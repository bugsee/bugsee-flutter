// The Dart end of the breadcrumb filter, over the REAL generated channels: a fake native end answers
// on the pigeon channels with the real codec and asks the way native does. The filter FAILS CLOSED:
// everything but a valid crumb from the filter is an answer of null (drop), never the original.
import 'dart:async';

import 'package:bugsee_flutter/src/bridge/bridge.dart';
import 'package:bugsee_flutter/src/bridge/messages.g.dart';
import 'package:bugsee_flutter/src/facade/breadcrumb.dart';
import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, debugPrint;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';

const _host = 'dev.flutter.pigeon.bugsee_flutter.BugseeBridgeHostApi';
const _dart = 'dev.flutter.pigeon.bugsee_flutter.BugseeBridgeFlutterApi';
final _codec = BugseeBridgeHostApi.pigeonChannelCodec;

class FakeNative {
  FakeNative(this.messenger) {
    for (final method in _methods) {
      messenger.setMockMessageHandler('$_host.$method', (data) async {
        final args = data == null
            ? const <Object?>[]
            : _codec.decodeMessage(data)! as List<Object?>;
        calls.add(method);
        if (method == 'setBreadcrumbFilterEnabled') {
          if (refuse) {
            return _codec.encodeMessage(<Object?>['sdk-error', 'no', null]);
          }
          enabled = args[0]! as bool;
          return _codec.encodeMessage(<Object?>[null]);
        }
        answers.add((
          args[0]! as String,
          args[1] as BreadcrumbFilterAnswerMessage?,
        ));
        return _codec.encodeMessage(<Object?>[true]);
      });
    }
  }

  static const _methods = [
    'setBreadcrumbFilterEnabled',
    'answerBreadcrumbFilter',
  ];

  final TestDefaultBinaryMessenger messenger;
  final List<String> calls = [];
  final List<(String, BreadcrumbFilterAnswerMessage?)> answers = [];
  bool enabled = false;
  bool refuse = false;

  Future<void> ask({
    String id = 'r1',
    String category = 'http',
    String level = 'info',
    String? message = 'GET https://x.test/?token=abc',
    String type = 'default',
    Map<String, Object?>? data,
  }) => messenger.handlePlatformMessage(
    '$_dart.onBreadcrumbFilterRequest',
    _codec.encodeMessage(<Object?>[
      BreadcrumbFilterRequestMessage(
        requestId: id,
        category: category,
        level: level,
        message: message,
        type: type,
        data: data,
      ),
    ]),
    (_) {},
  );

