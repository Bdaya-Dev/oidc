// Reconciles a patrol test run against patrol's OWN printed summary, and fails
// the job when the two disagree.
//
// WHY THIS EXISTS
//
// `patrol_log_plus` counts a test into `Total` as soon as it announces `start`
// (`patrol_log_reader.dart:69` -- `int get totalTests => _singleEntries.length`,
// appended on `TestEntryStatus.start`). The three result buckets are
// independent filters over that same list, matching `success`, `failure` and
// `skip` respectively (`:72`, `:76`, `:83`). A test whose closing entry never
// arrives keeps `openingTestEntry.status`
// (`patrol_single_test_entry.dart:33-34`), which is `start` -- and `start`
// matches NONE of the three buckets. The vanished test is therefore counted in
// `Total` and nowhere else.
//
// The consequence is not merely cosmetic. `failedTestsCount == 0` makes
// `web_test_backend.dart:649-654` take the `else if (exitCode != 0)` branch, so
// the run ends with the misleading "Playwright process exited unexpectedly with
// code 1" instead of "Some tests failed." -- and no test is ever named.
//
// Observed in the web job (run 90178636000): `Total: 13, Successful: 11,
// Failed: 0, Skipped: 0`, exit 1, and the only trace of the two lost profiles
// was that their `🧪` start markers were adjacent lines with nothing between
// them. Naming them cost a re-run of a 26-minute job.
//
// No code in patrol compares `total` against `successful + failed + skipped`.
// This does, over patrol's own stdout, so a test that starts and never reports
// counts as a FAILURE and says which one it was.
//
// It also holds each CI leg to its expected test count and skip allowlist
// (tool/patrol_expected_tests.json): exactly that many tests ran, and every
// skipped test is one the leg allows, with a reason. An allowlisted test that
// ran is reported as stale with a warning, so the list can't rot.
//
// Usage (CI):
//   dart run tool/patrol_tally.dart <log-file> \
//     --expectations tool/patrol_expected_tests.json --leg <leg>
//   dart run tool/patrol_tally.dart <log-file> --minimum-tests <n>
// Exits 1 and prints `::error::` annotations when the run does not reconcile,
// 64 on a usage error or an expectations file that doesn't fit.

import 'dart:convert';
import 'dart:io';

const expectationsSchema = 'oidc.patrol_expected_tests/1';

/// What one CI leg must produce.
class PatrolLegExpectations {
  PatrolLegExpectations({required this.tests, this.allowedSkips = const {}});

  /// Reads leg [leg] of [json] (tool/patrol_expected_tests.json). Throws
  /// [FormatException] when it isn't there or isn't well formed.
  factory PatrolLegExpectations.parse(Object? json, String leg) {
    if (json is! Map<String, dynamic> || json['schema'] != expectationsSchema) {
      throw const FormatException('not an $expectationsSchema document');
    }
    final legs = json['legs'];
    final entry = legs is Map<String, dynamic> ? legs[leg] : null;
    if (entry is! Map<String, dynamic>) {
      throw FormatException('no leg "$leg"');
    }
    final tests = entry['tests'];
    if (tests is! int || tests < 1) {
      throw FormatException('leg "$leg" needs a positive integer "tests"');
    }
    final skips = entry['allowed_skips'] ?? <String, dynamic>{};
    if (skips is! Map<String, dynamic> ||
        skips.values.any((r) => r is! String || r.trim().isEmpty)) {
      throw FormatException(
        'leg "$leg": "allowed_skips" must map test names to reasons',
      );
    }
    return PatrolLegExpectations(
      tests: tests,
      allowedSkips: skips.cast<String, String>(),
    );
  }

  /// How many tests the run must report in total.
  final int tests;

  /// Test name, as patrol prints it with its file (`app_test <name>`) -> why
  /// it may skip.
  final Map<String, String> allowedSkips;
}

/// Strips SGR escape sequences. patrol colours the file path and the duration
/// on every closing line (`AnsiCodes.gray`), and writes cursor-clearing codes
/// when `clearTestSteps` is on, so raw CI stdout is not plain text.
final _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// patrol's own lifecycle markers (`patrol_log_plus/lib/src/emojis.dart`).
const _startMarker = '🧪';
const _successMarker = '✅';
const _failureMarker = '❌';
const _skipMarker = '⏩';

