@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/patrol_tally.dart';

// patrol_log_plus counts a test into `Total` the moment it announces `start`
// (patrol_log_reader.dart:69 -- `totalTests => _singleEntries.length`), and the
// three result buckets are independent filters over that same list:
//
//   successfulTests -> status == success   (:72)
//   failedTests     -> status == failure   (:76)
//   skippedTests    -> status == skip      (:83)
//
// A test whose closing entry never arrives keeps `openingTestEntry.status`,
// which is `TestEntryStatus.start` (patrol_single_test_entry.dart:33), and
// `start` is matched by NONE of the three. So a vanished test is counted in
// Total and nowhere else, and `failedTestsCount == 0` sends
// web_test_backend.dart:649 down the "Playwright process exited unexpectedly"
// branch instead of "Some tests failed."
//
// That is how the web job printed `Total: 13, Successful: 11, Failed: 0,
// Skipped: 0` and exited 1 without naming either lost test (run 90178636000).
// The invariant `successful + failed + skipped == total` is exactly the
// assertion patrol does not make, so make it here, over patrol's own output.

/// The Hybrid/Implicit loss as it actually appeared in the web job, trimmed to
/// the lines the reconciler reads. Both markers are adjacent in the raw log --
/// no `✅`, no `❌`, no exception banner between them.
const _webJobLoss = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(26s)[0m
🧪 app_test OIDC Conformance: Hybrid RP
🧪 app_test OIDC Conformance: Implicit RP
🧪 app_test OIDC Conformance: RP-Initiated Logout
✅ OIDC Conformance: RP-Initiated Logout [90m(patrol_test/app_test.dart)[0m [90m(42s)[0m

Test summary:
📝 Total: 13
✅ Successful: 11
❌ Failed: 0
⏩ Skipped: 0
📊 Report: /home/runner/work/oidc/oidc/packages/oidc/example/report.xml
⏱️  Duration: 25m 30s
''';

/// A healthy run: every started test reported, and the buckets add up.
const _healthyRun = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(26s)[0m
🧪 app_test OIDC Conformance: Hybrid RP
✅ OIDC Conformance: Hybrid RP [90m(patrol_test/app_test.dart)[0m [90m(31s)[0m
⏩ app_test OIDC Conformance: Dynamic RP

Test summary:
📝 Total: 3
✅ Successful: 2
❌ Failed: 0
⏩ Skipped: 1
📊 Report: /home/runner/work/oidc/oidc/packages/oidc/example/report.xml
⏱️  Duration: 2m 30s
''';

void main() {
  group('reconcilePatrolTally', () {
    test('accepts a run whose buckets add up to Total', () {
      final result = reconcilePatrolTally(_healthyRun, minimumTests: 3);
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.total, 3);
      expect(result.unreported, isEmpty);
    });

    test('rejects the web job run, and NAMES both tests that vanished', () {
      final result = reconcilePatrolTally(_webJobLoss, minimumTests: 13);

      // The bug this exists to catch: 11 + 0 + 0 != 13.
      expect(result.total, 13);
      expect(result.successful, 11);
      expect(result.failed, 0);
      expect(result.skipped, 0);
      expect(result.accountedFor, 11);
      expect(result.unaccountedFor, 2);

      expect(result.errors, isNotEmpty);
      final joined = result.errors.join('\n');
      // Naming the lost tests is the whole point: `Failed: 0` with exit 1 is
      // unreadable, and re-running CI to find out which profile broke costs a
      // 26-minute job.
      expect(joined, contains('OIDC Conformance: Hybrid RP'));
      expect(joined, contains('OIDC Conformance: Implicit RP'));
      // A test that DID report must not be blamed.
      expect(joined, isNot(contains('Basic RP')));
      expect(joined, isNot(contains('RP-Initiated Logout')));

      expect(
        result.unreported,
        containsAll(<String>[
          'OIDC Conformance: Hybrid RP',
          'OIDC Conformance: Implicit RP',
        ]),
      );
    });

    test('fails the count even when the lifecycle markers are absent, so a '
        'sharded or lifecycle-hidden run cannot pass silently', () {
      // patrol hides the 🧪/✅ lines when `hideTestLifecycle` is on
      // (web_test_backend.dart:608-626). The arithmetic must still hold; only
      // the NAMING degrades.
      const summaryOnly = '''
Test summary:
📝 Total: 13
✅ Successful: 11
❌ Failed: 0
⏩ Skipped: 0
''';
      final result = reconcilePatrolTally(summaryOnly, minimumTests: 13);
      expect(result.unaccountedFor, 2);
      expect(result.errors, isNotEmpty);
      expect(result.unreported, isEmpty);
      expect(
        result.errors.join('\n'),
        contains('2'),
        reason: 'the count must survive even when no name can be attached',
      );
    });

    test('rejects a run that printed no summary at all -- a job killed mid-run '
        'must not read as success', () {
      final result = reconcilePatrolTally(
        '🧪 app_test OIDC Conformance: Basic RP\n',
        minimumTests: 13,
      );
      expect(result.errors, isNotEmpty);
      expect(result.errors.join('\n'), contains('summary'));
    });

    test('enforces a minimum test count, so a run that executed nothing cannot '
        'pass', () {
      const ranOne = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(26s)[0m

Test summary:
📝 Total: 1
✅ Successful: 1
❌ Failed: 0
⏩ Skipped: 0
''';
      final result = reconcilePatrolTally(ranOne, minimumTests: 13);
      expect(result.unaccountedFor, 0);
      expect(result.errors, isNotEmpty);
      expect(
        result.errors.join('\n'),
        contains('13'),
        reason: 'the message must state the count that was expected',
      );
    });

    test('reads the last summary when a log contains more than one', () {
      // patrol prints its summary once per invocation; a re-run inside the same
      // step would append a second. The final one is the run being judged.
      const twoSummaries = '''
Test summary:
📝 Total: 1
✅ Successful: 1
❌ Failed: 0
⏩ Skipped: 0

Test summary:
📝 Total: 13
✅ Successful: 11
❌ Failed: 0
⏩ Skipped: 0
''';
      final result = reconcilePatrolTally(twoSummaries, minimumTests: 13);
      expect(result.total, 13);
      expect(result.unaccountedFor, 2);
    });
  });

  group("patrol_cli_plus 6.0.0's web summary", () {
    // web_test_backend.dart (patrol_cli_plus-v6.0.0) relabels the skip
    // counter "Skipped or not run" when Playwright exits non-zero with skips:
    // some of those tests may never have started.
    const failingWebRun = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(26s)[0m
🧪 app_test OIDC Conformance: Hybrid RP
❌ OIDC Conformance: Hybrid RP [90m(patrol_test/app_test.dart)[0m [90m(31s)[0m

Test summary:
📝 Total: 4
✅ Successful: 1
❌ Failed: 1
⏩ Skipped or not run: 2
📊 Report: /home/runner/work/oidc/oidc/packages/oidc/example/report.xml
⏱️  Duration: 3m 10s
''';

    test('reads "Skipped or not run" as the skip count', () {
      final result = reconcilePatrolTally(failingWebRun, minimumTests: 4);
      expect(result.total, 4);
      expect(result.failed, 1);
      expect(result.skipped, 2);
      expect(
        result.errors.where((e) => e.contains('summary')),
        isEmpty,
        reason: result.errors.join('\n'),
      );
    });

    test('does not read the relabelled counter as a lifecycle line', () {
      final result = reconcilePatrolTally(failingWebRun, minimumTests: 4);
      expect(result.unreported, isEmpty);
      expect(
        result.errors.where((e) => e.contains('Skipped or not run')),
        isEmpty,
        reason: result.errors.join('\n'),
      );
    });
  });

  group('failures and look-alike lines', () {
    test('fails a run that reports a failed test, even when it adds up', () {
      const failedRun = '''
🧪 app_test OIDC Conformance: Basic RP
❌ OIDC Conformance: Basic RP (26s)
Test summary:
📝 Total: 1
✅ Successful: 0
❌ Failed: 1
⏩ Skipped: 0
''';
      final result = reconcilePatrolTally(failedRun);
      expect(result.errors.join('\n'), contains('1 failed test(s)'));
    });

    test('fails a desktop run whose Results line reports a failure', () {
      final result = reconcilePatrolTally(
        'Results: 3 passed, 1 failed, 0 skipped (4 total)\n',
        minimumTests: 4,
      );
      expect(result.errors.join('\n'), contains('1 failed test(s)'));
    });

    test('ignores app output that only looks like a summary', () {
      // --verbose forwards app stdout as `[app] ...`; it must not count.
      const appEcho = '''
[app] 📝 Total: 3
[app] ✅ Successful: 3
[app] ❌ Failed: 0
[app] ⏩ Skipped: 0
[app] Results: 3 passed, 0 failed, 0 skipped (3 total)
''';
      final result = reconcilePatrolTally(appEcho);
      expect(result.total, isNull);
      expect(result.errors.join('\n'), contains('summary'));
    });
  });

  group('desktop summary line', () {
    // patrol's linux and windows backends print one "Results:" line instead
    // of the Total/Successful/Failed/Skipped block (windows job, run
    // 51127986345).
    const desktopRun = '''
   ✓ offline_mode_test emits warning after repeated refresh failures
Results: 6 passed, 0 failed, 0 skipped (6 total)
✓ Completed executing app with entrypoint test_bundle.dart for windows
''';

    test('accepts a desktop run whose counts add up', () {
      final result = reconcilePatrolTally(desktopRun, minimumTests: 4);
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.total, 6);
      expect(result.successful, 6);
    });

    test('still enforces the minimum on a desktop run', () {
      final result = reconcilePatrolTally(desktopRun, minimumTests: 7);
      expect(result.errors.join('\n'), contains('expected at least 7'));
    });

    test('rejects a desktop run killed before its Results line', () {
      final result = reconcilePatrolTally(
        '   ✓ offline_mode_test enters offline mode after refresh failure\n',
        minimumTests: 4,
      );
      expect(result.errors.join('\n'), contains('summary'));
    });
  });

  group('per-leg expectations', () {
    PatrolLegExpectations leg(
      int tests, [
      Map<String, String> skips = const {},
    ]) => PatrolLegExpectations(tests: tests, allowedSkips: skips);

    // The desktop backends print one line per test and a skip as "○ <name>
    // (skipped)" (desktop_test_backend.dart, _logTestResult).
    const desktopSkip = '''
  ✓ app_test OIDC Conformance: RP-Initiated Logout
  ○ app_test OIDC Conformance: Back-Channel Logout (skipped)
Results: 1 passed, 0 failed, 1 skipped (2 total)
''';

    test('accepts the exact count with an allowlisted skip', () {
      final result = reconcilePatrolTally(
        _healthyRun,
        expectations: leg(3, {
          'app_test OIDC Conformance: Dynamic RP': 'needs a public host',
        }),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.skippedNames, ['app_test OIDC Conformance: Dynamic RP']);
      expect(result.staleAllowedSkips, isEmpty);
    });

    test('fails a run with fewer tests than the leg expects', () {
      final result = reconcilePatrolTally(
        _healthyRun,
        expectations: leg(4, {
          'app_test OIDC Conformance: Dynamic RP': 'needs a public host',
        }),
      );
      expect(result.errors.join('\n'), contains('ran 3 test(s)'));
      expect(result.errors.join('\n'), contains('expects exactly 4'));
    });

    test('fails a run with more tests than the leg expects', () {
      final result = reconcilePatrolTally(
        _healthyRun,
        expectations: leg(2, {
          'app_test OIDC Conformance: Dynamic RP': 'needs a public host',
        }),
      );
      expect(result.errors.join('\n'), contains('expects exactly 2'));
    });

    test('fails a skip the leg does not allow, naming it', () {
      final result = reconcilePatrolTally(_healthyRun, expectations: leg(3));
      expect(result.errors, hasLength(1));
      expect(
        result.errors.single,
        contains('skipped app_test OIDC Conformance: Dynamic RP'),
      );
    });

    test('fails a desktop skip the leg does not allow, naming it', () {
      final result = reconcilePatrolTally(desktopSkip, expectations: leg(2));
      expect(
        result.errors.join('\n'),
        contains('skipped app_test OIDC Conformance: Back-Channel Logout'),
      );
    });

    test('accepts an allowlisted desktop skip', () {
      final result = reconcilePatrolTally(
        desktopSkip,
        expectations: leg(2, {
          'app_test OIDC Conformance: Back-Channel Logout':
              'needs a public host',
        }),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
    });

    test(
      'fails a skip it cannot name, since it cannot check the allowlist',
      () {
        const unnamed = '''
Results: 1 passed, 0 failed, 1 skipped (2 total)
''';
        final result = reconcilePatrolTally(
          unnamed,
          expectations: leg(2, {'app_test anything': 'reason'}),
        );
        expect(result.errors.join('\n'), contains('named 0 of the 1 skipped'));
      },
    );

    test('reports an allowlisted test that ran as stale, without failing', () {
      final result = reconcilePatrolTally(
        desktopSkip.replaceFirst(
          'Results: 1 passed, 0 failed, 1 skipped (2 total)',
          '  ✓ app_test OIDC Conformance: Session Management\n'
              'Results: 2 passed, 0 failed, 1 skipped (3 total)',
        ),
        expectations: leg(3, {
          'app_test OIDC Conformance: Back-Channel Logout':
              'needs a public host',
          'app_test OIDC Conformance: Session Management':
              'needs a public host',
        }),
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.staleAllowedSkips, [
        'app_test OIDC Conformance: Session Management',
      ]);
      expect(formatWarnings(result), contains('::warning::'));
      expect(
        formatWarnings(result),
        contains('app_test OIDC Conformance: Session Management'),
      );
    });

    test('a passed line without the file token, as web prints it, is stale '
        'too', () {
      final result = reconcilePatrolTally(
        _healthyRun,
        expectations: leg(3, {
          'app_test OIDC Conformance: Dynamic RP': 'needs a public host',
          'app_test OIDC Conformance: Basic RP': 'needs a public host',
        }),
      );
      expect(result.staleAllowedSkips, ['app_test OIDC Conformance: Basic RP']);
    });

    test('an allowlisted test that never ran is not stale', () {
      final result = reconcilePatrolTally(
        desktopSkip,
        expectations: leg(2, {
          'app_test OIDC Conformance: Back-Channel Logout':
              'needs a public host',
          'app_test OIDC Conformance: Session Management':
              'needs a public host',
        }),
      );
      expect(result.staleAllowedSkips, isEmpty);
    });

    // With an exact count, one test reported twice plus one test that never
    // ran still adds up. So a name may report once, and only once.
    group('each test reports once', () {
      const twice = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(26s)[0m
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP [90m(patrol_test/app_test.dart)[0m [90m(25s)[0m

Test summary:
📝 Total: 2
✅ Successful: 2
❌ Failed: 0
⏩ Skipped: 0
''';

      test('fails a test that started and passed twice, with or without a '
          'leg', () {
        for (final result in [
          reconcilePatrolTally(twice, expectations: leg(2)),
          reconcilePatrolTally(twice),
        ]) {
          expect(
            result.errors.join('\n'),
            contains('OIDC Conformance: Basic RP reported 2 results'),
          );
          expect(
            result.errors.join('\n'),
            contains('OIDC Conformance: Basic RP started 2 times'),
          );
        }
      });

      test('fails a test that both passed and skipped, even when the skip '
          'is allowlisted', () {
        const both = '''
🧪 app_test OIDC Conformance: Dynamic RP
✅ OIDC Conformance: Dynamic RP [90m(patrol_test/app_test.dart)[0m [90m(3s)[0m
⏩ app_test OIDC Conformance: Dynamic RP

Test summary:
📝 Total: 2
✅ Successful: 1
❌ Failed: 0
⏩ Skipped: 1
''';
        final result = reconcilePatrolTally(
          both,
          expectations: leg(2, {
            'app_test OIDC Conformance: Dynamic RP': 'needs a public host',
          }),
        );
        expect(
          result.errors.join('\n'),
          contains('OIDC Conformance: Dynamic RP both passed and skipped'),
        );
      });

      test('fails a desktop test reported twice', () {
        const desktopTwice = '''
  ✓ app_test OIDC Conformance: RP-Initiated Logout
  ✓ app_test OIDC Conformance: RP-Initiated Logout
Results: 2 passed, 0 failed, 0 skipped (2 total)
✓ Completed executing app with entrypoint test_bundle.dart for linux
''';
        final result = reconcilePatrolTally(desktopTwice, expectations: leg(2));
        expect(
          result.errors.join('\n'),
          contains('OIDC Conformance: RP-Initiated Logout reported 2 results'),
        );
      });

      test('fails a desktop test that both passed and skipped, even when the '
          'skip is allowlisted', () {
        const desktopBoth = '''
  ✓ app_test OIDC Conformance: Back-Channel Logout
  ○ app_test OIDC Conformance: Back-Channel Logout (skipped)
Results: 1 passed, 0 failed, 1 skipped (2 total)
''';
        final result = reconcilePatrolTally(
          desktopBoth,
          expectations: leg(2, {
            'app_test OIDC Conformance: Back-Channel Logout':
                'needs a public host',
          }),
        );
        expect(
          result.errors.join('\n'),
          contains(
            'OIDC Conformance: Back-Channel Logout both passed and skipped',
          ),
        );
      });

      test("does not count the flutter tool's own completion line as a "
          'test', () {
        const done = '''
  ✓ app_test OIDC Conformance: RP-Initiated Logout
Results: 1 passed, 0 failed, 0 skipped (1 total)
✓ Completed executing app with entrypoint test_bundle.dart for linux
✓ Completed executing app with entrypoint test_bundle.dart for linux
''';
        final result = reconcilePatrolTally(done, expectations: leg(1));
        expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      });

      test("does not count the flutter tool's tab-indented build line as a "
          'test', () {
        const built = '''
\t✓ Built build/linux/x64/release/bundle/oidc_example
\t✓ Built build/linux/x64/release/bundle/oidc_example
  ✓ app_test OIDC Conformance: RP-Initiated Logout
Results: 1 passed, 0 failed, 0 skipped (1 total)
''';
        final result = reconcilePatrolTally(built, expectations: leg(1));
        expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      });

      test("keeps a test name's own trailing parentheses, so it does not "
          'match a shorter allowlist entry', () {
        const own = '''
⏩ app_test OIDC Conformance: Back-Channel Logout (RFC 9207)

Test summary:
📝 Total: 1
✅ Successful: 0
❌ Failed: 0
⏩ Skipped: 1
''';
        final result = reconcilePatrolTally(
          own,
          expectations: leg(1, {
            'app_test OIDC Conformance: Back-Channel Logout': 'reason',
          }),
        );
        expect(result.skippedNames, [
          'app_test OIDC Conformance: Back-Channel Logout (RFC 9207)',
        ]);
        expect(
          result.errors.join('\n'),
          contains(
            'skipped app_test OIDC Conformance: Back-Channel Logout (RFC 9207)',
          ),
        );
      });
    });

    group('parse', () {
      Object doc(Object? leg) => {
        'schema': 'oidc.patrol_expected_tests/1',
        'legs': {'linux-basic': leg},
      };

      test('reads a leg', () {
        final parsed = PatrolLegExpectations.parse(
          doc({
            'tests': 6,
            'allowed_skips': {'app_test X': 'why'},
          }),
          'linux-basic',
        );
        expect(parsed.tests, 6);
        expect(parsed.allowedSkips, {'app_test X': 'why'});
      });

      test('rejects a document that does not fit', () {
        for (final (json, leg) in [
          (<String, Object>{'schema': 'other', 'legs': {}}, 'linux-basic'),
          (doc({'tests': 6}), 'linux-rest'),
          (doc({'tests': 0}), 'linux-basic'),
          (doc({'tests': '6'}), 'linux-basic'),
          (
            doc({
              'tests': 6,
              'allowed_skips': {'app_test X': ' '},
            }),
            'linux-basic',
          ),
        ]) {
          expect(
            () => PatrolLegExpectations.parse(json, leg),
            throwsFormatException,
            reason: '$json / $leg',
          );
        }
      });
    });

    // The file CI reads: every leg it names is well formed, and every job
    // that runs patrol has its legs in it.
    test('tool/patrol_expected_tests.json has every CI leg', () {
      final json = jsonDecode(
        File('tool/patrol_expected_tests.json').readAsStringSync(),
      );
      for (final name in [
        'web',
        'web-no-token',
        for (final os in ['linux', 'windows']) ...[
          for (final shard in ['basic', 'implicit', 'hybrid', 'rest'])
            '$os-$shard',
          '$os-no-token',
        ],
      ]) {
        expect(() => PatrolLegExpectations.parse(json, name), returnsNormally);
      }
    });
  });

  group('formatFindings', () {
    test('emits a GitHub Actions error annotation per finding', () {
      final result = reconcilePatrolTally(_webJobLoss, minimumTests: 13);
      final rendered = formatFindings(result);
      expect(rendered, contains('::error::'));
      expect(rendered, contains('OIDC Conformance: Hybrid RP'));
    });

    test('renders nothing for a healthy run', () {
      final result = reconcilePatrolTally(_healthyRun, minimumTests: 3);
      expect(formatFindings(result), isEmpty);
    });
  });
}
