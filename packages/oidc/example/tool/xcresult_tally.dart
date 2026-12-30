// Checks an iOS patrol run against the .xcresult bundle xcodebuild wrote, and
// fails the job unless every expected test ran and passed.
//
// WHY THIS EXISTS
//
// patrol_plus prints its iOS "Test summary" from the unified log it follows
// during the run (the host's whole `log stream` in patrol_cli_plus 5.5.2,
// `simctl spawn <udid> log stream` from 5.6.0), picking out PATROL_LOG lines.
// That stream drops messages when its reader falls behind, and on the 3-vCPU
// macos-26 runner it does. In run 51688884935 (ios light), xcodebuild printed
// "Executed 16 tests, with 0 failures" while patrol printed "Total: 14,
// Successful: 13": two tests lost their opening line and one ("Back-Channel
// Logout") lost its closing line. The gate of that time, which reconciled
// patrol's printed summary, then failed a run that had passed.
//
// xcodebuild writes the result bundle itself, from XCTest, so nothing in it
// depends on the device log. This tool reads it with
// `xcrun xcresulttool get test-results summary` and `... tests` (Xcode 16+)
// and checks it against tool/ios_expected_tests.json for the leg:
//   - exactly one bundle was written during this run (bundles that were in
//     --bundle-dir before the run, listed in --preexisting, don't count);
//   - the bundle holds exactly the leg's expected number of test cases, so a
//     test that never ran fails the job;
//   - every case passed. A skip or an expected failure passes only when the
//     leg allowlists that test, with a reason. An allowlisted test that
//     passed instead is reported as stale, not failed;
//   - the bundle's result is "Passed" and its summary agrees with the tree.
//
// The verdict is written to --json-out on every exit path (schema
// oidc.xcresult_tally/1). Its `result` is "passed", "failed", or what stopped
// the check: "no_bundle", "multiple_bundles", "xcresulttool_failed",
// "parse_error", "bad_expectations".
//
// Usage (CI, through tool/run_tallied.sh xcresult):
//   dart run tool/xcresult_tally.dart --bundle-dir <dir> --preexisting <file>
//       --expectations <json> --leg <name> [--json-out <file>]
// Replaying saved xcresulttool output:
//   dart run tool/xcresult_tally.dart --summary-json <f> --tests-json <f>
//       --expectations <json> --leg <name> [--json-out <file>]
// Exits 1 with `::error::` annotations when the run doesn't pass, 64 on bad
// arguments.

import 'dart:convert';
import 'dart:io';

/// Test results xcresulttool reports. "unknown" and anything else mean the
/// test has no result.
const _passed = 'Passed';
const _failed = 'Failed';
const _skipped = 'Skipped';
const _expectedFailure = 'Expected Failure';

const schema = 'oidc.xcresult_tally/1';
const expectationsSchema = 'oidc.ios_expected_tests/1';

/// What one leg of the iOS job must produce.
class LegExpectations {
  LegExpectations({
    required this.tests,
    this.allowedSkips = const {},
    this.allowedExpectedFailures = const {},
    this.requiredTests = const [],
  });

  /// Reads leg [leg] of the JSON in [json] (tool/ios_expected_tests.json).
  /// Throws [FormatException] when it isn't there or isn't well formed.
  factory LegExpectations.parse(Object? json, String leg) {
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
    Map<String, String> reasons(String key) {
      final value = entry[key] ?? <String, dynamic>{};
      if (value is! Map<String, dynamic> ||
          value.values.any((r) => r is! String || r.trim().isEmpty)) {
        throw FormatException(
          'leg "$leg": "$key" must map test identifiers to reasons',
        );
      }
      return value.cast<String, String>();
    }

    final required = entry['required_tests'] ?? <Object?>[];
    if (required is! List ||
        required.any((t) => t is! String || t.trim().isEmpty) ||
        required.toSet().length != required.length) {
      throw FormatException(
        'leg "$leg": "required_tests" must list distinct test identifiers',
      );
    }

    return LegExpectations(
      tests: tests,
      allowedSkips: reasons('allowed_skips'),
      allowedExpectedFailures: reasons('allowed_expected_failures'),
      requiredTests: required.cast<String>(),
    );
  }

  /// How many test cases the bundle must hold.
  final int tests;

  /// Test identifier (`<class>/<method>`) -> why it may skip.
  final Map<String, String> allowedSkips;

  /// Test identifier -> why it may end as an expected failure.
  final Map<String, String> allowedExpectedFailures;

