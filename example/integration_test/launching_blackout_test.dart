// Runs on a device or simulator (it needs the native SDKs):
//
//   cd example && flutter test integration_test/launching_blackout_test.dart -d <device>
//
// The stand-in endpoint is required on both platforms (the uploaded bundle is what the test
// asserts; on iOS the SDK also refuses the placeholder token and stops itself mid-test without
// it). On Android use http://10.0.2.2:8196, on the iOS simulator http://localhost:8196:
//   ISSUE_OK=1 UPLOAD_STATUS=503 python3 support/mock_api.py 8196 /tmp/mock.log
//   --dart-define=BUGSEE_ENDPOINT=http://localhost:8196
//
// Two SDK behaviours other wrappers work around (issue #85), measured at the pins, on Android
// and iOS with the same file:
//
//  1. Calls made while the SDK status is `launching` (bugsee-cocoa#227: an early iOS 7.0 beta
//     dropped them). Facade calls are issued the moment `getStatus` answers `launching`; what
//     the SDK keeps is read back where it CAN be read (attributes, the breadcrumb answer). Events,
//     traces, log lines and breadcrumbs are read from an uploaded report bundle (needs the
//     stand-in endpoint, support/mock_api.py with ISSUE_OK=1 UPLOAD_STATUS=503): every batch
//     carries its own id, so the batch that ran inside the window is told from the others.
//  2. Blackout across `stop`: `startBlackout`, `Bugsee.stop`, launch again, and what `isBlackout`
//     and the `BlackoutStarted` / `BlackoutEnded` lifecycle events say. (A stop the SDK does by
//     itself, iOS after a refused placeholder token, is not this: see doc/verification.md.)
//
// The in-window batch is asserted in the bundle (the stand-in is required). Every measurement is printed as `integration: ...`; the asserts hold what is the same on both
// platforms and what the docs state. On iOS, `xcrun simctl uninstall <udid>
// com.bugsee.bugseeFlutterExample` before running it after facade_test (pending reports make the
// SDK stop a later launch of the same install).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bugsee_flutter/bugsee_flutter.dart';
import 'package:bugsee_flutter_example/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/bundle_reader.dart';

void say(String line) => debugPrint('integration: $line');

