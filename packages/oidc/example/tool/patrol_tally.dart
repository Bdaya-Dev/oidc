// Holds one patrol run to its CI leg, from the file `patrol_plus test
// --results-json` wrote (schema patrol.test_results/1), and fails the job when
// they disagree.
//
// The leg (tool/patrol_expected_tests.json) says how many tests must run and
// which of them may skip, by name and with a reason. Exactly that many ran,
// each once, none failed or was left unfinished, and every skipped test is one
// the leg allows. An allowlisted test that ran is reported as stale with a
// warning, so the list can't rot.
//
// The exact count matters: the outcomes of a `patrol-log` file (web without a
// Playwright report) come from a log that can drop lines, so a test can be
// missing from it altogether.
//
// Usage (CI):
//   dart run tool/patrol_tally.dart <results.json> \
//     --expectations tool/patrol_expected_tests.json --leg <leg>
// Exits 1 and prints `::error::` annotations when the run does not pass,
// including when there is no results file, and 64 on a usage error or an
// expectations file that doesn't fit.

import 'dart:convert';
import 'dart:io';

const expectationsSchema = 'oidc.patrol_expected_tests/1';

/// The schema of patrol's results file.
const resultsSchema = 'patrol.test_results/1';

/// Where patrol says the outcomes of a results file come from.
const _knownSources = {
  'app-service',
  'playwright',
  'patrol-log',
  'device-log',
  'xcresult',
};

const _statuses = ['passed', 'failed', 'skipped', 'unfinished'];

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

  /// How many tests the run must report.
  final int tests;

  /// Test name, with its file (`app_test <name>`) -> why it may skip.
  final Map<String, String> allowedSkips;
}

/// One test of a results file.
typedef PatrolTest = ({String name, String status});

/// The outcome of checking one patrol run.
class PatrolTallyResult {
  PatrolTallyResult({
    this.tests = const [],
    this.source,
    this.errors = const [],
    this.staleAllowedSkips = const [],
  });

  /// The tests of the results file, in its order.
  final List<PatrolTest> tests;

  /// The file's `source`.
  final String? source;

  /// Why this run must not be treated as green. Empty means it passes.
  final List<String> errors;

  /// Allowlisted skips that ran instead. Not an error; the entry is stale.
  final List<String> staleAllowedSkips;

  /// The names of the tests with [status].
  List<String> named(String status) => [
    for (final t in tests)
      if (t.status == status) t.name,
  ];
}

/// Checks [content], the results file of one `patrol_plus test` run, against
/// [expectations].
PatrolTallyResult checkPatrolResults(
  String content, {
  required PatrolLegExpectations expectations,
}) {
  PatrolTallyResult unreadable(String why) =>
      PatrolTallyResult(errors: ["patrol's results file cannot be read: $why"]);

  final Object? json;
  try {
    json = jsonDecode(content);
  } on FormatException catch (e) {
    return unreadable('not JSON (${e.message})');
  }
  if (json is! Map<String, dynamic> || json['schema'] != resultsSchema) {
    return unreadable('not a $resultsSchema document');
  }
  final entries = json['tests'];
  if (entries is! List) {
    return unreadable('"tests" is not a list');
  }
  final tests = <PatrolTest>[];
  for (final entry in entries) {
    if (entry case {
      'name': final String name,
      'status': final String status,
    } when _statuses.contains(status)) {
      tests.add((name: name, status: status));
    } else {
      return unreadable('unknown test entry $entry');
    }
  }

  final source = json['source'];
  final errors = <String>[];
  final result = PatrolTallyResult(
    tests: tests,
    source: source is String ? source : null,
    errors: errors,
    staleAllowedSkips: [
      for (final t in tests)
        if (t.status == 'passed' &&
            expectations.allowedSkips.containsKey(t.name))
          t.name,
    ],
  );

  if (!_knownSources.contains(source)) {
    errors.add('the results file has an unknown "source": $source');
  }
  final counts = {
    'total': tests.length,
    for (final status in _statuses) status: result.named(status).length,
  };
  for (final MapEntry(:key, value: counted) in counts.entries) {
    if (json[key] != counted) {
      errors.add(
        'the results file says "$key": ${json[key]} but lists $counted',
      );
    }
  }
  if (tests.length != expectations.tests) {
    errors.add(
      'patrol reported ${tests.length} test(s), and this leg expects exactly '
      '${expectations.tests}. A test that was added, removed or lost changes '
      'the count; update tool/patrol_expected_tests.json in the same change '
      'when that is intended.',
    );
  }
  for (final name in result.named('failed')) {
    errors.add('patrol reported a failed test: $name');
  }
  for (final name in result.named('unfinished')) {
    errors.add('a test started and never finished: $name');
  }
  final seen = <String>{};
  for (final t in tests) {
    if (!seen.add(t.name)) {
      errors.add(
        '${t.name} is reported more than once. A repeat can hide a test that '
        'never ran from the count.',
      );
    }
  }
  for (final name in result.named('skipped')) {
    if (!expectations.allowedSkips.containsKey(name)) {
      errors.add(
        'patrol skipped $name, which this leg does not allow. Make it run, or '
        'add it to allowed_skips in tool/patrol_expected_tests.json with the '
        'reason it cannot run here.',
      );
    }
  }
  return result;
}

/// Renders [result] as GitHub Actions error annotations. Empty when the run
/// passes.
String formatFindings(PatrolTallyResult result) => result.errors
    // An annotation is one line: GitHub drops everything after the first
    // newline, so fold the detail into it.
    .map((e) => '::error::${e.replaceAll('\n', '%0A')}')
    .join('\n');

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
      'usage: dart run tool/patrol_tally.dart <results.json> '
      '--expectations <json> --leg <leg>',
    );
  exit(64);
}

void main(List<String> args) {
  if (args.isEmpty) {
    _usage('no results file given');
  }
  final resultsPath = args.first;
  String option(String name) {
    final index = args.indexOf(name);
    if (index == -1 || index + 1 >= args.length) {
      _usage('$name needs a value');
    }
    return args[index + 1];
  }

  final expectationsPath = option('--expectations');
  final leg = option('--leg');
  final PatrolLegExpectations expectations;
  try {
    expectations = PatrolLegExpectations.parse(
      jsonDecode(File(expectationsPath).readAsStringSync()),
      leg,
    );
  } on Object catch (e) {
    _usage('cannot read leg "$leg" of $expectationsPath: $e');
  }

  final file = File(resultsPath);
  if (!file.existsSync()) {
    stdout.writeln(
      '::error::patrol wrote no results file at $resultsPath, so the run '
      'did not complete.',
    );
    exit(1);
  }

  final result = checkPatrolResults(
    file.readAsStringSync(),
    expectations: expectations,
  );

  stdout.writeln(
    'patrol tally: Total=${result.tests.length} '
    'Passed=${result.named('passed').length} '
    'Failed=${result.named('failed').length} '
    'Skipped=${result.named('skipped').length} '
    'Unfinished=${result.named('unfinished').length} '
    '(source: ${result.source})',
  );
  final skipped = result.named('skipped');
  if (skipped.isNotEmpty) {
    stdout.writeln('skipped: ${skipped.join(', ')}');
  }
  final warnings = formatWarnings(result);
  if (warnings.isNotEmpty) {
    stdout.writeln(warnings);
  }
  if (result.errors.isEmpty) {
    stdout.writeln('patrol tally passes.');
    return;
  }
  stdout.writeln(formatFindings(result));
  exit(1);
}
