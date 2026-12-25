// Checks an iOS patrol run against the .xcresult bundle xcodebuild wrote, and
// fails the job unless every test in it has a passing result.
//
// WHY THIS EXISTS
//
// patrol_plus prints its iOS "Test summary" from the simulator's unified log:
// `xcrun simctl spawn <udid> log stream` with no predicate, filtered for
// PATROL_LOG lines on the host. The unified log drops messages when its
// consumer falls behind, and on the 3-vCPU macos-26 runner it does. In run
// 51688884935 (ios light), xcodebuild printed "Executed 16 tests, with 0
// failures" while patrol printed "Total: 14, Successful: 13": two tests lost
// their opening line and one ("Back-Channel Logout") lost its closing line.
// tool/patrol_tally.dart, which reconciles patrol's printed summary, then
// failed a run that had passed.
//
// xcodebuild writes the result bundle itself, from XCTest, so nothing in it
// depends on the device log. This tool reads it with
// `xcrun xcresulttool get test-results summary` and `... tests` (Xcode 16+)
// and fails when:
//   - no bundle was written during this run, or more than one was;
//   - xcresulttool can't read it, or its JSON lacks a field;
//   - the bundle's result isn't "Passed", or any test failed;
//   - the summary's counts don't add up, or disagree with the test tree;
//   - a test case in the tree has no result;
//   - fewer than --minimum-tests tests passed.
//
// Usage (CI, through tool/run_tallied.sh xcresult):
//   dart run tool/xcresult_tally.dart --bundle-dir <dir> --newer <marker>
//       --minimum-tests <n> [--json-out <file>]
// Replaying saved xcresulttool output:
//   dart run tool/xcresult_tally.dart --summary-json <f> --tests-json <f>
//       --minimum-tests <n>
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
    required this.result,
    required this.total,
    required this.passed,
    required this.failed,
    required this.skipped,
    required this.expectedFailures,
    required this.cases,
    required this.errors,
  });

  /// The summary's fields; null when missing or of the wrong type.
  final String? result;
  final int? total;
  final int? passed;
  final int? failed;
  final int? skipped;
  final int? expectedFailures;

  /// Every `Test Case` node of the tree.
  final List<XcresultCase> cases;

  /// Reasons the run must not be treated as green. Empty means it passed.
  final List<String> errors;

  Map<String, Object?> toJson() => {
    'schema': 'oidc.xcresult_tally/1',
    'result': result,
    'totalTestCount': total,
    'passedTests': passed,
    'failedTests': failed,
    'skippedTests': skipped,
    'expectedFailures': expectedFailures,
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

/// Checks the JSON of `xcresulttool get test-results summary` ([summary]) and
/// `... tests` ([tests]).
///
/// [minimumTests] is how many tests must pass (an expected failure counts as
/// a pass, a skip doesn't), so a run that registered nothing can't pass.
XcresultTallyResult reconcileXcresult(
  Object? summary,
  Object? tests, {
  required int minimumTests,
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
  final result = resultValue is String ? resultValue : null;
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

  if (result != _passed) {
    errors.add('the xcresult result is ${result ?? 'missing'}, not Passed.');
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

  final passing = cases
      .where((c) => c.result == _passed || c.result == _expectedFailure)
      .length;
  if (passing < minimumTests) {
    errors.add(
      'the xcresult bundle has $passing passing test(s), expected at least '
      '$minimumTests.',
    );
  }

  return XcresultTallyResult(
    result: result,
    total: total,
    passed: passed,
    failed: failed,
    skipped: skipped,
    expectedFailures: expected,
    cases: cases,
    errors: errors,
  );
}

/// The `.xcresult` directories directly in [dir] modified after [newer].
List<Directory> findBundles(Directory dir, DateTime newer) {
  if (!dir.existsSync()) {
    return [];
  }
  return [
    for (final entity in dir.listSync(followLinks: false))
      if (entity is Directory &&
          entity.path.endsWith('.xcresult') &&
          entity.statSync().modified.isAfter(newer))
        entity,
  ]..sort((a, b) => a.path.compareTo(b.path));
}

/// Renders [result] as GitHub Actions error annotations. Empty when it passed.
String formatFindings(XcresultTallyResult result) {
  return result.errors
      .map((e) => '::error::${e.replaceAll('\n', '%0A')}')
      .join('\n');
}

/// A Markdown table of the test cases, for `$GITHUB_STEP_SUMMARY`.
String formatStepSummary(XcresultTallyResult result, String bundle) {
  final buffer = StringBuffer()
    ..writeln('### iOS tests (${bundle.split('/').last})')
    ..writeln()
    ..writeln(
      'Result **${result.result}**: ${result.passed} passed, '
      '${result.failed} failed, ${result.skipped} skipped, '
      '${result.expectedFailures} expected failures, '
      '${result.total} total.',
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
      '--newer <marker> --minimum-tests <n> [--json-out <file>]\n'
      '       dart run tool/xcresult_tally.dart --summary-json <file> '
      '--tests-json <file> --minimum-tests <n> [--json-out <file>]',
    );
  exit(64);
}

Never _fail(String message) {
  stdout.writeln('::error::${message.replaceAll('\n', '%0A')}');
  exit(1);
}

/// Runs `xcrun xcresulttool get test-results <what>` on [bundle] and decodes
/// its JSON. Fails the run when the tool fails or prints something else.
Object? _xcresulttool(String what, String bundle) {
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
    _fail('could not run xcresulttool: $e');
  }
  if (run.exitCode != 0) {
    _fail(
      'xcresulttool get test-results $what exited ${run.exitCode} on '
      '$bundle:\n${run.stderr}',
    );
  }
  try {
    return jsonDecode(run.stdout as String);
  } on FormatException catch (e) {
    _fail('xcresulttool get test-results $what printed no JSON: $e');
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
    'newer',
    'summary-json',
    'tests-json',
    'minimum-tests',
    'json-out',
  };
  final unknown = options.keys.where((k) => !known.contains(k));
  if (unknown.isNotEmpty) {
    _usage('unknown option(s): ${unknown.join(', ')}');
  }
  final minimumTests = int.tryParse(options['minimum-tests'] ?? '');
  if (minimumTests == null) {
    _usage('--minimum-tests needs a whole number');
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
    summary = jsonDecode(File(summaryPath).readAsStringSync());
    tests = jsonDecode(File(testsPath).readAsStringSync());
    bundleName = summaryPath;
  } else {
    final dir = options['bundle-dir'];
    final marker = options['newer'];
    if (dir == null || marker == null) {
      _usage('--bundle-dir and --newer are required');
    }
    final markerFile = File(marker);
    if (!markerFile.existsSync()) {
      _usage('no marker file at $marker');
    }
    final bundles = findBundles(Directory(dir), markerFile.lastModifiedSync());
    if (bundles.isEmpty) {
      _fail(
        'no .xcresult bundle was written to $dir during this run, so the '
        'run cannot be checked (did xcodebuild run at all?).',
      );
    }
    if (bundles.length > 1) {
      _fail(
        '${bundles.length} .xcresult bundles were written to $dir during this '
        'run; expected one:\n${bundles.map((b) => b.path).join('\n')}',
      );
    }
    bundleName = bundles.single.path;
    summary = _xcresulttool('summary', bundleName);
    tests = _xcresulttool('tests', bundleName);
  }

  final result = reconcileXcresult(summary, tests, minimumTests: minimumTests);
  final jsonOut = options['json-out'];
  if (jsonOut != null) {
    File(jsonOut)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        const JsonEncoder.withIndent(
          '  ',
        ).convert({'bundle': bundleName, ...result.toJson()}),
      );
  }
  final stepSummary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (stepSummary != null && stepSummary.isNotEmpty) {
    File(stepSummary).writeAsStringSync(
      formatStepSummary(result, bundleName),
      mode: FileMode.append,
    );
  }
  stdout.writeln(
    'xcresult tally ($bundleName): result=${result.result} '
    'total=${result.total} passed=${result.passed} failed=${result.failed} '
    'skipped=${result.skipped} expectedFailures=${result.expectedFailures} '
    'cases=${result.cases.length}',
  );
  final findings = formatFindings(result);
  if (findings.isNotEmpty) {
    stdout.writeln(findings);
    exit(1);
  }
  stdout.writeln('xcresult tally passes: every test in the bundle passed.');
}
