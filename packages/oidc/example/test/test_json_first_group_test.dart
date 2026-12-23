// JSON fixtures are split across adjacent string literals on purpose.
// ignore_for_file: missing_whitespace_between_adjacent_strings
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/test_json_first_group.dart';

// Event shapes as `flutter test --file-reporter json:<path>` writes them. The
// hidden "loading" test is written as soon as the runner starts loading a
// file, before any browser has run anything; a `group` event only once a
// suite has loaded and declared its tests.
const _start =
    '{"protocolVersion":"0.1.1","runnerVersion":null,"pid":1,'
    '"type":"start","time":0}\n';
const _suite =
    '{"suite":{"id":0,"platform":"chrome","path":"test/a_test.dart"},'
    '"type":"suite","time":0}\n';
const _loading =
    '{"test":{"id":1,"name":"loading test/a_test.dart","suiteID":0,'
    '"groupIDs":[]},"type":"testStart","time":0}\n';
const _group =
    '{"group":{"id":2,"suiteID":0,"parentID":null,"name":"","testCount":1},'
    '"type":"group","time":900}\n';

void main() {
  group('hasGroupEvent', () {
    test('is false while the suite is only loading', () {
      expect(hasGroupEvent('$_start$_suite$_loading'), isFalse);
    });

    test('is true once a group event is written', () {
      expect(hasGroupEvent('$_start$_suite$_loading$_group'), isTrue);
    });

    test('ignores a last line that is still being written', () {
      final partial = _group.substring(0, _group.length - 1);
      expect(hasGroupEvent('$_start$_loading$partial'), isFalse);
      expect(hasGroupEvent('$_start$_loading$partial\n'), isTrue);
    });

    test('skips lines that are not JSON', () {
      expect(hasGroupEvent('not json\n$_loading'), isFalse);
      expect(hasGroupEvent('not json\n$_group'), isTrue);
    });

    test('is false for an empty or missing report', () {
      expect(hasGroupEvent(''), isFalse);
    });
  });

  group('the command', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('first'));
    tearDown(() => tmp.delete(recursive: true));

    // Platform.resolvedExecutable is flutter_tester here, not dart.
    Future<ProcessResult> run(String report, String seconds) => Process.run(
      'dart',
      ['tool/test_json_first_group.dart', report, '--timeout-seconds', seconds],
      runInShell: Platform.isWindows,
    );

    test('exits 0 when the report already has a group event', () async {
      final report = File('${tmp.path}/r.json')
        ..writeAsStringSync('$_start$_loading$_group');
      final result = await run(report.path, '5');
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    });

    test('exits 3 when no suite starts within the timeout', () async {
      final report = File('${tmp.path}/r.json')
        ..writeAsStringSync('$_start$_loading');
      final result = await run(report.path, '2');
      expect(result.exitCode, 3, reason: '${result.stdout}${result.stderr}');
      expect(result.stdout, contains('no test suite started within 2s'));
    });

    test('exits 3 when the report never appears', () async {
      final result = await run('${tmp.path}/missing.json', '2');
      expect(result.exitCode, 3);
    });

    test('exits 64 for a bad timeout', () async {
      final result = await run('${tmp.path}/r.json', '0');
      expect(result.exitCode, 64);
    });
  });
}
