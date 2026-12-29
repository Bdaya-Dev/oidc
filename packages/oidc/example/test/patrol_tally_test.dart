@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/patrol_tally.dart';

/// A results file as `patrol_plus test --results-json` writes it. [tests] maps
/// a test name to its status; [override] replaces top-level keys.
String _results(
  List<(String, String)> tests, {
  String source = 'playwright',
  Map<String, Object?> override = const {},
}) => jsonEncode({
  'schema': 'patrol.test_results/1',
  'total': tests.length,
  for (final status in ['passed', 'failed', 'skipped', 'unfinished'])
    status: tests.where((t) => t.$2 == status).length,
  'tests': [
    for (final (name, status) in tests) {'name': name, 'status': status},
  ],
  'source': source,
  ...override,
});

const _basic = 'app_test OIDC Conformance: Basic RP';
const _dynamic = 'app_test OIDC Conformance: Dynamic RP';
const _healthy = [(_basic, 'passed'), (_dynamic, 'skipped')];

PatrolTallyResult _check(
  String content, {
  int tests = 2,
  Map<String, String> allowed = const {_dynamic: 'no hosted request object'},
}) => checkPatrolResults(
  content,
  expectations: PatrolLegExpectations(tests: tests, allowedSkips: allowed),
);

void main() {
  group('checkPatrolResults', () {
    test("passes the leg's tests with an allowlisted skip", () {
      final result = _check(_results(_healthy));
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.named('skipped'), [_dynamic]);
      expect(result.staleAllowedSkips, isEmpty);
    });

    test('fails a skip the leg does not allow, naming it', () {
      final result = _check(_results(_healthy), allowed: {});
      expect(result.errors.single, contains('patrol skipped $_dynamic'));
    });

    for (final status in ['failed', 'unfinished']) {
      test('fails a $status test, naming it', () {
        final result = _check(
          _results([(_basic, status), (_dynamic, 'skipped')]),
        );
        expect(result.errors.join('\n'), contains(_basic));
      });
    }

    // A patrol-log file can miss tests altogether, so only the count tells.
    for (final expected in [1, 3]) {
      test('fails 2 tests when the leg expects $expected', () {
        final result = _check(
          _results(_healthy, source: 'patrol-log'),
          tests: expected,
        );
        expect(result.errors.single, contains('expects exactly $expected'));
      });
    }

    test('fails a test reported twice', () {
      final result = _check(_results([(_basic, 'passed'), (_basic, 'passed')]));
      expect(result.errors.join('\n'), contains('more than once'));
    });

    test('fails totals that disagree with the listed tests', () {
      final result = _check(_results(_healthy, override: {'passed': 2}));
      expect(result.errors.single, contains('"passed": 2 but lists 1'));
    });

    test('fails a source it does not know', () {
      final result = _check(_results(_healthy, source: 'guesswork'));
      expect(result.errors.single, contains('unknown "source"'));
    });

    for (final (what, content) in [
      ('an empty file', ''),
      ('another schema', '{"schema":"x","tests":[]}'),
      (
        'an unknown status',
        _results([(_basic, 'maybe'), (_dynamic, 'skipped')]),
      ),
    ]) {
      test('fails $what', () {
        expect(_check(content).errors.single, contains('cannot be read'));
      });
    }

    test('reports an allowlisted test that ran as stale, without failing', () {
      final result = _check(
        _results([(_basic, 'passed'), (_dynamic, 'passed')]),
      );
      expect(result.errors, isEmpty);
      expect(result.staleAllowedSkips, [_dynamic]);
      expect(formatWarnings(result), contains('::warning::$_dynamic'));
    });
  });

  group('the checked-in expectations', () {
    // A name that no test has would only show up in CI, as an unexpected skip.
    final registered = RegExp("'(OIDC [^']+)'")
        .allMatches(File('patrol_test/app_test.dart').readAsStringSync())
        .map((m) => m[1]!)
        .toSet();
    Map<String, dynamic> legs(String path) =>
        (jsonDecode(File(path).readAsStringSync())
                as Map<String, dynamic>)['legs']
            as Map<String, dynamic>;
    List<String> allowed(Map<String, dynamic> legs, String leg) =>
        ((legs[leg] as Map<String, dynamic>)['allowed_skips']
                as Map<String, dynamic>)
            .keys
            .toList();

    final patrol = legs('tool/patrol_expected_tests.json');
    final ios = legs('tool/ios_expected_tests.json');

    test('every patrol leg parses', () {
      final json = jsonDecode(
        File('tool/patrol_expected_tests.json').readAsStringSync(),
      );
      for (final leg in patrol.keys) {
        PatrolLegExpectations.parse(json, leg);
      }
    });

    test('every allowed skip names a registered test', () {
      for (final leg in patrol.keys) {
        for (final name in allowed(patrol, leg)) {
          expect(registered, contains(name.replaceFirst('app_test ', '')));
        }
      }
      for (final leg in ios.keys) {
        for (final id in allowed(ios, leg)) {
          // patrol_plus writes + for each space.
          final name = id
              .replaceFirst('RunnerUITests/app_test+', '')
              .replaceAll('+', ' ');
          expect(registered, contains(name), reason: id);
        }
      }
    });

    test('each platform allows the plans it skips', () {
      int count(Map<String, dynamic> of, String leg) => allowed(of, leg).length;
      expect(count(patrol, 'web'), 6);
      expect(count(patrol, 'linux-rest'), 5);
      expect(count(patrol, 'windows-rest'), 5);
      expect(count(patrol, 'android-rest'), 8);
      expect(count(ios, 'light'), 8);
    });
  });
}
