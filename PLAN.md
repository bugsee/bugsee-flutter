# Bugsee Flutter SDK 10.x: project status

The 7.x rewrite of `bugsee_flutter` (package version `10.0.0-beta.2`; on pub.dev, both packages; the feedback package's first version was published by hand, later ones by `release.yml`) on `main` (formerly the `nextgen` branch, kept as the archive), plus the separate
`bugsee_flutter_feedback` package. **The implementation is feature complete and merged**; what remains is the owner's decisions, the
known gaps below and the release itself. Sources: the wrapper workbook (`sdk/wrapper-workbook` in `bugsee/specs`, the authoritative
order of work; how it is met: [doc/workbook-conformance.md](doc/workbook-conformance.md)), the wrapper, options, report and identity specs in the
same repository, and the React Native 7.x SDK as the reference design.

Contents: [Status](#status) | [Decisions taken](#decisions-taken) | [Open decisions](#open-decisions-for-the-owner) |
[Known gaps and filed issues](#known-gaps-and-filed-issues) | [Release checklist](#release-checklist) |
[Runtime verification](#runtime-verification-of-launch-and-options) | [Phase record](#phase-record) | [Test and mutation record](#test-and-mutation-record)

## Status

| Area | State | Docs |
|---|---|---|
| Foundations: pins, drift guards, CI, wrapper registration before launch, identity | Done | [architecture](doc/architecture.md), [CI.md](.github/CI.md) |
| Pigeon bridge, lifecycle, secure rectangles, report handlers | Done | [architecture](doc/architecture.md) |
| Options (100 typed fields), launch, stop, status | Done | [README](README.md) |
| Public facade: attributes, user, events, traces, logs, breadcrumbs, notify, blackout, upload, dialog, lifecycle stream, `BugseeSecureView` | Done | [api-surface](doc/api-surface.md) |
| Dart exceptions and obfuscated-stack support | Done | [exceptions](doc/exceptions.md) |
| `dart:io` network capture | Done | [network](doc/network.md) |
| `print` / `debugPrint` log capture | Done | [logs](doc/logs.md) |
| Flutter view hierarchy (`vh`) | Done | [view-hierarchy](doc/view-hierarchy.md) |
| Attachments, annotated screenshots, `createReport` | Done | [attachments](doc/attachments.md) |
| Feedback package `bugsee_flutter_feedback` | Done | [its README](packages/bugsee_flutter_feedback/README.md) |
| Device verification harness (emulator and simulator) | Done, not in CI | [verification](doc/verification.md) |
| Documentation pass, migration guide | Done (this pass) | [doc/README.md](doc/README.md) |
| **Not exposed on purpose** | APM transactions and spans, the appearance system, `relaunch`, secure rectangles and activities (replaced by `BugseeSecureView`), `deleteCollectedDataOnDevice`, native views | [api-surface](doc/api-surface.md) |
| **Not verified** | the production backend; what a backend (apidev, 2026-11-23) made of the uploaded symbols and crashes: symbolication was read back by hand (apidev, 2026-11-24): Android and iOS native frames symbolicated, iOS Dart exceptions raw until bugsee-appserver#280 and bugsee-background-worker#182 are deployed; the harness's own read-back and its other later checks have never run on a device or backend, see scenario 11 | [verification](doc/verification.md) |

## Decisions taken

| # | Decision | Reason |
|---|---|---|
| D1 | **Native pins:** Android 7.7.0 (Maven Central), iOS 7.2.0 (stable) via SwiftPM `github.com/bugsee/spm`; every pin in `native-versions.json` with provenance | one source, compared by tests |
| D2 | **iOS is SwiftPM only**, no podspec | Bugsee publishes no CocoaPods pod |
| D3 | **Compatibility with the 9.x Dart API: deferred** to the owner (see below). The facade is isolated in `lib/src/bugsee.dart` / `bugsee_runtime.dart` so a layer could sit beside it | |
| D4 | **The feedback chat is a separate package**, mirroring the native split and React Native | apps that never show it do not carry SwiftUI / Compose |
| D5 | **Flutter floor 3.50.0 / Dart 3.14.0** (moved from 3.41.0 / 3.11.0 on 2026-11-12, user decision for the 10.0 major: Direct Interop, AGP 9, `material_ui`; the rest of this row is the measurement behind the old floor, which is now the lowest the SwiftPM-only plugin could have). The plugin is SwiftPM-only, so `flutter pub get` fails on Linux and Windows with "only Swift Package Manager compatible" before 3.41.0. Measured on CI (Linux): 3.27.0/3.27.4, 3.29.0/3.29.3, 3.32.0/3.32.8, 3.35.0/3.35.7, 3.38.0/3.38.9/3.38.10 fail; 3.41.0, 3.41.9, 3.44.0, 3.44.9, 3.47.7 pass (no stable 3.39 or 3.40). Competitor floors (pub.dev, 2026-10-20): Sentry >=3.44, Firebase and Datadog >=3.27, Bugsnag, Shake and Embrace >=3.10, Instabug >=1.17. macOS developers on older Flutter could enable SwiftPM by hand; unsupported | the SwiftPM minimum (3.41.0) is a consequence of D2; the 3.50.0 floor is a choice (this row's first sentence) |
| D6 | **A clean break from 9.x**: a new facade, typed `BugseeOptions`, `LaunchResult`; migration guide instead of a shim ([doc/migration-from-9x.md](doc/migration-from-9x.md)) | the 9.x API wraps 6.x SDK concepts (pause/resume, appearance, flat option keys) |
| D7 | **Pigeon** for the bridge (typed host API, Dart/Java/Swift committed, version pinned); **no Pigeon enum**: enums cross by SDK value or name | Pigeon sends ordinals; workbook 7.4 |
| D8 | **The app applies the Bugsee Gradle plugin** (4.1.2, mandatory, not autolinkable), no ordering workaround is needed (upstream #33 is fixed in 4.1.0) | a Flutter plugin cannot apply a plugin to the app |
| D9 | **Dart errors are filed as error reports by default** (`reportAsCrash: false`; `true` is an opt-in) | Dart errors never end the app; crash reports count against crash-free sessions and replace iOS's single stored crash report; RN files only fatal errors as crashes |
| D10 | **Capture of what only Dart sees is opt-in and explicit** (`installNetworkCapture`, `installLogCapture`, `installErrorHandlers`), filters run in Dart first and fail closed | privacy; nothing changes for an app that does not call them |
| D11 | **One pub workspace, two packages published separately** (core first, then feedback), one committed `pubspec.lock` at the root with `--enforce-lockfile` in CI, a hosted (not path) constraint between them, lock-step versions | lets the feedback package depend on the core without a path dependency or overrides |
| D12 | **A native wrapper replaced on identity refinement; process-wide stores outside it** (secure rectangles, lifecycle hub, view-hierarchy snapshot, network channel) | workbook 5.4.2 |
| D13 | **Direct Interop is not used in 10.0** (the floor moved to Flutter 3.50 partly for it, D5): the bridge stays Pigeon over platform channels (D7). Pigeon's interop mode is preview and Kotlin-only on Android; the stable generators (JNIgen, FFIgen) work on our Java and Objective-C but a synchronous call cannot help the calls the SDK makes on the main thread. A candidate for the secure-rectangle store only, after a frame-capture measurement | [doc/direct-interop-spike.md](doc/direct-interop-spike.md) |
| D14 | **The view-hierarchy walk is sliced after a quiet stretch, strictly consistent, with the unsliced walk as the floor** (issue #28; ported from the Unity SDK's sliced `vh` walk, bugsee-unity PR #286, with two deliberate differences: strict restart instead of weak consistency, and slices only in quiet stretches, never between frames). 1-4 ms slices (12% of a frame), a frame abandons the walk, three abandoned walks in a row give way to a walk in one piece; first snapshot, `busyCap`, retry and explicit capture stay in one piece | [doc/view-hierarchy.md](doc/view-hierarchy.md) "The sliced walk"; the gain in dropped frames is **not yet measured on a device** (a harness, `example/integration_test/view_hierarchy_slicing_timing_test.dart`, exists; the one attempt on 2026-11-23 stopped because the phone went offline over USB before install) |

## Open decisions for the owner

1. **A 9.x compatibility layer** (D3): offer a `bugsee.dart`-style shim over the 10.x facade, or none. The migration guide is written for
   "none".
2. **Whether to publish**, and when. Both native pins are stable releases now (Android 7.7.0, iOS 7.2.0; the iOS pin was `7.0.0-beta7`, then `7.0.0`, until then), so a stable
   `10.0.0` is no longer blocked by a beta dependency; **decided 2026-11-23: a beta first** (`10.0.0-beta.1`, published 2026-11-27; `10.0.0-beta.2` with Android 7.7.0, iOS 7.2.0 and Gradle plugin 4.1.2); the stable `10.0.0` follows the beta soak and the remaining device and backend verification.
3. **pub.dev name and ownership.** `bugsee_flutter` exists on pub.dev (latest `9.0.4`, publisher `bugsee.com`), so 10.x continues that
   package. `bugsee_flutter_feedback` does not exist yet (checked 2026-10-22) and must be created under the same publisher.
4. **Versioning of the first release**: `10.0.0-beta.1` first, `10.0.0` after the beta (was `10.0.0-dev.1`). The versions in `pubspec.yaml` (both packages), `wrapper_identity.dart`,
   the iOS `BGSFlutterWrapper.m` and `feedback_version.dart` must move together (a drift guard checks it).
5. **The default branch.** Done 2026-11-23: `nextgen` was squash-merged into `main` (the repository requires linear history; `nextgen` stays as the archive of the
   per-change history), so `native-pins.yml` and Dependabot run on the rewrite (`.github/CI.md`, "Default branch"). The `release` branch is the 9.x line;
   open PR #1 targets it.
6. **Required checks and CODEOWNERS** (`.github/CI.md`): branch protection with only `ci-ok`, and an owner team.
7. **Real-device verification** before a stable release (below).

## Known gaps and filed issues

State re-checked with `gh issue view` on 2026-11-17 (no state changed since 2026-11-06). The pins moved to Android 7.5.0 / plugin 4.1.0 on 2026-11-06, to 7.5.1 / 4.1.1 on 2026-11-12, to Android 7.6.0 / plugin 4.1.1 / iOS 7.1.0 on 2026-11-17, and to Android 7.7.0 / iOS 7.2.0 on 2026-12-08, to plugin 4.1.2 on 2026-12-21 (the state below was not re-checked then); the closed rows are kept with how each was verified, at the version it was verified on.

| Issue | State | What |
|---|---|---|
| [bugsee-android-gradle-plugin#33](https://github.com/bugsee/bugsee-android-gradle-plugin/issues/33) | **closed, fixed in plugin 4.1.0** | `injectBugsee<Variant>BuildId` task validation: the example builds debug, release and profile from clean WITHOUT the ordering workaround (2026-11-06); the README snippet is gone |
| [bugsee-android#316](https://github.com/bugsee/bugsee-android/issues/316) | **closed, fixed in 7.5.0** | the report screenshot in a `SurfaceView` (Flutter's default): device-verified (scenario 9, both render modes: content, the secure box black, the rest equal to the unsecured frame) |
| [bugsee-android#309](https://github.com/bugsee/bugsee-android/issues/309) | **closed, fixed in 7.5.0** (`ca76e4eb4`; #324 `11d21c1a6`, #355 `9b45e488e` cover screenshot/clear/updateFrom) | stage re-check after `importFile`, atomic under the stage lock, a rejected `move` keeps its source. Read from source and covered by scenario 3 and the attachments test; the race itself was NOT re-measured on a device. The wrapper's own undo of a late add stays as defence in depth (its JUnit model still passes) |
| [bugsee-cocoa#291](https://github.com/bugsee/bugsee-cocoa/issues/291) | **closed**, `8ab24e8f9` is in `release@5c6b9d9db` (7.0.1) | `BugseeFeedback.setListener` ordering. The wrapper still never sets nil (kept; not re-measured on iOS) |
| [bugsee-cocoa#265](https://github.com/bugsee/bugsee-cocoa/issues/265) / [bugsee-android#299](https://github.com/bugsee/bugsee-android/issues/299) | **closed, in both pins** (fixed before iOS 7.0.1 / Android 7.5.1; the pins are 7.1.0 / 7.6.0 now, device-measured at the older ones) | the wrapper channel's `log` timestamp: implemented (`ageMs` on the bridge, `now - ageMs` on the SDK clock); measured on a device, Android: a line delayed 3 s by a filter is recorded 1 ms after the one printed before it and 4005 ms before the next. iOS is covered by XCTest only (no iOS run) |
| [specs#61](https://github.com/bugsee/specs/issues/61) | open | workbook 7.1: the Android recovered-report row disagrees with 7.4.2 (measured: not main, edits land) |
| [specs#63](https://github.com/bugsee/specs/issues/63) | open | the wrapper-channel README says "not implemented"; both SDKs ship it |
| [specs#64](https://github.com/bugsee/specs/issues/64) | open | `vh` spec and workbook 6.7 still call the Android wait unfixed; PR #120 is in 7.4.2 |
| [specs#65](https://github.com/bugsee/specs/issues/65) | open | workbook 1.4.2: the four-library logcat grep cannot reach 4 for APK-mapped libraries |

Other gaps, none with an issue:

* **One physical Android device has been used, for the Android 7.5.0 move** (WOD-LX1, Android 14, arm64): the integration tests `facade, launch, cold_start, exceptions, attachments, feedback, network, logs` pass; `view_hierarchy_test` fails on it because the 12 ms walk budget cuts a walk that takes 25-29 ms there in a debug (JIT) build (`truncated: true`, as designed; the emulator takes 3 ms): a speed effect, not an SDK change. In a profile build (AOT, `flutter drive --profile`) the same test passes on that device (one walk 8.9 ms for 327 nodes) and on the iPhone XS (5.2 ms for 310 nodes; its Android-only third test is skipped by design), so the failure is the debug build, not the budget or the SDKs. A true release build has no VM service, so no integration test can run in it. Walk cost on those devices (profile, median of 25): a lazy list screen of ~900 nodes took 17.0 ms (Android phone) and 1.7 ms (iPhone XS) before the type-name cache, and 10.3 ms and 0.8 ms after (same output, same node counts); an eager 1000-row `Column` took 55.6 to 38.4 ms and 6.9 to 4.5 ms, and, measured in one run against the unskipped walk, 40.7 to 30.5 ms and 4.6 to 3.5 ms with off-screen subtrees that stay inside their box skipped by a cheap check (same payload, tested both ways). Frame timing while scrolling with the publisher on vs off (profile, 3 rounds of 14 flings each, FrameTiming/vsync intervals): no measurable difference on a lazy list on either phone; on an eager 1000-row list a walk straight after a frame cost 2-3% of frames and raised the p99 interval by 1-2 vsyncs, so walks now wait for 100 ms without a frame (an endless animation still gets one per 3 s); after that the Android phone shows no difference and the iPhone XS p99 (55.6 vs 40.0 ms) is within the spread between its own off rounds (35-50 ms), with 13 walks in the run, so a small remaining effect is not excluded. Allocation trimming in the walker and writer (matrix per depth, lazy child lists, no per-node option list, no join for the length) took a lazy list 8.7-9.0 to 6.9-7.5 ms on the Android phone and 4-7% on the iPhone XS, eager 1000 rows 30.2 to 25.8 ms, payload byte for byte identical (one run each). The 12 ms budget has no derivation in the repo; the iPhone 16 Pro and the Galaxy Tab SM-T725 were not part of this comparison (the tablet dropped off wireless adb). The device cannot `adb root`, so the harness scenarios ran on an emulator (API 30). Two physical iPhones were used, an iPhone XS and (further below) a wired iPhone 16 Pro. The iPhone XS (iOS 18.7.9, wired, Debug, 2026-11-06, iOS 7.0.1): `facade` (one run lost the VM service connection, the rerun passed), `launch`, `cold_start`, `exceptions`, `feedback` pass; `view_hierarchy_test` fails the same way as on the Android device (`truncated: true`: the 12 ms walk budget on a slow debug build). `attachments`, `network` and `logs` ran against a temporary copy of the stand-in API bound to the Mac's LAN address, after the Local Network prompt was allowed on the phone (the example app now declares `NSLocalNetworkUsageDescription` and `NSAllowsLocalNetworking`; the permission is reset by every reinstall, so each run needs a tap) and all three pass with the bundle read back: handler and created reports carry their files, screenshot and summary, and the network bundle holds the captured events (32 captured, 30 handed to the SDK, 2 dropped by the Dart filter, redactions applied). The log bundle holds 1019 wrapper lines with their own capture times (114 distinct millisecond values): `F-SLOW`, held three seconds by an async filter, is stamped 1 ms after `F-BEFORE`, and `F-AFTER` four seconds later, so the iOS 7.0.1 timestamp overload keeps the capture time on a device (before this it was proven in XCTest only). The iOS device harness scenarios (recovered crash, exception bundles) were not run on a phone, and `view_hierarchy` was not run on the iPhone 16 Pro. The same three tests (`attachments`, `network`, `logs`) also pass on a wired iPhone 16 Pro (iOS 27.2, iOS SDK 7.0.1) against the stand-in API, with four bundles read back: handler and created reports with their files and screenshot, 30 network events, and 1019 wrapper log lines in which `F-SLOW` (held three seconds by the filter) is stamped in the same millisecond as `F-BEFORE` and `F-AFTER` four seconds later. Over Wi-Fi it could not be tested: `flutter test` refuses a wireless iOS device and a `flutter drive` launch hung for 614 s.
* **The iOS simulator slice of the SDK has no crash reporter and files no logged exceptions**: recovered iOS crash reports, iOS exception
  bundles, crash across an update, and release or profile runs need a physical iPhone (the crash matrix has run on an iPhone XS, 2026-11-18, doc/verification.md: recovered
  reports for native signals, Objective-C exceptions and a Swift trap; a `raise(7)`, which is SIGEMT on Darwin and not SIGBUS (10), left no report; SIGBUS itself is not yet measured on a device). The workbook's iOS recovery claims (off-main, capped,
  a late completion re-persists) were not measured.
* The Gradle plugin 4.0.6 failure arm was not run; `optimizeExtensionsLoading=false` and the feedback safety-net path were not run.
* **End-to-end symbolication (2026-11-23/24, `doc/verification.md` scenario 11):** read back from apidev. Android (obfuscated release, R8): everything symbolicated, including the
  Dart 3.14 stack. iOS: native crashes symbolicated; **Dart exceptions stay raw** because two ready records share the build-id UUID and the backend's batch lookup returned the
  App dSYM (not the Dart `.symbols`): backend bug, fixes in review (bugsee-appserver#280, bugsee-background-worker#182), nothing to change in the wrapper. The tokens exist on
  apidev only (production answers `ApplicationNotFoundError`), so the runs used apidev. Next step: re-run the iOS scenario once both fixes are deployed.
* A production-backend run: not done (no production tokens); the harness otherwise uses a loopback stand-in; server-side symbolication was run offline with the
  backend's `dart_symbolize` (2026-11-18, `doc/exceptions.md`): it decodes the Android arm64 stack of a Dart 3.14 build only because the worker strips the
  stack's header (with the header it crashes, as Flutter 3.50's `flutter symbolize` does: `_kDartSnapshotText`, no `_kDartIsolateSnapshotInstructions`);
  its vendored `native_stack_traces` copy is from 2023 and needs a bump to 0.7.x to stop depending on that (owner: the backend; not changed here). A real iOS stack
  was not decoded.
* Secure views do not cover the first frame of a newly appearing region (documented on the widget); iOS verified in portrait only. Android startup: the SDK's `wrapper-hold` is on (found by the API audit of 2026-11-12: the wrapper never used it), so the first ~4 s of a session are not recorded and, while the hold is on, no secure view is recorded (a time cap ends it even if Dart has not published, so this is not a guarantee past the cap); measured on the Android phone in a profile build (hold released on the first frame), a debug build there reaches its first frame late (the 10 s cap released it). iOS has no equivalent.
* The Android logcat echo of `print` is not governed by the Dart log filter (needs a native filter; documented).
* `tvOS`, `visionOS`, the Android leak module, `x86_64` and `armeabi-v7a` ABIs, a second display, rotation and split screen were not covered.
* **Lifecycle delivery limit**: guarantees end at the hop into the channel sink. A message sent while the Dart side has no handler is held only
  by Flutter's channel buffer, which by default keeps ONE message per channel: a restarted isolate may see that one after it sets a handler, any
  older ones are dropped, and the engine reports an error that native only logs. The hub replays the latest status to each new receiver, flushes
  report events still in its own buffer and, when the final receiver detaches, puts its in-flight events back in front of it; only an event
  already SENT over the channel while Dart has no handler is not retried. Consumers must not rely on delivery surviving an isolate restart.

## Release checklist

Publishing is done by `.github/workflows/release.yml` when a maintainer pushes the tag (step 7); nothing else here publishes, and an agent
never tags or publishes. The one-time setup (step 0) is by hand on pub.dev and GitHub.

0. **One-time setup, before the first tag** (pub.dev and GitHub admin; the workflow cannot do it, see `.github/CI.md`, "Releases"):
   - Publish the FIRST version of `bugsee_flutter_feedback` by hand (a new package cannot use automated publishing): from a clean checkout of
     the release commit on Flutter 3.50.0, after the core is live, `scripts/publish_feedback.sh --publish`. Skip when it already exists.
   - pub.dev, Admin tab of EACH package (`bugsee_flutter`, publisher bugsee.com, and `bugsee_flutter_feedback`): enable automated publishing from
     GitHub Actions, repository `bugsee/bugsee-flutter`, tag pattern `v{{version}}`; tick "Require GitHub Actions environment" with `pub.dev`.
   - GitHub, Settings, Environments: create `pub.dev` with NO required reviewers (the release is approved once, at `release-tag`), and "deployment branches and tags" limited to the `v*` tags.
   - GitHub, Settings, Rules, tags: two rulesets on `v*` (a bypass covers every rule of its ruleset): "Release tag creation (v*)" (rule `creation`, bypass the Admin role and the tagging App) and "Release tags (v*)" (rules `update`, `deletion`, `non_fast_forward`, bypass the Admin role only), so only maintainers and the App create tags and the App can never move or delete one.
   - GitHub, Settings, Environments: create `sdk-metadata` and set its variable `SDK_METADATA_ROLE_ARN` (the AWS role the OIDC token assumes, set up separately); limit its "deployment branches and tags" to the `v*` tags, the same as `pub.dev`, so only a tag-push run can enter it; until the variable is set the `update-sdk-metadata` job fails (the core is already on pub.dev: set the variable, then *Re-run failed jobs*).
   - The `tag` job of `release.yml` (`.github/CI.md`, "Releases", "Approvals"): a GitHub App with Contents read and write on this repository only; GitHub, Settings, Environments: create `release-tag` with required reviewers, deployment branches limited to `main`, the variable `RELEASE_TAG_APP_CLIENT_ID` and the secret `RELEASE_TAG_APP_PRIVATE_KEY`; the App in the bypass list of "Release tag creation (v*)" only. "Prevent self-review" is off on `release-tag` (two maintainers); turning it on is the owner's choice.
   - Rehearse: Actions, `release`, Run workflow, `dryRun` true, the default (needs `release.yml` on the default branch). It runs the gate only (with the dry runs of both packages); the tag job runs only with `dryRun` false and the publish jobs on a tag push only, so the first real run is the first time the approval, OIDC and the upload are exercised.

1. **Decide** the open questions above (publish or not, name and publisher, the first version, the default branch).
2. **Pins final.** If a native pin moves, edit `native-versions.json`, then run `dart scripts/sync_option_manifests.dart`, the two
   source-reading scripts (`scripts/verify_option_manifests.dart`, `scripts/extract_report_enums.dart` / `extract_data_requests.dart` with
   the private SDK checkouts) and `dart scripts/generate_options.dart`; commit the diff (see `.github/CI.md`, "Option registry"). Re-run the device harness.
3. **Version.** Set the same version in `pubspec.yaml`, `packages/bugsee_flutter_feedback/pubspec.yaml` (and its `bugsee_flutter` lower bound),
   `lib/src/wrapper_identity.dart`, `ios/bugsee_flutter/Sources/bugsee_flutter_wrapper/BGSFlutterWrapper.m`, and the feedback package's
   `feedback_version.dart` (Android's wrapper version is generated from `pubspec.yaml` into `BuildConfig`); add the `## <version>` entry at the top of both `CHANGELOG.md` files (the tests require it to be the pubspec version); move any "Next release (not yet versioned)" section of `CHANGELOG.md` under the new `## <version>` heading.
4. **Verify on real hardware** at least one Android and one iOS device (the harness: `doc/verification.md`; iOS recovery and exception bundles
   need a device), then update `doc/verification.md`.
5. **CI green** on the release commit: `format`, codegen checks, `analyze + test` and `ios build + XCTest` (a push to `main`) on the floor and stable legs, `build apk`, `pub publish dry-run`, `pana` (the pub.dev score: `scripts/pana_check.sh .`; every section full, the dependencies section may lose 10), `ci-ok`.
6. **Dry runs, clean tree, Flutter 3.50.0** (the floor):
   ```sh
   flutter pub get --enforce-lockfile
   flutter pub publish --dry-run              # the core: 0 warnings
   scripts/publish_feedback.sh                # the feedback package: a dry run by default, then the archive check
   flutter pub publish --to-archive=/tmp/core.tar.gz && scripts/check_pub_archive.sh /tmp/core.tar.gz
   ```
7. **Run the release.** With `ci-ok` green on the head of `main` (the release commit): Actions, `release`, Run workflow from `main` with `dryRun` unticked.
   The gate runs first (the whole check, before any tag exists); then approve the `release-tag` environment and the `tag` job creates the tag `v<version>`
   (the form the 9.x tags use), whose push starts `release.yml` again to publish. By hand
   instead: `git tag -a v<version> -m "<version>" <commit> && git push origin v<version>` (`-s` only with a signing key). `release.yml` runs the gate, publishes the
   core, waits until it is live, then publishes the feedback package, with no approval after `release-tag` (a tag pushed by hand needs none at all: only admins can push one); once the core is published, the `update-sdk-metadata` job raises `latest` in `https://download.bugsee.com/sdk/meta/flutter/latest.json` (a pre-release tag leaves `latest` alone on purpose: the job succeeds without a change) (its own job, holding only an AWS OIDC token). Manual fallback if the workflow cannot be used: the core first (`flutter pub
   publish` from the repository root), wait until it is live on pub.dev, then `scripts/publish_feedback.sh --publish`.
8. **Release notes.** Write the GitHub release for the tag from the CHANGELOG.
9. **After:** check the pub.dev pages (README rendering, scores, the Platforms and SDK tabs), install from pub.dev into a clean app on both platforms,
   and make `main` hold the release (see open decision 5).

## Runtime verification of launch and options

`example/integration_test/launch_test.dart` passes on an Android emulator and an iOS simulator: the status sequence `launching, launched,
[already running], stopping, stopped, launching, launched, stopping`; the SDK reports our option values back (enums as internal integers); a blank
token is a typed `invalidToken`. Android auto-init was verified on an emulator: with the manifest token, `Bugsee.launch` answers `alreadyRunning`, the
manifest's duration 60 applies (not the 20 passed) and the attach replays `launching, launched`; with `com.bugsee.auto-init` false the same call
launches with duration 20. The endpoint normalisation was observed by hand on both platforms (the SDK reported the version-less base URL) but is
not asserted by a test: its repeatable evidence is the manifests, the SDK source and `test/endpoint_test.dart`. Not verified at runtime: a launch
refused while stopping (a race, covered by JUnit, XCTest and Dart with fakes), iOS background deferral, token rejection by the SDK (a placeholder
token launches), tvOS and visionOS.

## Phase record

All phases are merged into `main` (they were merged into `nextgen` first). Per-phase detail lives in the docs listed in Status; this is only the map.

| Phase | PR | Scope |
|---|---|---|
| 1 Foundations (workbook Part 0 and 1) | #3 | `native-versions.json`, drift guards, Android NDK artefact and Gradle plugin, iOS 15 and the privacy manifest |
| CI/CD | #4 | format gate, publish dry-run, `ci-ok`, weekly pin check, Dependabot |
| 2 Registration before launch (Part 2 and 3) | #5 | Android provider at `initOrder` 200, iOS `+load` registrar, identity |
| 3a Bridge and lifecycle (Part 4) | #6 | Pigeon, lifecycle hub, identity refinement |
| 3b Secure rectangles (Part 5) | #7 | pull model, units per platform, `BugseeSecureView` internals |
| 3c Report handlers (Part 7) | #8 | native pipeline, `ReportProxy`, `requestData` |
| 4a Options, launch, status | #9 | `BugseeOptions`, `launch`, `stop`, `status` |
| 4b The rest of the facade | #10 | attributes, user, events, breadcrumbs, notify, blackout, reports, lifecycle stream, secure view |
| 5a Dart exceptions | #11 | `logException`, installed handlers, obfuscated stacks |
| 5b Network capture | #12 | `HttpOverrides`, wrapper channel |
| 5c View hierarchy | #15 | `vh` data request, native snapshot cache |
| 5d Log capture | #16 | `print`, `debugPrint`, `forwardLog` |
| 6 Reports | #13 | attachments, annotated screenshots, `createReport` |
| 7 Device verification (Part 9) | #17 | the harness and `doc/verification.md` |
| 8a Feedback package | #14 | `bugsee_flutter_feedback` |
| 8b Documentation | this pass | README, doc index, architecture, conformance, migration, plan |

Facts worth keeping from the work (each is in the doc named):

* **SDK facts read from source, not the workbook** (the SDKs are authoritative): secure rectangles take Android physical pixels in
  `View.getLocationOnScreen` space and iOS points; both SDKs ship the wrapper channel at the pins and both take the hidden `$$ENDPOINT` and strip
  `/v2`; `getLaunchOptions` is merged on both while `getHostLaunchOptions` still differs; bugsee-android PR #120 is in 7.4.2 but the report waits only for
  off-main snapshots; the SDK's report-handler budget is 30 s per handler live (ours 20 s) and 3 s on iOS recovery (ours 2 s)
  (`doc/api-surface.md`, `doc/view-hierarchy.md`, `.claude/CLAUDE.md`).
* **Measured on a device (Phase 7):** a native-crash report recovered after a normal Android session is dispatched on `BugseeReportHandlerThread` with the live
  window, so the Dart handler runs and its edits land (the workbook table says main; the early-crash recovery path is the one that completes at once).
* **Option manifests cross-check** (`scripts/verify_option_manifests.dart`, 2026-10-21, Android `v7.4.2`, iOS `origin/nextgen@0581aa02c`, beta7): keys, hidden
  keys and enum values in the vendored manifests equal what the SDK source declares. Inventory: Android 87 options (84 public, 3 hidden), iOS 70 (69
  public, 1 hidden), 49 shared; the leak module's four options and one deprecated option have no typed field; defaults differed on exactly two shared keys
  (`capture.video.adaptive`, `config.max-data-size`). Moving the iOS pin to 7.0.0 (manifest of 2026-10-30) changed that: iOS gained
  `config.max-pending-reports` and `config.max-pending-report-age` (now 72 options, 71 public, 51 shared) and its `config.max-data-size` default went
  from 50 to 150 (as Android), so only `capture.video.adaptive` still differs.
  Re-run 2026-11-27 at the current pins (Android `v7.6.1`, iOS `origin/release@b65bdca06` = 7.1.0): the vendored manifests equal the CDN files (`sync_option_manifests.dart --check`) and the source (`verify_option_manifests.dart`: Android 85 public keys, iOS 71), `extract_option_docs.dart --check` is current, the generated files are current; 88 / 72 options in all, one default difference between the platforms (`capture.video.adaptive`, reviewed), no key or default changed from 7.6.0. The report-enum and `vh` fixtures were not re-extracted: none of the source files they read changed between `v7.6.0` and `v7.6.1`.
* **Pre-existing, worked around:** `flutter build ios --simulator` fails on Flutter 3.41 / Xcode 27.1 (an order-sensitive architecture check); the harness
  builds with `--config-only` plus `xcodebuild` for one simulator.

## Test and mutation record

Counts from the last full run of the tree (see `doc/verification.md`, "Environment"): `flutter test` about 1350 tests (1355 in the run for this pass), the feedback package 22, Android JUnit
396 (core) + 16 (feedback), iOS XCTest 335 (core) + 23 (feedback).

Every test added in the feature phases was mutation-checked: the behaviour broken in a copy, the test seen failing, the code restored. Survivors were
either real gaps (and the test was strengthened) or equivalent mutants, recorded in the docs.

| Area | Mutants (all killed in the end, except the recorded equivalent ones) |
|---|---|
| Foundations (Phase 1, workbook 1.1.3) | `test/native_versions_test.dart` seen failing for a missing NDK artefact, an iOS pin drift and Gradle plugin 4.0.6 and 4.0.9 (the guard was not trusted before) |
| Facade (4b) | 18 + 2 Dart, 19 Android, 17 iOS, 7 drift, 20 second batch |
| Exceptions (5a) | 63 Dart/drift, 8 Java, 7 Objective-C; review round 24 Dart, 8 dispatcher, 4 drift |
| Network (5b) | 110 Dart, 24 Android, 21 iOS |
| View hierarchy (5c) | about 80 Dart, 23 Java, 23 Objective-C (five Dart equivalents listed in `doc/view-hierarchy.md`) |
| Logs (5d) | 66 Dart, 14 Android, 13 iOS |
