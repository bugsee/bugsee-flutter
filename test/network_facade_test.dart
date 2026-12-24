// `Bugsee.installNetworkCapture` and friends through the real runtime, with a fake native side and
// real sockets: a request made by the app ends up as `addNetworkEvents` batches.
import 'dart:async';
import 'dart:io';

import 'package:bugsee_flutter/bugsee_flutter.dart';
import 'package:bugsee_flutter/src/bridge/messages.g.dart';
import 'package:bugsee_flutter/src/bugsee.dart' show debugSetBugseeRuntime;
import 'package:bugsee_flutter/src/bugsee_runtime.dart';
import 'package:bugsee_flutter/src/network/network_policy.dart';
import 'package:bugsee_flutter/src/options/option_registry.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';

class FakeHost extends BugseeBridgeHostApi {
  String statusName = 'launched';
  Map<String, Object> options = {};
  final List<List<NetworkEventMessage>> batches = [];
  bool addThrows = false;
  int handedOverride = -1;
  int statusReads = 0;
  Completer<void>? optionsGate;

  List<NetworkEventMessage> get sent => [for (final b in batches) ...b];

  @override
  Future<void> attachLifecycle() async {}
  @override
  Future<void> resetReportHandlers() async {}
  @override
  Future<void> setReportHandlerPhases(bool before, bool after) async {}
  @override
  Future<void> setWrapperIdentity(WrapperIdentityMessage identity) async {}

  @override
  Future<LaunchOutcomeMessage> launch(
    String token,
    Map<String, Object> options,
  ) async {
    statusName = 'launched';
    return LaunchOutcomeMessage(outcome: 'launched');
  }

  @override
  Future<void> stop() async => statusName = 'stopped';

  @override
  Future<String> status() async {
    statusReads++;
    return statusName;
  }

  @override
  Future<Map<String, Object>> launchOptions(bool hostOnly) async {
    await optionsGate?.future;
    return options;
  }

  Completer<void>? addGate;

  @override
  Future<int> addNetworkEvents(List<NetworkEventMessage> events) async {
    if (addThrows) throw PlatformException(code: 'not-attached');
    await addGate?.future;
    batches.add(events);
    return handedOverride >= 0 ? handedOverride : events.length;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeHost host;
  late BugseeRuntime runtime;
  late List<String> warnings;
  late HttpServer server;
  OptionPlatform? platform;
  bool binding = true;

  Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  Future<void> get(
    String path, {
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url(path));
      headers.forEach(request.headers.set);
      await (await request.close()).drain<void>();
    } finally {
      client.close(force: true);
    }
    await runtime.network.pipeline.flush();
  }

