// Checks that a `flutter test` run actually finished, from the JSON events it
// wrote with `--file-reporter json:<path>`, and fails the job when it did not.
//
// WHY THIS EXISTS
//
// `flutter test` exits 0 when it is sent SIGTERM mid-run. Measured with
// Flutter 3.47.6 on macOS: a two-test file whose second test was still running
// when the tool got SIGTERM printed "Some tests failed." and then exited 0. The
// macos job's integration step trusted that status. In PR #549 a stuck
// app_test.dart was killed and the step, and the job, went green.
//
// The json reporter writes a final `{"type":"done","success":...}` event only
// when the run completes, and a `testDone` for every test it started. A killed
// run has neither, whatever exit status the tool returns.
//
// Usage (CI):
//   dart run tool/flutter_test_tally.dart <json-file> --minimum-tests <n>
// Exits 1 and prints `::error::` annotations when the run did not complete.

import 'dart:convert';
import 'dart:io';

/// The outcome of checking one `flutter test` JSON event stream.
class FlutterTestTallyResult {
  FlutterTestTallyResult({
    required this.done,
    required this.success,
    required this.passed,
    required this.failed,
    required this.skipped,
    required this.unfinished,
    required this.errors,
  });

  /// Whether the stream contains the final `done` event.
  final bool done;

  /// `done.success`; null when there is no `done` event or it carried null.
  final bool? success;

  /// Visible tests (not the hidden "loading" ones) by result.
  final int passed;
  final int failed;
  final int skipped;

  /// Names of visible tests that started and never finished.
  final List<String> unfinished;

  final List<String> errors;

  int get completed => passed + failed + skipped;
}

/// Checks [jsonLines], the `--file-reporter json:` output of one run.
///
/// [minimumTests] is the number of visible tests the file must complete, so a
/// run that loaded nothing, or ran a smoke path by mistake, cannot pass.
FlutterTestTallyResult reconcileFlutterTestJson(
  String jsonLines, {
  required int minimumTests,
}) {
  final names = <int, String>{};
  final finished = <int>{};
  var done = false;
  bool? success;
  var passed = 0;
  var failed = 0;
  var skipped = 0;
  var unparsable = 0;

  for (final raw in const LineSplitter().convert(jsonLines)) {
    final line = raw.trim();
    if (line.isEmpty) {
      continue;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      // A killed process can leave a half-written last line.
      unparsable++;
      continue;
    }
    if (decoded is! Map<String, dynamic>) {
      continue;
    }
    switch (decoded['type']) {
      case 'testStart':
        final test = decoded['test'] as Map<String, dynamic>;
        names[test['id'] as int] = test['name'] as String? ?? '<unnamed>';
      case 'testDone':
        final id = decoded['testID'] as int;
        finished.add(id);
        if (decoded['hidden'] == true) {
          break;
        }
        if (decoded['skipped'] == true) {
          skipped++;
        } else if (decoded['result'] == 'success') {
          passed++;
        } else {
          failed++;
        }
      case 'done':
        done = true;
        success = decoded['success'] as bool?;
    }
  }

  final unfinished = [
    for (final entry in names.entries)
      if (!finished.contains(entry.key)) entry.value,
  ];

  final result = FlutterTestTallyResult(
    done: done,
    success: success,
    passed: passed,
    failed: failed,
    skipped: skipped,
    unfinished: unfinished,
    errors: [],
  );

  if (!done) {
    result.errors.add(
      'flutter test wrote no final "done" event, so the run did not complete '
      '(killed or crashed). flutter test can exit 0 when killed, so its exit '
      'status alone does not prove the tests ran.'
      '${unparsable > 0 ? ' $unparsable line(s) were cut off.' : ''}',
    );
  } else if (success != true) {
    result.errors.add(
      'flutter test reported success=$success in its "done" '
      'event.',
    );
  }
  if (unfinished.isNotEmpty) {
    result.errors.add(
      '${unfinished.length} test(s) started and never finished:\n'
      '  Unfinished: ${unfinished.join('\n  Unfinished: ')}',
    );
  }
  if (failed > 0) {
    result.errors.add('$failed test(s) failed.');
  }
  if (result.completed < minimumTests) {
    result.errors.add(
      'flutter test completed ${result.completed} test(s), expected at least '
      '$minimumTests.',
    );
  }
  return result;
}

/// Renders [result] as GitHub Actions error annotations. Empty when the run
/// completed.
String formatFindings(FlutterTestTallyResult result) {
  return result.errors
      .map((e) => '::error::${e.replaceAll('\n', '%0A')}')
      .join('\n');
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln(
      'usage: dart run tool/flutter_test_tally.dart <json-file> '
      '[--minimum-tests <n>]',
    );
    exit(64);
  }
  final path = args.first;
  var minimumTests = 1;
  final minIndex = args.indexOf('--minimum-tests');
  if (minIndex != -1 && minIndex + 1 < args.length) {
    minimumTests = int.parse(args[minIndex + 1]);
  }

  final file = File(path);
  if (!file.existsSync()) {
    stdout.writeln(
      '::error::flutter test wrote no JSON report at $path, so the run '
      'cannot be checked.',
    );
    exit(1);
  }

  final result = reconcileFlutterTestJson(
    file.readAsStringSync(),
    minimumTests: minimumTests,
  );
  stdout.writeln(
    'flutter test tally ($path): done=${result.done} '
    'success=${result.success} passed=${result.passed} '
    'failed=${result.failed} skipped=${result.skipped} '
    'unfinished=${result.unfinished.length}',
  );
  final findings = formatFindings(result);
  if (findings.isNotEmpty) {
    stdout.writeln(findings);
    exit(1);
  }
}