  /// Test identifiers that must be in the bundle and pass. The count can't
  /// tell a lost test from a placeholder that stands in for it.
  final List<String> requiredTests;
}

/// One test case from the `tests` tree.
class XcresultCase {
  XcresultCase(this.name, this.result);

  /// `nodeIdentifier` (`<class>/<method>`), or `name` when it has none.
  final String name;

  /// The `result` string, or null when the node has none.
  final String? result;

  Map<String, Object?> toJson() => {'name': name, 'result': result};
}

/// The outcome of checking one result bundle.
class XcresultTallyResult {
  XcresultTallyResult({
    required this.bundleResult,
    required this.total,
    required this.passed,
    required this.failed,
    required this.skipped,
    required this.expectedFailures,
    required this.cases,
    required this.expectations,
    required this.errors,
    required this.staleAllowedSkips,
    required this.staleAllowedExpectedFailures,
    this.runnerHungBeforeTests = false,
  });

  /// The summary's fields; null when missing or of the wrong type.
  final String? bundleResult;
  final int? total;
  final int? passed;
  final int? failed;
  final int? skipped;
  final int? expectedFailures;

  /// Every `Test Case` node of the tree.
  final List<XcresultCase> cases;

  final LegExpectations expectations;

  /// Reasons the run must not be treated as green. Empty means it passed.
  final List<String> errors;

  /// Whether XCTest's runner hung before it reached the tests, so none
  /// started: the bundle's only case is the error itself. The job then says so
  /// in a step of its own, which tool/ci/apple_queue.py reads.
  final bool runnerHungBeforeTests;

  /// Allowlisted tests that didn't skip (or didn't fail as expected). Not an
  /// error: the allowlist entry is out of date.
  final List<String> staleAllowedSkips;
  final List<String> staleAllowedExpectedFailures;

  Map<String, Object?> toJson() => {
    'result': errors.isEmpty ? 'passed' : 'failed',
    'bundle_result': bundleResult,
    'totalTestCount': total,
    'passedTests': passed,
    'failedTests': failed,
    'skippedTests': skipped,
    'expectedFailures': expectedFailures,
    'expected_tests': expectations.tests,
    'allowed_skips': expectations.allowedSkips.length,
    'allowed_expected_failures': expectations.allowedExpectedFailures.length,
    'required_tests': expectations.requiredTests.length,
    'stale_allowed_skip': staleAllowedSkips,
    'stale_allowed_expected_failure': staleAllowedExpectedFailures,
    'runner_hung_before_tests': runnerHungBeforeTests,
    'cases': [for (final c in cases) c.toJson()],
    'errors': errors,
  };
}

/// Collects the `Test Case` nodes under [nodes]. What hangs under a test case
/// (repetitions, failure messages) belongs to it and isn't visited.
void _collectCases(Object? nodes, List<XcresultCase> into) {
  if (nodes is! List) {
    return;
  }
  for (final node in nodes) {
    if (node is! Map<String, dynamic>) {
      continue;
    }
    if (node['nodeType'] == 'Test Case') {
      final id = node['nodeIdentifier'] ?? node['name'] ?? '<unnamed>';
      final result = node['result'];
      into.add(XcresultCase('$id', result is String ? result : null));
    } else {
      _collectCases(node['children'], into);
    }
  }
}

String _firstLine(Object? text) => '${text ?? ''}'.split('\n').first;

/// XCTest's failure text for a runner that never connected.
const _runnerHung = 'The test runner hung before establishing connection';

