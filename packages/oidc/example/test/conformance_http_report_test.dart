@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/conformance_http.dart';

String _line(String request, int attempt, String outcome) =>
    'OIDC_E2E_EVENT ${jsonEncode({'schema': eventSchema, 'type': attemptType, 'request': request, 'url': 'https://suite/x', 'attempt': attempt, 'outcome': outcome, 'phase': 'connecting', 'elapsed_ms': 20000})}';

/// A request that got through on its second attempt.
List<String> _recovered(String id) => [
  _line(id, 1, 'timeout'),
  _line(id, 2, 'response'),
];

Map<String, dynamic> _check(List<String> lines, {int max = 2}) =>
    checkConformanceHttp(extractAttempts([lines.join('\n')]), max);

void main() {
  test('the budget counts requests with a transport failure', () {
    final within = _check([
      ..._recovered('a'),
      ..._recovered('b'),
      _line('c', 1, 'response'),
    ]);
    expect(within['result'], 'passed');
    expect(within['stalled_requests'], 2);
    expect(within['requests'], 3);
    expect(within['attempts'], 5);
    expect(
      stallAnnotations(within).first,
      contains('attempt 2; failed: timeout while connecting after 20000ms'),
    );

    final over = _check([
      ..._recovered('a'),
      ..._recovered('b'),
      ..._recovered('c'),
    ]);
    expect(over['result'], 'stall_budget_exceeded');
  });

  test('a request that never got through counts too', () {
    final report = _check([
      _line('a', 1, 'timeout'),
      _line('a', 2, 'connection_error'),
      _line('b', 1, 'error'),
    ], max: 0);
    expect(report['result'], 'stall_budget_exceeded');
    expect(report['stalled_requests'], 1);
    expect(stallAnnotations(report).single, contains('never got through in'));
  });

  test('a log without the app output does not pass', () {
    expect(_check(['flutter: something else'])['result'], 'no_app_output');
  });

  test('reads the simulator log and the JSON reporter, each attempt once', () {
    final event = _line('a', 1, 'response');
    final attempts = extractAttempts([
      '2026-12-25 18:42:07 Df Runner[1:2] (Flutter) flutter: $event',
      jsonEncode({'type': 'print', 'message': event}),
      'OIDC_E2E_EVENT {"schema":"$eventSchema","type":"something_else"}',
    ]);
    expect(attempts, hasLength(1));
  });

  test('reads desktop, web and logcat lines', () {
    final attempts = extractAttempts([
      '\x1B[37m[app] ${_line('a', 1, 'response')}\x1B[0m',
      '12-25 18:42:07.000  1  2 I flutter : ${_line('b', 1, 'response')}',
    ]);
    expect(attempts, hasLength(2));
  });

  test('an unreadable event is an error', () {
    expect(
      () => extractAttempts(['OIDC_E2E_EVENT {"schema":']),
      throwsFormatException,
    );
  });

  test('the committed policy is readable', () {
    final policy = File('tool/conformance_http_policy.json').readAsStringSync();
    expect(parsePolicy(jsonDecode(policy)), {
      'android': 1,
      'ios': 2,
      'linux': 1,
      'macos': 1,
      'web': 1,
      'windows': 1,
    });
    expect(() => parsePolicy({'schema': policySchema}), throwsFormatException);
  });
}
