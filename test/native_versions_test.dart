// Drift guard for every pinned native version (workbook 1.1, 1.2.2, 1.4.1).
//
// native-versions.json is the single source. Each other place that has to repeat
// a value is read here and compared to it. Change one copy and this file must
// fail; see the mutation notes in PLAN.md Phase 1.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String read(String path) => File(path).readAsStringSync();

/// Uncommented lines only.
String liveOf(String yaml) =>
    yaml.split('\n').where((l) => !l.trimLeft().startsWith('#')).join('\n');

/// Job id -> body, for a workflow's `jobs:` section (two-space job keys).
Map<String, String> jobsOf(String live) {
  final jobs = live.substring(live.indexOf('\njobs:'));
  final headers = RegExp(
    r'^  ([a-z0-9-]+):\s*$',
    multiLine: true,
  ).allMatches(jobs).toList();
  return {
    for (var i = 0; i < headers.length; i++)
      headers[i].group(1)!: jobs.substring(
        headers[i].end,
        i + 1 < headers.length ? headers[i + 1].start : jobs.length,
      ),
  };
}

/// Why the `update-sdk-metadata` job of release.yml breaks its rule: it needs `publish-core`, runs on a
/// tag push only, in the `sdk-metadata` environment, holds exactly `id-token: write` (nothing else),
/// has no `run:` step and no checkout, and calls the shared action pinned by a full commit SHA.
List<String> metadataJobViolations(String where, String job, bool publishes) {
  final out = <String>[];
  if (publishes) out.add('$where: the SDK metadata job must not publish');
  final needs = RegExp(
    r'^    needs: \[([^\]]*)\]',
    multiLine: true,
  ).firstMatch(job);
  if (needs == null ||
      !needs
          .group(1)!
          .split(',')
          .map((e) => e.trim())
          .contains('publish-core')) {
    out.add('$where: the SDK metadata job must need publish-core');
  }
  final jobIf = RegExp(r'^    if: (.*)$', multiLine: true).firstMatch(job);
  if (jobIf == null ||
      jobIf.group(1)!.trim() != "github.event_name == 'push'") {
    out.add(
      "$where: the SDK metadata job must run on a tag push only (if: github.event_name == 'push')",
    );
  }
  if (!RegExp(
    r'^    environment: sdk-metadata\s*$',
    multiLine: true,
  ).hasMatch(job)) {
    out.add(
      '$where: the SDK metadata job must run in `environment: sdk-metadata`',
    );
  }
  if (!RegExp(
    r'^    permissions:\n      id-token: write\n(?!      )',
    multiLine: true,
  ).hasMatch(job)) {
    out.add(
      '$where: the SDK metadata job permissions must be exactly id-token: write',
    );
  }
  // No YAML parser is a dependency of this repo (package:yaml is not in pubspec.lock), so this is
  // structural text matching: block-style `steps:`, exactly one `- ` step, and that step is the action.
  final stepsAt = RegExp(r'^    steps:\s*$', multiLine: true).firstMatch(job);
  if (stepsAt == null) {
    out.add('$where: the SDK metadata job needs a block-style `steps:` list');
  } else {
    final steps = job
        .substring(stepsAt.end)
        .split('\n')
        .where((l) => RegExp(r'^      - ').hasMatch(l))
        .toList();
    if (steps.length != 1 ||
        !RegExp(
          r'^      - uses: bugsee/\.github/actions/update-sdk-metadata@[0-9a-f]{40}(\s+#.*)?$',
        ).hasMatch(steps.single)) {
      out.add(
        '$where: the SDK metadata job must have exactly one step: the update-sdk-metadata action pinned by a full SHA',
      );
    }
  }
  // The action's inputs: exactly these three, with these values (no allow-prerelease, no bucket override).
  final withAt = RegExp(r'^        with:\s*$', multiLine: true).firstMatch(job);
  final inputs = <String, String>{};
  var unreadInput = false;
  if (withAt != null) {
    for (final l in job.substring(withAt.end).split('\n')) {
      if (l.trim().isEmpty) continue;
      // The mapping ends at the first line indented less than its entries.
      if (l.length - l.trimLeft().length < 10) break;
      final m = RegExp(r'^          ([A-Za-z0-9_-]+):\s*(.*?)\s*$')
          .firstMatch(l);
      if (m == null) {
        // a quoted key, a nested value, anything this reader cannot check
        unreadInput = true;
        continue;
      }
      inputs[m.group(1)!] = m.group(2)!;
    }
  }
  const wantInputs = {
    'sdk': 'flutter',
    'version': r'${{ needs.publish-core.outputs.version }}',
    'role-to-assume': r'${{ vars.SDK_METADATA_ROLE_ARN }}',
  };
  if (unreadInput ||
      inputs.length != wantInputs.length ||
      wantInputs.entries.any((e) => inputs[e.key] != e.value)) {
    out.add(
      '$where: the action `with:` must be exactly sdk: flutter, the publish-core version output and the SDK_METADATA_ROLE_ARN variable',
    );
  }
  // Only the job-level `if:`: a step-level condition (`if: false`, quoted or flow style) would skip the action.
  // Comments are dropped first: whole-line ones, and trailing ones (`#` after whitespace, so the `#14` in
  // `bugsee/.github#15` is a comment only because a space precedes it).
  final code = job
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('#'))
      .map((l) => l.replaceFirst(RegExp(r'\s#.*$'), ''))
      .join('\n');
  if (RegExp('\\bif["\']?\\s*:').allMatches(code).length != 1) {
    out.add(
      '$where: the SDK metadata job takes no condition but its job-level if',
    );
  }
  // Any syntax: `run:`, `- run:`, `{run: ...}`; every `uses` key (flow style too) must be a full SHA.
  if (RegExp(r'\brun\s*:').hasMatch(job)) {
    out.add('$where: the SDK metadata job takes no run step');
  }
  final usesKeys = RegExp(r'\buses\s*:\s*(\S+)').allMatches(job).toList();
  if (usesKeys.length != 1 ||
      usesKeys.any((m) => !RegExp(r'@[0-9a-f]{40}$').hasMatch(m.group(1)!))) {
    out.add(
      '$where: every `uses:` of the SDK metadata job must be pinned by a full commit SHA',
    );
  }
  if (RegExp('secrets', caseSensitive: false).hasMatch(job) ||
      job.contains('actions/checkout') ||
      job.contains('continue-on-error')) {
    out.add(
      '$where: the SDK metadata job takes no secret, checkout or continue-on-error',
    );
  }
  return out;
}