/// The outcome of reconciling one patrol run.
class PatrolTallyResult {
  PatrolTallyResult({
    required this.total,
    required this.successful,
    required this.failed,
    required this.skipped,
    required this.started,
    required this.reported,
    required this.errors,
    this.skippedNames = const [],
    this.staleAllowedSkips = const [],
  });

  /// The four numbers patrol printed, or null when it printed no summary.
  final int? total;
  final int? successful;
  final int? failed;
  final int? skipped;

  /// Test names seen on a `🧪` line.
  final List<String> started;

  /// Test names seen on a `✅` / `❌` / `⏩` line.
  final List<String> reported;

  /// Human-readable reasons this run must not be treated as green. Empty means
  /// the run reconciles.
  final List<String> errors;

  /// The names of the tests patrol reported as skipped, with their file
  /// (`app_test <name>`), in order and without repeats.
  final List<String> skippedNames;

  /// Allowlisted skips that ran instead. Not an error; the entry is stale.
  final List<String> staleAllowedSkips;

  /// `successful + failed + skipped` -- the tests patrol actually placed in a
  /// bucket.
  int? get accountedFor =>
      (successful == null || failed == null || skipped == null)
      ? null
      : successful! + failed! + skipped!;

  /// Tests counted in `Total` that landed in no bucket. Anything above zero is
  /// a test that started and never reported.
  int? get unaccountedFor {
    final counted = accountedFor;
    return (total == null || counted == null) ? null : total! - counted;
  }

  /// The names of the tests that started and never reported.
  ///
  /// Best effort: it is empty when patrol was run with the lifecycle lines
  /// hidden. [unaccountedFor] is the authoritative signal; this only attaches
  /// names to it.
  List<String> get unreported {
    final closed = reported.toSet();
    return started.where((name) => !closed.contains(name)).toList();
  }
}

/// Normalizes a test name so a `🧪` line and its matching `✅`/`❌` line
/// compare equal.
///
/// They are NOT printed the same way, and which shape applies is decided by the
/// marker, not by the text. `TestEntry.pretty()` branches on `isFinished`,
/// which is true for `success` and `failure` ONLY:
///
///   🧪 / ⏩  -> '<emoji> <name>'         -- keeps the leading file token
///   ✅ / ❌  -> '<emoji> <nameWithPath>'  -- `nameWithPath` DROPS the first
///                                          whitespace-delimited token and
///                                          appends `(<dir>/<file>.dart)`
///
/// and the closing line additionally carries a `(<n>s)` duration. So the file
/// token is stripped from the first shape and never from the second; guessing
/// from the text instead would eat the real first word of any test name whose
/// second word carries the punctuation the guess keyed on.
String _normalizeName(String raw, {required bool hasFileToken}) {
  var name = raw.replaceAll(_ansi, '').trim();
  // Drop the trailing groups patrol appends: the source path and the
  // execution time on a closing line, and `(skipped)` / `(FAILED)` on a
  // desktop line. Only those shapes are removed, so a test whose own name ends
  // in parentheses, such as "B (RFC 9207)", keeps them.
  final trailingGroup = RegExp(
    r'\s*\((?:[^()]*\.dart|[0-9]+s|skipped|FAILED)\)$',
  );
  while (trailingGroup.hasMatch(name)) {
    name = name.replaceFirst(trailingGroup, '').trim();
  }
  if (hasFileToken) {
    final firstSpace = name.indexOf(' ');
    // Only when something is left afterwards: a bare, unprefixed name must not
    // be normalized down to the empty string.
    if (firstSpace > 0 && firstSpace + 1 < name.length) {
      name = name.substring(firstSpace + 1).trim();
    }
  }
  return name;
}

(int, int, int, int)? _lastDesktopResults(List<String> lines) {
  final pattern = RegExp(
    r'^Results:\s*([0-9]+) passed, ([0-9]+) failed, ([0-9]+) skipped '
    r'\(([0-9]+) total\)\s*$',
  );
  (int, int, int, int)? found;
  for (final line in lines) {
    final m = pattern.firstMatch(line.replaceAll(_ansi, '').trim());
    if (m != null) {
      found = (
        int.parse(m.group(1)!),
        int.parse(m.group(2)!),
        int.parse(m.group(3)!),
        int.parse(m.group(4)!),
      );
    }
  }
  return found;
}

