@TestOn('vm')
library;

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
      final result = reconcilePatrolTally(failedRun, minimumTests: 1);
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
      final result = reconcilePatrolTally(appEcho, minimumTests: 1);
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

  group('requiredTests', () {
    const chainA =
        'ephemeral: end-session then authorize chain completes (#503)';
    const chainB =
        'ephemeral: two managers, concurrent and chained flows all complete '
        '(#503)';
    const consent =
        'non-ephemeral: consent alert is never cancelled by the plugin (#503)';
    const required = [chainA, chainB, consent];

    // The light shard with CHAIN_503 set: the three chain tests ran and
    // passed. Their own names end in "(#503)", which the closing line follows
    // with the file and the duration.
    const chainRan =
        '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP (patrol_test/app_test.dart) (26s)
🧪 chain_503_test $chainA
✅ $chainA (patrol_test/chain_503_test.dart) (41s)
🧪 chain_503_test $chainB
✅ $chainB (patrol_test/chain_503_test.dart) (95s)
🧪 chain_503_test $consent
✅ $consent (patrol_test/chain_503_test.dart) (7s)
Test summary:
📝 Total: 4
✅ Successful: 4
❌ Failed: 0
⏩ Skipped: 0
''';

    // The same shard with the define lost: the file registers its
    // placeholder, and the total is still above the floor of 4.
    const placeholderRan = '''
🧪 app_test OIDC Conformance: Basic RP
✅ OIDC Conformance: Basic RP (patrol_test/app_test.dart) (26s)
🧪 offline_mode_test enters offline mode after refresh failure
✅ enters offline mode after refresh failure (patrol_test/offline_mode_test.dart) (3s)
🧪 offline_mode_test exits offline mode after subsequent success
✅ exits offline mode after subsequent success (patrol_test/offline_mode_test.dart) (3s)
🧪 offline_mode_test emits warning after repeated refresh failures
✅ emits warning after repeated refresh failures (patrol_test/offline_mode_test.dart) (3s)
🧪 chain_503_test #503 chain tests: not run on this platform or shard
✅ #503 chain tests: not run on this platform or shard (patrol_test/chain_503_test.dart) (1s)
Test summary:
📝 Total: 5
✅ Successful: 5
❌ Failed: 0
⏩ Skipped: 0
''';

    test('accepts a run where every required test passed', () {
      final result = reconcilePatrolTally(
        chainRan,
        minimumTests: 4,
        requiredTests: required,
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
    });

    test('fails when a placeholder ran in place of the required tests, '
        'although the count is above the floor', () {
      final withoutRequirement = reconcilePatrolTally(
        placeholderRan,
        minimumTests: 4,
      );
      expect(withoutRequirement.errors, isEmpty);

      final result = reconcilePatrolTally(
        placeholderRan,
        minimumTests: 4,
        requiredTests: required,
      );
      expect(result.errors, hasLength(3));
      for (final name in required) {
        expect(
          result.errors.join('\n'),
          contains('required test "$name" did not pass: it never ran'),
        );
      }
    });

    test('fails when a required test failed', () {
      final failed = chainRan.replaceFirst('✅ $chainB', '❌ $chainB');
      final result = reconcilePatrolTally(
        failed,
        minimumTests: 4,
        requiredTests: required,
      );
      expect(
        result.errors.join('\n'),
        contains(
          'required test "$chainB" did not pass: it failed or was '
          'skipped',
        ),
      );
    });

    test('fails when a required test started and never reported', () {
      final lost = chainRan.replaceFirst(
        '✅ $consent (patrol_test/chain_503_test.dart) (7s)\n',
        '',
      );
      final result = reconcilePatrolTally(
        lost,
        minimumTests: 4,
        requiredTests: required,
      );
      expect(
        result.errors.join('\n'),
        contains(
          'required test "$consent" did not pass: it started and '
          'never reported',
        ),
      );
    });
  });

  group('parsePatrolTallyArgs', () {
    test('reads the log path, the floor and repeated --require-test', () {
      final args = parsePatrolTallyArgs([
        'patrol-ios.log',
        '--minimum-tests',
        '4',
        '--require-test',
        'a (#503)',
        '--require-test',
        'b',
      ]);
      expect(args.logPath, 'patrol-ios.log');
      expect(args.minimumTests, 4);
      expect(args.requiredTests, ['a (#503)', 'b']);
    });

    test('defaults the floor to 1 with no required tests', () {
      final args = parsePatrolTallyArgs(['x.log']);
      expect(args.minimumTests, 1);
      expect(args.requiredTests, isEmpty);
    });

    test('rejects a missing value, an unknown option and no log path', () {
      expect(
        () => parsePatrolTallyArgs(['x.log', '--require-test']),
        throwsFormatException,
      );
      expect(
        () => parsePatrolTallyArgs(['x.log', '--require']),
        throwsFormatException,
      );
      expect(
        () => parsePatrolTallyArgs(['--minimum-tests', '4']),
        throwsFormatException,
      );
    });
  });
}