/// Why [text] (workflow file [name]) breaks the publishing rule, or an empty list.
///
/// Only `release.yml` publishes: a real publish (a `pub publish` that is neither `--dry-run` nor
/// `--to-archive=`, or `publish_feedback.sh --publish`) must sit in a job that runs in the
/// `pub.dev` environment, holds `id-token: write`, needs the `gate` job, and in a step that runs
/// on a tag push only (`github.event_name == 'push'`). `id-token: write` exists only in such jobs.
List<String> publishViolations(String name, String text) {
  final out = <String>[];
  final live = liveOf(text);
  final isRelease = name == 'release.yml';
  final realPublish = RegExp(
    r'(?:(?:flutter|dart) pub publish|publish_feedback\.sh --publish)',
  );
  // Each command of a line is classified on its own: `pub publish --dry-run && pub publish --force`
  // is a real publish.
  bool isReal(String l) => l
      .split(RegExp(r'&&|\|\||;|\|'))
      .any(
        (c) =>
            realPublish.hasMatch(c) &&
            !c.contains('--dry-run') &&
            !c.contains('--to-archive='),
      );
  if (!live.contains('\njobs:')) return out;
  final jobs = jobsOf(live);
  for (final e in jobs.entries) {
    final job = e.value;
    final real = job.split('\n').where(isReal).toList();
    final hasToken = RegExp(
      r'^      id-token: write\s*$',
      multiLine: true,
    ).hasMatch(job);
    final where = '$name job ${e.key}';
    if (isRelease && e.key == 'update-sdk-metadata') {
      // The one job besides the publishing ones that may hold id-token: its own AWS token, no
      // pub.dev credential. It publishes nothing and follows the core on a tag push only.
      out.addAll(metadataJobViolations(where, job, real.isNotEmpty));
      continue;
    }
    if (real.isNotEmpty && !isRelease) {
      out.add('$where: only release.yml publishes');
    }
    if (hasToken && !isRelease) {
      out.add('$where: id-token: write outside release.yml');
    }
    if (hasToken && real.isEmpty) {
      out.add('$where: id-token: write outside a publishing job');
    }
    if (real.isEmpty) continue;
    if (!RegExp(
      r'^    environment: pub\.dev\s*$',
      multiLine: true,
    ).hasMatch(job)) {
      out.add('$where: a publishing job must run in `environment: pub.dev`');
    }
    if (!hasToken) {
      out.add('$where: a publishing job needs id-token: write (OIDC)');
    }
    final needs = RegExp(
      r'^    needs: \[([^\]]*)\]',
      multiLine: true,
    ).firstMatch(job);
    if (needs == null ||
        !needs.group(1)!.split(',').map((e) => e.trim()).contains('gate')) {
      out.add('$where: a publishing job must need the gate job');
    }
    // The job runs after a SUCCESSFUL gate: no condition may override that (`always()` runs a job
    // after a failed need), and a failed gate must not be tolerated.
    final jobIf = RegExp(r'^    if: (.*)$', multiLine: true).firstMatch(job);
    if (jobIf != null &&
        RegExp(r'always\(\)|cancelled\(\)|failure\(\)')
            .hasMatch(jobIf.group(1)!)) {
      out.add(
        '$where: a job-level if must not run the job after a failed gate',
      );
    }
    if (live.contains('continue-on-error')) {
      out.add('$where: continue-on-error would let a failed gate pass');
    }
    final steps = job.split(RegExp(r'\n      - '));
    for (final step in steps) {
      if (!step.split('\n').any(isReal)) continue;
      // `push` required, alone or AND-ed with more (never OR-ed with another event).
      final cond = RegExp(r'^\s+if: (.*)$', multiLine: true).firstMatch(step);
      if (cond == null ||
          !RegExp(r"^github\.event_name == 'push'( && [^|]*)?$")
              .hasMatch(cond.group(1)!.trim())) {
        out.add('$where: a real publish step must run on a tag push only');
      }
    }
    // pub.dev OIDC: setup-dart exchanges the runner token for PUB_TOKEN; before the publish.
    final realAt = steps.indexWhere((st) => st.split('\n').any(isReal));
    final oidcAt = steps.indexWhere(
      (st) => st.contains('uses: dart-lang/setup-dart@v1'),
    );
    if (oidcAt < 0 || oidcAt > realAt) {
      out.add(
        '$where: a publishing job must run dart-lang/setup-dart (the pub.dev OIDC token) before the publish',
      );
    }
  }
  if (isRelease && jobs.containsKey('gate')) {
    final gate = jobs['gate']!;
    if (gate.contains('id-token') || gate.contains('environment:')) {
      out.add('$name: the gate must not hold the OIDC token or an environment');
    }
  }
  return out;
}

/// The two lines of release.yml that the least-privilege rule allows there and nowhere else: the App
/// key (the repository's one secret) and the App token's one write permission. Where they may sit is
/// [tagJobViolations]'s rule.
const tagKeyLine =
    r'          private-key: ${{ secrets.RELEASE_TAG_APP_PRIVATE_KEY }}';
const tagWriteLine = '          permission-contents: write';

/// The condition of everything that only a release by hand (`workflow_dispatch`, `dryRun` false) runs.
const manualRelease =
    "github.event_name == 'workflow_dispatch' && !inputs.dryRun";

/// The steps of a job body, each from its `      - ` line to the next.
List<String> stepsOf(String job) {
  final at = RegExp(r'^    steps:\s*$', multiLine: true).firstMatch(job);
  if (at == null) return [];
  return job
      .substring(at.end)
      .split(RegExp(r'\n(?=      - )'))
      .where((st) => st.startsWith('      - '))
      .toList();
}

/// A decision is its test AND the failure it causes: `if [ <test> ]; then`, one echo, `exit 1`, `fi`.
bool refuses(String body, String test) => RegExp(
  '${RegExp.escape('if [ $test ]; then')}\n +echo [^\n]*\n +exit 1\n +fi(?:\n|\$)',
).hasMatch(body);

const _ciOkQuery =
    '--jq \'[.check_runs[] | select(.name == "ci-ok")] | length > 0 and all(.conclusion == "success")\')"';
const _tagAbsentQuery =
    r'--jq "[.[] | select(.ref == \"refs/tags/$TAG\")] | length")"';
const _readMain =
    r'head="$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)"';

