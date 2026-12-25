# CI/CD

Only `release.yml` publishes (pub.dev, on a pushed version tag; see "Releases" below), and only its `tag` job creates that tag. Nothing else here publishes, tags or
deploys. All workflows except `claude-review.yml` (owned by the org's shared workflow, which needs
`pull-requests`/`issues` write, `id-token` write and a secret) use top-level `permissions: contents: read`
and checkout with `persist-credentials: false`; the one other permission is `id-token: write` on the two publishing jobs and the `update-sdk-metadata` job of `release.yml`. The one secret is the GitHub App key of `release.yml`'s `tag` job, used there only.

## Workflows

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | PR, push to `main`, manual (any branch) | Format, bridge and option codegen, analyze + test, the iOS build and XCTests (pushes only; a PR is checked on a Mac first: "iOS" below), Android APK build, `pub publish --dry-run`, the `pana` score, and the aggregate `ci-ok` |
| `native-pins.yml` | weekly (Mon 06:17 UTC), manual | Verifies the pins in `native-versions.json` still exist upstream, and that the vendored option manifests are still the SDKs' published ones (`dart scripts/sync_option_manifests.dart --check`). Network checks live only here, never in PR CI |
| `release.yml` | manual (`dryRun` true by default: a rehearsal; false from `main`: a release), push of a tag `v<version>` | The release. By hand: the gate, then after the `release-tag` approval the tag `v<version>`, created with a GitHub App token. On that tag push: the gate again, then publish `bugsee_flutter`, then `bugsee_flutter_feedback`, to pub.dev with OIDC, then update the SDK version file. See "Releases" |
| `claude-review.yml` | PR opened / updated | Calls the shared org review workflow. Advisory; do not require it (needs an org secret, unavailable to fork PRs). Do not edit it here |

### `ci.yml` jobs and check names

