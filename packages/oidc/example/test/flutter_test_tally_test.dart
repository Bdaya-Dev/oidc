// JSON fixtures are split across adjacent string literals on purpose.
// ignore_for_file: missing_whitespace_between_adjacent_strings
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

import '../tool/flutter_test_tally.dart';

// Event shapes as `flutter test --file-reporter json:<path>` writes them
// (Flutter 3.47.6). The hidden "loading" test is how the runner reports
// loading a file; it never counts as a test.
const _loading =
    '{"test":{"id":1,"name":"loading /x/app_test.dart","suiteID":0,'
    '"groupIDs":[]},"type":"testStart","time":0}\n'
    '{"testID":1,"result":"success","skipped":false,"hidden":true,'
    '"type":"testDone","time":10}\n';

String _test(int id, String name, {String result = 'success', bool? skipped}) =>
    '{"test":{"id":$id,"name":"$name","suiteID":0,"groupIDs":[2]},'
    '"type":"testStart","time":20}\n'
    '{"testID":$id,"result":"$result","skipped":${skipped ?? false},'
    '"hidden":false,"type":"testDone","time":30}\n';

String _started(int id, String name) =>
    '{"test":{"id":$id,"name":"$name","suiteID":0,"groupIDs":[2]},'
    '"type":"testStart","time":40}\n';

const _doneOk = '{"success":true,"type":"done","time":50}\n';

void main() {
  group('reconcileFlutterTestJson', () {
    test('accepts a completed run', () {
      final result = reconcileFlutterTestJson(
        '$_loading${_test(3, 'fast')}${_test(4, 'skipped one', skipped: true)}'
        '$_doneOk',
        minimumTests: 2,
      );
      expect(result.errors, isEmpty, reason: result.errors.join('\n'));
      expect(result.passed, 1);
      expect(result.skipped, 1);
      expect(result.completed, 2);
    });

    test('rejects a run killed mid-test, even though flutter exited 0', () {
      // The exact shape a SIGTERM leaves: the running test has a testStart
      // and nothing after it, and there is no "done" event.
      final result = reconcileFlutterTestJson(
        '$_loading${_test(3, 'fast')}${_started(4, 'Hybrid RP')}',
        minimumTests: 1,
      );
      expect(result.done, isFalse);
      expect(result.unfinished, ['Hybrid RP']);
      final joined = result.errors.join('\n');
      expect(joined, contains('"done"'));
      expect(joined, contains('Hybrid RP'));
    });

    test('tolerates a half-written last line and still fails the run', () {
      final result = reconcileFlutterTestJson(
        '$_loading${_test(3, 'fast')}{"test":{"id":4,"na',
        minimumTests: 1,
      );
      expect(result.errors, isNotEmpty);
      expect(result.errors.join('\n'), contains('cut off'));
    });

    test('rejects a completed run with a failure', () {
      final result = reconcileFlutterTestJson(
        '$_loading${_test(3, 'broken', result: 'error')}'
        '{"success":false,"type":"done","time":50}\n',
        minimumTests: 1,
      );
      expect(result.failed, 1);
      expect(result.errors.join('\n'), contains('success=false'));
    });

    test(
      'enforces the minimum, so a run that executed nothing cannot pass',
      () {
        final result = reconcileFlutterTestJson(
          '$_loading$_doneOk',
          minimumTests: 3,
        );
        expect(result.completed, 0);
        expect(result.errors.join('\n'), contains('expected at least 3'));
      },
    );

    test('an empty report fails', () {
      final result = reconcileFlutterTestJson('', minimumTests: 1);
      expect(result.errors, isNotEmpty);
    });
  });

  group('formatFindings', () {
    test('folds each finding into one annotation line', () {
      final result = reconcileFlutterTestJson(
        _started(4, 'Hybrid RP'),
        minimumTests: 1,
      );
      final rendered = formatFindings(result);
      expect(rendered, startsWith('::error::'));
      expect(rendered, contains('%0A'));
    });
  });
}
