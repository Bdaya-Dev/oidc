import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/platform_semantics.dart';

void main() {
  final lines = <String>[];
  final failures = <String>[];
  late TestExceptionReporter report;

  // Keeps a test's failure here, so a later test can look at it.
  setUpAll(() {
    report = reportTestException;
    reportTestException = (details, _) => failures.add('${details.exception}');
  });
  tearDownAll(() => reportTestException = report);

  group('guarded', () {
    guardPlatformSemantics(
      log: lines.add,
      poll: const Duration(milliseconds: 10),
    );

    testWidgets('the platform turns semantics on during a test', (tester) async {
      tester.platformDispatcher.semanticsEnabledTestValue = true;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    });

    testWidgets('a handle the code under test leaks', (tester) async {
      tester.ensureSemantics();
    });
  });

  test('the platform did not fail the test, and was logged once', () {
    expect(lines, hasLength(1));
    const marker = 'OIDC_E2E_EVENT ';
    expect(lines.single, startsWith(marker));
    final event =
        jsonDecode(lines.single.substring(marker.length))
            as Map<String, dynamic>;
    expect(event['schema'], 'oidc.e2e_event/1');
    expect(event['type'], 'platform_semantics_enabled');
    expect(event['platform'], defaultTargetPlatform.name);
    expect(event['test'], contains('turns semantics on during a test'));
    expect(event['ms_since_test_start'], isA<int>());
  });

  test('a leaked handle still fails its test', () {
    expect(failures, hasLength(1));
    expect(failures.single, contains('A SemanticsHandle was active'));
  });

  test('every Patrol test file uses the guard', () {
    final files = Directory('patrol_test')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('_test.dart'));
    expect(files, isNotEmpty);
    for (final file in files) {
      expect(
        file.readAsStringSync(),
        contains(RegExp(r'^  guardPlatformSemantics\(\);$', multiLine: true)),
        reason: file.path,
      );
    }
  });
}