/// Why the tagging half of release.yml breaks its rule, or an empty list.
///
/// The gate, for a release by hand, refuses a run outside main, a main that moved, a tag that exists,
/// and a commit without a successful ci-ok, each read as written (its step's `if:`, the test AND the
/// `exit 1` that acts on it), and checks the version with `scripts/check_release.sh`. The `tag` job
/// runs for a release by hand only (its one condition, job level; no step may take one, it could skip
/// the re-check, the token or the tag), needs the gate, runs in `environment: release-tag` (required
/// reviewers), checks nothing out, and has exactly three steps: a re-check that main is still the gated
/// commit (with the read-only token); the App token action pinned by a full SHA with exactly the App's
/// client id, its key, this repository and `contents: write`; then one `run:` that creates the tag
/// object and one ref under `refs/tags/` and nothing else. The key is the file's only secret.
List<String> tagJobViolations(String text) {
  const where = 'release.yml';
  final out = <String>[];
  final live = liveOf(text);
  if (!live.contains('\njobs:')) return ['$where: no jobs'];
  final jobs = jobsOf(live);
  final gate = jobs['gate'];
  final tag = jobs['tag'];
  if (gate == null || tag == null) return ['$where: the jobs gate and tag'];

  String step(String name) => stepsOf(gate).firstWhere(
    (st) => st.startsWith('      - name: $name\n'),
    orElse: () => '',
  );
  bool when(String st, String cond) =>
      st.split('\n').contains('        if: $cond');
  final outsideMain = step('A release is cut from main only');
  final ciOk = step('ci-ok passed on this commit');
  final moved = step('main has not moved since the dispatch');
  final exists = step('The tag does not exist yet');
  final gateNeeds = <String, bool>{
    'a release by hand outside main is refused':
        when(
          outsideMain,
          "$manualRelease && github.ref != 'refs/heads/main'",
        ) &&
        RegExp(r'\n          exit 1(?:\n|$)').hasMatch(outsideMain),
    'ci-ok passed (tag push and release by hand)':
        when(ciOk, "github.event_name == 'push' || !inputs.dryRun") &&
        ciOk.contains(_ciOkQuery) &&
        refuses(ciOk, r'"$ok" != true'),
    'main has not moved':
        when(moved, manualRelease) &&
        moved.contains(_readMain) &&
        refuses(moved, r'"$head" != "$GITHUB_SHA"'),
    'the tag is absent':
        when(exists, manualRelease) &&
        exists.contains(_tagAbsentQuery) &&
        refuses(exists, r'"$n" != 0'),
    'the version is checked': gate.contains(
      r'version="$(scripts/check_release.sh "$tag")"',
    ),
  };
  for (final e in gateNeeds.entries) {
    if (!e.value) {
      out.add(
        '$where job gate: ${e.key} (as written: condition, test and exit 1)',
      );
    }
  }

  if (!RegExp(r'^    needs: \[gate\]\s*$', multiLine: true).hasMatch(tag)) {
    out.add('$where job tag: must need gate');
  }
  // One condition in the job, its own, at job level (any syntax counts: `if:`, quoted, flow).
  final conds = RegExp('\\bif["\']?\\s*:').allMatches(
    tag
        .split('\n')
        .map((l) => l.replaceFirst(RegExp(r'\s#.*$'), ''))
        .join('\n'),
  );
  if (conds.length != 1 ||
      !RegExp(
        '^    if: ${RegExp.escape(manualRelease)}\\s*\$',
        multiLine: true,
      ).hasMatch(tag)) {
    out.add(
      '$where job tag: one condition, at job level: a release by hand only (a step-level if could skip the re-check, the token or the tag)',
    );
  }
  if (!RegExp(
    r'^    environment: release-tag\s*$',
    multiLine: true,
  ).hasMatch(tag)) {
    out.add('$where job tag: must run in `environment: release-tag`');
  }
  if (tag.contains('continue-on-error')) {
    out.add('$where job tag: continue-on-error would let a failed step pass');
  }
  if (tag.contains('actions/checkout')) {
    out.add('$where job tag: no checkout next to the token');
  }
  final steps = stepsOf(tag);
  final usesKeys = RegExp(r'\buses\s*:\s*(\S+)').allMatches(tag).toList();
  if (steps.length != 3 ||
      usesKeys.length != 1 ||
      !steps[1].contains('uses: ') ||
      !RegExp(r'^actions/create-github-app-token@[0-9a-f]{40}$')
          .hasMatch(usesKeys.single.group(1)!)) {
    out.add(
      '$where job tag: exactly three steps, the second the App token action pinned by a full SHA',
    );
  }
  final recheck = steps.isEmpty ? '' : steps.first;
  if (!recheck.contains(r'GH_TOKEN: ${{ github.token }}') ||
      !recheck.contains(r'SHA: ${{ needs.gate.outputs.sha }}') ||
      !recheck.contains(_readMain) ||
      !refuses(recheck, r'"$head" != "$SHA"')) {
    out.add(
      '$where job tag: the first step re-checks, with the read-only token, that main is still the gated commit',
    );
  }
  final withAt = RegExp(r'^        with:\s*$', multiLine: true).firstMatch(tag);
  final inputs = <String, String>{};
  var unread = false;
  if (withAt != null) {
    for (final l in tag.substring(withAt.end).split('\n')) {
      if (l.trim().isEmpty) continue;
      if (l.length - l.trimLeft().length < 10) break;
      final m = RegExp(r'^          ([A-Za-z0-9_-]+):\s*(.*?)\s*$')
          .firstMatch(l);
      if (m == null) {
        unread = true;
        continue;
      }
      inputs[m.group(1)!] = m.group(2)!;
    }
  }
  const want = {
    'client-id': r'${{ vars.RELEASE_TAG_APP_CLIENT_ID }}',
    'private-key': r'${{ secrets.RELEASE_TAG_APP_PRIVATE_KEY }}',
    'repositories': 'bugsee-flutter',
    'permission-contents': 'write',
  };
  if (unread ||
      inputs.length != want.length ||
      want.entries.any((e) => inputs[e.key] != e.value)) {
    out.add(
      '$where job tag: the token action `with:` must be exactly the client id, the key, this repository and permission-contents: write',
    );
  }
  // The key appears once in the whole file, in that input; no other secret anywhere; one App token.
  if (RegExp('secrets', caseSensitive: false).allMatches(live).length != 1 ||
      !tag.contains(tagKeyLine) ||
      'create-github-app-token'.allMatches(live).length != 1) {
    out.add(
      '$where: the App key is the only secret, used once, by the token action of the tag job',
    );
  }
  final run = steps.length == 3 ? steps.last : '';
  if (!run.contains(r'GH_TOKEN: ${{ steps.app.outputs.token }}') ||
      !run.contains('-f ref="refs/tags/\$TAG"') ||
      RegExp(r'-f ref=').allMatches(run).length != 1 ||
      RegExp(r'git push|--method|-X\s|\bPATCH\b|\bDELETE\b|/git/refs/')
          .hasMatch(run) ||
      RegExp(r'\bgh api\b').allMatches(run).length != 2) {
    out.add(
      '$where job tag: the last step creates the tag object and one ref under refs/tags/, nothing else',
    );
  }
  return out;
}