Future<void> _stopAndWait() async {
  await Bugsee.stop();
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (await Bugsee.getStatus() != BugseeStatus.stopped &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(await Bugsee.getStatus(), BugseeStatus.stopped);
}

/// Registered by each test so a failure (or a missed window) leaves the SDK stopped: the next test
/// then fails on its own account, not on the `stopped` precondition.
void _stopOnTearDown() => addTearDown(() async {
  try {
    if (await Bugsee.getStatus() != BugseeStatus.stopped) {
      await Bugsee.stop();
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (await Bugsee.getStatus() != BugseeStatus.stopped &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  } on Object catch (e) {
    say('teardown: $e');
  }
});

/// The text of every entry of the bundle (on disk, or the stand-in API's) for the report [summary], or
/// `null` when none arrived in time.
Future<Map<String, String>?> _bundleTexts(String summary) async {
  final client = HttpClient();
  try {
    final deadline = DateTime.now().add(const Duration(seconds: 40));
    while (DateTime.now().isBefore(deadline)) {
      // Android keeps the bundle on disk (a refused upload); iOS hands it to the system, so the
      // stand-in API's copy is read.
      try {
        for (final f in bundles(Directory.systemTemp.parent)) {
          final zip = readZip(f.readAsBytesSync());
          final request = zip['request.json'];
          if (request != null &&
              (jsonDecode(utf8.decode(request)) as Map)['summary'] == summary) {
            return {
              for (final e in zip.entries)
                e.key: utf8.decode(e.value, allowMalformed: true),
            };
          }
        }
      } on Object {
        // Still being written, or not a bundle: try again.
      }
      try {
        final list = await client.getUrl(Uri.parse('$endpoint/__bundles'));
        final body = await utf8.decodeStream(await list.close());
        for (final b in jsonDecode(body) as List) {
          final request = (b as Map)['request'];
          if (request is Map && request['summary'] == summary) {
            final plain = await client.getUrl(
              Uri.parse('$endpoint/__plain?file=${b['file']}'),
            );
            final response = await plain.close();
            final bytes = await response.fold<BytesBuilder>(
              BytesBuilder(),
              (a, c) => a..add(c),
            );
            return {
              for (final e in readZip(bytes.takeBytes()).entries)
                e.key: utf8.decode(e.value, allowMalformed: true),
            };
          }
        }
      } on Object catch (e) {
        say('launching: the stand-in API did not answer: $e');
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final android = defaultTargetPlatform == TargetPlatform.android;

  testWidgets('calls made while the SDK is launching', (tester) async {
    _stopOnTearDown();
    await Bugsee.clearAllAttributes();
    expect(await Bugsee.getStatus(), BugseeStatus.stopped);

    // Batches of calls are sent back to back, none awaited before the next is sent (the platform
    // thread handles them in order), between two `getStatus`: a batch whose two statuses both
    // say `launching` ran entirely inside the window. Polling a status and THEN calling loses the
    // window: on a simulator it is over before a reply comes back. The loop runs from the
    // moment `launch` is called, so the batches before the window are made while stopped (and
    // dropped as documented), and are not reported.
    // The window is a few milliseconds on a simulator: a run that misses it stops and tries
    // again, up to 8 times.
    late Future<LaunchResult> launch;
    // Why the sends bracket: every facade call awaits `ensureStarted()` first, which is cached once
    // attached (the `clearAllAttributes` above attached it), so it resumes in a microtask and the
    // native requests of the whole batch are sent in this turn, in order, between the two status
    // requests. Awaiting the calls before reading the second status would not be sound either:
    // the window is over before the batch settles.
    final seen = <String>[];
    final threw = <String>[];
    var sawLaunching = false;
    // The id of the batch that ran entirely inside the window, and every id sent.
    String? windowId;
    final sent = <String>[];
    for (var attempt = 1; attempt <= 8 && !sawLaunching; attempt++) {
      if (attempt > 1) {
        await launch;
        await _stopAndWait();
      }
      launch = Bugsee.launch(defaultToken, options: exampleOptions());
      var batches = 0;
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (DateTime.now().isBefore(deadline)) {
        batches++;
        // The trailing dot keeps wl-1-1 from matching inside wl-1-10.
        final id = 'wl-$attempt-$batches.';
        sent.add(id);
        final before = Bugsee.getStatus();
        final calls =
            <String, Future<Object?>>{
              'event': Bugsee.event('while-launching-$id', {'a': 1}),
              'trace': Bugsee.trace('while-launching-$id', 1),
              'log': Bugsee.log('while launching $id'),
              'addBreadcrumb': Bugsee.addBreadcrumb(
                BugseeBreadcrumb(category: 'c', message: 'while launching $id'),
              ),
              'setAttribute': Bugsee.setAttribute(
                'while.launching',
                'kept-$id',
              ),
              'getAttribute': Bugsee.getAttribute('while.launching'),
            }.map(
              (k, v) => MapEntry(
                k,
                v.then<Object?>((r) => r, onError: (Object e) => 'threw $e'),
              ),
            );
        final after = Bugsee.getStatus();
        final results = {for (final e in calls.entries) e.key: await e.value};
        // Every batch, not only the window one: no call may throw at any status.
        threw.addAll(
          results.entries
              .where((e) => '${e.value}'.startsWith('threw '))
              .map((e) => '${e.key} in $id -> ${e.value}'),
        );
        final from = await before;
        final to = await after;
        if (from == BugseeStatus.launched) break;
        if (from == BugseeStatus.launching && to == BugseeStatus.launching) {
          sawLaunching = true;
          windowId = id;
          say('launching: window batch id=$id');
          for (final e in results.entries) {
            seen.add('${e.key} (launching) -> ${e.value}');
            say('launching: ${seen.last}');
          }
          break;
        }
      }
      say('launching: sawLaunching=$sawLaunching after $batches batches');
      expect(threw, isEmpty, reason: 'no call throws, whatever the status');
      if (sawLaunching) {
        expect(
          seen,
          contains('getAttribute (launching) -> kept-$windowId'),
          reason: 'the attribute store is not gated on the status',
        );
      }
    }
    expect(
      sawLaunching,
      isTrue,
      reason: 'the launching window was not caught in 8 launches; nothing was measured',
    );
    final result = await launch;
    say('launching: launch -> $result (sawLaunching=$sawLaunching)');
    expect(await Bugsee.getStatus(), BugseeStatus.launched);
    // Same calls once launched, for comparison with what was said while launching.
    final crumb = await Bugsee.addBreadcrumb(
      const BugseeBreadcrumb(category: 'c', message: 'launched'),
    );
    say('launching: addBreadcrumb once launched -> $crumb');
    expect(crumb, isTrue);
    expect(await Bugsee.getAttribute('while.launching'), 'kept-$windowId');
    say('launching: platform=${android ? 'android' : 'ios'}');

    // What the SDK KEPT of the window batch, read from an uploaded bundle (bugsee-cocoa#227).
    expect(
      endpoint,
      isNotEmpty,
      reason: 'the bundle is what this test measures: run against support/mock_api.py (BUGSEE_ENDPOINT)',
    );
    // A control: a trace made once launched, to tell "the SDK drops a trace made while launching"
    // from "the bundle has no user trace of this kind at all".
    final summary =
        'launching-blackout ${DateTime.now().microsecondsSinceEpoch}';
    await Bugsee.trace('after-launch-$summary', 1);
    await Bugsee.upload(summary, 'calls made while launching');
    final texts = await _bundleTexts(summary);
    expect(
      texts,
      isNotNull,
      reason: 'no bundle for "$summary" reached the stand-in API',
    );
    say('launching: bundle entries=${texts!.keys.toList()}');
    final inWindow = windowId!;
    for (final id in sent) {
      final where = [
        for (final e in texts.entries)
          if (e.value.contains(id)) e.key,
      ];
      say(
        'launching: batch $id${id == inWindow ? ' (IN THE WINDOW)' : ''} '
        'found in ${where.isEmpty ? 'nothing' : where}',
      );
    }
    // What the docs record as device facts (doc/api-surface.md "WHILE the status is
    // launching", doc/verification.md section 12, doc/design-rules.md). If an SDK bump
    // changes one (bugsee-cocoa#227 coming back), update those docs with this list.
    final expected = <String, String>{
      'events.user.json': 'while-launching-$inWindow',
      'log.json': 'while launching $inWindow',
      'breadcrumbs.json': 'while launching $inWindow',
      // Android drops the trace (not investigated); iOS keeps it.
      if (!android) 'traces.user.json': 'while-launching-$inWindow',
    };
    // An entry may carry a uuid prefix (`<uuid>.events.user.json`, seen on iOS 7.2.0).
    String? entry(String name) => texts.entries
        .where((t) => t.key == name || t.key.endsWith('.$name'))
        .map((t) => t.value)
        .firstOrNull;
    for (final e in expected.entries) {
      expect(
        entry(e.key),
        contains(e.value),
        reason:
            'the SDK kept the in-window batch in ${e.key} when this was measured '
            '(doc/api-surface.md, doc/verification.md section 12, doc/design-rules.md: update them with this)',
      );
    }
    say(
      'launching: trace in traces.user.json: '
      '${entry('traces.user.json')?.contains('while-launching-$inWindow')}',
    );
    say(
      'launching: control trace made once launched, in traces.user.json: '
      '${entry('traces.user.json')?.contains('after-launch-$summary')} '
      '(entries holding it: ${[for (final e in texts.entries)
        if (e.value.contains('after-launch-$summary')) e.key]})',
    );

    await Bugsee.clearAllAttributes();
    await _stopAndWait();
  });

  testWidgets('blackout across stop and a later launch', (tester) async {
    _stopOnTearDown();
    final events = <String>[];
    final sub = Bugsee.lifecycleEvents.listen((e) => events.add(e.name));
    expect(await Bugsee.getStatus(), BugseeStatus.stopped);
    expect(await Bugsee.isBlackout(), isFalse);

    expect(
      await Bugsee.launch(defaultToken, options: exampleOptions()),
      LaunchResult.launched,
    );
    await Bugsee.startBlackout();
    expect(await Bugsee.isBlackout(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(
      await Bugsee.getStatus() == BugseeStatus.launched &&
          !events.contains('Stopping'),
      isTrue,
      reason:
          'the SDK stopped itself (placeholder token) before the app-made stop; '
          'run against support/mock_api.py (BUGSEE_ENDPOINT) so the token is not refused. events=$events',
    );
    await _stopAndWait();
    final afterStop = await Bugsee.isBlackout();
    say('blackout: isBlackout after stop = $afterStop');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    say('blackout: events through stop = $events');
    final throughStop = List<String>.of(events);

    events.clear();
    final again = await Bugsee.launch(defaultToken, options: exampleOptions());
    say('blackout: second launch -> $again');
    expect(await Bugsee.getStatus(), BugseeStatus.launched);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final afterRelaunch = await Bugsee.isBlackout();
    say('blackout: isBlackout after the second launch = $afterRelaunch');
    say('blackout: events through the second launch = $events');

    // What both SDKs do at the pins (measured, no wrapper code): an app-made stop ends the
    // blackout and a later launch starts clear. A stop the SDK makes itself on iOS does not; see
    // blackout_selfstop_test.dart.
    expect(throughStop, contains('BlackoutStarted'));
    expect(throughStop, contains('BlackoutEnded'), reason: 'stop ends it');
    expect(
      throughStop.indexOf('BlackoutEnded'),
      lessThan(throughStop.indexOf('Stopped')),
      reason: 'BlackoutEnded comes before Stopped',
    );
    expect(
      events,
      isNot(contains('BlackoutStarted')),
      reason: 'the second launch starts clear',
    );
    expect(afterStop, isFalse, reason: 'stop ends a blackout');
    expect(afterRelaunch, isFalse, reason: 'a later launch starts clear');

    await Bugsee.endBlackout();
    await _stopAndWait();
    await sub.cancel();
  });
}