/// Checks the JSON of `xcresulttool get test-results summary` ([summary]) and
/// `... tests` ([tests]) against [expectations].
XcresultTallyResult reconcileXcresult(
  Object? summary,
  Object? tests, {
  required LegExpectations expectations,
}) {
  final errors = <String>[];
  final s = summary is Map<String, dynamic> ? summary : <String, dynamic>{};
  if (summary is! Map<String, dynamic>) {
    errors.add('the xcresult summary is not a JSON object.');
  }
  int? count(String key) {
    final value = s[key];
    if (value is int) {
      return value;
    }
    if (summary is Map<String, dynamic>) {
      errors.add('the xcresult summary has no integer "$key".');
    }
    return null;
  }

  final resultValue = s['result'];
  final bundleResult = resultValue is String ? resultValue : null;
  final total = count('totalTestCount');
  final passed = count('passedTests');
  final failed = count('failedTests');
  final skipped = count('skippedTests');
  final expected = count('expectedFailures');

  final cases = <XcresultCase>[];
  if (tests is Map<String, dynamic> && tests['testNodes'] is List) {
    _collectCases(tests['testNodes'], cases);
  } else {
    errors.add('the xcresult test tree has no "testNodes" list.');
  }

  if (bundleResult != _passed) {
    errors.add(
      'the xcresult result is ${bundleResult ?? 'missing'}, not Passed.',
    );
  }

  final failures = s['testFailures'];
  final failedCases = [
    for (final c in cases)
      if (c.result == _failed) c.name,
  ];
  if ((failed ?? 0) > 0 || failedCases.isNotEmpty) {
    final lines = <String>[
      if (failures is List)
        for (final f in failures)
          if (f is Map<String, dynamic>)
            '${f['testName'] ?? '<unnamed>'}: ${_firstLine(f['failureText'])}',
    ];
    errors.add(
      '${failed ?? failedCases.length} test(s) failed:\n  '
      '${(lines.isNotEmpty ? lines : failedCases).join('\n  ')}',
    );
  }

  final unexpectedSkips = [
    for (final c in cases)
      if (c.result == _skipped &&
          !expectations.allowedSkips.containsKey(c.name))
        c.name,
  ];
  if (unexpectedSkips.isNotEmpty) {
    errors.add(
      '${unexpectedSkips.length} test(s) skipped without an entry in '
      'allowed_skips:\n  ${unexpectedSkips.join('\n  ')}',
    );
  }
  final unexpectedExpectedFailures = [
    for (final c in cases)
      if (c.result == _expectedFailure &&
          !expectations.allowedExpectedFailures.containsKey(c.name))
        c.name,
  ];
  if (unexpectedExpectedFailures.isNotEmpty) {
    errors.add(
      '${unexpectedExpectedFailures.length} test(s) ended as an expected '
      'failure without an entry in allowed_expected_failures:\n  '
      '${unexpectedExpectedFailures.join('\n  ')}',
    );
  }

  final noResult = [
    for (final c in cases)
      if (c.result != _passed &&
          c.result != _failed &&
          c.result != _skipped &&
          c.result != _expectedFailure)
        '${c.name} (${c.result ?? 'no result'})',
  ];
  if (noResult.isNotEmpty) {
    errors.add(
      '${noResult.length} test case(s) have no result:\n  '
      '${noResult.join('\n  ')}',
    );
  }

  if (total != null &&
      passed != null &&
      failed != null &&
      skipped != null &&
      expected != null) {
    final sum = passed + failed + skipped + expected;
    if (sum != total) {
      errors.add(
        'the xcresult summary does not add up: $passed passed + $failed '
        'failed + $skipped skipped + $expected expected failures = $sum, '
        'but totalTestCount is $total.',
      );
    }
    if (cases.length != total) {
      errors.add(
        'the xcresult test tree has ${cases.length} test case(s), but the '
        'summary counts $total.',
      );
    }
  }

  final resultOf = {for (final c in cases) c.name: c.result};
  final unmetRequired = [
    for (final name in expectations.requiredTests)
      if (resultOf[name] != _passed)
        '$name (${resultOf.containsKey(name) ? resultOf[name] ?? 'no result' : 'not in the bundle'})',
  ];
  if (unmetRequired.isNotEmpty) {
    errors.add(
      '${unmetRequired.length} required test(s) did not pass:\n  '
      '${unmetRequired.join('\n  ')}',
    );
  }

  if (cases.length != expectations.tests) {
    errors.add(
      'the xcresult bundle has ${cases.length} test case(s); this leg expects '
      '${expectations.tests} (tool/ios_expected_tests.json). A test that '
      'never ran, or one added without updating the file, fails here.',
    );
  }

  final runnerHung =
      total == 1 &&
      passed == 0 &&
      failed == 1 &&
      cases.length == 1 &&
      cases.single.name.endsWith('encountered an error') &&
      failures is List &&
      failures.length == 1 &&
      failures.single is Map &&
      _firstLine(
        (failures.single as Map)['failureText'],
      ).startsWith(_runnerHung);

  final byName = {for (final c in cases) c.name: c.result};
  return XcresultTallyResult(
    runnerHungBeforeTests: runnerHung,
    bundleResult: bundleResult,
    total: total,
    passed: passed,
    failed: failed,
    skipped: skipped,
    expectedFailures: expected,
    cases: cases,
    expectations: expectations,
    errors: errors,
    staleAllowedSkips: [
      for (final name in expectations.allowedSkips.keys)
        if (byName[name] != _skipped) name,
    ],
    staleAllowedExpectedFailures: [
      for (final name in expectations.allowedExpectedFailures.keys)
        if (byName[name] != _expectedFailure) name,
    ],
  );
}

