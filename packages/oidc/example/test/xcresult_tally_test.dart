@TestOn('vm')
library;

import 'dart:convert';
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
  'result': ?result,
  'children': [
    {'nodeType': 'Device', 'name': 'iPhone 17 Pro', 'result': ?result},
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

/// The 16 test names of the ios (light) leg, as XCTest names them.
final _lightNames = [
  for (var i = 0; i < 11; i++) 'app_test OIDC Conformance $i',
  'app_test OIDC Conformance: Back-Channel Logout',
  'desktop_shared_port_test Desktop shared loopback port: not run on this shard',
  'offline_mode_test a',
  'offline_mode_test b',
  'offline_mode_test c',
];

List<Map<String, dynamic>> _light({Map<String, String> results = const {}}) => [
  for (final n in _lightNames) _case(n, results[n] ?? 'Passed'),
];

LegExpectations _expect(
  int tests, {
  Map<String, String> skips = const {},
  Map<String, String> expectedFailures = const {},
  List<String> required = const [],
}) => LegExpectations(
  tests: tests,
  allowedSkips: skips,
  allowedExpectedFailures: expectedFailures,
  requiredTests: required,
);

void main() {
  // The bundle of job 163196098472: XCTest's runner never connected.
  group('a runner that hung before any test', () {
    const hung = 'The test runner hung before establishing connection.';
    const caseName = 'RunnerUITests-Runner (67596) encountered an error';
    bool hangs({
      int total = 1,
      int passed = 0,
      int failed = 1,
      String name = caseName,
      List<String> texts = const [hung],
      int extraCases = 0,
    }) => reconcileXcresult(
      _summary(
        total: total,
        passed: passed,
        failed: failed,
        result: 'Failed',
        failures: [
          for (final text in texts) {'testName': name, 'failureText': text},
        ],
      ),
      _tests([
        {'nodeType': 'Test Case', 'name': name, 'result': 'Failed'},
        for (var i = 0; i < extraCases; i++) _case('t$i', 'Passed'),
      ]),
      expectations: _expect(9),
    ).runnerHungBeforeTests;

    test('is told apart, in the JSON too, and the run still fails', () {
      expect(hangs(), isTrue);
      final result = reconcileXcresult(
        _summary(
          total: 1,
          passed: 0,
          failed: 1,
          result: 'Failed',
          failures: [
            {'testName': caseName, 'failureText': hung},
          ],
        ),
        _tests([
          {'nodeType': 'Test Case', 'name': caseName, 'result': 'Failed'},
        ]),
        expectations: _expect(9),
      );
      expect(result.errors, isNotEmpty);
      expect(result.toJson()['runner_hung_before_tests'], isTrue);
    });

    test('not once any test ran, or for any other failure', () {
      expect(hangs(total: 2, passed: 1, extraCases: 1), isFalse);
      expect(hangs(total: 2), isFalse);
      expect(hangs(passed: 1), isFalse);
      expect(hangs(failed: 0), isFalse);
      expect(hangs(extraCases: 1), isFalse);
      expect(hangs(name: 'RunnerUITests/app_test a'), isFalse);
      expect(hangs(texts: const ['Crash: Runner at main']), isFalse);
      expect(hangs(texts: const [hung, 'Crash']), isFalse);
      expect(hangs(texts: const []), isFalse);
    });
  });

  group('reconcileXcresult', () {
    test('passes run 51688884935 light, which patrol miscounted', () {
      final result = reconcileXcresult(
        _summary(total: 16, passed: 16),
        _tests(_light()),
        expectations: _expect(16),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.toJson()['result'], 'passed');
      expect(result.toJson()['expected_tests'], 16);
    });

    test('fails 12 of 16 skipped, naming each skip', () {
      final skipped = {for (final n in _lightNames.take(12)) n: 'Skipped'};
      final result = reconcileXcresult(
        _summary(total: 16, passed: 4, skipped: 12),
        _tests(_light(results: skipped)),
        expectations: _expect(16),
      );
      final joined = result.errors.join('\n');
      expect(joined, contains('12 test(s) skipped without an entry'));
      expect(joined, contains('RunnerUITests/app_test OIDC Conformance 0'));
      expect(result.toJson()['result'], 'failed');
    });

    test('passes an allowlisted skip and reports a stale entry', () {
      const skippedName = 'RunnerUITests/offline_mode_test a';
      const staleName = 'RunnerUITests/offline_mode_test b';
      final result = reconcileXcresult(
        _summary(total: 16, passed: 15, skipped: 1),
        _tests(_light(results: {'offline_mode_test a': 'Skipped'})),
        expectations: _expect(
          16,
          skips: {skippedName: 'needs a network', staleName: 'flaky once'},
        ),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.staleAllowedSkips, [staleName]);
      expect(result.toJson()['stale_allowed_skip'], [staleName]);
      expect(result.toJson()['allowed_skips'], 2);
    });

    test('fails an expected failure unless it is allowlisted', () {
      final results = {'offline_mode_test c': 'Expected Failure'};
      final summary = _summary(total: 16, passed: 15, expected: 1);

      final unlisted = reconcileXcresult(
        summary,
        _tests(_light(results: results)),
        expectations: _expect(16),
      );
      expect(
        unlisted.errors.join('\n'),
        contains(
          'expected failure without an entry in allowed_expected_failures:\n'
          '  RunnerUITests/offline_mode_test c',
        ),
      );

      final listed = reconcileXcresult(
        summary,
        _tests(_light(results: results)),
        expectations: _expect(
          16,
          expectedFailures: {
            'RunnerUITests/offline_mode_test c': 'known XCTest quirk',
          },
        ),
      );
      expect(listed.errors, isEmpty, reason: listed.errors.join('\n'));
    });

    test(
      'fails a required test that is missing or did not pass, naming it',
      () {
        // The count alone can't tell a lost test from a stand-in: a placeholder
        // that registers when a dart-define is lost keeps the total the same.
        const kept = 'RunnerUITests/offline_mode_test a';
        const skipped = 'RunnerUITests/offline_mode_test b';
        const lost = 'RunnerUITests/chain_503_test ephemeral: chain (#503)';
        final result = reconcileXcresult(
          _summary(total: 16, passed: 15, skipped: 1),
          _tests(_light(results: {'offline_mode_test b': 'Skipped'})),
          expectations: _expect(
            16,
            skips: {skipped: 'allowed to skip, but required to run'},
            required: [kept, skipped, lost],
          ),
        );
        final joined = result.errors.join('\n');
        expect(
          joined,
          contains(
            '2 required test(s) did not pass:\n'
            '  $skipped (Skipped)\n'
            '  $lost (not in the bundle)',
          ),
        );
        expect(joined, isNot(contains(kept)));
        expect(result.toJson()['required_tests'], 3);
        expect(result.toJson()['result'], 'failed');
      },
    );

    test('passes when every required test passed', () {
      final result = reconcileXcresult(
        _summary(total: 16, passed: 16),
        _tests(_light()),
        expectations: _expect(
          16,
          required: ['RunnerUITests/offline_mode_test c'],
        ),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
    });

    test('fails when a test never ran', () {
      final result = reconcileXcresult(
        _summary(total: 15, passed: 15),
        _tests(_light().sublist(1)),
        expectations: _expect(16),
      );
      expect(
        result.errors.join('\n'),
        contains('has 15 test case(s); this leg expects 16'),
      );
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
        expectations: _expect(2),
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
        expectations: _expect(2),
      );
      expect(result.errors.join('\n'), contains('RunnerUITests/b'));
    });

    test('fails a case with no result', () {
      final result = reconcileXcresult(
        _summary(total: 2, passed: 1),
        _tests([_case('a', 'Passed'), _case('killed', null)]),
        expectations: _expect(2),
      );
      final joined = result.errors.join('\n');
      expect(joined, contains('RunnerUITests/killed (no result)'));
      expect(joined, contains('does not add up'));
    });

    test('fails when the tree and the summary disagree', () {
      final result = reconcileXcresult(
        _summary(total: 3, passed: 3),
        _tests([_case('a', 'Passed'), _case('b', 'Passed')]),
        expectations: _expect(2),
      );
      expect(
        result.errors.join('\n'),
        contains('2 test case(s), but the summary counts 3'),
      );
    });

    test('fails a malformed summary and tree', () {
      final malformed = reconcileXcresult(
        {'result': 'Passed', 'totalTestCount': '16'},
        {'nodes': <Object>[]},
        expectations: _expect(1),
      );
      final joined = malformed.errors.join('\n');
      expect(joined, contains('no integer "totalTestCount"'));
      expect(joined, contains('no integer "passedTests"'));
      expect(joined, contains('no "testNodes" list'));

      final notAnObject = reconcileXcresult(
        <Object>[],
        _tests(_light()),
        expectations: _expect(16),
      );
      expect(notAnObject.errors.join('\n'), contains('not a JSON object'));
    });
  });

  group('LegExpectations', () {
    test('the checked-in file parses for every leg the workflow uses', () {
      final json = jsonDecode(
        File('tool/ios_expected_tests.json').readAsStringSync(),
      );
      const registration =
          'RunnerUITests/app_test+oidc_darwin+is+the+registered+OidcPlatform';
      const file = 'RunnerUITests/chain_503_test';
      // As the bundle names them: patrol_plus 6 writes + for each space.
      const endSession =
          '$file+ephemeral:+end-session+then+authorize+chain+completes+(#503)';
      const twoManagers =
          '$file+ephemeral:+two+managers,+concurrent+and+chained+flows+all+'
          'complete+(#503)';
      const roundTrip =
          '$file+ephemeral:+end-session,+sign-in+and+error+redirects+report+'
          'their+native+events+(#520)';
      const headers =
          '$file+ephemeral:+additionalHeaderFields+reach+the+sign-in+'
          'request+(#520)';
      const cancel =
          '$file+ephemeral:+a+cancelled+sign-in+ends+with+a+cancelled+'
          'event+(#520)';
      const timeout =
          '$file+ephemeral:+a+sign-in+that+never+redirects+times+out+with+a+'
          'failed+event+(#520)';
      const cookies =
          '$file+ephemeral:+sign-ins+share+no+cookies+with+each+other+(#520)';
      const tapContinue =
          '$file+non-ephemeral:+a+sign-in+completes+after+Continue+and+leaves+'
          'no+cookie+for+an+ephemeral+one+(#520)';
      const cancelAfterContinue =
          '$file+non-ephemeral:+a+cancel+right+after+Continue+ends+the+'
          'sign-in+and+its+sheet+(#520)';
      const replaceAfterContinue =
          '$file+non-ephemeral:+a+second+sign-in+right+after+Continue+'
          'replaces+the+first+(#520)';
      const cancelSheet =
          '$file+ephemeral:+Cancel+on+the+sheet+ends+the+sign-in+as+'
          'cancelled+(#520)';
      const cancelAlert =
          '$file+non-ephemeral:+Cancel+on+the+consent+alert+ends+the+'
          'sign-in+as+cancelled+(#520)';
      const modal =
          '$file+ephemeral:+end-session+completes+while+an+app+modal+is+'
          'open+(#520)';
      const consent =
          '$file+non-ephemeral:+consent+alert+is+never+cancelled+by+the+plugin+'
          '(#503)';
      const chain = [
        registration,
        endSession,
        twoManagers,
        roundTrip,
        headers,
        cookies,
        tapContinue,
        cancelAfterContinue,
        replaceAfterContinue,
        cancelSheet,
        cancelAlert,
        cancel,
        timeout,
        modal,
        consent,
      ];
      final light = LegExpectations.parse(json, 'light');
      expect(light.tests, 32);
      expect(light.requiredTests, chain);
      final heavy = LegExpectations.parse(json, 'heavy');
      expect(heavy.tests, 9);
      expect(heavy.requiredTests, [registration]);
      final noTokenLight = LegExpectations.parse(json, 'no-token-light');
      expect(noTokenLight.tests, 21);
      expect(noTokenLight.requiredTests, chain);
      final noTokenHeavy = LegExpectations.parse(json, 'no-token-heavy');
      expect(noTokenHeavy.tests, 8);
      expect(noTokenHeavy.requiredTests, [registration]);
      final ios27 = LegExpectations.parse(json, 'ios27');
      expect(ios27.tests, 14);
      expect(ios27.requiredTests, chain.where((t) => t != registration));
    });

    test('rejects a missing leg, a bad count and a skip without a reason', () {
      Map<String, Object?> doc(Map<String, Object?> leg) => {
        'schema': 'oidc.ios_expected_tests/1',
        'legs': {'light': leg},
      };
      expect(
        () => LegExpectations.parse(doc({'tests': 1}), 'heavy'),
        throwsFormatException,
      );
      expect(
        () => LegExpectations.parse(doc({'tests': 0}), 'light'),
        throwsFormatException,
      );
      expect(
        () => LegExpectations.parse(
          doc({
            'tests': 1,
            'allowed_skips': {'RunnerUITests/a': ' '},
          }),
          'light',
        ),
        throwsFormatException,
      );
      expect(
        () => LegExpectations.parse({'legs': <String, Object?>{}}, 'light'),
        throwsFormatException,
      );
      for (final bad in [
        'RunnerUITests/a',
        [' '],
        [1],
        ['RunnerUITests/a', 'RunnerUITests/a'],
      ]) {
        expect(
          () => LegExpectations.parse(
            doc({'tests': 1, 'required_tests': bad}),
            'light',
          ),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });
  });

  group('findNewBundles', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xcresult_tally_test');
    });
    tearDown(() async {
      await tmp.delete(recursive: true);
    });

    test('returns only .xcresult directories not listed beforehand', () {
      Directory('${tmp.path}/ios_results_1.xcresult').createSync();
      Directory('${tmp.path}/ios_results_2.xcresult').createSync();
      File('${tmp.path}/file.xcresult').writeAsStringSync('');
      Directory('${tmp.path}/other').createSync();

      final found = findNewBundles(tmp, {'ios_results_1.xcresult'});
      expect(found.map((d) => d.path.split(RegExp(r'[/\\]')).last), [
        'ios_results_2.xcresult',
      ]);
      expect(
        findNewBundles(tmp, {
          'ios_results_1.xcresult',
          'ios_results_2.xcresult',
        }),
        isEmpty,
      );
      expect(findNewBundles(Directory('${tmp.path}/missing'), {}), isEmpty);
    });
  });
}