/// The skip counter's label. patrol_cli_plus 6.0.0's web backend prints
/// "Skipped or not run" instead of "Skipped" when Playwright exits non-zero
/// with skips, because some of those tests may never have started.
const _skippedLabel = 'Skipped(?: or not run)?';

/// The last `<emoji> <label>: <n>` summary line. Anchored to the whole line, and
/// never a line patrol forwarded from the app (`[app] ...` under --verbose), so
/// app output that happens to print "Total: 3" can't pose as the summary.
int? _lastCount(List<String> lines, String label) {
  final pattern = RegExp('^(?!\\[)(?:\\S+\\s+)?$label:\\s*([0-9]+)\\s*\$');
  int? found;
  for (final line in lines) {
    final match = pattern.firstMatch(line.replaceAll(_ansi, '').trim());
    if (match != null) {
      found = int.parse(match.group(1)!);
    }
  }
  return found;
}

/// The desktop backends' line for a skipped test: `○ <name> (skipped)`
/// (desktop_test_backend.dart, `_logTestResult`).
const _desktopSkipMarker = '○';

/// The desktop backends' lines for a passed and a failed test, indented by
/// exactly two spaces: `  ✓ <name>` and `  ✗ <name> (FAILED)`. The indent tells
/// them apart from the flutter tool's own lines, `✓ Completed executing ...`
/// (no indent) and `\t✓ Built ...` (a tab).
final _desktopResultLine = RegExp(r'^  ([✓✗]) (.+)$');

