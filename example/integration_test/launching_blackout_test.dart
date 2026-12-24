// Runs on a device or simulator (it needs the native SDKs):
//
//   cd example && flutter test integration_test/launching_blackout_test.dart -d <device>
//
// On iOS add the stand-in endpoint (python3 support/mock_api.py 8196 &), or the SDK refuses the
// placeholder token and stops itself mid-test:
//   --dart-define=BUGSEE_ENDPOINT=http://localhost:8196
//
// Two SDK behaviours other wrappers work around (issue #85), measured at the pins, on Android
// and iOS with the same file:
//
//  1. Calls made while the SDK status is `launching` (bugsee-cocoa#227: an early iOS 7.0 beta
//     dropped them). Facade calls are issued the moment `getStatus` answers `launching`; what
//     the SDK keeps is read back where it CAN be read (attributes, the breadcrumb answer). Events,
//     traces and log lines have no read-back, so the test shows they complete without error and
//     leaves the SDK's behaviour to the source references in doc/api-surface.md.
//  2. Blackout across `stop`: `startBlackout`, `Bugsee.stop`, launch again, and what `isBlackout`
//     and the `BlackoutStarted` / `BlackoutEnded` lifecycle events say. (A stop the SDK does by
//     itself, iOS after a refused placeholder token, is not this: see doc/verification.md.)
//
// Every measurement is printed as `integration: ...`; the asserts hold what is the same on both
// platforms and what the docs state. On iOS, `xcrun simctl uninstall <udid>
// com.bugsee.bugseeFlutterExample` before running it after facade_test (pending reports make the
// SDK stop a later launch of the same install).

import 'package:bugsee_flutter/bugsee_flutter.dart';
import 'package:bugsee_flutter_example/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final android = defaultTargetPlatform == TargetPlatform.android;

  testWidgets('calls made while the SDK is launching', (tester) async {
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
    final seen = <String>[];
    var sawLaunching = false;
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
        final before = Bugsee.getStatus();
        final calls =
            <String, Future<Object?>>{
              'event': Bugsee.event('while-launching', {'a': 1}),
              'trace': Bugsee.trace('while-launching', 1),
              'log': Bugsee.log('while launching'),
              'addBreadcrumb': Bugsee.addBreadcrumb(
                const BugseeBreadcrumb(
                  category: 'c',
                  message: 'while launching',
                ),
              ),
              'setAttribute': Bugsee.setAttribute('while.launching', 'kept'),
              'getAttribute': Bugsee.getAttribute('while.launching'),
            }.map(
              (k, v) => MapEntry(
                k,
                v.then<Object?>((r) => r, onError: (Object e) => 'threw $e'),
              ),
            );
        final after = Bugsee.getStatus();
        final results = {for (final e in calls.entries) e.key: await e.value};
        final from = await before;
        final to = await after;
        if (from == BugseeStatus.launched) break;
        if (from == BugseeStatus.launching && to == BugseeStatus.launching) {
          sawLaunching = true;
          for (final e in results.entries) {
            seen.add('${e.key} (launching) -> ${e.value}');
            say('launching: ${seen.last}');
          }
          break;
        }
      }
      say('launching: sawLaunching=$sawLaunching after $batches batches');
      expect(
        seen.where((s) => s.contains('threw')),
        isEmpty,
        reason: 'a call during launching never throws',
      );
      if (sawLaunching) {
        expect(
          seen,
          contains('getAttribute (launching) -> kept'),
          reason: 'the attribute store is not gated on the status',
        );
      }
    }
    final result = await launch;
    say('launching: launch -> $result (sawLaunching=$sawLaunching)');
    expect(await Bugsee.getStatus(), BugseeStatus.launched);
    // Same calls once launched, for comparison with what was said while launching.
    final crumb = await Bugsee.addBreadcrumb(
      const BugseeBreadcrumb(category: 'c', message: 'launched'),
    );
    say('launching: addBreadcrumb once launched -> $crumb');
    expect(crumb, isTrue);
    expect(await Bugsee.getAttribute('while.launching'), 'kept');
    say('launching: platform=${android ? 'android' : 'ios'}');

    await Bugsee.clearAllAttributes();
    await _stopAndWait();
  });

  testWidgets('blackout across stop and a later launch', (tester) async {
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