  void dispose() {
    for (final method in _methods) {
      messenger.setMockMessageHandler('$_host.$method', null);
    }
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late FakeNative native;
  late BugseeBridge bridge;
  final reported = <FlutterErrorDetails>[];
  void Function(FlutterErrorDetails)? previous;
  setUp(() {
    native = FakeNative(messenger);
    bridge = BugseeBridge(
      breadcrumbFilterDeadline: const Duration(milliseconds: 50),
    );
    previous = FlutterError.onError;
    FlutterError.onError = reported.add;
  });
  tearDown(() {
    FlutterError.onError = previous;
    reported.clear();
    native.dispose();
    BugseeBridgeFlutterApi.setUp(null);
  });

  group('registration', () {
    test('tells native whether a Dart filter exists', () async {
      await bridge.setBreadcrumbFilter((c) => c);
      expect(native.enabled, isTrue);
      await bridge.setBreadcrumbFilter(null);
      expect(native.enabled, isFalse);
    });

    test('a refusal leaves the previous filter in place', () async {
      await bridge.setBreadcrumbFilter((c) => null);
      native.refuse = true;
      await expectLater(
        bridge.setBreadcrumbFilter((c) => c),
        throwsA(isA<PlatformException>()),
      );
      await expectLater(
        bridge.setBreadcrumbFilter(null),
        throwsA(isA<PlatformException>()),
      );
      native.refuse = false;
      await native.ask();
      await settle();
      // Still the first filter (drop-all): not the refused one, not cleared.
      expect(native.answers.single.$2, isNull);
      expect(reported, isEmpty);
    });
  });

  group('answers', () {
    test('an unchanged crumb is answered as it came', () async {
      await bridge.setBreadcrumbFilter((c) => c);
      await native.ask(
        data: {
          'a': 1,
          'b': [true, null],
        },
      );
      await settle();
      final (id, crumb) = native.answers.single;
      expect(id, 'r1');
      expect(crumb!.category, 'http');
      expect(crumb.level, 'info');
      expect(crumb.message, 'GET https://x.test/?token=abc');
      expect(crumb.type, 'default');
      expect(crumb.data, {
        'a': 1,
        'b': [true, null],
      });
    });

    test(
      'a crumb without a message reaches the filter and stays without',
      () async {
        BugseeBreadcrumb? seen;
        await bridge.setBreadcrumbFilter((c) {
          seen = c;
          return BugseeBreadcrumb(
            category: c.category,
            type: c.type,
            data: {'url': 'https://x.test/'},
          );
        });
        await native.ask(
          message: null,
          data: {'url': 'https://x.test/?token=abc'},
        );
        await settle();
        expect(seen!.message, isNull);
        final crumb = native.answers.single.$2!;
        expect(crumb.message, isNull);
        expect(crumb.data, {'url': 'https://x.test/'});
      },
    );

    test('the filter sees the crumb and an async edit is answered', () async {
      BugseeBreadcrumb? seen;
      await bridge.setBreadcrumbFilter((c) async {
        seen = c;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return BugseeBreadcrumb(
          category: c.category,
          message: c.message!.split('?').first,
          level: BreadcrumbLevel.warning,
          type: c.type,
        );
      });
      await native.ask(level: 'fatal');
      await settle();
      expect(seen!.level, BreadcrumbLevel.fatal);
      expect(seen!.message, 'GET https://x.test/?token=abc');
      final crumb = native.answers.single.$2!;
      expect(crumb.message, 'GET https://x.test/');
      expect(crumb.level, 'warning');
      expect(crumb.data, isNull);
    });

    test('null drops', () async {
      await bridge.setBreadcrumbFilter((c) => null);
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
      expect(reported, isEmpty);
    });

    test('a throw drops, never the original, and is not reported', () async {
      await bridge.setBreadcrumbFilter((c) => throw StateError('boom'));
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
      expect(reported, isEmpty);
    });

    test('a filter failing repeatedly warns only once, type only', () async {
      final lines = <String>[];
      final oldPrint = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => lines.add(m ?? '');
      addTearDown(() => debugPrint = oldPrint);
      await bridge.setBreadcrumbFilter((c) => throw StateError('secret-data'));
      for (var i = 0; i < 3; i++) {
        await native.ask();
        await settle();
      }
      expect(native.answers, hasLength(3));
      expect(reported, isEmpty);
      final warned = lines.where((l) => l.contains('breadcrumb filter failed'));
      expect(warned, hasLength(1));
      expect(warned.single, contains('StateError'));
      expect(warned.single, isNot(contains('secret-data')));
    });

    test('an async error drops', () async {
      await bridge.setBreadcrumbFilter((c) async => throw StateError('boom'));
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
    });

    test('a wrong return type drops', () async {
      // What a dynamically typed caller can do: the value is not a BugseeBreadcrumb.
      await bridge.setBreadcrumbFilter(
        (c) => ('nope' as Object?) as FutureOr<BugseeBreadcrumb?>,
      );
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
      expect(reported, isEmpty);
    });

    test('data the SDKs cannot carry drops', () async {
      await bridge.setBreadcrumbFilter(
        (c) => BugseeBreadcrumb(
          category: c.category,
          message: c.message,
          data: {'when': DateTime(2026)},
        ),
      );
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
    });

    test(
      'no answer within the deadline drops, and the late one is not sent',
      () async {
        final late = Completer<BugseeBreadcrumb?>();
        await bridge.setBreadcrumbFilter((c) => late.future);
        await native.ask();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(native.answers.single.$2, isNull);
        expect(reported, isEmpty);
        late.complete(const BugseeBreadcrumb(category: 'a', message: 'late'));
        await settle();
        expect(native.answers, hasLength(1));
      },
    );

    test('a level it does not know drops without asking the filter', () async {
      var asked = false;
      await bridge.setBreadcrumbFilter((c) {
        asked = true;
        return c;
      });
      await native.ask(level: 'loud');
      await settle();
      expect(asked, isFalse);
      expect(native.answers.single.$2, isNull);
    });

    test('a question with no filter in Dart is dropped', () async {
      BugseeBridgeFlutterApi.setUp(bridge);
      await native.ask();
      await settle();
      expect(native.answers.single.$2, isNull);
    });

    test('several questions at once are each answered once', () async {
      final gate = Completer<void>();
      await bridge.setBreadcrumbFilter((c) async {
        await gate.future;
        return c;
      });
      await native.ask(id: 'a', message: 'one');
      await native.ask(id: 'b', message: 'two');
      gate.complete();
      await settle();
      expect(
        {for (final (id, c) in native.answers) id: c!.message},
        {'a': 'one', 'b': 'two'},
      );
    });
  });
}