/// Reconciles [log] -- the captured stdout of one `patrol_plus test` run.
///
/// [minimumTests] is a ratchet: patrol reports a run that executed nothing as a
/// clean pass, so a floor is the only way a green result can mean "the tests
/// ran". It mirrors the Android job's existing `Total:` gate. [expectations],
/// when given, replaces it with the leg's exact count and checks every skip
/// against the leg's allowlist.
PatrolTallyResult reconcilePatrolTally(
  String log, {
  int minimumTests = 1,
  PatrolLegExpectations? expectations,
}) {
  final lines = log.split('\n');

  final started = <String>[];
  final reported = <String>[];
  final skippedNames = <String>{};
  // Every result line per test name (without its file token), in order.
  final outcomes = <String, List<String>>{};
  void outcome(String name, String what) => (outcomes[name] ??= []).add(what);
  for (final rawLine in lines) {
    final line = rawLine.replaceAll(_ansi, '').trim();
    final desktop = _desktopResultLine.firstMatch(
      rawLine.replaceAll(_ansi, '').trimRight(),
    );
    if (desktop != null) {
      outcome(
        _normalizeName(desktop.group(2)!, hasFileToken: true),
        desktop.group(1) == '✓' ? 'passed' : 'failed',
      );
      continue;
    }
    // The summary block reuses the same emojis as prefixes for its counters
    // ("✅ Successful: 11"), so a line that carries a `<Label>: <n>` counter is
    // a summary line, not a lifecycle line.
    if (RegExp(
      '^\\S+\\s+(Total|Successful|Failed|$_skippedLabel):',
    ).hasMatch(line)) {
      continue;
    }
    if (line.startsWith(_startMarker)) {
      started.add(
        _normalizeName(line.substring(_startMarker.length), hasFileToken: true),
      );
    } else if (line.startsWith(_successMarker)) {
      final name = _normalizeName(
        line.substring(_successMarker.length),
        hasFileToken: false,
      );
      reported.add(name);
      outcome(name, 'passed');
    } else if (line.startsWith(_failureMarker)) {
      final name = _normalizeName(
        line.substring(_failureMarker.length),
        hasFileToken: false,
      );
      reported.add(name);
      outcome(name, 'failed');
    } else if (line.startsWith(_skipMarker)) {
      // `skip` is not `isFinished`, so patrol prints the unmodified name.
      final raw = line.substring(_skipMarker.length);
      final name = _normalizeName(raw, hasFileToken: true);
      reported.add(name);
      outcome(name, 'skipped');
      skippedNames.add(_normalizeName(raw, hasFileToken: false));
    } else if (line.startsWith(_desktopSkipMarker)) {
      // `○ app_test <name> (skipped)`: the trailing group goes with the rest.
      final raw = line.substring(_desktopSkipMarker.length);
      outcome(_normalizeName(raw, hasFileToken: true), 'skipped');
      skippedNames.add(_normalizeName(raw, hasFileToken: false));
    }
  }

  // Whether [name], as an allowlist writes it, has a passed or failed line.
  // Some result lines carry its file token and some (web's) don't.
  bool ran(String name) => [
    name,
    _normalizeName(name, hasFileToken: true),
  ].any((key) => outcomes[key]?.any((o) => o != 'skipped') ?? false);

  var total = _lastCount(lines, 'Total');
  var successful = _lastCount(lines, 'Successful');
  var failed = _lastCount(lines, 'Failed');
  var skipped = _lastCount(lines, _skippedLabel);

  // The desktop backends (linux, windows) print one line instead of the
  // block: "Results: 6 passed, 0 failed, 0 skipped (6 total)".
  if (total == null ||
      successful == null ||
      failed == null ||
      skipped == null) {
    final results = _lastDesktopResults(lines);
    if (results != null) {
      (successful, failed, skipped, total) = results;
    }
  }

  final result = PatrolTallyResult(
    total: total,
    successful: successful,
    failed: failed,
    skipped: skipped,
    started: started,
    reported: reported,
    errors: [],
    skippedNames: skippedNames.toList(),
    staleAllowedSkips: [
      ...?expectations?.allowedSkips.keys.where(
        (name) => ran(name) && !skippedNames.contains(name),
      ),
    ],
  );

  if (total == null ||
      successful == null ||
      failed == null ||
      skipped == null) {
    result.errors.add(
      'patrol printed no complete test summary '
      '(Total/Successful/Failed/Skipped). A run killed before it could report '
      'must not be read as success.',
    );
    return result;
  }

  if (failed > 0) {
    result.errors.add(
      'patrol reported $failed failed test(s). Treated as a FAILURE here even '
      'if patrol exited 0.',
    );
  }

  // A test counted twice hides a test that never ran from every count check,
  // so each name must start and report once, allowlisted or not.
  final startCounts = <String, int>{};
  for (final name in started) {
    startCounts[name] = (startCounts[name] ?? 0) + 1;
  }
  startCounts.forEach((name, count) {
    if (count > 1) {
      result.errors.add(
        '$name started $count times. Each test must run once; a repeat can '
        'hide a test that never ran from the counts.',
      );
    }
  });
  outcomes.forEach((name, seen) {
    if (seen.length < 2) return;
    final both = seen.contains('passed') && seen.contains('skipped');
    result.errors.add(
      '$name ${both ? 'both passed and skipped, and ' : ''}reported '
      '${seen.length} results (${seen.join(', ')}). Each test must report '
      'once; a repeat can hide a test that never ran from the counts.',
    );
  });

  if (expectations != null) {
    if (total != expectations.tests) {
      result.errors.add(
        'patrol ran $total test(s), and this leg expects exactly '
        '${expectations.tests}. A test that was added, removed or never '
        'registered changes the count; update tool/patrol_expected_tests.json '
        'in the same change when that is intended.',
      );
    }
    if (skippedNames.length != skipped) {
      result.errors.add(
        'patrol counted $skipped skipped test(s) but named '
        '${skippedNames.length} of the $skipped skipped, so they cannot be '
        'checked against the allowlist. Treated as a FAILURE here.',
      );
    }
    for (final name in skippedNames) {
      if (!expectations.allowedSkips.containsKey(name)) {
        result.errors.add(
          'patrol skipped $name, which this leg does not allow. Make it run, '
          'or add it to allowed_skips in tool/patrol_expected_tests.json with '
          'the reason it cannot run here.',
        );
      }
    }
  } else if (total < minimumTests) {
    result.errors.add(
      'patrol executed $total test(s), expected at least $minimumTests. '
      'patrol reports a run that executed nothing as a clean pass, so a '
      'green result without this floor does not mean the tests ran.',
    );
  }

  final residue = result.unaccountedFor!;
  if (residue > 0) {
    final names = result.unreported;
    result.errors.add(
      '$residue test(s) started and never reported: '
      '$successful successful + $failed failed + $skipped skipped = '
      '${result.accountedFor}, but Total is $total. patrol leaves such a test '
      'in `start` status, which none of its three counters match '
      '(patrol_single_test_entry.dart:33), so it is invisible in the summary '
      'and `Failed: 0` masks it. Treated as a FAILURE here.'
      '${names.isEmpty ? ' patrol printed no lifecycle markers, so the '
                'name(s) could not be recovered; re-run with the test '
                'lifecycle visible.' : '\n  Lost: ${names.join('\n  Lost: ')}'}',
    );
  } else if (residue < 0) {
    result.errors.add(
      'patrol reported more results ($successful + $failed + $skipped) than '
      'tests it started ($total); the summary is inconsistent.',
    );
  }

  return result;
}

