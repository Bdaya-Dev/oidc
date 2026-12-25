@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/xcresult_tally.dart';

/// `xcresulttool get test-results summary` JSON, shaped like Xcode 16+ prints
/// it (only the fields the tally reads, plus the required arrays).
Map<String, dynamic> _summary({
  required int total,
  required int passed,
  String result = 'Passed',
  int failed = 0,
  int skipped = 0,
  int expected = 0,
  List<Map<String, dynamic>> failures = const [],
}) => {
  'title': 'RunnerUITests',
  'environmentDescription': 'Runner · iPhone 17 Pro',
  'topInsights': <Object>[],
  'result': result,
  'totalTestCount': total,
  'passedTests': passed,
  'failedTests': failed,
  'skippedTests': skipped,
  'expectedFailures': expected,
  'statistics': <Object>[],
  'devicesAndConfigurations': <Object>[],
  'testFailures': failures,
};

Map<String, dynamic> _case(String method, String? result) => {
  'nodeType': 'Test Case',
  'nodeIdentifier': 'RunnerUITests/$method',
  'name': method,
  if (result != null) 'result': result,
  'children': [
    {
      'nodeType': 'Device',
      'name': 'iPhone 17 Pro',
      if (result != null) 'result': result,
    },
  ],
};

/// `xcresulttool get test-results tests` JSON: plan > bundle > suite > cases.
Map<String, dynamic> _tests(List<Map<String, dynamic>> cases) => {
  'devices': <Object>[],
  'testPlanConfigurations': <Object>[],
  'testNodes': [
    {
      'nodeType': 'Test Plan',
      'name': 'Runner',
      'children': [
        {
          'nodeType': 'UI test bundle',
          'name': 'RunnerUITests',
          'children': [
            {
              'nodeType': 'Test Suite',
              'name': 'RunnerUITests',
              'children': cases,
            },
          ],
        },
      ],
    },
  ],
};

/// The 16 tests of run 51688884935's ios (light) leg, all passed per
/// xcodebuild ("Executed 16 tests, with 0 failures"), while patrol's summary
/// said "Total: 14, Successful: 13".
final _light = [
  for (var i = 0; i < 13; i++) _case('app_test OIDC Conformance $i', 'Passed'),
  _case('app_test OIDC Conformance: Back-Channel Logout', 'Passed'),
  _case('offline_mode_test a', 'Passed'),
  _case('offline_mode_test b', 'Passed'),
];

void main() {
  group('reconcileXcresult', () {
    test('passes the run patrol miscounted from the device log', () {
      final result = reconcileXcresult(
        _summary(total: 16, passed: 16),
        _tests(_light),
        minimumTests: 4,
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.cases, hasLength(16));
      expect(
        result.cases.map((c) => c.name),
        contains(
          'RunnerUITests/app_test OIDC Conformance: Back-Channel Logout',
        ),
      );
    });

    test('counts an expected failure as passing and a skip as not', () {
      final result = reconcileXcresult(
        _summary(total: 3, passed: 1, skipped: 1, expected: 1),
        _tests([
          _case('a', 'Passed'),
          _case('b', 'Skipped'),
          _case('c', 'Expected Failure'),
        ]),
        minimumTests: 2,
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));

      final tooFew = reconcileXcresult(
        _summary(total: 3, passed: 1, skipped: 1, expected: 1),
        _tests([
          _case('a', 'Passed'),
          _case('b', 'Skipped'),
          _case('c', 'Expected Failure'),
        ]),
        minimumTests: 3,
      );
      expect(tooFew.errors.join('\n'), contains('2 passing test(s)'));
    });

    test('fails and names a failed test', () {
      final result = reconcileXcresult(
        _summary(
          result: 'Failed',
          total: 2,
          passed: 1,
          failed: 1,
          failures: [
            {
              'testName': 'app_test OIDC Conformance: Hybrid RP',
              'targetName': 'RunnerUITests',
              'failureText': 'Expected: empty\n  Actual: [...]',
              'testIdentifier': 7,
            },
          ],
        ),
        _tests([
          _case('a', 'Passed'),
          _case('app_test OIDC Conformance: Hybrid RP', 'Failed'),
        ]),
        minimumTests: 1,
      );
      final joined = result.errors.join('\n');
      expect(joined, contains('result is Failed'));
      expect(
        joined,
        contains('app_test OIDC Conformance: Hybrid RP: Expected: empty'),
      );
      expect(joined, isNot(contains('Actual')));
    });

    test('fails a failed case even when the summary says otherwise', () {
      final result = reconcileXcresult(
        _summary(total: 2, passed: 2),
        _tests([_case('a', 'Passed'), _case('b', 'Failed')]),
        minimumTests: 1,
      );
      expect(result.errors.join('\n'), contains('RunnerUITests/b'));
    });

    test('fails a case with no result', () {
      final result = reconcileXcresult(
        _summary(total: 2, passed: 1),
        _tests([_case('a', 'Passed'), _case('killed', null)]),
        minimumTests: 1,
      );
      final joined = result.errors.join('\n');
      expect(joined, contains('RunnerUITests/killed (no result)'));
      expect(joined, contains('does not add up'));
    });

    test('fails when the tree and the summary disagree', () {
      final result = reconcileXcresult(
        _summary(total: 3, passed: 3),
        _tests([_case('a', 'Passed'), _case('b', 'Passed')]),
        minimumTests: 1,
      );
      expect(
        result.errors.join('\n'),
        contains('2 test case(s), but the summary counts 3'),
      );
    });

    test('fails an empty bundle and a malformed summary', () {
      final empty = reconcileXcresult(
        _summary(total: 0, passed: 0),
        _tests([]),
        minimumTests: 1,
      );
      expect(empty.errors.join('\n'), contains('0 passing test(s)'));

      final malformed = reconcileXcresult(
        {'result': 'Passed', 'totalTestCount': '16'},
        {'nodes': <Object>[]},
        minimumTests: 1,
      );
      final joined = malformed.errors.join('\n');
      expect(joined, contains('no integer "totalTestCount"'));
      expect(joined, contains('no integer "passedTests"'));
      expect(joined, contains('no "testNodes" list'));

      final notAnObject = reconcileXcresult(
        <Object>[],
        _tests(_light),
        minimumTests: 1,
      );
      expect(notAnObject.errors.join('\n'), contains('not a JSON object'));
    });
  });

  group('findBundles', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xcresult_tally_test');
    });
    tearDown(() async {
      await tmp.delete(recursive: true);
    });

    test('returns only .xcresult directories newer than the marker', () async {
      Directory('${tmp.path}/old.xcresult').createSync();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      final marker = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      Directory('${tmp.path}/ios_results_2.xcresult').createSync();
      File('${tmp.path}/file.xcresult').writeAsStringSync('');
      Directory('${tmp.path}/other').createSync();

      final found = findBundles(tmp, marker);
      expect(found.map((d) => d.path.split(RegExp(r'[/\\]')).last), [
        'ios_results_2.xcresult',
      ]);
      expect(findBundles(Directory('${tmp.path}/missing'), marker), isEmpty);
    });
  });
}
