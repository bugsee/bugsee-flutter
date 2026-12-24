// iOS only (issue #85): a stop the SDK makes by itself (the example's placeholder token is refused
// a few hundred milliseconds after a launch). Records what a blackout does across it, and what a
// second launch does. Its own file: the SDK refuses every later launch in the same process after
// such a stop, which would fail the other tests.
//
//   cd example && flutter test integration_test/blackout_selfstop_test.dart -d <simulator>
//
// Findings are printed as `integration: selfstop: ...` and recorded in doc/verification.md (12).

import 'package:bugsee_flutter/bugsee_flutter.dart';
import 'package:bugsee_flutter_example/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void say(String line) => debugPrint('integration: $line');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final android = defaultTargetPlatform == TargetPlatform.android;

  // iOS only: a stop the SDK makes by itself (the example's placeholder token is refused a few
  // hundred milliseconds after a launch). Records what a blackout does across it and whether the
  // next launch starts blacked out. The stop-time facts are asserted: if the SDK changes them, update
  // doc/verification.md (12), doc/api-surface.md, doc/design-rules.md and the startBlackout dartdoc.
  testWidgets('blackout across a stop the SDK makes itself', (tester) async {
    if (android) return;
    final events = <String>[];
    final sub = Bugsee.lifecycleEvents.listen((e) => events.add(e.name));
    await Bugsee.launch(defaultToken, options: exampleOptions());
    await Bugsee.startBlackout();
    say(
      'selfstop: isBlackout after startBlackout = ${await Bugsee.isBlackout()}',
    );
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (await Bugsee.getStatus() == BugseeStatus.launched &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    say('selfstop: status=${await Bugsee.getStatus()} events=$events');
    final afterSdkStop = await Bugsee.isBlackout();
    say('selfstop: isBlackout after the SDK stop = $afterSdkStop');
    const docs =
        'doc/verification.md (12), doc/api-surface.md, doc/design-rules.md and the startBlackout dartdoc cite this';
    expect(await Bugsee.getStatus(), BugseeStatus.stopped, reason: docs);
    expect(events, containsAll(['Stopping', 'Stopped']), reason: docs);
    expect(events, isNot(contains('BlackoutEnded')), reason: docs);
    expect(afterSdkStop, isTrue, reason: docs);
    events.clear();
    Object? again;
    try {
      again = await Bugsee.launch(defaultToken, options: exampleOptions());
    } on BugseeLaunchException catch (e) {
      again = e.reason; // the refused placeholder token: no new session starts
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    say('selfstop: second launch -> $again events=$events');
    say(
      'selfstop: isBlackout after the second launch attempt = '
      '${await Bugsee.isBlackout()}',
    );
    await Bugsee.endBlackout();
    final afterEnd = await Bugsee.isBlackout();
    say('selfstop: isBlackout after endBlackout (stopped) = $afterEnd');
    expect(afterEnd, isFalse, reason: docs);
    if (await Bugsee.getStatus() != BugseeStatus.stopped) await Bugsee.stop();
    await sub.cancel();
  });
}