/// Renders [result] as GitHub Actions error annotations. Empty when the run
/// reconciles.
String formatFindings(PatrolTallyResult result) {
  if (result.errors.isEmpty) {
    return '';
  }
  return result.errors
      // An annotation is one line: GitHub drops everything after the first
      // newline, so fold the detail into it.
      .map((e) => '::error::${e.replaceAll('\n', '%0A')}')
      .join('\n');
}

/// Renders [result]'s stale allowlist entries as GitHub Actions warning
/// annotations. Empty when there are none.
String formatWarnings(PatrolTallyResult result) => result.staleAllowedSkips
    .map(
      (name) =>
          '::warning::$name is allowlisted as a skip for this leg but ran; '
          'remove it from tool/patrol_expected_tests.json.',
    )
    .join('\n');

Never _usage(String message) {
  stderr
    ..writeln(message)
    ..writeln(
      'usage: dart run tool/patrol_tally.dart <log-file> '
      '(--expectations <json> --leg <leg> | --minimum-tests <n>)',
    );
  exit(64);
}

void main(List<String> args) {
  if (args.isEmpty) {
    _usage('no log file given');
  }
  final logPath = args.first;
  String? option(String name) {
    final index = args.indexOf(name);
    if (index == -1) {
      return null;
    }
    if (index + 1 >= args.length) {
      _usage('$name needs a value');
    }
    return args[index + 1];
  }

  final minimumArg = option('--minimum-tests');
  final expectationsPath = option('--expectations');
  final leg = option('--leg');
  if ((expectationsPath == null) != (leg == null)) {
    _usage('--expectations and --leg go together');
  }
  if (expectationsPath != null && minimumArg != null) {
    _usage('--minimum-tests does not apply with --expectations');
  }
  final minimumTests = minimumArg == null ? 1 : int.tryParse(minimumArg);
  if (minimumTests == null) {
    _usage('--minimum-tests needs a whole number');
  }
  PatrolLegExpectations? expectations;
  if (expectationsPath != null) {
    try {
      expectations = PatrolLegExpectations.parse(
        jsonDecode(File(expectationsPath).readAsStringSync()),
        leg!,
      );
    } on Object catch (e) {
      _usage('cannot read leg "$leg" of $expectationsPath: $e');
    }
  }

  final file = File(logPath);
  if (!file.existsSync()) {
    stdout.writeln(
      '::error::patrol produced no log at $logPath, so the run cannot be '
      'reconciled.',
    );
    exit(1);
  }

  final result = reconcilePatrolTally(
    file.readAsStringSync(),
    minimumTests: minimumTests,
    expectations: expectations,
  );

  stdout.writeln(
    'patrol tally: Total=${result.total} Successful=${result.successful} '
    'Failed=${result.failed} Skipped=${result.skipped} '
    '(accounted for: ${result.accountedFor})',
  );

  if (result.skippedNames.isNotEmpty) {
    stdout.writeln('skipped: ${result.skippedNames.join(', ')}');
  }
  final warnings = formatWarnings(result);
  if (warnings.isNotEmpty) {
    stdout.writeln(warnings);
  }
  if (result.errors.isEmpty) {
    stdout.writeln('patrol tally reconciles: every started test reported.');
    return;
  }
  stdout.writeln(formatFindings(result));
  exit(1);
}
