// Drift guards for the breadcrumb filter (Bugsee.setBreadcrumbFilter): TEXT repeated across Dart,
// Android and iOS, and two rules cheap to see in source. The behaviour itself is tested by
// test/breadcrumb_filter_test.dart, BreadcrumbFilterPipelineTest (JUnit) and
// BGSFlutterBreadcrumbFilterTests (XCTest).
import 'dart:io';

import 'package:bugsee_flutter/src/facade/breadcrumb.dart';
import 'package:flutter_test/flutter_test.dart';

/// Source with comments removed, so a call that is only commented out does not satisfy a guard.
String code(String path) =>
    File(path)
        .readAsStringSync()
        .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
        .replaceAll(RegExp(r'//[^\n]*'), '');

const java = 'android/src/main/java/com/bugsee/flutter';
const objc = 'ios/bugsee_flutter/Sources/bugsee_flutter_wrapper';
const swift = 'ios/bugsee_flutter/Sources/bugsee_flutter';

int constant(String source, RegExp pattern) =>
    int.parse(pattern.firstMatch(source)!.group(1)!.replaceAll('_', ''));

void main() {
  final pipelineJava = code('$java/BreadcrumbFilterPipeline.java');
  final filterObjc = code('$objc/BGSFlutterBreadcrumbFilter.m');

  final javaDeadline = constant(
    pipelineJava,
    RegExp(r'DEADLINE_MS\s*=\s*([\d_]+)L'),
  );
  final objcDeadline = constant(
    filterObjc,
    RegExp(r'BGSFlutterBreadcrumbFilterDeadlineMs\s*=\s*(\d+)'),
  );

  group('the deadline', () {
    test('native repeats one value on both platforms', () {
      expect(javaDeadline, objcDeadline);
    });

    test('Dart answers before native gives up, inside the iOS SDK 10 s', () {
      // iOS: "Call the decision block within 10 seconds": past that the SDK drops the crumb and
      // ignores a later answer (Bugsee.h, +setBreadcrumbFilter:). Android has no timeout at all and
      // never recycles the pooled entry of an unanswered crumb, so native always answers itself.
      expect(
        breadcrumbFilterDartDeadline.inMilliseconds,
        lessThan(javaDeadline),
      );
      expect(javaDeadline, lessThan(10000));
    });
  });

  group('the limits', () {
    test('the queue and the data depth are the same on both platforms', () {
      expect(
        constant(pipelineJava, RegExp(r'MAX_PENDING\s*=\s*(\d+)')),
        constant(
          filterObjc,
          RegExp(r'BGSFlutterBreadcrumbFilterMaxPending\s*=\s*(\d+)'),
        ),
      );
      expect(
        constant(pipelineJava, RegExp(r'MAX_DEPTH\s*=\s*(\d+)')),
        constant(
          filterObjc,
          RegExp(r'BGSFlutterBreadcrumbFilterMaxDepth\s*=\s*(\d+)'),
        ),
      );
    });
  });

  group('the SDK slot is touched in one place only', () {
    test('Android installs through the pipeline', () {
      final offenders = [
        for (final f in Directory(java).listSync().whereType<File>())
          if (f.path.endsWith('.java') &&
              !f.path.endsWith('Messages.java') &&
              !f.path.endsWith('BreadcrumbFilterPipeline.java') &&
              code(f.path)
                  .contains(RegExp(r'Bugsee(\.|::)setBreadcrumbFilter\b')))
            f.path,
      ];
      expect(offenders, isEmpty);
      expect(pipelineJava, contains('Bugsee::setBreadcrumbFilter'));
    });

    test('iOS installs through the filter and never takes the delegate', () {
      final offenders = [
        for (final f in Directory(objc).listSync().whereType<File>())
          if (f.path.endsWith('.m') &&
              !f.path.endsWith('BGSFlutterBreadcrumbFilter.m') &&
              code(f.path).contains('[Bugsee setBreadcrumbFilter:'))
            f.path,
      ];
      expect(offenders, isEmpty);
      expect(filterObjc, contains('[Bugsee setBreadcrumbFilter:'));
      for (final path in [
        '$swift/BugseeFlutterPlugin.swift',
        '$objc/BGSFlutterBreadcrumbFilter.m',
        '$objc/BGSFlutterWrapper.m',
      ]) {
        expect(
          code(path),
          isNot(contains('setBugseeDelegate')),
          reason: '$path takes the app\'s delegate',
        );
        expect(code(path), isNot(contains('bugseeFilterBreadcrumb')));
      }
    });

    test(
      'the filter never answers with the original crumb after a failure',
      () {
        // Every drop path answers null / nil; the only place the SDK's crumb goes back is after the
        // answer was written onto it and read back.
        expect(
          RegExp(r'callback\.run\(item\.crumb\)').allMatches(pipelineJava),
          hasLength(1),
        );
        expect(
          RegExp(r'item\.decision, stuck \? item\.crumb : nil')
              .allMatches(filterObjc),
          hasLength(1),
        );
      },
    );
  });
}