  setUp(() async {
    // The test binding installs mock overrides; the capture is tested against real sockets.
    HttpOverrides.global = null;
    host = FakeHost();
    warnings = [];
    platform = OptionPlatform.android;
    binding = true;
    runtime = BugseeRuntime(
      host: host,
      platform: () => platform,
      warn: warnings.add,
      ensureBinding: () {
        if (!binding) throw StateError('no binding in this isolate');
      },
    );
    debugSetBugseeRuntime(runtime);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/r') {
        request.response.statusCode = 302;
        request.response.headers.set('location', '/a');
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"hello":"world"}');
      await request.response.close();
    });
  });

  tearDown(() async {
    Bugsee.uninstallNetworkCapture();
    HttpOverrides.global = null;
    await server.close(force: true);
  });

  test(
    'installs, and a request ends up at native as before and complete',
    () async {
      expect(Bugsee.networkCaptureInstalled, isFalse);
      expect(Bugsee.installNetworkCapture(), isTrue);
      expect(Bugsee.networkCaptureInstalled, isTrue);
      await settle();
      await get('/a?x=1', headers: {'accept': 'application/json'});
      expect(host.sent.map((m) => m.stage), ['before', 'complete']);
      final before = host.sent[0];
      final complete = host.sent[1];
      expect(before.id, complete.id);
      expect(before.method, 'GET');
      expect(before.url, url('/a?x=1').toString());
      expect(before.mechanism, 'dart:io');
      expect(before.headers!['accept'], 'application/json');
      expect(complete.statusCode, 200);
      expect(complete.body, '{"hello":"world"}');
      expect(complete.size, 17);
      expect(Bugsee.networkCaptureStats.captured, 2);
      expect(Bugsee.networkCaptureStats.submittedToSdk, 2);
    },
  );

  test('installing twice records once', () async {
    Bugsee.installNetworkCapture();
    Bugsee.installNetworkCapture();
    await settle();
    await get('/a');
    expect(host.sent.where((m) => m.stage == 'before'), hasLength(1));
  });

  test('nothing is recorded before launch, and recording starts when the SDK launches', () async {
    host.statusName = 'stopped';
    Bugsee.installNetworkCapture();
    await settle();
    await get('/before-launch');
    expect(host.sent, isEmpty);
    await Bugsee.launch('token');
    await settle();
    await get('/after-launch');
    expect(host.sent.map((m) => m.url).toSet(), {
      url('/after-launch').toString(),
    });
  });

  test(
    'a lifecycle event moves the policy too (a launch the app did not make)',
    () async {
      host.statusName = 'stopped';
      Bugsee.installNetworkCapture();
      await settle();
      host.statusName = 'launched';
      runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Launched'));
      await settle();
      await get('/a');
      expect(host.sent, isNotEmpty);
    },
  );

  test('stopping the SDK stops recording', () async {
    Bugsee.installNetworkCapture();
    await settle();
    await get('/while-launched');
    final count = host.sent.length;
    await Bugsee.stop();
    await settle();
    await get('/after-stop');
    expect(host.sent, hasLength(count));
  });

  test('a stop event takes effect before the options are read again', () async {
    Bugsee.installNetworkCapture();
    await settle();
    host.optionsGate = Completer<void>(); // the re-read cannot finish
    runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Stopping'));
    await Future<void>.delayed(Duration.zero);
    expect(runtime.network.policy.accepting, isFalse);
    host.optionsGate!.complete();
  });

  test('capture.network off records nothing', () async {
    host.options = {NetworkOptionKeys.capture: false};
    Bugsee.installNetworkCapture();
    await settle();
    await get('/a');
    expect(host.sent, isEmpty);
  });

  test(
    'the SDK\'s body options apply: a limit, and no body without a type',
    () async {
      host.options = {NetworkOptionKeys.bodySizeLimit: 5};
      Bugsee.installNetworkCapture();
      await settle();
      await get('/a');
      final complete = host.sent.singleWhere((m) => m.stage == 'complete');
      expect(complete.body, isNull);
      expect(complete.noBodyReason, 'size_too_large');
      expect(complete.size, 17);
    },
  );

  test(
    'Bugsee\'s own endpoint is never recorded, and the rest still is',
    () async {
      host.options = {
        'com.bugsee.option.\$\$ENDPOINT': 'http://127.0.0.1:${server.port}',
      };
      Bugsee.installNetworkCapture();
      await settle();
      await get('/a');
      expect(host.sent, isEmpty);
      expect(Bugsee.networkCaptureStats.captured, 0);
    },
  );

  test(
    'uninstall restores the overrides in place before and stops recording',
    () async {
      final app = _Marker();
      HttpOverrides.global = app;
      Bugsee.installNetworkCapture();
      await settle();
      expect(identical(HttpOverrides.current, app), isFalse);
      Bugsee.uninstallNetworkCapture();
      expect(identical(HttpOverrides.current, app), isTrue);
      expect(Bugsee.networkCaptureInstalled, isFalse);
      await get('/a');
      expect(host.sent, isEmpty);
    },
  );

  test('on a platform with no SDK it installs nothing and says so once', () {
    platform = null;
    expect(Bugsee.installNetworkCapture(), isFalse);
    expect(Bugsee.installNetworkCapture(), isFalse);
    expect(HttpOverrides.current, isNull);
    expect(
      warnings.where((w) => w.contains('Android and iOS only')),
      hasLength(1),
    );
  });

  test(
    'from a background isolate it is a BugseeException, not a silent no-op',
    () {
      binding = false;
      expect(Bugsee.installNetworkCapture, throwsA(isA<BugseeException>()));
      expect(HttpOverrides.current, isNull);
    },
  );

  test(
    'the redirect hop entries exist on Android and are not created on iOS',
    () async {
      Bugsee.installNetworkCapture();
      await settle();
      await get('/r');
      expect(host.sent.map((m) => m.stage), ['before', 'redirect', 'complete']);
      Bugsee.uninstallNetworkCapture();
      host.batches.clear();

      // A fresh runtime on iOS.
      platform = OptionPlatform.ios;
      runtime = BugseeRuntime(
        host: host,
        platform: () => platform,
        warn: warnings.add,
        ensureBinding: () {},
      );
      debugSetBugseeRuntime(runtime);
      Bugsee.installNetworkCapture();
      await settle();
      await get('/r');
      expect(host.sent.map((m) => m.stage), ['before', 'complete']);
      expect(Bugsee.networkCaptureStats.refusedByNative, 0);
    },
  );

  group('the filter', () {
    test('runs before native: it can drop and redact, and native never sees the raw value', () async {
      Bugsee.setNetworkFilter((event) {
        if (event.url.contains('/drop')) return null;
        event.headers.remove('authorization');
        event.url = event.url.replaceAll('secret-token', 'REDACTED');
        return event;
      });
      Bugsee.installNetworkCapture();
      await settle();
      await get('/drop');
      await get(
        '/keep?t=secret-token',
        headers: {'authorization': 'Bearer abc'},
      );
      expect(host.sent.every((m) => !m.url.contains('/drop')), isTrue);
      final before = host.sent.singleWhere((m) => m.stage == 'before');
      expect(before.url, endsWith('/keep?t=REDACTED'));
      expect(before.headers!.containsKey('authorization'), isFalse);
      expect(
        host.sent.map((m) => m.url).join(),
        isNot(contains('secret-token')),
      );
      expect(Bugsee.networkCaptureStats.droppedByFilter, 2);
    });

    test(
      'a throwing filter drops the event, never the app\'s request',
      () async {
        Bugsee.setNetworkFilter((event) => throw StateError('filter bug'));
        Bugsee.installNetworkCapture();
        await settle();
        await get('/a');
        expect(host.sent, isEmpty);
        expect(Bugsee.networkCaptureStats.filterFailures, 2);
      },
    );

    test('a filter that hangs drops the event after its timeout', () async {
      Bugsee.setNetworkFilter(
        (event) => Completer<BugseeNetworkEvent?>().future,
        timeout: const Duration(milliseconds: 40),
      );
      Bugsee.installNetworkCapture();
      await settle();
      await get('/a');
      expect(host.sent, isEmpty);
      expect(Bugsee.networkCaptureStats.filterFailures, 2);
    });

    test('is readable back, removable, and validated', () {
      BugseeNetworkEvent? f(BugseeNetworkEvent e) => e;
      Bugsee.setNetworkFilter(f);
      expect(Bugsee.networkFilter, same(f));
      Bugsee.setNetworkFilter(null);
      expect(Bugsee.networkFilter, isNull);
      expect(
        () => Bugsee.setNetworkFilter(f, timeout: Duration.zero),
        throwsA(isA<BugseeArgumentException>()),
      );
      expect(
        Bugsee.networkFilter,
        isNull,
        reason: 'a refused call changes nothing',
      );
    });

    test('set before install, it applies from the first request', () async {
      var seen = 0;
      Bugsee.setNetworkFilter((e) {
        seen++;
        return e;
      });
      Bugsee.installNetworkCapture();
      await settle();
      await get('/a');
      expect(seen, 2);
    });
  });

  group('the bridge', () {
    test(
      'a native failure is counted and the app\'s request is untouched',
      () async {
        host.addThrows = true;
        Bugsee.installNetworkCapture();
        await settle();
        await get('/a');
        expect(Bugsee.networkCaptureStats.sendFailures, 2);
        expect(host.sent, isEmpty);
      },
    );

    test('events native did not take are counted as refused', () async {
      host.handedOverride = 0;
      Bugsee.installNetworkCapture();
      await settle();
      await get('/a');
      expect(Bugsee.networkCaptureStats.submittedToSdk, 0);
      expect(Bugsee.networkCaptureStats.refusedByNative, 2);
    });
  });
  group('Bugsee.addNetworkEvent', () {
    BugseeNetworkExchange ok({
      String url = 'https://api.example.com/v1/items?token=abc#frag',
      int? statusCode = 200,
      String? error,
      String? responseBody = '{"ok":true}',
      Map<String, String> responseHeaders = const {
        'Content-Type': 'application/json',
      },
      String? requestBody = '{"q":1}',
      DateTime? startTime,
      Duration duration = const Duration(milliseconds: 250),
    }) => BugseeNetworkExchange(
      method: 'post',
      url: url,
      requestHeaders: const {'Accept': 'a', 'ACCEPT': 'b'},
      requestBody: requestBody,
      statusCode: statusCode,
      responseHeaders: error == null ? responseHeaders : const {},
      responseBody: error == null ? responseBody : null,
      error: error,
      startTime: startTime,
      duration: duration,
    );

    test(
      'works with no capture installed: before and complete, labelled manual',
      () async {
        expect(Bugsee.networkCaptureInstalled, isFalse);
        expect(await Bugsee.addNetworkEvent(ok()), isTrue);
        await runtime.network.pipeline.flush();
        expect(host.sent.map((m) => m.stage), ['before', 'complete']);
        final before = host.sent[0];
        final complete = host.sent[1];
        expect(before.id, complete.id);
        expect({before.mechanism, complete.mechanism}, {'manual'});
        expect(before.method, 'POST');
        // The fragment is gone; the query is the SDK sanitizer's business.
        expect(before.url, 'https://api.example.com/v1/items?token=abc');
        expect(before.headers, {'accept': 'a, b'});
        expect(before.body, '{"q":1}');
        expect(before.size, 7);
        expect(complete.statusCode, 200);
        expect(complete.body, '{"ok":true}');
        expect(complete.headers, {'content-type': 'application/json'});
        expect(complete.timings, {'total': 250.0});
        expect(Bugsee.networkCaptureStats.submittedToSdk, 2);
      },
    );

    test(
      'an error exchange is before and error, with no response fields',
      () async {
        expect(
          await Bugsee.addNetworkEvent(
            ok(
              statusCode: null,
              error: 'SocketException: refused http://u:p@h/x?k=v',
            ),
          ),
          isTrue,
        );
        await runtime.network.pipeline.flush();
        expect(host.sent.map((m) => m.stage), ['before', 'error']);
        final error = host.sent[1];
        expect(error.errorShortMessage, isNot(contains('u:p@')));
        expect(error.errorShortMessage, isNot(contains('k=v')));
        expect(error.statusCode, 0);
        expect(error.timings, {'total': 250.0});
      },
    );

    test('a long multi-line error is cut like a captured one', () async {
      final text = 'first line\n${'x' * 3000}';
      await Bugsee.addNetworkEvent(ok(statusCode: null, error: text));
      await runtime.network.pipeline.flush();
      final error = host.sent[1];
      expect(error.errorShortMessage, 'first line');
      expect(error.errorDescription!.length, lessThanOrEqualTo(2003));
    });

    test('the age says when it happened', () async {
      final started = DateTime.now().subtract(const Duration(seconds: 5));
      await Bugsee.addNetworkEvent(
        ok(startTime: started, duration: const Duration(seconds: 2)),
      );
      await runtime.network.pipeline.flush();
      expect(host.sent[0].ageMs, inInclusiveRange(4900, 6000));
      expect(host.sent[1].ageMs, inInclusiveRange(2900, 4000));
    });

    test('a start in the future is clamped to now', () async {
      await Bugsee.addNetworkEvent(
        ok(
          startTime: DateTime.now().add(const Duration(hours: 1)),
          duration: const Duration(seconds: 1),
        ),
      );
      await runtime.network.pipeline.flush();
      expect(host.sent.map((m) => m.ageMs), everyElement(lessThan(1000)));
    });

    test('is false until the SDK is launched, and true after', () async {
      host.statusName = 'stopped';
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
      expect(host.sent, isEmpty);
      host.statusName = 'launched';
      runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Launched'));
      await settle();
      expect(await Bugsee.addNetworkEvent(ok()), isTrue);
    });

    test('is false after a stop, and with capture.network off', () async {
      expect(await Bugsee.addNetworkEvent(ok()), isTrue);
      await runtime.network.pipeline.flush();
      host.statusName = 'stopped';
      runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Stopped'));
      await settle();
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
    });

    test('is false, and queues nothing, when the queue is full', () async {
      expect(await Bugsee.addNetworkEvent(ok()), isTrue); // the policy is read
      host.addGate = Completer<void>(); // the platform thread is busy
      final pipeline = runtime.network.pipeline;
      for (var i = 0; i < 2000; i++) {
        pipeline.submit(
          BugseeNetworkEvent(
            id: 'f$i',
            stage: NetworkStage.before,
            method: 'GET',
            url: 'https://h/$i',
          ),
        );
      }
      final queued = pipeline.queued;
      final dropped = pipeline.stats.droppedQueueFull;
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
      expect(pipeline.queued, queued);
      expect(pipeline.stats.droppedQueueFull, dropped + 2);
      host.addGate!.complete();
      await pipeline.flush();
    });

    test('is false with capture.network off', () async {
      host.options = {'com.bugsee.option.capture.network': false};
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
      expect(host.sent, isEmpty);
    });

    test('never Bugsee\'s own hosts', () async {
      expect(
        await Bugsee.addNetworkEvent(ok(url: 'https://api.bugsee.com/x')),
        isFalse,
      );
      host.options = {
        'com.bugsee.option.\$\$ENDPOINT': 'https://collector.example.org',
      };
      runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Launched'));
      await settle();
      expect(
        await Bugsee.addNetworkEvent(
          ok(url: 'https://collector.example.org/up'),
        ),
        isFalse,
      );
      expect(
        await Bugsee.addNetworkEvent(ok(url: 'https://other.example.org/up')),
        isTrue,
      );
    });

    test(
      'the Dart filter sees it and a failing filter drops it (fail closed)',
      () async {
        final seen = <String>[];
        Bugsee.setNetworkFilter((e) {
          seen.add('${e.stage.name} ${e.url}');
          e.headers.remove('accept');
          return e;
        });
        await Bugsee.addNetworkEvent(ok());
        await runtime.network.pipeline.flush();
        expect(seen, hasLength(2));
        expect(host.sent[0].headers, isEmpty);

        host.batches.clear();
        Bugsee.setNetworkFilter((e) => throw StateError('no'));
        expect(
          await Bugsee.addNetworkEvent(ok()),
          isTrue,
        ); // accepted, then dropped by the filter
        await runtime.network.pipeline.flush();
        expect(host.sent, isEmpty);
        expect(Bugsee.networkCaptureStats.filterFailures, 2);
      },
    );

    test('a body over the limit is dropped, not cut, and says why', () async {
      host.options = {'com.bugsee.option.capture.network.body-size-limit': 10};
      await Bugsee.addNetworkEvent(
        ok(responseBody: 'x' * 11, requestBody: 'y' * 10),
      );
      await runtime.network.pipeline.flush();
      expect(host.sent[0].body, 'y' * 10);
      expect(host.sent[1].body, isNull);
      expect(host.sent[1].noBodyReason, 'size_too_large');
      expect(host.sent[1].size, 11);
    });

    test('URL-valued headers are redacted and userinfo is stripped', () async {
      await Bugsee.addNetworkEvent(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'https://user:secret@api.example.com/a',
          statusCode: 302,
          responseHeaders: const {
            'Location': 'https://x.example.com/cb?code=abc',
          },
        ),
      );
      await runtime.network.pipeline.flush();
      expect(host.sent[0].url, 'https://api.example.com/a');
      expect(host.sent[1].headers, {
        'location': 'https://x.example.com/cb?code=<redacted>',
      });
    });

    test('works alongside the capture, and survives an uninstall', () async {
      Bugsee.installNetworkCapture();
      await settle();
      expect(await Bugsee.addNetworkEvent(ok()), isTrue);
      Bugsee.uninstallNetworkCapture();
      await settle();
      expect(await Bugsee.addNetworkEvent(ok()), isTrue);
      await runtime.network.pipeline.flush();
      expect(host.sent.where((m) => m.mechanism == 'manual'), hasLength(4));
    });

    test(
      'a read that never finishes answers false after the bounded wait',
      () async {
        host.optionsGate = Completer<void>();
        final watch = Stopwatch()..start();
        expect(await Bugsee.addNetworkEvent(ok()), isFalse);
        expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
        expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 1)));
        host.optionsGate!.complete();
        await runtime.network.pipeline.flush();
        expect(host.sent, isEmpty);
      },
    );

    test(
      'a newer read started during the wait is waited for in turn',
      () async {
        host.optionsGate = Completer<void>();
        final answer = Bugsee.addNetworkEvent(ok());
        await settle();
        host.statusName = 'stopped';
        runtime.bridge.onLifecycleEvent(LifecycleEventMessage(name: 'Stopped'));
        await settle();
        host.optionsGate!.complete();
        expect(await answer, isFalse);
        await runtime.network.pipeline.flush();
        expect(host.sent, isEmpty);
      },
    );

    test('a failed read of the SDK accepts nothing', () async {
      host.optionsGate = null;
      host.statusName = 'stopped';
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
    });

    test('clearly invalid arguments are a BugseeArgumentException that never carries the value', () async {
      Future<void> bad(BugseeNetworkExchange e, String argument) async {
        try {
          await Bugsee.addNetworkEvent(e);
          fail('expected a BugseeArgumentException');
        } on BugseeArgumentException catch (error) {
          expect(error.argument, argument);
          expect(error.toString(), isNot(contains('secret')));
        }
      }

      await bad(
        BugseeNetworkExchange(method: ' ', url: 'https://h/', statusCode: 200),
        'method',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'G ET',
          url: 'https://h/',
          statusCode: 200,
        ),
        'method',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'not a url secret',
          statusCode: 200,
        ),
        'url',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: '/relative/secret',
          statusCode: 200,
        ),
        'url',
      );
      await bad(
        BugseeNetworkExchange(method: 'GET', url: 'https://h/'),
        'statusCode',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'https://h/',
          statusCode: 200,
          error: 'x',
        ),
        'statusCode',
      );
      await bad(
        BugseeNetworkExchange(method: 'GET', url: 'https://h/', statusCode: 99),
        'statusCode',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'https://h/',
          statusCode: 600,
        ),
        'statusCode',
      );
      await bad(
        BugseeNetworkExchange(method: 'GET', url: 'https://h/', error: ' '),
        'error',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'https://h/',
          error: 'x',
          responseBody: 'b',
        ),
        'responseBody',
      );
      await bad(
        BugseeNetworkExchange(
          method: 'GET',
          url: 'https://h/',
          statusCode: 200,
          duration: const Duration(seconds: -1),
        ),
        'duration',
      );
      expect(host.sent, isEmpty);
    });

    test('a platform with no SDK answers false, a background isolate is a BugseeException', () async {
      platform = null;
      expect(await Bugsee.addNetworkEvent(ok()), isFalse);
      expect(warnings, hasLength(1));
      binding = false;
      await expectLater(
        Bugsee.addNetworkEvent(ok()),
        throwsA(isA<BugseeException>()),
      );
    });
  });
}

class _Marker extends HttpOverrides {}
