import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/http_client.dart';
import '../integration_test/conformance/lifecycle.dart';
import '../integration_test/e2e_events/recorder.dart';
import '../integration_test/e2e_events/schema.dart';
import '../tool/conformance_http.dart';

void main() {
  late Directory dir;
  late List<String> printed;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('e2e_events_test');
    printed = [];
  });
  tearDown(() => dir.deleteSync(recursive: true));

  E2eEventRecorder recorder({String? directory}) => E2eEventRecorder(
    platform: 'linux',
    shard: 'basic',
    harness: 'patrol',
    ci: true,
    tokenPresent: true,
    directory: directory ?? dir.path,
    proc: 'abc123',
    printLine: printed.add,
    now: () => DateTime.utc(2026, 12, 23, 10),
  );

  Map<String, Object?> envelope(String type, {int seq = 0}) => {
    'schema': e2eEventSchema,
    'seq': seq,
    'proc': 'p',
    'ts': '2026-12-23T10:00:00.000Z',
    'mono_ms': 5,
    'platform': 'ios',
    'shard': 'all',
    'type': type,
  };

  group('validateEvent', () {
    test('accepts a complete login_end', () {
      expect(
        validateEvent({
          ...envelope('login_end'),
          'plan': 'oidcc-client-basic-certification-test-plan',
          'module': 'oidcc-client-test',
          'instance_id': 'i1',
          'outcome': 'threw',
          'duration_ms': 3200,
          'error_class': 'OidcException',
          'error': 'boom',
        }),
        isEmpty,
      );
    });

    test('accepts null status and result on module_verdict', () {
      expect(
        validateEvent({
          ...envelope('module_verdict'),
          'plan': 'p',
          'module': 'm',
          'instance_id': 'i',
          'status': null,
          'result': null,
          'accepted': false,
          'client': 'no user',
        }),
        isEmpty,
      );
    });

    test('rejects a missing required field', () {
      final errors = validateEvent({
        ...envelope('plan_start'),
        'plan': 'p',
        'modules': ['a'],
      });
      expect(errors, ['missing field "plan_id"']);
    });

    test('rejects a value outside the allowed set', () {
      final errors = validateEvent({
        ...envelope('plan_skipped'),
        'plan': 'p',
        'reason_code': 'felt_like_it',
        'reason': 'r',
      });
      expect(
        errors.single,
        startsWith('field "reason_code" is "felt_like_it"'),
      );
    });

    test('rejects a wrong type', () {
      final errors = validateEvent({
        ...envelope('plan_end'),
        'plan': 'p',
        'plan_id': 'id',
        'module_count': '13',
        'successful_logins': 1,
        'successful_logouts': 0,
        'rejected_modules': 0,
      });
      expect(errors, ['field "module_count" must be an integer']);
    });

    test('rejects an unexpected field', () {
      final errors = validateEvent({
        ...envelope('module_rerun'),
        'plan': 'p',
        'module': 'm',
        'instance_id': 'i',
        'reason': 'r',
        'note': 'extra',
      });
      expect(errors, ['unexpected field "note"']);
    });

    test('rejects an unknown type and another schema version', () {
      final errors = validateEvent({
        ...envelope('mystery'),
        'schema': 'oidc.e2e_event/2',
      });
      expect(errors, contains('unknown event type "mystery"'));
      expect(errors, contains(startsWith('schema is "oidc.e2e_event/2"')));
    });

    test('rejects an unknown platform', () {
      final errors = validateEvent({
        ...envelope('proc_start'),
        'platform': 'fuchsia',
        'harness': 'patrol',
        'ci': true,
        'token_present': false,
      });
      expect(errors.single, startsWith('field "platform" is "fuchsia"'));
    });

    test('rejects something that is not an object', () {
      expect(validateEvent([1, 2]), ['not a JSON object']);
    });
  });

  group('parseEventFile', () {
    String line(int seq, {String proc = 'p'}) => jsonEncode({
      ...envelope('proc_start', seq: seq),
      'proc': proc,
      'harness': 'patrol',
      'ci': true,
      'token_present': true,
    });

    test('accepts consecutive seq numbers', () {
      final r = parseEventFile('${line(0)}\n${line(1)}\n${line(2)}\n');
      expect(r.fileErrors, isEmpty);
      expect(r.lines.expand((l) => l.errors), isEmpty);
    });

    test('reports a gap in seq', () {
      final r = parseEventFile('${line(0)}\n${line(2)}\n');
      expect(r.lines[1].errors.single, contains('events are missing'));
    });

    test('reports a repeated seq', () {
      final r = parseEventFile('${line(0)}\n${line(0)}\n');
      expect(r.lines[1].errors.single, contains('an event repeats'));
    });

    test('reports a seq that does not start at 0', () {
      final r = parseEventFile('${line(1)}\n');
      expect(r.lines[0].errors.single, contains('seq 1, expected 0'));
    });

    test('reports a file cut off mid-line', () {
      final full = '${line(0)}\n${line(1)}\n';
      final r = parseEventFile(full.substring(0, full.length - 10));
      expect(r.fileErrors.single, contains('cut off'));
      expect(r.lines.last.errors.single, startsWith('not JSON'));
    });

    test('reports an empty line', () {
      final r = parseEventFile('${line(0)}\n\n${line(1)}\n');
      expect(r.lines[1].errors, ['empty line']);
    });
  });

  group('E2eEventRecorder', () {
    test('starts with proc_start and writes one valid line per event', () {
      recorder()
        ..emit('plan_start', {
          'plan': 'p',
          'plan_id': 'id',
          'modules': ['m1', 'm2'],
        })
        ..emit('plan_end', {
          'plan': 'p',
          'plan_id': 'id',
          'module_count': 2,
          'successful_logins': 1,
          'successful_logouts': 0,
          'rejected_modules': 0,
        });
      final file = File('${dir.path}/events-abc123.jsonl');
      final parsed = parseEventFile(file.readAsStringSync());
      expect(parsed.fileErrors, isEmpty);
      expect(parsed.lines.expand((l) => l.errors), isEmpty);
      expect(parsed.lines.map((l) => l.event!['type']), [
        'proc_start',
        'plan_start',
        'plan_end',
      ]);
      expect(parsed.lines.map((l) => l.event!['seq']), [0, 1, 2]);
      expect(parsed.lines.first.event, containsPair('harness', 'patrol'));
      expect(parsed.lines.first.event, containsPair('shard', 'basic'));
    });

    test('mirrors each line to stdout with the frame prefix', () {
      recorder().emit('plan_start', {
        'plan': 'p',
        'plan_id': 'id',
        'modules': <String>[],
      });
      expect(printed, hasLength(2));
      expect(printed.every((l) => l.startsWith(e2eEventFramePrefix)), isTrue);
      final lines = File('${dir.path}/events-abc123.jsonl').readAsLinesSync();
      expect(
        printed.map((l) => l.substring(e2eEventFramePrefix.length)),
        lines,
      );
    });

    test('throws on an event the schema rejects, and writes nothing', () {
      final r = recorder();
      expect(
        () => r.emit('plan_start', {'plan': 'p'}),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('missing field "plan_id"'),
          ),
        ),
      );
      final lines = File('${dir.path}/events-abc123.jsonl').readAsLinesSync();
      expect(lines, hasLength(1));
      // The next event still gets the next seq number.
      r.emit('plan_skipped', {
        'plan': 'p',
        'reason_code': 'third_party_init',
        'reason': 'r',
      });
      expect(
        parseEventFile(
          File('${dir.path}/events-abc123.jsonl').readAsStringSync(),
        ).lines.expand((l) => l.errors),
        isEmpty,
      );
    });

    test('drops null optional fields and keeps null nullable ones', () {
      recorder().emit('module_verdict', {
        'plan': 'p',
        'module': 'm',
        'instance_id': 'i',
        'status': null,
        'result': null,
        'accepted': false,
        'client': 'no user',
        'poll_error': null,
      });
      final last =
          jsonDecode(
                File('${dir.path}/events-abc123.jsonl').readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect(last.containsKey('status'), isTrue);
      expect(last['status'], isNull);
      expect(last.containsKey('poll_error'), isFalse);
    });

    test('clips long strings', () {
      recorder().emit('plan_skipped', {
        'plan': 'p',
        'reason_code': 'third_party_init',
        'reason': 'x' * 5000,
      });
      final last =
          jsonDecode(
                File('${dir.path}/events-abc123.jsonl').readAsLinesSync().last,
              )
              as Map<String, Object?>;
      final reason = last['reason']! as String;
      expect(reason, hasLength(maxFieldLength));
      expect(reason, endsWith(clipMarker));
    });

    test('creates the directory', () {
      recorder(directory: '${dir.path}/nested/dir').emit('plan_skipped', {
        'plan': 'p',
        'reason_code': 'hosted_request_uri',
        'reason': 'r',
      });
      expect(
        File('${dir.path}/nested/dir/events-abc123.jsonl').existsSync(),
        isTrue,
      );
    });

    test('without a directory, only the stdout mirror is written', () {
      E2eEventRecorder(
        platform: 'web',
        shard: 'all',
        harness: 'patrol',
        ci: true,
        tokenPresent: false,
        proc: 'w',
        printLine: printed.add,
      ).emit('plan_skipped', {
        'plan': 'p',
        'reason_code': 'form_post_unsupported',
        'reason': 'r',
      });
      expect(printed, hasLength(2));
      expect(dir.listSync(), isEmpty);
    });
  });

  group('describeError', () {
    test('names the error and its cause', () {
      final d = describeError(
        const OidcException(
          'token request failed',
          internalException: SocketException('reset'),
        ),
      );
      expect(d['error_class'], 'OidcException');
      expect(d['cause_class'], 'SocketException');
      expect(d['cause'], contains('reset'));
    });

    test('has no cause fields for an error without one', () {
      final d = describeError(StateError('x'));
      expect(d.keys, ['error_class', 'error']);
    });

    test('is empty for no error', () {
      expect(describeError(null), isEmpty);
    });
  });

  group('events that carry an error', () {
    // The Android TIMEOUT and desktop loopback-timeout paths throw an
    // OidcFlowTimeoutException that wraps a cause. On logout_end, whose schema
    // used to lack the cause fields, emit() threw a StateError inside the
    // logout catch and the plan never wrote plan_end.
    test('logout_end takes a wrapped error, and the recorder writes it', () {
      final error = OidcFlowTimeoutException(
        internalException: TimeoutException('t'),
      );
      expect(
        () => recorder().emit('logout_end', {
          'plan': 'oidcc-client-rp-initiated-logout-certification-test-plan',
          'module': 'oidcc-client-test-rp-init-logout-no-state',
          'instance_id': 'i1',
          'outcome': 'expected_failure',
          'expected': 'timeout',
          ...describeError(error),
        }),
        returnsNormally,
      );
      final line = File('${dir.path}/events-abc123.jsonl')
          .readAsLinesSync()
          .map((l) => jsonDecode(l) as Map<String, Object?>)
          .singleWhere((e) => e['type'] == 'logout_end');
      expect(line['cause_class'], 'TimeoutException');
    });

    test('every event type with error fields has all of them', () {
      for (final MapEntry(key: type, value: fields) in eventFields.entries) {
        if (!fields.containsKey('error_class')) continue;
        for (final name in errorFields.keys) {
          expect(fields, contains(name), reason: '$type lacks "$name"');
        }
      }
    });

    test('logout_end accepts the tolerated outcome', () {
      expect(
        validateEvent({
          ...envelope('logout_end'),
          'plan': 'p',
          'module': 'm',
          'instance_id': 'i',
          'outcome': 'tolerated',
          'expected': 'unconstrained',
          'error_class': 'OidcException',
          'error': 'x',
        }),
        isEmpty,
      );
    });
  });
  group('records the lifecycle suite and the HTTP client write', () {
    late List<String> lines;
    late E2eEventRecorder recorder;

    setUp(() {
      lines = [];
      recorder = E2eEventRecorder(
        platform: 'ios',
        shard: 'light',
        harness: 'patrol',
        ci: true,
        tokenPresent: true,
        printLine: lines.add,
      );
    });

    // What tool/conformance_http.dart and a reader of the files get back.
    Map<String, Object?> last() {
      final line = lines.last.substring(e2eEventFramePrefix.length);
      final event = jsonDecode(line) as Map<String, Object?>;
      expect(validateEvent(event), isEmpty);
      return event;
    }

    // Traces that reach each nullable field both ways.
    final traces = <String, List<Map<String, Object?>>>{
      'no events': [],
      'a deferred cancel': [
        {'type': 'opening', 'flowId': 'a', 'timestampMs': 1},
        {'type': 'opened', 'flowId': 'a', 'timestampMs': 2},
        {
          'type': 'warning',
          'code': 'cancelDeferred',
          'flowId': 'a',
          'timestampMs': 3,
        },
        {
          'type': 'warning',
          'code': 'settled',
          'flowId': 'a',
          'waitedMs': 4,
          'capped': false,
          'timestampMs': 7,
        },
        {'type': 'opening', 'flowId': 'b', 'timestampMs': 8},
        {'type': 'opened', 'flowId': 'b', 'timestampMs': 9},
      ],
    };

    for (final MapEntry(key: name, value: trace) in traces.entries) {
      test('a cancel-before-sheet run summary, $name', () {
        recorder.emit('cancel_before_sheet_run', {
          'run': 'run 1',
          ...cancelBeforeSheetSummary(
            trace,
            bSignedIn: true,
            bMs: 5,
            presentedAfter: 0,
          ),
        });
        expect(last().keys, containsAll(['a_flow', 'a_settle_ms', 'b_error']));
      });
    }

    test('a trace event keeps its index apart from the envelope seq', () {
      for (final type in ['cancel_before_sheet_trace', 'unseen_sheet_trace']) {
        recorder.emit(type, {
          'run': 'run 1',
          'index': 1,
          'of': 2,
          'event': {'type': 'opened', 'flowId': 'a'},
        });
        expect(last()['index'], 1);
        expect(last()['event'], {'type': 'opened', 'flowId': 'a'});
      }
    });

    test('an unseen-sheet run summary', () {
      recorder.emit('unseen_sheet_run', {
        'run': 'run 1',
        'a_flow': 'a',
        'b_flow': null,
        'a_flow_timeout_event': true,
        'a_seen_by_poll': false,
        'a_seen_at_retire': true,
        'a_seen_at_retire_after_timeout': true,
        'stale_sheets': 0,
        'b_sheet_seen': false,
        'a_timed_out': true,
        'b_signed_in': false,
        'b_error': null,
        'presented_after': 0,
      });
      expect(last().containsKey('b_flow'), isTrue);
    });

    test('a lifecycle scenario outcome and the run verdict', () {
      recorder.emit('lifecycle_outcomes', {
        'name': 'two managers back to back',
        'status': 'passed',
        'detail': '',
      });
      expect(last()['detail'], '');
      recorder.emit('lifecycle_check', {
        'checked': true,
        'expected': 2,
        'ran': 2,
        'problems': 0,
        'stale_allowed_skips': <String>[],
      });
      expect(last()['stale_allowed_skips'], isEmpty);
      expect(
        () => recorder.emit('lifecycle_outcomes', {
          'name': 'x',
          'status': 'PASS',
          'detail': '',
        }),
        throwsStateError,
      );
    });

    test('an HTTP attempt line from the client', () async {
      final logs = <String>[];
      final client = ConformanceHttpClient(
        retryBudget: const Duration(seconds: 1),
        innerFactory: (_) => MockClient((_) async => http.Response('{}', 200)),
        log: logs.add,
      );
      await client.get(Uri.parse('https://op.test/x?state=secret'));
      final event =
          jsonDecode(logs.single.substring(conformanceEventMarker.length + 1))
              as Map<String, Object?>;
      recorder.emit('conformance_http_attempt', {
        for (final MapEntry(:key, :value) in event.entries)
          if (key != 'schema' && key != 'type') key: value,
      });
      expect(last()['outcome'], 'response');
      expect(extractAttempts(lines), hasLength(1));
    });
  });
}
