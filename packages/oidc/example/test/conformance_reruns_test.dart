@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/conformance_reruns.dart';

String _line(Map<String, Object?> event) =>
    'OIDC_E2E_EVENT ${jsonEncode({'schema': 'oidc.e2e_event/1', ...event})}';

/// One rerun event as the harness prints it (conformanceRerunEvent, api.dart).
String _rerun(String module, {String reason = 'late-request'}) => _line({
  'type': 'conformance_rerun',
  'module': module,
  'plan': 'oidcc-client-basic-certification-test-plan',
  'platform': 'ios',
  'instance': 'id-$module',
  'attempt': 1,
  'reason': reason,
  'login_started_at_ms': 1000,
  'first_request_at_ms': 95820,
  'gave_up_at_ms': 95520,
  'gave_up_source': 'native-timeout-event',
  'flow_timeout_ms': 90000,
});

/// The event the harness prints once a plan's modules have all run
/// (conformancePlanDoneEvent, api.dart).
String _planDone(int reruns, {String planId = 'plan-1'}) => _line({
  'type': 'conformance_plan_done',
  'plan': 'oidcc-client-basic-certification-test-plan',
  'plan_id': planId,
  'platform': 'ios',
  'modules': 30,
  'reruns': reruns,
});

/// The event the no-token smoke test prints (conformanceSmokeDoneEvent).
String _smokeDone() =>
    _line({'type': 'conformance_smoke_done', 'platform': 'linux'});

/// The record of a sign-out that timed out (signOutTimeoutRecord,
/// sign_out_repeat.dart).
String _signOutTimeout(String instance, {String? reason = 'page-reloaded'}) =>
    _line({
      'type': 'sign_out_timeout',
      'scenario': 'two managers back to back',
      'platform': 'ios',
      'instance': instance,
      'attempt': 1,
      'repeat_reason': reason,
      'opened_at_ms': 1000,
      'gave_up_at_ms': 95490,
      'suite_status': 'INTERRUPTED',
      'suite_log_read': true,
      'end_session_requests_ms': reason == 'no-request' ? [] : [8000, 39200],
    });

/// The lifecycle suite's own count (lifecycleRecords, lifecycle.dart).
String _lifecycleCheck(int signOutRepeats) => _line({
  'type': 'lifecycle_check',
  'platform': 'ios',
  'sign_out_repeats': signOutRepeats,
});

List<Map<String, dynamic>> _reruns(List<Map<String, dynamic>> events) =>
    events.where((e) => e['type'] == 'conformance_rerun').toList();

