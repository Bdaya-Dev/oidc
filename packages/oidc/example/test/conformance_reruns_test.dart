@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/conformance_reruns.dart';

/// One rerun event as the harness prints it (conformanceRerunEvent, api.dart).
String _event(String module, {String reason = 'late-request'}) =>
    'OIDC_E2E_EVENT ${jsonEncode({'schema': 'oidc.e2e_event/1', 'type': 'conformance_rerun', 'module': module, 'plan': 'oidcc-client-basic-certification-test-plan', 'platform': 'ios', 'instance': 'id-$module', 'attempt': 1, 'reason': reason, 'login_started_at_ms': 1000, 'first_request_at_ms': 95820, 'gave_up_at_ms': 95520, 'gave_up_source': 'native-timeout-event', 'flow_timeout_ms': 90000})}';

void main() {
  group('extractConformanceReruns', () {
    test('reads events whatever prefix the platform puts on the line', () {
      final log = [
        // iOS unified log (log show --style compact).
        '2026-12-25 05:00:03.253 Df Runner[123:456] flutter: ${_event('a')}',
        // linux/windows patrol --verbose.
        '[app] ${_event('b')}',
        // Android logcat through patrol.
        'I flutter : ${_event('c', reason: 'no-request')}',
        '[e2e] oidcc-client-test -> authResult ok',
      ].join('\n');
      final reruns = extractConformanceReruns(log);
      expect(reruns.map((e) => e['module']), ['a', 'b', 'c']);
      expect(reruns.last['reason'], 'no-request');
    });

    test("reads events from package:test's JSON reporter (macOS)", () {
      final log = [
        jsonEncode({'type': 'start', 'protocolVersion': '0.1.1'}),
        jsonEncode({
          'type': 'print',
          'testID': 3,
          'messageType': 'print',
          'message': _event('d'),
        }),
      ].join('\n');
      expect(extractConformanceReruns(log).single['module'], 'd');
    });

    test('ANSI colour around the line does not matter', () {
      expect(
        extractConformanceReruns(
          '\x1B[90m${_event('e')}\x1B[0m',
        ).single['module'],
        'e',
      );
    });

    test('a marker line that does not parse is an error, not a skip', () {
      expect(
        () => extractConformanceReruns('flutter: OIDC_E2E_EVENT {"schema":'),
        throwsFormatException,
      );
      expect(
        () => extractConformanceReruns(
          'OIDC_E2E_EVENT ${jsonEncode({'schema': 'other/1'})}',
        ),
        throwsFormatException,
      );
    });

    test('other event types are not reruns', () {
      final other =
          'OIDC_E2E_EVENT ${jsonEncode({'schema': 'oidc.e2e_event/1', 'type': 'something_else'})}';
      expect(extractConformanceReruns(other), isEmpty);
    });
  });

  group('RerunPolicy.parse', () {
    test('reads the per-job cap', () {
      final policy = RerunPolicy.parse({
        'schema': 'oidc.conformance_rerun_policy/1',
        'max_reruns_per_job': 2,
      });
      expect(policy.maxRerunsPerJob, 2);
    });

    test('rejects a document that does not fit', () {
      for (final json in <Object?>[
        {'schema': 'other', 'max_reruns_per_job': 2},
        {'schema': 'oidc.conformance_rerun_policy/1'},
        {'schema': 'oidc.conformance_rerun_policy/1', 'max_reruns_per_job': -1},
        {
          'schema': 'oidc.conformance_rerun_policy/1',
          'max_reruns_per_job': '2',
        },
      ]) {
        expect(() => RerunPolicy.parse(json), throwsFormatException);
      }
    });

    test('tool/conformance_rerun_policy.json is well formed', () {
      final policy = RerunPolicy.parse(
        jsonDecode(
          File('tool/conformance_rerun_policy.json').readAsStringSync(),
        ),
      );
      expect(policy.maxRerunsPerJob, 2);
    });
  });

  group('checkConformanceReruns', () {
    final policy = RerunPolicy(maxRerunsPerJob: 2);

    test('passes a job within its budget and reports the count', () {
      final report = checkConformanceReruns(
        [
          extractConformanceReruns('${_event('a')}\n${_event('b')}'),
        ].expand((e) => e).toList(),
        policy,
      );
      expect(report['result'], 'passed');
      expect(report['reruns'], 2);
      expect(report['max_reruns_per_job'], 2);
      expect((report['events'] as List).length, 2);
    });

    test('fails a job over its budget with rerun_budget_exceeded', () {
      final report = checkConformanceReruns(
        extractConformanceReruns(
          [_event('a'), _event('b'), _event('c')].join('\n'),
        ),
        policy,
      );
      expect(report['result'], 'rerun_budget_exceeded');
      expect(report['reruns'], 3);
    });

    test('annotates each rerun with its module, reason and timing', () {
      final lines = rerunAnnotations(extractConformanceReruns(_event('a')));
      expect(
        lines.single,
        startsWith('::warning title=conformance-rerun (ios)::'),
      );
      expect(lines.single, contains('a'));
      expect(lines.single, contains('late-request'));
      expect(lines.single, contains('+94.82s'));
      expect(lines.single, contains('+94.52s'));
      expect(lines.single, isNot(contains('\n')));
    });
  });

  group('main', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('reruns'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<(int, String, Map<String, dynamic>?)> run(List<String> logs) async {
      final policy = File('${tmp.path}/policy.json')
        ..writeAsStringSync(
          jsonEncode({
            'schema': 'oidc.conformance_rerun_policy/1',
            'max_reruns_per_job': 1,
          }),
        );
      final out = '${tmp.path}/reruns.json';
      final result = await Process.run('dart', [
        'run',
        'tool/conformance_reruns.dart',
        '--policy',
        policy.path,
        '--json-out',
        out,
        ...logs,
      ]);
      final json = File(out).existsSync()
          ? jsonDecode(File(out).readAsStringSync()) as Map<String, dynamic>
          : null;
      return (result.exitCode, '${result.stdout}${result.stderr}', json);
    }

    test('reads plain and gzipped logs and fails over budget', () async {
      final plain = File('${tmp.path}/a.log')..writeAsStringSync(_event('a'));
      final gz = File('${tmp.path}/b.log.gz')
        ..writeAsBytesSync(gzip.encode(utf8.encode(_event('b'))));
      final (code, out, json) = await run([plain.path, gz.path]);
      expect(code, 1, reason: out);
      expect(json?['result'], 'rerun_budget_exceeded');
      expect(json?['reruns'], 2);
      expect(out, contains('::warning title=conformance-rerun'));
      expect(out, contains('::error::'));
    });

    test('passes a log with no reruns', () async {
      final plain = File('${tmp.path}/a.log')..writeAsStringSync('nothing\n');
      final (code, out, json) = await run([plain.path]);
      expect(code, 0, reason: out);
      expect(json?['result'], 'passed');
      expect(json?['reruns'], 0);
    });

    test('a missing log fails, and says so in the JSON', () async {
      final (code, out, json) = await run(['${tmp.path}/none.log']);
      expect(code, 1, reason: out);
      expect(json?['result'], 'no_log');
    });

    test('an event it cannot read fails, and says so in the JSON', () async {
      final bad = File('${tmp.path}/a.log')
        ..writeAsStringSync('flutter: OIDC_E2E_EVENT {');
      final (code, out, json) = await run([bad.path]);
      expect(code, 1, reason: out);
      expect(json?['result'], 'parse_error');
    });
  });
}