/// The `.xcresult` directories directly in [dir] whose names aren't in
/// [preexisting]: the bundles this run wrote.
List<Directory> findNewBundles(Directory dir, Set<String> preexisting) {
  if (!dir.existsSync()) {
    return [];
  }
  return [
    for (final entity in dir.listSync(followLinks: false))
      if (entity is Directory &&
          entity.path.endsWith('.xcresult') &&
          !preexisting.contains(
            entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
          ))
        entity,
  ]..sort((a, b) => a.path.compareTo(b.path));
}

/// Renders [errors] as GitHub Actions error annotations.
String formatFindings(List<String> errors) {
  return errors.map((e) => '::error::${e.replaceAll('\n', '%0A')}').join('\n');
}

/// A Markdown table of the test cases, for `$GITHUB_STEP_SUMMARY`.
String formatStepSummary(XcresultTallyResult result, String bundle) {
  final buffer = StringBuffer()
    ..writeln('### iOS tests (${bundle.split('/').last})')
    ..writeln()
    ..writeln(
      'Bundle result **${result.bundleResult}**: ${result.passed} passed, '
      '${result.failed} failed, ${result.skipped} skipped, '
      '${result.expectedFailures} expected failures, ${result.total} total; '
      '${result.expectations.tests} expected.',
    )
    ..writeln()
    ..writeln('| Test | Result |')
    ..writeln('| --- | --- |');
  for (final c in result.cases) {
    buffer.writeln('| ${c.name.replaceAll('|', r'\|')} | ${c.result} |');
  }
  return buffer.toString();
}

Never _usage(String message) {
  stderr
    ..writeln(message)
    ..writeln(
      'usage: dart run tool/xcresult_tally.dart --bundle-dir <dir> '
      '--preexisting <file> --expectations <json> --leg <name> '
      '[--json-out <file>]\n'
      '       dart run tool/xcresult_tally.dart --summary-json <file> '
      '--tests-json <file> --expectations <json> --leg <name> '
      '[--json-out <file>]',
    );
  exit(64);
}

void _writeJson(String? path, Map<String, Object?> body) {
  if (path == null) {
    return;
  }
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({'schema': schema, ...body}),
    );
}

/// Fails the run before a bundle could be checked, with [code] as the JSON's
/// `result`.
Never _stop(String? jsonOut, String code, String message, {String? bundle}) {
  _writeJson(jsonOut, {
    'result': code,
    'bundle': ?bundle,
    'errors': [message],
  });
  stdout.writeln(formatFindings([message]));
  exit(1);
}

/// Runs `xcrun xcresulttool get test-results <what>` on [bundle] and decodes
/// its JSON.
Object? _xcresulttool(String what, String bundle, String? jsonOut) {
  final ProcessResult run;
  try {
    run = Process.runSync('xcrun', [
      'xcresulttool',
      'get',
      'test-results',
      what,
      '--path',
      bundle,
      '--compact',
    ]);
  } on ProcessException catch (e) {
    _stop(
      jsonOut,
      'xcresulttool_failed',
      'could not run xcresulttool: $e',
      bundle: bundle,
    );
  }
  if (run.exitCode != 0) {
    _stop(
      jsonOut,
      'xcresulttool_failed',
      'xcresulttool get test-results $what exited ${run.exitCode} on '
          '$bundle:\n${run.stderr}',
      bundle: bundle,
    );
  }
  try {
    return jsonDecode(run.stdout as String);
  } on FormatException catch (e) {
    _stop(
      jsonOut,
      'parse_error',
      'xcresulttool get test-results $what printed no JSON: $e',
      bundle: bundle,
    );
  }
}

Object? _readJson(String path, String? jsonOut) {
  try {
    return jsonDecode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    _stop(jsonOut, 'parse_error', 'could not read $path: ${e.message}');
  } on FormatException catch (e) {
    _stop(jsonOut, 'parse_error', '$path is not JSON: $e');
  }
}