void main() {
  final pins = jsonDecode(read('native-versions.json')) as Map<String, dynamic>;
  final flutterPin = pins['flutter'] as Map<String, dynamic>;
  final android = pins['android'] as Map<String, dynamic>;
  final ios = pins['ios'] as Map<String, dynamic>;

  group('native-versions.json', () {
    test('Android Gradle plugin is >= 4.0.7 (4.0.6 silently unregisters every extension)', () {
      final parts = (android['gradlePlugin'] as String)
          .split('.')
          .map(int.parse)
          .toList();
      final v = parts[0] * 1000000 + parts[1] * 1000 + parts[2];
      expect(v, greaterThanOrEqualTo(4 * 1000000 + 0 * 1000 + 7));
    });

    test('no SNAPSHOT pins', () {
      expect(jsonEncode(pins), isNot(contains('SNAPSHOT')));
    });
  });

  group('pubspec.yaml', () {
    final pubspec = read('pubspec.yaml');

    test('Dart floor matches (plugin and example)', () {
      final dart = flutterPin['dart'] as String;
      final caret = '^${dart.split('.').take(2).join('.')}.0';
      expect(pubspec, contains('sdk: $caret'));
      expect(read('example/pubspec.yaml'), contains('sdk: $caret'));
    });

    test('version is semver and the CHANGELOG has an entry for it', () {
      final v = RegExp(
        r'^version: (\S+)\s*$',
        multiLine: true,
      ).firstMatch(pubspec)!.group(1)!;
      expect(
        v,
        matches(
          RegExp(r'^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'),
        ),
      );
      expect(
        read('CHANGELOG.md'),
        startsWith('## $v\n'),
        reason: 'newest CHANGELOG entry must be the pubspec version',
      );
    });

    test('repository and issue tracker point at the real repo', () {
      expect(
        pubspec,
        contains('repository: https://github.com/bugsee/bugsee-flutter\n'),
      );
      expect(
        pubspec,
        contains(
          'issue_tracker: https://github.com/bugsee/bugsee-flutter/issues\n',
        ),
      );
    });

    test('Flutter floor matches', () {
      expect(pubspec, contains('flutter: ">=${flutterPin['min']}"'));
    });
  });

  group('Android', () {
    final gradle = read('android/build.gradle');

    test('reads the pins instead of repeating them', () {
      expect(gradle, contains('native-versions.json'));
      expect(gradle, contains(r'bugsee-android:${nativeVersions.android.sdk}'));
      expect(gradle, contains('nativeVersions.android.minSdk'));
      expect(
        RegExp(r'com\.bugsee:bugsee-android[a-z-]*:\d').hasMatch(gradle),
        isFalse,
        reason: 'a literal version here would not be covered by native-versions.json',
      );
    });

    test('declares the NDK artefact next to the core (workbook 1.2.1)', () {
      expect(
        gradle,
        contains(
          r'api "com.bugsee:bugsee-android:${nativeVersions.android.sdk}"',
        ),
      );
      expect(
        gradle,
        contains(
          r'api "com.bugsee:bugsee-android-ndk:${nativeVersions.android.sdk}"',
        ),
      );
    });

    test('example applies the Gradle plugin at the pinned version', () {
      final settings = read('example/android/settings.gradle.kts');
      expect(
        settings,
        contains(
          'id("com.bugsee.android.gradle") version "${android['gradlePlugin']}"',
        ),
      );
      expect(
        read('example/android/app/build.gradle.kts'),
        contains('id("com.bugsee.android.gradle")'),
      );
    });

    test('example turns the native symbol upload on (off by default in the plugin)', () {
      // Without it a native crash in a release build reaches the backend as raw addresses.
      // A live statement, not text in a comment or in a disabled block: the line starts with the code.
      expect(
        read('example/android/app/build.gradle.kts'),
        matches(
          RegExp(
            r'^bugsee\s*\{\s*ndk\s*\{\s*enabled\.set\(true\)\s*\}\s*\}',
            multiLine: true,
          ),
        ),
      );
      // The token file the comment and the README name is the one the plugin reads and git ignores.
      expect(
        read('example/android/.gitignore'),
        contains('/bugsee.properties'),
      );
      expect(read('README.md'), contains('ndk { enabled.set(true) }'));
    });
  });

  group('iOS', () {
    final manifest = read('ios/bugsee_flutter/Package.swift');

    test('pins the SPM package exactly', () {
      expect(
        manifest,
        contains('.package(url: "${ios['spmUrl']}", exact: "${ios['sdk']}")'),
      );
    });

    test('deployment target matches', () {
      expect(manifest, contains('.iOS("${ios['deploymentTarget']}")'));
      final pbx = read('example/ios/Runner.xcodeproj/project.pbxproj');
      final targets = RegExp(r'IPHONEOS_DEPLOYMENT_TARGET = ([\d.]+);')
          .allMatches(pbx)
          .map((m) => m.group(1))
          .toSet();
      expect(targets, {ios['deploymentTarget']});
    });

    test('committed Package.resolved files pin the same SPM version', () {
      final files = Process.runSync('git', ['ls-files', '*Package.resolved'])
          .stdout
          .toString()
          .trim()
          .split('\n')
          .where((f) => f.isNotEmpty)
          .toList();
      expect(
        files,
        isNotEmpty,
        reason: 'expected committed Package.resolved files',
      );
      for (final f in files) {
        final pins = (jsonDecode(read(f))['pins'] as List)
            .cast<Map<String, dynamic>>();
        final spm = pins.where(
          (p) =>
              (p['location'] as String).toLowerCase() ==
              (ios['spmUrl'] as String).toLowerCase(),
        );
        expect(spm, hasLength(1), reason: '$f must pin ${ios['spmUrl']}');
        expect(
          spm.single['state']['version'],
          ios['sdk'],
          reason: '$f drifted from native-versions.json',
        );
        // The revision too: the device verification harness matches it, and a retagged package
        // keeps its version string.
        expect(
          spm.single['state']['revision'],
          ios['spmRevision'],
          reason: '$f: bugsee/spm revision drifted from native-versions.json',
        );
        final fb = pins.where(
          (p) =>
              (p['location'] as String).toLowerCase() ==
              (ios['feedbackSpmUrl'] as String).toLowerCase(),
        );
        if (fb.isNotEmpty) {
          expect(
            fb.single['state']['revision'],
            ios['feedbackSpmRevision'],
            reason: '$f: bugsee/feedback-spm revision drifted',
          );
        }
      }
    });

    test('the test-only wrapper package pins the SPM package the same way', () {
      final tests = read('ios/wrapper_tests/Package.swift');
      expect(
        tests,
        contains('.package(url: "${ios['spmUrl']}", exact: "${ios['sdk']}")'),
      );
      expect(tests, contains('.iOS("${ios['deploymentTarget']}")'));
    });

    test('has no podspec: Bugsee publishes no pod, so one could not build', () {
      expect(
        Directory('ios')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.podspec')),
        isEmpty,
      );
    });
  });

  group('pigeon', () {
    final pin = (pins['pigeon'] as Map<String, dynamic>)['version'] as String;

    test('the generator package pins the same version, exactly', () {
      expect(
        read('pigeons/pubspec.yaml'),
        matches(RegExp('^  pigeon: ${RegExp.escape(pin)}\$', multiLine: true)),
      );
    });

    test('the lockfile resolves the same version', () {
      expect(
        read('pigeons/pubspec.lock'),
        matches(
          RegExp('pigeon:\\n(?:.*\\n)*?    version: "${RegExp.escape(pin)}"'),
        ),
      );
    });

    test('every committed generated file was produced by that version', () {
      for (final f in [
        'lib/src/bridge/messages.g.dart',
        'android/src/main/java/com/bugsee/flutter/Messages.java',
        'ios/bugsee_flutter/Sources/bugsee_flutter/Messages.g.swift',
      ]) {
        expect(
          read(f),
          contains('Autogenerated from Pigeon (v$pin)'),
          reason: '$f was generated by another pigeon',
        );
      }
    });

    test('pigeon is not a dependency of the plugin (needs a newer meta)', () {
      expect(read('pubspec.yaml'), isNot(contains('pigeon:')));
    });

    test('the generated bridge is internal: not exported', () {
      expect(read('lib/bugsee_flutter.dart'), isNot(contains('bridge')));
      expect(read('lib/bugsee_flutter.dart'), isNot(contains('messages')));
    });
  });

  group('CI', () {
    final ci = read('.github/workflows/ci.yml');
    // Live (uncommented) lines only.
    final live = ci
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('#'))
        .join('\n');

    test('uses a supported JDK on a live line', () {
      final jdks = ((android['jdk'] as Map)['supported'] as List).cast<int>();
      final all = RegExp(
        r"""^\s*java-version: ['"](\d+)['"]""",
        multiLine: true,
      ).allMatches(live).toList();
      final setups = RegExp(r'uses: actions/setup-java@')
          .allMatches(live)
          .length;
      expect(all, isNotEmpty, reason: 'no live java-version line in ci.yml');
      expect(
        all.length,
        setups,
        reason: 'every setup-java step needs a live java-version',
      );
      for (final m in all) {
        expect(jdks, contains(int.parse(m.group(1)!)));
      }
    });

    test('enables SwiftPM before pub get in the same job (the plugin has no podspec)', () {
      final enable = RegExp(
        r'^\s*- run: flutter config --enable-swift-package-manager\s*$\n(?:.*\n)*?\s*- run: flutter pub get[^\n]*$',
        multiLine: true,
      );
      // Every job that runs pub get must enable SwiftPM first.
      for (final job
          in live
              .split(RegExp(r'^  (?=[a-z-]+:\s*$)', multiLine: true))
              .where((j) => j.contains('flutter pub get'))) {
        expect(
          enable.hasMatch(job),
          isTrue,
          reason: 'job lacks a live SwiftPM enable step before pub get:\n$job',
        );
      }
      expect(enable.hasMatch(live), isTrue);
    });

    test('tests the Flutter floor via the matrix', () {
      final floor = RegExp(
        "^\\s*flutter-version: '${RegExp.escape(flutterPin['min'] as String)}'\\s*\$",
        multiLine: true,
      );
      // The test, ios and apk jobs must run the floor.
      expect(
        RegExp(
          r'^\s*flutter-version: \$\{\{ matrix\.flutter-version \}\}\s*$',
          multiLine: true,
        ).allMatches(live).length,
        3,
        reason: 'each job must read the version from its matrix',
      );
      // Three matrices plus the format job pinned to the floor.
      expect(
        floor.allMatches(live).length,
        8,
        reason:
            'floor must be in the three matrices, the format job, bridge-codegen, '
            'options-codegen, publish-check and pana',
      );
      for (final job in [
        'format',
        'bridge-codegen',
        'options-codegen',
        'publish-check',
        'pana',
      ]) {
        expect(
          jobsOf(live)[job],
          matches(floor),
          reason: '$job must run on the floor',
        );
      }
      expect(
        jobsOf(live)['pana'],
        contains('scripts/pana_check.sh .'),
        reason: 'the pana job scores the core',
      );
    });

    test('builds iOS (script, macOS, pushes only) and Android', () {
      final jobs = jobsOf(live);
      final ios = jobs['ios']!;
      // Intel: the arm64 pool (macos-latest) had "capacity constraints" in 2026-12.
      expect(ios, contains('runs-on: macos-26-intel'));
      expect(live, contains('\n  workflow_dispatch:\n'));
      // Skipped on a PR only; the same script runs on a Mac before the PR is opened.
      expect(ios, contains("    if: github.event_name != 'pull_request'\n"));
      expect(
        ios,
        contains(
          "run: scripts/check_ios.sh \${{ matrix.channel == 'floor' && '--no-xctest' || '' }}",
        ),
      );
      expect(jobs['test'], contains('runs-on: ubuntu-latest'));
      expect(jobs['test'], contains('run: flutter test'));
      final script = read('scripts/check_ios.sh');
      expect(script, contains('flutter build ios --debug --no-codesign'));
      expect(script, contains('flutter pub get --enforce-lockfile'));
      expect(script, contains("trap 'rm -rf \"\$root/build/ios\"' EXIT"));
      expect(live, contains('flutter build apk --debug'));
    });

    test('checks the generated option registry, offline, on the floor', () {
      final job = jobsOf(live)['options-codegen']!;
      expect(job, contains('dart scripts/generate_options.dart --check'));
      for (final network in ['sync_option_manifests', 'check_native_pins']) {
        expect(live, isNot(contains(network)), reason: 'no network in PR CI');
      }
      // The SDK checkouts the source cross-check reads are private: never a CI step.
      expect(live, isNot(contains('verify_option_manifests')));
      expect(live, isNot(contains('extract_option_docs')));
    });

    test('checks the bridge codegen and runs the iOS wrapper tests', () {
      expect(live, contains('dart scripts/generate_pigeon.dart --check'));
      final script = read('scripts/check_ios.sh');
      expect(script, contains('cd ios/wrapper_tests'));
      expect(
        script,
        contains('xcodebuild test -scheme bugsee_flutter_wrapper_tests'),
      );
      // The scheme the workflow names is the package's name.
      expect(
        read('ios/wrapper_tests/Package.swift'),
        contains('name: "bugsee_flutter_wrapper_tests"'),
      );
    });

    test(
      '.pubignore repeats every .gitignore rule and drops the dev trees',
      () {
        final pub = read('.pubignore');
        for (final rule
            in read('.gitignore')
                .split('\n')
                .where(
                  (l) => l.trim().isNotEmpty && !l.trimLeft().startsWith('#'),
                )) {
          expect(pub, contains(rule), reason: '.pubignore lacks `$rule`');
        }
        expect(pub, contains('/ios/wrapper_tests/'));
        expect(pub, contains('/pigeons/'));
      },
    );

    test('claude-review.yml calls the shared workflow', () {
      final review = read('.github/workflows/claude-review.yml');
      expect(
        review,
        contains(
          'uses: bugsee/.github/.github/workflows/claude-review.yml@main',
        ),
      );
    });
  });

  group('workflows', () {
    final files = Directory('.github/workflows')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.yml'))
        .toList();
    // claude-review.yml and bugseeai.yml are thin callers of the org's shared workflows (a job that
    // `uses:` a reusable workflow cannot set timeout-minutes; the called workflow owns it).
    final ours = files.where(
      (f) =>
          !f.path.endsWith('claude-review.yml') &&
          !f.path.endsWith('bugseeai.yml'),
    );

    test('every workflow is least-privilege', () {
      for (final f in ours) {
        // release.yml: the tag job's App key and the App token's contents: write are exempt here,
        // exactly those two lines (where they may sit is `tagJobViolations`'s rule, below).
        final raw = liveOf(read(f.path));
        final live = f.path.endsWith('/release.yml')
            ? raw
                  .replaceFirst('$tagKeyLine\n', '')
                  .replaceFirst('$tagWriteLine\n', '')
            : raw;
        // The one write permission there is: the OIDC token of a publishing job in release.yml
        // (where it may sit is checked by `only the release workflow publishes` below).
        final noToken = f.path.endsWith('/release.yml')
            ? live.replaceAll(
                RegExp(r'^      id-token: write\n', multiLine: true),
                '',
              )
            : live;
        expect(
          live,
          matches(
            RegExp(r'^permissions:\n  contents: read\n', multiLine: true),
          ),
          reason: '${f.path}: top-level permissions must be contents: read',
        );
        expect(
          noToken,
          isNot(contains('write')),
          reason: '${f.path}: no write permission',
        );
        expect(
          live,
          isNot(contains(RegExp(r'secrets\s*[.\[]'))),
          reason: '${f.path}: no secrets',
        );
        final checkouts = RegExp(
          r'uses: actions/checkout@v\d+\n\s+with:\n\s+persist-credentials: false',
        ).allMatches(live).length;
        expect(
          checkouts,
          RegExp(r'uses: actions/checkout@').allMatches(live).length,
          reason: '${f.path}: every checkout needs persist-credentials: false',
        );
      }
    });

    test('every job has a timeout', () {
      for (final f in ours) {
        for (final e in jobsOf(liveOf(read(f.path))).entries) {
          // Job level only (4-space indent); a step-level timeout does not count.
          expect(
            e.value,
            matches(RegExp(r'^    timeout-minutes: \d+\s*$', multiLine: true)),
            reason: '${f.path} job ${e.key}',
          );
        }
      }
    });

    // Was "nothing publishes: pub publish is always a dry run". The release workflow now publishes
    // (pub.dev automated publishing, OIDC), so the rule is where a publish may sit, not that there
    // is none; every other workflow still only dry-runs or writes an archive.
    test('only the release workflow publishes, only under the environment, only after the gate', () {
      // The shared-workflow callers (claude-review.yml needs id-token: write for its own purpose)
      // hold no `run:` lines; only our own workflows can publish.
      for (final f in ours) {
        final name = f.path.split('/').last;
        expect(publishViolations(name, read(f.path)), isEmpty, reason: name);
      }
      // release.yml really has them (a rule that matched nothing would pass vacuously).
      final jobs = jobsOf(liveOf(read('.github/workflows/release.yml')));
      expect(jobs.keys, [
        'gate',
        'publish-core',
        'publish-feedback',
        'update-sdk-metadata',
        'tag',
      ]);
      expect(jobs['publish-core'], contains('flutter pub publish --force'));
      expect(
        jobs['publish-feedback'],
        contains('scripts/publish_feedback.sh --publish --yes'),
      );
      expect(
        jobs['publish-feedback'],
        contains('needs: [gate, publish-core]'),
        reason: 'the sibling depends on the core: it follows it',
      );
    });

    test('the publishing rule fails when it is broken (mutations)', () {
      final release = read('.github/workflows/release.yml');
      final ci = read('.github/workflows/ci.yml');
      List<String> v(String name, String text) => publishViolations(name, text);
      String swap(String text, String from, String to) {
        expect(text, contains(from), reason: 'the mutation must apply: $from');
        return text.replaceFirst(from, to);
      }

      // A publish anywhere but release.yml (a dry run or an archive is fine).
      expect(
        v(
          'ci.yml',
          swap(
            ci,
            'flutter pub publish --dry-run',
            'flutter pub publish --force',
          ),
        ),
        contains(contains('only release.yml publishes')),
      );
      expect(
        v(
          'ci.yml',
          swap(
            ci,
            '- run: scripts/publish_feedback.sh\n',
            '- run: scripts/publish_feedback.sh --publish\n',
          ),
        ),
        contains(contains('only release.yml publishes')),
      );
      // The OIDC token outside release.yml.
      expect(
        v(
          'ci.yml',
          swap(
            ci,
            '    timeout-minutes: 15\n',
            '    timeout-minutes: 15\n    permissions:\n      id-token: write\n',
          ),
        ),
        contains(contains('id-token: write outside release.yml')),
      );
      // A publishing job without the environment, without the token, without the gate.
      expect(
        v('release.yml', swap(release, '    environment: pub.dev\n', '')),
        contains(contains('environment: pub.dev')),
      );
      expect(
        v('release.yml', swap(release, '      id-token: write\n', '')),
        contains(contains('needs id-token: write')),
      );
      expect(
        v('release.yml', swap(release, '    needs: [gate]\n', '')),
        contains(contains('must need the gate job')),
      );
      expect(
        v(
          'release.yml',
          swap(release, 'needs: [gate, publish-core]', 'needs: [publish-core]'),
        ),
        contains(contains('must need the gate job')),
      );
      // The token in a job that publishes nothing (the gate).
      expect(
        v(
          'release.yml',
          swap(
            release,
            '      checks: read\n',
            '      checks: read\n      id-token: write\n',
          ),
        ),
        contains(contains('outside a publishing job')),
      );
      // The SDK metadata job: broken in each way it is guarded against.
      final meta = v(
        'release.yml',
        swap(release, 'needs: [publish-core]', 'needs: [gate]'),
      );
      expect(meta, contains(contains('must need publish-core')));
      expect(
        v('release.yml', swap(release, '    environment: sdk-metadata\n', '')),
        contains(contains('environment: sdk-metadata')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            '    permissions:\n      id-token: write\n    steps:\n      - uses: bugsee',
            '    permissions:\n      id-token: write\n      contents: read\n    steps:\n      - uses: bugsee',
          ),
        ),
        contains(contains('exactly id-token: write')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            "    needs: [publish-core]\n    if: github.event_name == 'push'\n    runs-on: ubuntu-24.04",
            "    needs: [publish-core]\n    runs-on: ubuntu-24.04",
          ),
        ),
        contains(contains('tag push only')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            'update-sdk-metadata@c06408712ac253ef7db7341f740ffbc0ca1ba4b7',
            'update-sdk-metadata@main',
          ),
        ),
        contains(contains('full commit SHA')),
      );
      // The action inputs: a wrong sdk, an extra input, a version from another source.
      expect(
        v('release.yml', swap(release, 'sdk: flutter', 'sdk: android')),
        contains(contains('`with:` must be exactly')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            '          sdk: flutter\n',
            '          sdk: flutter\n          allow-prerelease: true\n',
          ),
        ),
        contains(contains('`with:` must be exactly')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            r'${{ needs.publish-core.outputs.version }}',
            r'${{ needs.gate.outputs.version }}',
          ),
        ),
        contains(contains('`with:` must be exactly')),
      );
      // A quoted extra input after the required ones; a step-level condition, plain or quoted.
      expect(
        v(
          'release.yml',
          swap(
            release,
            'role-to-assume: \${{ vars.SDK_METADATA_ROLE_ARN }}\n',
            'role-to-assume: \${{ vars.SDK_METADATA_ROLE_ARN }}\n          "allow-prerelease": true\n',
          ),
        ),
        contains(contains('`with:` must be exactly')),
      );
      // A trailing comment mentioning `if:` is not a condition.
      expect(
        v(
          'release.yml',
          swap(
            release,
            '# bugsee/.github#15\n',
            '# bugsee/.github#15, if: ever needed\n',
          ),
        ),
        isNot(contains(contains('job-level if'))),
      );
      for (final cond in ['if: \${{ false }}', "'if': false"]) {
        expect(
          v(
            'release.yml',
            swap(
              release,
              '    steps:\n      - uses: bugsee/.github/actions/update-sdk-metadata@c06408712ac253ef7db7341f740ffbc0ca1ba4b7 # bugsee/.github#15\n',
              '    steps:\n      - uses: bugsee/.github/actions/update-sdk-metadata@c06408712ac253ef7db7341f740ffbc0ca1ba4b7 # bugsee/.github#15\n        $cond\n',
            ),
          ),
          contains(contains('no condition but its job-level if')),
          reason: cond,
        );
      }
      // Flow-style run step, uppercase secrets, second unpinned uses, second step.
      final stepsHead = '    steps:\n      - uses: bugsee/.github';
      expect(
        v(
          'release.yml',
          swap(
            release,
            stepsHead,
            '    steps:\n      - {run: echo hi}\n      - uses: bugsee/.github',
          ),
        ),
        allOf(
          contains(contains('no run step')),
          contains(contains('exactly one step')),
        ),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            'role-to-assume: \${{ vars.SDK_METADATA_ROLE_ARN }}',
            'role-to-assume: \${{ vars.SDK_METADATA_ROLE_ARN }}\n          token: \${{ SECRETS.X }}',
          ),
        ),
        contains(contains('no secret')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            stepsHead,
            '    steps:\n      - uses: actions/cache@v4\n      - uses: bugsee/.github',
          ),
        ),
        allOf(
          contains(contains('full commit SHA')),
          contains(contains('exactly one step')),
        ),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            stepsHead,
            '    steps:\n      - uses: actions/cache@0123456789012345678901234567890123456789\n      - uses: bugsee/.github',
          ),
        ),
        contains(contains('exactly one step')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            '    steps:\n      - uses: bugsee/.github',
            '    steps:\n      - run: echo hi\n      - uses: bugsee/.github',
          ),
        ),
        contains(contains('no run step')),
      );
      // A real publish that a manual run would reach.
      expect(
        v(
          'release.yml',
          swap(
            release,
            "        if: github.event_name == 'push' && steps.live.outputs.state != 'live'\n        run: flutter pub publish --force",
            '        run: flutter pub publish --force',
          ),
        ),
        contains(contains('tag push only')),
      );
      // A dry run chained to a real publish is a real publish.
      expect(
        v(
          'ci.yml',
          swap(
            ci,
            '- run: flutter pub publish --dry-run',
            '- run: flutter pub publish --dry-run && flutter pub publish --force',
          ),
        ),
        contains(contains('only release.yml publishes')),
      );
      // A condition that also admits a manual run.
      expect(
        v(
          'release.yml',
          release.replaceAll(
            "if: github.event_name == 'push' && steps.live.outputs.state != 'live'",
            "if: github.event_name == 'push' || github.event_name == 'workflow_dispatch'",
          ),
        ),
        contains(contains('tag push only')),
      );
      // A publishing job that runs after a failed gate.
      expect(
        v(
          'release.yml',
          swap(
            release,
            "    needs: [gate]\n    # A manual run",
            "    needs: [gate]\n    if: always()\n    # A manual run",
          ),
        ),
        contains(contains('after a failed gate')),
      );
      expect(
        v(
          'release.yml',
          swap(
            release,
            '    timeout-minutes: 45\n    # checks: read',
            '    timeout-minutes: 45\n    continue-on-error: true\n    # checks: read',
          ),
        ),
        contains(contains('continue-on-error')),
      );
      // No pub.dev OIDC setup before the publish (nothing would authenticate it).
      expect(
        v(
          'release.yml',
          release.replaceAll(
            RegExp(r'      - uses: dart-lang/setup-dart@v1\n(?:        .*\n)+'),
            '',
          ),
        ),
        contains(contains('dart-lang/setup-dart')),
      );
      expect(v('release.yml', release), isEmpty);
    });

    test('release.yml tags by hand: gated, approved, an App token that only creates the tag', () {
      final text = read('.github/workflows/release.yml');
      expect(tagJobViolations(text), isEmpty);
      // The exempt lines are really there (an exemption that matched nothing would hide nothing).
      final live = liveOf(text);
      expect(live, contains('$tagKeyLine\n'));
      expect(live, contains('$tagWriteLine\n'));
      // No other workflow tags or holds the App key.
      for (final f in Directory(
        '.github/workflows',
      ).listSync().whereType<File>()) {
        if (f.path.endsWith('/release.yml')) continue;
        final other = liveOf(f.readAsStringSync());
        expect(
          other,
          isNot(contains('create-github-app-token')),
          reason: f.path,
        );
        expect(other, isNot(contains('RELEASE_TAG_APP')), reason: f.path);
        expect(other, isNot(contains('git/refs')), reason: f.path);
      }
    });

    test('the tagging rule fails when it is broken (mutations)', () {
      final text = read('.github/workflows/release.yml');
      List<String> v(String t) => tagJobViolations(t);
      String swap(String from, String to) {
        expect(text, contains(from), reason: 'the mutation must apply: $from');
        return text.replaceFirst(from, to);
      }

      // The gate's checks for a release by hand: dropped, inverted, or no longer failing.
      expect(
        v(
          swap(
            " && github.ref != 'refs/heads/main'\n",
            " && github.ref == 'refs/heads/main'\n",
          ),
        ),
        contains(contains('outside main is refused')),
      );
      expect(
        v(
          swap(
            "        if: github.event_name == 'push' || !inputs.dryRun\n",
            "        if: github.event_name == 'push'\n",
          ),
        ),
        contains(contains('ci-ok passed')),
      );
      expect(
        v(
          swap(
            'all(.conclusion == "success")',
            'all(.conclusion == "failure")',
          ),
        ),
        contains(contains('ci-ok passed')),
      );
      expect(
        v(swap(r'if [ "$ok" != true ]; then', r'if [ "$ok" = true ]; then')),
        contains(contains('ci-ok passed')),
      );
      expect(
        v(
          swap(
            r'if [ "$head" != "$GITHUB_SHA" ]; then',
            r'if [ "$head" = "$GITHUB_SHA" ]; then',
          ),
        ),
        contains(contains('main has not moved')),
      );
      expect(
        v(swap(r'if [ "$n" != 0 ]; then', r'if [ "$n" = 0 ]; then')),
        contains(contains('the tag is absent')),
      );
      expect(
        v(
          swap(
            '      - name: The tag does not exist yet\n        if: $manualRelease\n',
            '      - name: The tag does not exist yet\n        if: false\n',
          ),
        ),
        contains(contains('the tag is absent')),
      );
      expect(
        v(
          swap(
            r'version="$(scripts/check_release.sh "$tag")"',
            r'version="${tag#v}"',
          ),
        ),
        contains(contains('the version is checked')),
      );
      // A check that warns instead of failing.
      final ciOkFail = RegExp(
        r'(if \[ "\$ok" != true \]; then\n +echo [^\n]*\n) +exit 1\n',
      );
      expect(ciOkFail.hasMatch(text), isTrue);
      expect(
        v(text.replaceFirstMapped(ciOkFail, (m) => m.group(1)!)),
        contains(contains('ci-ok passed')),
      );
      // The tag job: run on a dry run or a tag push, a step skipped, no gate, no approval.
      expect(
        v(
          swap(
            '    if: $manualRelease\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n    environment: release-tag\n',
            "    if: github.event_name == 'workflow_dispatch'\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n    environment: release-tag\n",
          ),
        ),
        contains(contains('one condition, at job level')),
      );
      for (final step in [
        '      - name: main is still the gated commit\n',
        '      - name: Mint the tagging token\n',
        '      - name: Create the annotated tag\n',
      ]) {
        for (final cond in [
          '        if: false\n',
          "        'if': \${{ false }}\n",
        ]) {
          expect(
            v(swap(step, '$step$cond')),
            contains(contains('one condition, at job level')),
            reason: '$step$cond',
          );
        }
      }
      final tagNeeds = '    needs: [gate]\n    if: $manualRelease\n';
      expect(
        v(swap(tagNeeds, '    if: $manualRelease\n')),
        contains(contains('must need gate')),
      );
      expect(
        v(swap('    environment: release-tag\n', '')),
        contains(contains('environment: release-tag')),
      );
      expect(
        v(
          swap(
            '    timeout-minutes: 10\n    environment: release-tag\n',
            '    timeout-minutes: 10\n    continue-on-error: true\n    environment: release-tag\n',
          ),
        ),
        contains(contains('continue-on-error')),
      );
      // The re-check after the approval: dropped, inverted.
      final recheck = RegExp(
        r'      - name: main is still the gated commit\n(?:        [^\n]*\n)*?          fi\n',
      );
      expect(recheck.hasMatch(text), isTrue);
      expect(
        v(text.replaceFirst(recheck, '')),
        allOf(
          contains(contains('re-checks')),
          contains(contains('exactly three steps')),
        ),
      );
      expect(
        v(
          swap(
            r'if [ "$head" != "$SHA" ]; then',
            r'if [ "$head" = "$SHA" ]; then',
          ),
        ),
        contains(contains('re-checks')),
      );
      // Repository code next to the token.
      expect(
        v(
          swap(
            '      - name: Mint the tagging token\n',
            '      - uses: actions/checkout@v7\n      - name: Mint the tagging token\n',
          ),
        ),
        allOf(
          contains(contains('no checkout')),
          contains(contains('exactly three steps')),
        ),
      );
      // The token action unpinned, or a wider token.
      expect(
        v(
          swap(
            'create-github-app-token@acaece7d8da19e4b5d04e168913c70a76932682e',
            'create-github-app-token@v3',
          ),
        ),
        contains(contains('pinned by a full SHA')),
      );
      expect(
        v(
          swap(
            '          permission-contents: write\n',
            '          permission-contents: write\n          permission-workflows: write\n',
          ),
        ),
        contains(contains('`with:` must be exactly')),
      );
      expect(
        v(swap('          repositories: bugsee-flutter\n', '')),
        contains(contains('`with:` must be exactly')),
      );
      // The key used a second time.
      expect(
        v(
          swap(
            '          GH_TOKEN: \${{ steps.app.outputs.token }}\n',
            '          GH_TOKEN: \${{ steps.app.outputs.token }}\n          KEY: \${{ secrets.RELEASE_TAG_APP_PRIVATE_KEY }}\n',
          ),
        ),
        contains(contains('the only secret')),
      );
      // The last step moving a ref, deleting one, pushing, or writing outside refs/tags/.
      expect(
        v(
          swap(
            r'gh api "repos/$GITHUB_REPOSITORY/git/refs" -f ref=',
            r'gh api -X PATCH "repos/$GITHUB_REPOSITORY/git/refs" -f ref=',
          ),
        ),
        contains(contains('nothing else')),
      );
      expect(
        v(swap('-f ref="refs/tags/\$TAG"', '-f ref="refs/heads/\$TAG"')),
        contains(contains('nothing else')),
      );
      expect(
        v(
          swap(
            '          echo "tagged',
            '          gh api -X DELETE "repos/\$GITHUB_REPOSITORY/git/refs/tags/v1"\n          echo "tagged',
          ),
        ),
        contains(contains('nothing else')),
      );
      expect(
        v(
          swap(
            '          echo "tagged',
            '          git push origin main\n          echo "tagged',
          ),
        ),
        contains(contains('nothing else')),
      );
      // The tag job adds nothing the publishing rule forbids.
      expect(publishViolations('release.yml', text), isEmpty);
      expect(v(text), isEmpty);
    });

    test('release.yml: version tag or by hand, dry run by default, never overlapping, the gate is ci.yml\'s checks', () {
      final live = liveOf(read('.github/workflows/release.yml'));
      final jobs = jobsOf(live);
      expect(live, contains("tags: ['v[0-9]*.[0-9]*.[0-9]*']"));
      expect(live, contains('workflow_dispatch:'));
      expect(live, isNot(contains('pull_request')));
      expect(live, isNot(contains('branches:')));
      expect(
        live,
        matches(RegExp(r'dryRun:\n(?:\s+.*\n)*?\s+default: true\n')),
      );
      expect(
        live,
        contains(
          r"group: ${{ github.event_name == 'push' && 'release' || (inputs.dryRun && format('release-dry-{0}', github.run_id) || 'release-tag') }}",
        ),
        reason: 'one publishing run at a time; tagging runs never race for a tag; a rehearsal has its own group',
      );
      // Both publish jobs exist for a tag push only (the environment's tag rule would refuse a branch).
      for (final j in ['publish-core', 'publish-feedback']) {
        expect(
          jobs[j],
          contains("    if: github.event_name == 'push'\n"),
          reason: j,
        );
      }
      // A status read keeps its exit code: never `echo "...$(pub_dev_status.sh ...)"` in a publishing job.
      for (final j in ['publish-core', 'publish-feedback']) {
        expect(
          jobs[j],
          isNot(contains(r'echo "state=$(scripts/pub_dev_status')),
          reason:
              '$j: a failing status call would be lost and read as nothing to do',
        );
      }
      expect(live, contains('cancel-in-progress: false'));
      // The gate repeats ci.yml's format and codegen commands, on the floor.
      final ci = liveOf(read('.github/workflows/ci.yml'));
      final gate = jobs['gate']!;
      for (final cmd in [
        'dart format --output=none --set-exit-if-changed lib test example/lib example/integration_test scripts pigeons packages',
        'dart scripts/generate_pigeon.dart --check',
        'dart scripts/generate_pigeon.dart --package packages/bugsee_flutter_feedback --check',
        'dart scripts/generate_options.dart --check',
      ]) {
        expect(ci, contains(cmd));
        expect(gate, contains(cmd), reason: cmd);
      }
      for (final cmd in [
        'flutter analyze',
        'flutter test',
        'flutter pub publish --dry-run',
        r'scripts/check_pub_archive.sh "$RUNNER_TEMP/core.tar.gz"',
        'scripts/check_release.sh',
        '- run: scripts/publish_feedback.sh\n',
        r'git merge-base --is-ancestor "$GITHUB_SHA" refs/remotes/origin/main',
        'name == "ci-ok"',
        'scripts/pana_check.sh .',
      ]) {
        expect(gate, contains(cmd), reason: cmd);
      }
      // The feedback package is scored once the core is live and BEFORE it is published.
      final fb = jobs['publish-feedback']!;
      final score = fb.indexOf(
        'scripts/pana_check.sh packages/bugsee_flutter_feedback',
      );
      expect(score, greaterThan(fb.indexOf('pub_dev_status.sh wait')));
      expect(
        score,
        lessThan(fb.indexOf('scripts/publish_feedback.sh --publish')),
      );
      expect(
        live,
        contains("sdk: '${flutterPin['dart']}'"),
        reason:
            'the Dart of the OIDC setup is the one the floor Flutter bundles',
      );
      final floor = "flutter-version: '${flutterPin['min']}'";
      expect(
        "flutter-version: '".allMatches(live).length,
        floor.allMatches(live).length,
        reason: 'every Flutter in the release is the floor',
      );
      // Publishing jobs check out the gated commit, not whatever the tag points at later.
      for (final j in ['publish-core', 'publish-feedback']) {
        expect(jobs[j], contains(r'ref: ${{ github.sha }}'), reason: j);
      }
    });

    test('ci-ok needs every other ci.yml job', () {
      final jobs = jobsOf(liveOf(read('.github/workflows/ci.yml')));
      final needs = RegExp(r'needs: \[([^\]]*)\]').firstMatch(jobs['ci-ok']!)!;
      final listed = needs.group(1)!.split(',').map((e) => e.trim()).toSet();
      expect(listed, jobs.keys.toSet()..remove('ci-ok'));
      final okJob = jobs['ci-ok']!;
      // Must run (and fail) on a cancelled run too: a skipped required check passes.
      expect(okJob, contains('if: always()'));
      expect(okJob, isNot(contains('cancelled()')));
      // The step that actually fails the job.
      expect(
        okJob,
        contains(
          'jq -e --arg event "\$EVENT" \'all(to_entries[]; .value.result == "success" or '
          '(.key == "ios" and .value.result == "skipped" and \$event == "pull_request"))\'',
        ),
        reason: 'ci-ok must fail unless every needed job succeeded (ios: skipped on a PR only)',
      );
      expect(okJob, contains(r'NEEDS: ${{ toJSON(needs) }}'));
      expect(okJob, contains(r'EVENT: ${{ github.event_name }}'));
    });

    test(
      'concurrency: PRs cancel superseded runs, pushes never share a group',
      () {
        final ci = liveOf(read('.github/workflows/ci.yml'));
        expect(
          ci,
          contains(
            r"group: ci-${{ github.event_name == 'pull_request' && github.ref || github.sha }}",
          ),
        );
        expect(
          ci,
          contains(
            r"cancel-in-progress: ${{ github.event_name == 'pull_request' }}",
          ),
        );
      },
    );

    test(
      'dependabot cannot bump Bugsee pins (Gradle entries ignore com.bugsee*)',
      () {
        final dep = liveOf(read('.github/dependabot.yml'));
        final gradle = RegExp(
          r'package-ecosystem: gradle\n(?:(?!  - package-ecosystem)[\s\S])*',
        ).allMatches(dep).toList();
        expect(gradle, hasLength(3));
        for (final g in gradle) {
          expect(g.group(0), contains('dependency-name: "com.bugsee*"'));
        }
      },
    );

    test('every dependabot entry targets the default branch (main)', () {
      final dep = liveOf(read('.github/dependabot.yml'));
      expect('package-ecosystem:'.allMatches(dep).length, greaterThan(0));
      expect(
        dep,
        isNot(contains('target-branch')),
        reason: 'no target-branch: the PRs land on the default branch, main',
      );
    });

    test('format gate is enforced on lib, test, example, scripts, pigeons and packages', () {
      expect(
        liveOf(read('.github/workflows/ci.yml')),
        contains(
          'dart format --output=none --set-exit-if-changed lib test example/lib example/integration_test scripts pigeons packages',
        ),
      );
    });

    test('native-pins runs on a schedule, in its own workflow only', () {
      final pins = liveOf(read('.github/workflows/native-pins.yml'));
      expect(pins, contains('schedule:'));
      expect(pins, contains('workflow_dispatch:'));
      expect(pins, contains('dart scripts/check_native_pins.dart'));
      expect(
        pins,
        contains('dart scripts/sync_option_manifests.dart --check'),
        reason: 'the vendored option manifests are refetched here, weekly',
      );
      expect(
        pins,
        isNot(matches(RegExp(r'^\s+ref: ', multiLine: true))),
        reason: 'scheduled runs use the default branch (main), whose tree holds the pins',
      );
      expect(
        pins,
        contains("sdk: '${flutterPin['dart']}'"),
        reason: 'Dart SDK must match flutter.dart in native-versions.json',
      );
      expect(
        liveOf(read('.github/workflows/ci.yml')),
        isNot(contains('check_native_pins')),
        reason: 'network checks must not run in PR CI',
      );
    });
  });
}