void main() {
  group('extractE2eEvents', () {
    test('reads events whatever prefix the platform puts on the line', () {
      final log = [
        // iOS unified log (log show --style compact).
        '2026-12-25 05:00:03.253 Df Runner[123:456] (Flutter) flutter: ${_rerun('a')}',
        // linux/windows patrol --verbose.
        '[app] ${_rerun('b')}',
        // Android logcat (logcat -v threadtime).
        '12-25 05:00:03.253  4321  4350 I flutter : ${_rerun('c', reason: 'no-request')}',
        '[e2e] oidcc-client-test -> authResult ok',
      ].join('\n');
      final reruns = _reruns(extractE2eEvents([log]));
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
          'message': _rerun('d'),
        }),
      ].join('\n');
      expect(_reruns(extractE2eEvents([log])).single['module'], 'd');
    });

    test('ANSI colour around the line does not matter', () {
      expect(
        _reruns(
          extractE2eEvents(['\x1B[90m${_rerun('e')}\x1B[0m']),
        ).single['module'],
        'e',
      );
    });

    // Android: the streamed logcat and the end-of-run dump overlap.
    test('the same event in two logs counts once', () {
      final events = extractE2eEvents([
        '${_rerun('a')}\n${_planDone(1)}',
        'I flutter : ${_rerun('a')}\nI flutter : ${_planDone(1)}',
      ]);
      expect(events, hasLength(2));
    });

    test('a marker line that does not parse is an error, not a skip', () {
      expect(
        () => extractE2eEvents(['flutter: OIDC_E2E_EVENT {"schema":']),
        throwsFormatException,
      );
      expect(
        () => extractE2eEvents([
          'OIDC_E2E_EVENT ${jsonEncode({'schema': 'other/1'})}',
        ]),
        throwsFormatException,
      );
    });
  });

  group('RerunPolicy.parse', () {
    test('reads the per-job caps', () {
      final policy = RerunPolicy.parse({
        'schema': 'oidc.conformance_rerun_policy/1',
        'max_reruns_per_job': 2,
        'max_sign_out_repeats_per_job': 1,
      });
      expect(policy.maxRerunsPerJob, 2);
      expect(policy.maxSignOutRepeatsPerJob, 1);
    });

    test('rejects a document that does not fit', () {
      final fits = {
        'schema': 'oidc.conformance_rerun_policy/1',
        'max_reruns_per_job': 2,
        'max_sign_out_repeats_per_job': 1,
      };
      for (final json in <Object?>[
        {...fits, 'schema': 'other'},
        for (final cap in [
          'max_reruns_per_job',
          'max_sign_out_repeats_per_job',
        ])
          for (final bad in [null, -1, '2']) {...fits, cap: bad},
      ]) {
        expect(
          () => RerunPolicy.parse(json),
          throwsFormatException,
          reason: '$json',
        );
      }
    });

    test('tool/conformance_rerun_policy.json is well formed', () {
      final policy = RerunPolicy.parse(
        jsonDecode(
          File('tool/conformance_rerun_policy.json').readAsStringSync(),
        ),
      );
      expect(policy.maxRerunsPerJob, 2);
      expect(policy.maxSignOutRepeatsPerJob, 1);
    });
  });

  group('checkConformanceReruns', () {
    final policy = RerunPolicy(maxRerunsPerJob: 2, maxSignOutRepeatsPerJob: 1);
    Map<String, dynamic> check(List<String> lines) =>
        checkConformanceReruns(extractE2eEvents([lines.join('\n')]), policy);

    test('passes a job within its budget and reports the count', () {
      final report = check([_rerun('a'), _rerun('b'), _planDone(2)]);
      expect(report['result'], 'passed');
      expect(report['reruns'], 2);
      expect(report['plans'], 1);
      expect(report['max_reruns_per_job'], 2);
      expect((report['events'] as List).length, 2);
    });

    test('passes a no-token job that only ran the smoke test', () {
      final report = check([_smokeDone()]);
      expect(report['result'], 'passed');
      expect(report['reruns'], 0);
    });

    test('fails a job over its budget with rerun_budget_exceeded', () {
      final report = check([
        _rerun('a'),
        _rerun('b'),
        _planDone(2),
        _rerun('c'),
        _planDone(1, planId: 'plan-2'),
      ]);
      expect(report['result'], 'rerun_budget_exceeded');
      expect(report['reruns'], 3);
    });

    // A log without the app's output (the wrong file, a lost logcat stream,
    // a truncated log show) used to pass as "0 reruns".
    test('fails a log with no harness output at all', () {
      final report = check(['[e2e] nothing structured here']);
      expect(report['result'], 'no_app_output');
    });

    test('fails when the plans counted more reruns than the log holds', () {
      final report = check([_rerun('a'), _planDone(2)]);
      expect(report['result'], 'count_mismatch');
    });

    test('fails when the log holds reruns no plan counted', () {
      final report = check([_rerun('a'), _rerun('b'), _planDone(1)]);
      expect(report['result'], 'count_mismatch');
    });

    test('passes a job with one sign-out repeat, beside its reruns', () {
      final report = check([
        _rerun('a'),
        _rerun('b'),
        _planDone(2),
        _signOutTimeout('i1'),
        _lifecycleCheck(1),
      ]);
      expect(report['result'], 'passed');
      expect(report['reruns'], 2);
      expect(report['sign_out_repeats'], 1);
      expect(report['max_sign_out_repeats_per_job'], 1);
      expect(
        (report['sign_out_timeouts'] as List).single,
        containsPair('repeat_reason', 'page-reloaded'),
      );
    });

    test('fails a job with two sign-out repeats', () {
      final report = check([
        _planDone(0),
        _signOutTimeout('i1'),
        _signOutTimeout('i2', reason: 'no-request'),
        _lifecycleCheck(2),
      ]);
      expect(report['result'], 'sign_out_repeat_budget_exceeded');
      expect(report['sign_out_repeats'], 2);
    });

    test('fails when the suite and the log disagree on sign-out repeats', () {
      for (final lines in [
        [_lifecycleCheck(1)],
        [_signOutTimeout('i1'), _lifecycleCheck(0)],
        [_signOutTimeout('i1')],
      ]) {
        final report = check([_planDone(0), ...lines]);
        expect(report['result'], 'sign_out_count_mismatch', reason: '$lines');
      }
    });

    test('reports a sign-out timeout that was not repeated, uncounted', () {
      final report = check([
        _planDone(0),
        _signOutTimeout('i1', reason: null),
        _lifecycleCheck(0),
      ]);
      expect(report['result'], 'passed');
      expect(report['sign_out_repeats'], 0);
      final timeouts = (report['sign_out_timeouts'] as List)
          .cast<Map<String, dynamic>>();
      expect(timeouts, hasLength(1));
      expect(signOutRepeatAnnotations(timeouts), isEmpty);
    });

    test('annotates each sign-out repeat with its reason and requests', () {
      List<String> annotate(String line) =>
          signOutRepeatAnnotations(extractE2eEvents([line]));
      final reloaded = annotate(_signOutTimeout('i1')).single;
      expect(reloaded, startsWith('::warning title=sign-out-repeat (ios)::'));
      expect(reloaded, contains('two managers back to back'));
      expect(reloaded, contains('page-reloaded'));
      expect(reloaded, contains('+7.00s and +38.20s'));
      expect(reloaded, contains('+94.49s'));
      expect(
        annotate(_signOutTimeout('i1', reason: 'no-request')).single,
        contains('no end-session request reached the suite'),
      );
    });

    test('a lost token request says so, with how far it got', () {
      final line = rerunAnnotations([
        {
          'platform': 'ios',
          'module': 'm',
          'reason': 'lost-token-request',
          'request_phase': 'awaiting_headers',
          'login_started_at_ms': 1000,
          'first_request_at_ms': 3000,
        },
      ]).single;
      expect(line, contains('request reached the suite at +2.00s'));
      expect(line, contains('the token request never did (awaiting_headers)'));
    });

    test('a lost token request with no arrival time still says it arrived', () {
      final line = rerunAnnotations([
        {'reason': 'lost-token-request', 'request_phase': 'awaiting_headers'},
      ]).single;
      expect(
        line,
        contains('authorization request reached the suite at an unknown time'),
      );
      expect(line, isNot(contains('no authorization request')));
    });

    test('a no-request rerun says no request arrived', () {
      final event =
          jsonDecode(
                  _rerun(
                    'a',
                    reason: 'no-request',
                  ).substring('OIDC_E2E_EVENT '.length),
                )
                as Map<String, dynamic>
            ..['first_request_at_ms'] = null;
      final line = rerunAnnotations([event]).single;
      expect(line, contains('no authorization request reached the suite'));
      expect(line, isNot(contains('at ?')));
    });

    test('annotates each rerun with its module, reason and timing', () {
      final lines = rerunAnnotations(_reruns(extractE2eEvents([_rerun('a')])));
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
            'max_sign_out_repeats_per_job': 1,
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
      ], runInShell: true);
      final json = File(out).existsSync()
          ? jsonDecode(File(out).readAsStringSync()) as Map<String, dynamic>
          : null;
      return (result.exitCode, '${result.stdout}${result.stderr}', json);
    }

    test('reads plain and gzipped logs and fails over budget', () async {
      final plain = File('${tmp.path}/a.log')
        ..writeAsStringSync('${_rerun('a')}\n${_planDone(2)}');
      final gz = File('${tmp.path}/b.log.gz')
        ..writeAsBytesSync(gzip.encode(utf8.encode(_rerun('b'))));
      final (code, out, json) = await run([plain.path, gz.path]);
      expect(code, 1, reason: out);
      expect(json?['result'], 'rerun_budget_exceeded');
      expect(json?['reruns'], 2);
      expect(out, contains('::warning title=conformance-rerun'));
      expect(out, contains('::error::'));
    });

    test('fails over the sign-out budget, and says so in the JSON', () async {
      final plain = File('${tmp.path}/a.log')
        ..writeAsStringSync(
          [
            _planDone(0),
            _signOutTimeout('i1'),
            _signOutTimeout('i2'),
            _lifecycleCheck(2),
          ].join('\n'),
        );
      final (code, out, json) = await run([plain.path]);
      expect(code, 1, reason: out);
      expect(json?['result'], 'sign_out_repeat_budget_exceeded');
      expect(out, contains('::warning title=sign-out-repeat'));
      expect(out, contains('::error::'));
    });

    test('a sign-out count that does not fit fails the job', () async {
      final plain = File('${tmp.path}/a.log')
        ..writeAsStringSync('${_planDone(0)}\n${_lifecycleCheck(1)}');
      final (code, out, json) = await run([plain.path]);
      expect(code, 1, reason: out);
      expect(json?['result'], 'sign_out_count_mismatch');
    });

    test('passes a log with a plan and no reruns', () async {
      final plain = File('${tmp.path}/a.log')..writeAsStringSync(_planDone(0));
      final (code, out, json) = await run([plain.path]);
      expect(code, 0, reason: out);
      expect(json?['result'], 'passed');
      expect(json?['reruns'], 0);
    });

    test(
      'fails a log with no harness output, and says so in the JSON',
      () async {
        final plain = File('${tmp.path}/a.log')..writeAsStringSync('nothing\n');
        final (code, out, json) = await run([plain.path]);
        expect(code, 1, reason: out);
        expect(json?['result'], 'no_app_output');
      },
    );

    test('a corrupt .gz log fails, and says so in the JSON', () async {
      final gz = File('${tmp.path}/c.log.gz')..writeAsStringSync('not gzip');
      final (code, _, json) = await run([gz.path]);
      expect(code, 1);
      expect(json!['result'], 'parse_error');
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