void main(List<String> args) {
  final options = <String, String>{};
  for (var i = 0; i < args.length; i += 2) {
    if (!args[i].startsWith('--') || i + 1 >= args.length) {
      _usage('bad argument: ${args[i]}');
    }
    options[args[i].substring(2)] = args[i + 1];
  }
  const known = {
    'bundle-dir',
    'preexisting',
    'summary-json',
    'tests-json',
    'expectations',
    'leg',
    'json-out',
  };
  final unknown = options.keys.where((k) => !known.contains(k));
  if (unknown.isNotEmpty) {
    _usage('unknown option(s): ${unknown.join(', ')}');
  }
  final jsonOut = options['json-out'];
  final expectationsPath = options['expectations'];
  final leg = options['leg'];
  if (expectationsPath == null || leg == null) {
    _usage('--expectations and --leg are required');
  }
  final LegExpectations expectations;
  try {
    expectations = LegExpectations.parse(
      jsonDecode(File(expectationsPath).readAsStringSync()),
      leg,
    );
  } on Object catch (e) {
    _stop(jsonOut, 'bad_expectations', '$expectationsPath: $e');
  }

  final Object? summary;
  final Object? tests;
  final String bundleName;
  if (options.containsKey('summary-json') ||
      options.containsKey('tests-json')) {
    final summaryPath = options['summary-json'];
    final testsPath = options['tests-json'];
    if (summaryPath == null || testsPath == null) {
      _usage('--summary-json and --tests-json go together');
    }
    summary = _readJson(summaryPath, jsonOut);
    tests = _readJson(testsPath, jsonOut);
    bundleName = summaryPath;
  } else {
    final dir = options['bundle-dir'];
    final preexistingPath = options['preexisting'];
    if (dir == null || preexistingPath == null) {
      _usage('--bundle-dir and --preexisting are required');
    }
    final preexistingFile = File(preexistingPath);
    if (!preexistingFile.existsSync()) {
      _usage('no file at $preexistingPath');
    }
    final preexisting = const LineSplitter()
        .convert(preexistingFile.readAsStringSync())
        .where((l) => l.isNotEmpty)
        .toSet();
    final bundles = findNewBundles(Directory(dir), preexisting);
    if (bundles.isEmpty) {
      _stop(
        jsonOut,
        'no_bundle',
        'no .xcresult bundle was written to $dir during this run, so the '
            'run cannot be checked (did xcodebuild run at all?).',
      );
    }
    if (bundles.length > 1) {
      _stop(
        jsonOut,
        'multiple_bundles',
        '${bundles.length} .xcresult bundles were written to $dir during '
            'this run; expected one:\n${bundles.map((b) => b.path).join('\n')}',
      );
    }
    bundleName = bundles.single.path;
    summary = _xcresulttool('summary', bundleName, jsonOut);
    tests = _xcresulttool('tests', bundleName, jsonOut);
  }

  final result = reconcileXcresult(summary, tests, expectations: expectations);
  _writeJson(jsonOut, {'bundle': bundleName, 'leg': leg, ...result.toJson()});
  final stepSummary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (stepSummary != null && stepSummary.isNotEmpty) {
    File(stepSummary).writeAsStringSync(
      formatStepSummary(result, bundleName),
      mode: FileMode.append,
    );
  }
  stdout.writeln(
    'xcresult tally ($bundleName, leg $leg): '
    'bundle_result=${result.bundleResult} total=${result.total} '
    'expected=${expectations.tests} passed=${result.passed} '
    'failed=${result.failed} skipped=${result.skipped} '
    'expectedFailures=${result.expectedFailures} cases=${result.cases.length}',
  );
  for (final name in result.staleAllowedSkips) {
    stdout.writeln(
      '::warning::$name is in allowed_skips for leg $leg but did not skip; '
      'remove the entry if it no longer needs to.',
    );
  }
  for (final name in result.staleAllowedExpectedFailures) {
    stdout.writeln(
      '::warning::$name is in allowed_expected_failures for leg $leg but did '
      'not end as an expected failure.',
    );
  }
  final stepOutput = Platform.environment['GITHUB_OUTPUT'];
  if (result.runnerHungBeforeTests &&
      stepOutput != null &&
      stepOutput.isNotEmpty) {
    File(stepOutput).writeAsStringSync(
      'runner_hung_before_tests=true\n',
      mode: FileMode.append,
    );
  }
  if (result.errors.isNotEmpty) {
    stdout.writeln(formatFindings(result.errors));
    exit(1);
  }
  stdout.writeln(
    'xcresult tally passes: all ${expectations.tests} expected tests ran and '
    'passed.',
  );
}