| Job id | Check name(s) | Runner | Notes |
|---|---|---|---|
| `format` | `format` | ubuntu | `dart format --set-exit-if-changed` over `lib test example/lib example/integration_test scripts pigeons packages`, run on the floor Flutter because formatter output changes between Dart releases |
| `bridge-codegen` | `bridge codegen is current` | ubuntu | `dart scripts/generate_pigeon.dart --check` (and the same with `--package packages/bugsee_flutter_feedback` for the feedback package's own bridge, plus `dart analyze` of both generator packages): regenerates the Dart/Java/Swift bridge from `pigeons/bridge.dart` with the pinned pigeon and fails if a committed generated file differs (the tree is left untouched). Runs on the floor Flutter because the generated Dart is `dart format`ted and formatter output varies by release. It also runs `dart analyze` in `pigeons/` (excluded from the root analysis, which has no `pub get` for it). Fix: run `dart scripts/generate_pigeon.dart` and commit |
| `options-codegen` | `option registry is current` | ubuntu | `dart scripts/generate_options.dart --check`: regenerates `lib/src/options/option_registry.g.dart` and `bugsee_options.g.dart` from the vendored manifests (`test/fixtures/option_manifests`) and fails if a committed file differs. Offline. Floor Flutter (the generated Dart is `dart format`ted). Fix: run it without `--check` and commit. See "Option registry" |
| `test` | `analyze + test (floor)`, `analyze + test (stable)` | ubuntu | `flutter analyze`, `flutter test`, and the same two in `packages/bugsee_flutter_feedback` (`test/feedback_package_drift_test.dart` guards what must agree across the packages) (includes the option registry/parity tests and the drift guards, among them `test/secure_rects_drift_test.dart` for the constants the secure-rectangle store repeats in Java and Objective-C, and `test/report_handlers_drift_test.dart` / `test/report_enum_parity_test.dart` for the report pipeline and the report enums, which read `test/fixtures/report_enums.json`, `test/facade_drift_test.dart` for the failure codes, attribute limits and breadcrumb names the facade repeats in Dart/Java/Objective-C, `test/exceptions_drift_test.dart` for the exception carrier's name and limits and which SDK call each path makes, `test/exceptions_worker_contract_test.dart` (the worker's routing/parsing rules replayed on real captured entries), and `test/logs_drift_test.dart` for the log wire (`test/fixtures/log_wire.json`) and the source-attribution rules, `test/log_pipeline_test.dart` / `log_capture_test.dart` / `logs_facade_test.dart` (hooks, pipeline, runtime), and `test/network_drift_test.dart` for the network wire vocabulary (`test/fixtures/network_wire.json`) the capture repeats in Dart/Java/Objective-C and the option keys it reads (against the vendored manifests), `test/http_capture_test.dart` / `http_capture_fake_test.dart` / `network_pipeline_test.dart` / `network_service_test.dart` / `network_facade_test.dart` / `body_capture_test.dart` (real local `HttpServer`s, no network), `test/public_api_test.dart`, which pins the exported symbols and `Bugsee`'s members so an accidental export fails, `test/view_hierarchy_drift_test.dart` for the managed view hierarchy: the `vh` type and budgets read from SDK source into `test/fixtures/data_requests.json` by `scripts/extract_data_requests.dart`, the answer path never blocking, one place converting units, the builder reading no text) |
| `ios` | `ios build + XCTest (floor)`, `ios build + XCTest (stable)` | macOS Intel (`macos-26-intel`); **pushes to `main` and manual runs only** | `scripts/check_ios.sh`: the example's debug iOS build with SwiftPM (it uses both packages), and on the stable leg the XCTests of both Objective-C wrapper-test packages (`ios/wrapper_tests`, `packages/bugsee_flutter_feedback/ios/feedback_wrapper_tests`) on a simulator. macOS is required: SwiftPM and the simulator only exist there. Skipped on a PR, which is checked with the same script on a Mac before it is opened ("iOS" below) |
| `build-android` | `build apk (floor)`, `build apk (stable)` | ubuntu | Debug APK of the example app (both packages), then the JUnit tests of both plugins (`:bugsee_flutter:testDebugUnitTest :bugsee_flutter_feedback:testDebugUnitTest`). Frees runner disk first (otherwise "No space left on device") |
| `publish-check` | `pub publish dry-run` | ubuntu | Runs on the floor Flutter, for BOTH packages: the root, whose archive (`flutter pub publish --to-archive`) is then listed by `scripts/check_pub_archive.sh` and fails on the sibling, any `pigeons/` or `wrapper_tests` tree, `local.properties`, `*.iml`, logs, build output or a lock file; then `scripts/publish_feedback.sh` (a dry-run of the sibling, with the same archive check, from a copy of the workspace made from the TRACKED files only (never the working tree: outside git pub no longer applies the root `.gitignore`, so untracked editor/build files would be published) without `.git`: pub applies every `.pubignore` between the git root and the package, so the root's `/packages/` rule hides the sibling when it is published from its own directory here). Package validity only. Fails on warnings (e.g. CHANGELOG missing the pubspec version, dirty git tree). Never uploads, needs no credentials |
| `pana` | `pana (pub.dev score)` | ubuntu | Scores the CORE the way pub.dev does (`scripts/pana_check.sh`, the floor Flutter). pana and everything it resolves are pinned by the committed `tools/pana/pubspec.lock` (`dart pub get --enforce-lockfile`; raise pana by editing `tools/pana/pubspec.yaml`, running `dart pub get` and committing both). The verdict is per section from pana's JSON: every section must be full, except the dependencies section, which may lose `PANA_DEPENDENCY_ALLOWANCE` points (default 10: "all dependencies on their latest version" moves when a dependency publishes, which no commit of ours causes); a loss anywhere else fails whatever the dependencies scored, and the sections that lost points are printed. 160/160 today. What stays unpinned: the pub.dev data pana reads (latest versions, advisories) and the SDK. The feedback package cannot be scored here: pana resolves its core dependency from pub.dev, so `release.yml` scores it after the core is live |
| `ci-ok` | `ci-ok` | ubuntu | `if: always()`; fails unless every job above succeeded (failed, cancelled and skipped needed jobs all fail it). Deliberately not `!cancelled()`: that would skip `ci-ok` on a cancelled run, and a skipped required check counts as passing |

Concurrency: PR runs of the same ref cancel superseded (running or pending) runs; every
push to `main` has its own group (its SHA), so none is cancelled or replaced. Every job has a `timeout-minutes`. Flutter SDK and pub cache use
`subosito/flutter-action`'s `cache: true`; no build outputs are cached or uploaded.

## Device verification harness (not in CI)

`scripts/device/` (Dart; `doc/verification.md`) builds the verification app (`example/lib/verify_main.dart`),
drives it on an Android emulator and an iOS simulator through the loopback mock API, and asserts the workbook Part 9 recipes
(native `SIGSEGV`, airplane-mode retention, crash across an update, obfuscated builds, secure regions at other densities,
hot restart). It needs a device and builds, so no workflow runs it; what CI runs is its pure core: the parsers, the
assertions and the 9.1 guards are tested in `test/device_harness_test.dart` (part of `flutter test`), together with drift guards
for everything the harness repeats (application id, bundle id, build flags, commands, mock endpoints, the pins it
reads from `native-versions.json`). The harness and its app are in `.pubignore` and in the archive check
(`scripts/check_pub_archive.sh`). Usage and the guards it applies by default are in `doc/verification.md`:

```bash
export VERIFY_GRADLE_HOME=<private gradle home>   # JDK 17/21; the default is build/device-verify/gradle-home
dart scripts/device/verify.dart build android      # debug, release (R8, --obfuscate), a second release, profile
dart scripts/device/verify.dart android --serial emulator-5554 --reuse
dart scripts/device/verify.dart build ios --udid <simulator>
dart scripts/device/verify.dart ios --udid <simulator> --reuse
```

## Device tests (not in CI)

`example/integration_test/{launch,cold_start,facade,launching_blackout,blackout_selfstop,exceptions,attachments,view_hierarchy,network,logs}_test.dart` (`network_test.dart` and `logs_test.dart` also need the stand-in API: `ISSUE_OK=1 UPLOAD_STATUS=503 python3 example/integration_test/support/mock_api.py 8196 /tmp/mock.log &` and `--dart-define=BUGSEE_ENDPOINT=http://10.0.2.2:8196`, or `http://localhost:8196` for iOS; it listens on 127.0.0.1 only) need the real SDKs and a device, so they run by hand. `launching_blackout_test.dart` needs the stand-in on both platforms (`--dart-define=BUGSEE_ENDPOINT=http://10.0.2.2:8196` on the Android emulator, `http://localhost:8196` on the iOS simulator; it fails without, the uploaded bundle is what it asserts), and on iOS without it the SDK refuses the placeholder token and stops itself mid-test. `blackout_selfstop_test.dart` is iOS only and the opposite: it needs that self-stop, so run it with the placeholder token and no `BUGSEE_ENDPOINT` (with the stand-in it waits 20 s and fails)
(the device harness above drives the verification app, not these): `cd example && flutter test integration_test/facade_test.dart -d <emulator or simulator>`.
`network_test.dart` needs a stand-in for the Bugsee API as the SDK's endpoint (`--dart-define=BUGSEE_ENDPOINT=http://<host>:<port>`; an Android debug build needs cleartext traffic allowed for that, which the example does not do: see `doc/network.md`) and `--dart-define=NET_HOLD=<seconds>` to keep the app alive while its bundle is read with `adb shell run-as`.
`logs_test.dart` needs the same stand-in (`mock_api.py` keeps the uploaded bundle, whose `log.json` is the readback; see `doc/logs.md`) and `--dart-define=LOGS_HOLD=<seconds>`. A plain `flutter test` run does NOT show the SDK's console echo of `print` (its zone sends `print` to the test reporter); use a plain app run for that. They use a placeholder token; iOS's SDK stops itself after the first refused upload, which `facade_test` accounts for (see
`.claude/CLAUDE.md`). `view_hierarchy_test.dart` needs no server: it picks a closed local port as the endpoint itself: on Android the SDK keeps the report bundle and the test reads its `viewtree.json` from the app's own files directory; on iOS it reads the SDK's capture buffer. The facade's own JUnit (`FacadeOpsTest`) and XCTest (`BGSFlutterFacadeOpsTests`) run in the `build-android` and `test` jobs.

## Option registry

Both SDKs publish an immutable options manifest per release (`https://download.bugsee.com/sdk/options/<sdk>/<version>.json`,
format in bugsee/specs `sdk/options`), generated from their live option registry. The two for the pins in
`native-versions.json` are vendored verbatim in `test/fixtures/option_manifests/{android,ios}.json`, so everything
reads them offline: `scripts/generate_options.dart` (the typed `BugseeOptions`, its enums, the registry), the Dart
parity tests (`test/option_manifests_test.dart`: strict on keys, types and enum values across platforms, default
differences listed explicitly), the JUnit test of the Android enum table and the XCTest against the real iOS
framework. Four checks, by where their inputs live:

| Check | Where | Inputs |
|---|---|---|
| `dart scripts/generate_options.dart --check` | PR CI (`options-codegen`) | the committed manifests and `docs.json` |
| `flutter test` (`option_manifests_test`, `options_registry_test`, `launch_options_test`, `launch_drift_test`) | PR CI (`test`) | the committed manifests |
| `dart scripts/sync_option_manifests.dart --check` | weekly `native-pins.yml`, or by hand | the network (the published manifests) |
| `dart scripts/verify_option_manifests.dart ...` and `dart scripts/extract_option_docs.dart ... --check` | by hand | the private SDK checkouts (Android tag, iOS `origin/release`); never CI |

Bumping a native pin: edit `native-versions.json`, run `sync_option_manifests.dart`, the two source scripts, then
`generate_options.dart`, and commit the diff: the review shows exactly which options appeared, changed or went.
The generator and the parity tests fail on anything that needs a decision (a new enum, a type that differs between the
platforms, a new default difference).

## How the floor is tested

`native-versions.json` `flutter.min` (3.50.0) is the Flutter floor and `flutter.dart` its
Dart. The `test` and `build-android` matrices each have a `floor` leg pinned to that
version and a `stable` leg. The `format` and `publish-check` jobs also run on the floor. The drift guard
(`test/native_versions_test.dart`) fails if a workflow's floor version, a `setup-java`
version or the `native-pins.yml` Dart SDK stops matching the JSON, so bumping the floor
means editing the JSON and the workflows together.

The floor cannot go lower on Linux/Windows: the plugin is SwiftPM-only, so
`flutter pub get` fails before 3.41.0 (measured; see PLAN.md, decision D5); the floor is 3.50.0 for other reasons (D5).

## Bridge codegen (Pigeon)

The Dart <-> native bridge is generated by Pigeon from `pigeons/bridge.dart`; the outputs
(`lib/src/bridge/messages.g.dart`, `android/.../Messages.java`,
`ios/.../Messages.g.swift`) are committed. The Pigeon version is pinned in
`native-versions.json` (`pigeon.version`), in `pigeons/pubspec.yaml` and by
`pigeons/pubspec.lock`; the drift guard compares them and the "Autogenerated from Pigeon
(vX)" header of every output. Pigeon lives in its own pure-Dart package (`pigeons/`)
for a reason that no longer holds (it needed a newer `meta` than Flutter 3.41.0 shipped; the 3.50.0 floor ships meta 1.19.0, so it could be a
dev_dependency of the plugin; not changed here). To change the bridge or bump Pigeon: edit, run
`dart scripts/generate_pigeon.dart` (needs network for `pub get`) and commit the result.
The generated Dart is formatted with the `dart` on PATH, so run it on the floor Flutter.

`.pubignore` replaces `.gitignore` for `pub publish`; it repeats the `.gitignore` rules
and drops `pigeons/`, `packages/` (the feedback package is published by itself, from its own directory, which has its own `.gitignore`/`.pubignore`) and `ios/wrapper_tests/` (whose `Sources` is a symlink pub would
publish as a full duplicate of the Objective-C sources).

## Two packages, one workspace

The repository is a pub workspace: the root `pubspec.yaml` lists `packages/bugsee_flutter_feedback` and `example`, so one
`flutter pub get` at the root resolves all three (one lock file at the root, COMMITTED, so CI and the example build resolve the same versions every run and a transitive release cannot break a job without a diff; the example has no lock of its own; `.pubignore` keeps it out of the published archive). Every `flutter pub get` in `ci.yml` is `--enforce-lockfile` (the floor legs of the two matrices, and the single-leg jobs, which run on the floor); the stable legs may move. To change a dependency: `flutter pub get` on the floor Flutter (3.50.0) and commit `pubspec.lock`.
The feedback package depends on `bugsee_flutter` by a hosted constraint that resolves to the sibling inside the workspace. They are
published separately and in order (core, then feedback); both dry-runs are in `publish-check`. The package-local checks run
inside the existing jobs (no job was added for it; the one new job, `pana`, scores the core and is in the `ci-ok` aggregate, so the branch protection needs no change).

## iOS wrapper tests

The plugin's own Swift package cannot host a test target (its Swift target imports
`Flutter`, which only the Flutter tool supplies). `ios/wrapper_tests` is a test-only
package whose `Sources/BugseeFlutterWrapper` is a symlink to the shipped Objective-C
target, so XCTest runs against exactly the shipped code. Locally:
`cd ios/wrapper_tests && xcodebuild test -collect-test-diagnostics never -scheme bugsee_flutter_wrapper_tests -destination 'platform=iOS Simulator,name=iPhone 17'` (without `-collect-test-diagnostics never` a failing run can sit for 10 minutes collecting diagnostics). The secure-rectangle tests need a simulator whose screen scale is not 1 (every current iPhone): two of them assert that and fail rather than pass vacuously on a 1x screen (workbook 5.3.3). The tracker tests create real `UIWindow`/`UIView`s.

## JDK

Android builds need JDK 17 or 21 (`native-versions.json` `android.jdk`). CI uses Zulu 21.
JDK 25 (Android Studio's bundled JBR) is not in the supported set: the example built a debug APK with it on Gradle 9.3.1 (measured), but CI runs 21.
Locally, point `JAVA_HOME` and `GRADLE_OPTS=-Dorg.gradle.java.home=...` at a 17 or 21 JDK.

The example builds with Gradle 9.6.0 and Android Gradle Plugin 9.5.3 (newer than Flutter 3.50 knows, AGP up to 9.4, and than its template, AGP 9.3.1 with Gradle 9.5.0; AGP 9.5 needs Gradle 9.6 at least; the README tells apps to keep the template pair), without the `kotlin-android` plugin;
`example/android/gradle.properties` keeps the two opt-outs Flutter's migrator writes (`android.builtInKotlin=false`, `android.newDsl=false`).
The example and tests import `material_ui` (`package:flutter/material.dart` is deprecated since 3.47).

## iOS

The iOS build and the XCTests run on macOS only, and hosted macOS runners are scarce (on 2026-12-22 no
hosted macOS job of the org started for hours, while Linux and Windows ran). So the `ios` job runs on
pushes to `main` (and on a manual run of `ci`, from any branch) only, and a PR is checked on a Mac before it is opened:

```sh
PATH=~/fvm/versions/3.50.0/bin:$PATH scripts/check_ios.sh   # the floor; the script picks an iPhone simulator
```

It must pass before the PR is opened; if it fails, fix it first. Name in the PR what it ran on (the script's last
line: commit, Flutter, and `xcodebuild -version` at the top). `ci-ok` accepts `ios` skipped on a PR and
nowhere else (a push needs it to succeed, so the release gate, which reads `ci-ok` on the release commit,
still needs the iOS job green on `main`). `test/native_versions_test.dart` guards the job's `if:`, the
script call and the `ci-ok` rule. If a leg on `main` is cancelled without a step having run (no runner),
re-run only the failed jobs of the newest run. The job runs on `macos-26-intel` (x64), not `macos-latest`:
in 2026-12 GitHub reported "capacity constraints" for macOS arm64 runners, and the floor leg on `main`
went unacquired five attempts running; the Intel image is the same macOS 26 with the same default Xcode
(26.6) the arm64 runs used. The script deletes `build/ios` on exit: Flutter 3.50's SwiftPM
copy of the plugin root nests `build/` into itself at the repo root.

## Releases

`release.yml` publishes BOTH packages from one tag, in lock-step (the same version in both pubspecs). The tag form is `v<version>`
(`v10.0.0`, `v10.0.0-beta.1`; the form the 9.x tags use). pub.dev needs a tag pattern with `{{version}}`: `v{{version}}` for each package, and the
workflow's `on.push.tags` matches it. Authentication is pub.dev's automated publishing (GitHub OIDC, [dart.dev docs](https://dart.dev/tools/pub/automated-publishing)):
no secret exists. pub.dev accepts it only from a run triggered by a TAG PUSH ("Pub.dev rejects publishing from GitHub Actions triggered without a
tag"), so a release is **one workflow, one button, two runs**:

1. Actions, `release`, Run workflow from `main`, `dryRun` unticked: the whole `gate` (below), then the `tag` job (after the `release-tag` approval)
   creates the tag with a GitHub App token. With `dryRun` ticked (the default) the run is a rehearsal: the `gate` only, from any branch.
2. That tag push starts `release.yml` again: the `gate` on the tagged commit, then the publish jobs, with no further approval.

The run that creates the tag cannot publish (it was not triggered by a tag push), and a tag pushed with the workflow's `GITHUB_TOKEN` would start no
second run, hence the App. The full gate runs BEFORE the tag exists, so a release that cannot publish (a failed dry run, archive check or pana score)
never leaves a tag behind (only an admin can delete one). A tag pushed by hand starts run 2 the same way.

| Job | Needs | Permissions | What it does |
|---|---|---|---|
| `gate` | | `contents: read`, `checks: read` | A release by hand: run from `main`, `main` not moved since the dispatch, the tag absent (its summary names the commit and the tag a reviewer approves). A tag push: the tag's commit is reachable from `origin/main`. Both: `scripts/check_release.sh` (tag == both pubspec versions == both CHANGELOG top entries; the wrapper identity, the feedback lower bound and the pins are compared by the `flutter test` below); a successful `ci-ok` check run exists on the commit (so the iOS and Android builds were green); then on the floor Flutter: format, both Pigeon checks, the option registry check, `flutter analyze` and `flutter test` (root and feedback package), `flutter pub publish --dry-run`, the core archive through `scripts/check_pub_archive.sh`, `scripts/publish_feedback.sh` (dry run) and the pana score of the core (`scripts/pana_check.sh .`). Holds no token and no environment |
| `tag` | `gate`; a release by hand only | `contents: read`; `environment: release-tag`; the App token | Re-checks with the read-only token that `main` is still the gated commit (the approval may come hours later: a fix or revert that landed meanwhile is never skipped), mints a GitHub App installation token (`actions/create-github-app-token`, pinned by SHA) for this repository with `contents: write` only, and creates the annotated tag (message: the version, unsigned, like `v10.0.0-beta.1`) on the gated commit through the REST API. No checkout, no step condition |
| `publish-core` | `gate`; tag push only | `contents: read`, `id-token: write`; `environment: pub.dev` | `dart-lang/setup-dart` (it exchanges the runner's OIDC token for the pub.dev credential, `PUB_TOKEN`; `subosito/flutter-action` does not), then `flutter pub publish --force` of `bugsee_flutter` (skipped when that version is already live: a re-run is safe) |
| `publish-feedback` | `gate`, `publish-core`; tag push only | the same; same environment | Waits (`scripts/pub_dev_status.sh wait`, 20 minutes) until the core version is live on pub.dev, then the pana score of the feedback package (`scripts/pana_check.sh packages/bugsee_flutter_feedback`: below the bar it stops this package before anything is uploaded), then `dart-lang/setup-dart` (the credential is short-lived, so it is minted after the wait), then `scripts/publish_feedback.sh --publish --yes`: it refuses a dirty tree and publishes from a copy of the TRACKED files (see its header). Skipped with a warning and a step summary when the package does not exist on pub.dev yet (below); skipped when that version is live |
| `update-sdk-metadata` | `publish-core`; tag push only | `id-token: write` only; `environment: sdk-metadata` | Runs the shared action `bugsee/.github/actions/update-sdk-metadata` (pinned by SHA, bugsee/.github#14) with `sdk: flutter`, the released version (`publish-core`'s `version` output, which is the gate's tag-derived version) and `vars.SDK_METADATA_ROLE_ARN`, to keep `latest` in `https://download.bugsee.com/sdk/meta/flutter/latest.json` current. A pre-release tag leaves `latest` alone on purpose (the action ignores pre-releases): the job is green with no change. No checkout, no pub.dev credential, no secret: its only credential is its AWS OIDC token. Never runs on a rehearsal. Until `SDK_METADATA_ROLE_ARN` is set on the `sdk-metadata` environment it fails (the release is already out: set the variable, then *Re-run failed jobs*). Restrict that environment's deployment branches and tags to `v*`, the same as `pub.dev`, so only a tag-push run can enter it |

- **Concurrency.** Tag pushes share the group `release`, never cancelled: a running release finishes first. GitHub keeps one running and ONE pending run per group, so a third tag push replaces the pending one (re-push it). Releases by hand share the group `release-tag`, so two never race for one tag. A rehearsal has a group of its own (`release-dry-<run id>`) and cannot displace a release.
- **The checked commit is the published one.** The publish jobs check out `github.sha`, not the tag's current target, so a tag moved after the gate publishes nothing unchecked.
- **First version of the feedback package.** pub.dev can enable automated publishing only for a package that already exists, so the very first version
  of `bugsee_flutter_feedback` is published by hand once (PLAN.md, release checklist). Until then `publish-feedback` publishes nothing and says so
  (the core is already out by then). After the manual publish and enabling automated publishing, the next tag publishes it.
- **Guards.** `test/native_versions_test.dart` ("workflows"): only `release.yml` publishes; a publishing job is under `environment: pub.dev`,
  holds `id-token: write`, needs `gate`, and publishes in a step that runs on a tag push only; `id-token: write` appears nowhere else but the `update-sdk-metadata` job, which must need `publish-core`, run on a tag push only in `environment: sdk-metadata`, hold exactly `id-token: write`, have no `run` step, checkout or secret, and pin the action by full SHA (mutation
  tests show each break failing); the gate repeats `ci.yml`'s format and codegen commands. `test/release_scripts_test.dart` runs both scripts
  (the pub.dev one against a local server). `scripts/pub_dev_status.sh` treats anything but 200/404 as an error, never as "not there".
- **Approvals.** A release is ONE approval: `release-tag`, before the tag exists; everything after it (the tag, its run, both publishes, the SDK
  version file) runs without waiting. The `pub.dev` and `sdk-metadata` environments have no reviewers, only the rule that a `v*` tag-push run may
  enter them: only an admin or the App can create a `v*` tag ("Release tag creation (v*)"), and the App tags only after the `release-tag` approval,
  so a tag push is already an approved release (until 2026-12 `pub.dev` also had reviewers: three approvals per release, the second and third
  repeating the first). A tag an admin pushes by hand therefore publishes without an approval.
  **Self-review** is allowed on `release-tag` (`prevent_self_review: false`, the setting of 2026-12): with two maintainers, one can dispatch and
  approve. Turning on "Prevent self-review" makes every release need the other maintainer: a choice for the owner, not a default.
  **Setup** (GitHub settings, not repo files): a GitHub App with repository permission Contents read and write (nothing else), installed on
  `bugsee/bugsee-flutter` only; environment `release-tag` with required reviewers and deployment branches limited to `main`, holding the variable
  `RELEASE_TAG_APP_CLIENT_ID` (the App's client id) and the secret `RELEASE_TAG_APP_PRIVATE_KEY`. **Two tag rulesets on `refs/tags/v*`**, because a
  bypass covers every rule of its ruleset: "Release tag creation (v*)" (rule `creation`; bypass: the Admin role and the App) and "Release tags (v*)"
  (rules `update`, `deletion`, `non_fast_forward`; bypass: the Admin role only). So the App may create a release tag and can never move or delete one,
  whatever its token's `contents: write` would otherwise allow. Check with
  `gh api repos/bugsee/bugsee-flutter/environments/release-tag` and `gh api repos/bugsee/bugsee-flutter/rulesets`. Guard: `tagJobViolations` in
  `test/native_versions_test.dart` (the gate's checks for a release by hand, each read as its `if:`, its test AND its `exit 1`; the `tag` job for a release
  by hand only, its one condition at job level and none on a step; `needs: [gate]`, the environment and no checkout; its first step the re-check of `main`
  with the read-only token; the action pinned with exactly those inputs; the key the file's only secret; the last step creating one ref under `refs/tags/`
  and nothing else; no other workflow holds the App or writes a ref; mutation tests for each).
- **Tagging by hand** still works (an admin; the ruleset lets nobody else create `v*` tags): `git tag -a v<version> -m "<version>" <commit> && git push origin v<version>`
  on the commit with a green `ci-ok`. `-s` needs a signing key; the release tags so far are annotated, not signed.
- **Manual fallback.** From a clean checkout of the tag on the floor Flutter: `flutter pub publish` for the core, wait until it is live, then
  `scripts/publish_feedback.sh --publish`. Never from an agent.

Maintainer setup (nothing here applies it): see the PR description of the release pipeline, "Approvals" above and PLAN.md, release checklist steps 0 and 7.

## Default branch

The rewrite lives on `main`, the default branch (it was `nextgen` until 2026-11-23; that branch is kept as the
archive of the per-change history and is no longer used). GitHub reads `dependabot.yml` and fires `schedule:`
triggers only from the default branch, so `native-pins.yml` and `dependabot.yml` work as they are: no
`target-branch`, and `native-pins.yml` checks out the default tree without a `ref`. Without a `target-branch`, the
`com.bugsee*` ignore rules also apply to Dependabot's security updates (GitHub makes the exception only when
`target-branch` is set), so a Bugsee pin is never bumped by Dependabot, security fixes included: such upgrades
are reviewed and made by hand through `native-versions.json`. The 9.x line is the `release` branch.

## Dependabot, templates

`dependabot.yml` bumps GitHub Actions, pub (root, `example`, `packages/bugsee_flutter_feedback`) and Gradle (`android`,
`example/android`, `packages/bugsee_flutter_feedback/android`) weekly. Bugsee's own artifacts are pinned in `native-versions.json`,
which Dependabot cannot read, and `example/android/settings.gradle.kts` repeats the Gradle plugin version literally. Both Gradle entries therefore `ignore` `com.bugsee*`, so Dependabot cannot bump a pin and break the drift guard; pins only change by hand, through the JSON.
`pull_request_template.md` carries the review checklist. There is no `CODEOWNERS`: the
org has no team that clearly owns this repo (teams: admin, android, bugsee, ios, web) and
the Android repo routes to individuals. Add one once an owner is chosen.

## Recommended branch protection (human admin action; not applied by this PR)

For `main`:

- Require a pull request before merging; require at least 1 approving review; dismiss
  stale approvals on new commits.
- Require status checks to pass, with **only `ci-ok`** as the required check; require the
  branch to be up to date before merging.
- Block force pushes and branch deletion; include administrators if the plan allows.
- Do not require `claude-review` or `native-pins`.
- Plan limits apply: on the free plan some of these (required reviews, required checks on
  private repos) may be unavailable; the Android repo documents the same constraint.

`native-pins` failing is a signal to act (a pin disappeared or an upstream is down), not a
merge gate. Run it from the Actions tab (`workflow_dispatch`) after changing a pin.

## Not verified outside GitHub

Workflows only run on GitHub. Locally they are checked with `actionlint`, a YAML parse,
and the drift guard; the script behind `native-pins.yml` is run against the real pins with
`dart scripts/check_native_pins.dart`.
