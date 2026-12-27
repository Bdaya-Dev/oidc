@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/api.dart';
import '../integration_test/conformance/sign_in_timing.dart';

// One structured record per sign-in attempt, so a slow sign-in can be split
// into the part before the authorization request reached the suite and the
// part after it, from the suite's own log instead of from printed text.
void main() {
  group('suiteAuthorizationArrivedAtMs', () {
    test('is the earliest authorization arrival in the suite log', () {
      expect(
        suiteAuthorizationArrivedAtMs([
          {'msg': 'Test instance abc created', 'time': 100},
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 150},
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 260},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 250},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 900},
        ]),
        250,
      );
    });

    test('counts the authorization block when the arrival line is missing', () {
      expect(
        suiteAuthorizationArrivedAtMs([
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 260},
        ]),
        260,
      );
    });

    test('is null when no authorization request arrived', () {
      expect(
        suiteAuthorizationArrivedAtMs([
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 150},
          {'msg': 'Authorization endpoint response params', 'time': 160},
        ]),
        isNull,
      );
      expect(suiteAuthorizationArrivedAtMs(const []), isNull);
    });

    test('skips an arrival entry without a time', () {
      expect(
        suiteAuthorizationArrivedAtMs([
          {'msg': 'Incoming HTTP request to /test/abc/authorize'},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 40},
        ]),
        40,
      );
    });
  });

  group('signInEventKind', () {
    final at = DateTime.utc(2026);
    test('names each native browser event', () {
      expect(signInEventKind(OidcBrowserOpeningEvent(at: at)), 'opening');
      expect(signInEventKind(OidcBrowserOpenedEvent(at: at)), 'opened');
      expect(
        signInEventKind(OidcBrowserRedirectReceivedEvent(at: at)),
        'redirectReceived',
      );
      expect(
        signInEventKind(OidcBrowserFlowCancelledEvent(at: at)),
        'cancelled',
      );
      expect(
        signInEventKind(
          OidcBrowserFlowFailedEvent(
            at: at,
            error: const OidcNativeError(
              kind: OidcNativeErrorKind.platformError,
              message: 'The flow timed out after 90 seconds.',
            ),
          ),
        ),
        'failed:platformError',
      );
      expect(
        signInEventKind(
          OidcBrowserNativeWarningEvent(at: at, code: 'sheetSeen'),
        ),
        'sheetSeen',
      );
    });
  });

  group('signInTimingRecord', () {
    const startedAtMs = 1798224021225;
    Map<String, Object?> record({
      List<Map<String, dynamic>>? suiteLog = const [
        {
          'msg': 'Incoming HTTP request to /test/abc/authorize',
          'time': startedAtMs + 40270,
        },
      ],
      List<({String kind, int ms})> marks = const [
        (kind: 'opening', ms: 10),
        (kind: 'opened', ms: 10),
        (kind: 'sheetSeen', ms: 290),
        (kind: 'redirectReceived', ms: 40270),
      ],
      String outcome = 'no_user',
      String module = 'oidcc-client-test-invalid-iss',
    }) => signInTimingRecord(
      platform: 'ios',
      module: module,
      attempt: 1,
      outcome: outcome,
      clientMs: 41329,
      startedAtMs: startedAtMs,
      marks: marks,
      suiteLog: suiteLog,
    );

    test('holds the browser marks and when the suite saw the request', () {
      expect(record(), {
        'schema': 'oidc.e2e_event/1',
        'type': 'sign_in_timing',
        'platform': 'ios',
        'module': 'oidcc-client-test-invalid-iss',
        'attempt': 1,
        'outcome': 'no_user',
        'client_ms': 41329,
        'browser': [
          ['opening', 10],
          ['opened', 10],
          ['sheetSeen', 290],
          ['redirectReceived', 40270],
        ],
        'browser_dropped': 0,
        'suite_log': 'read',
        'suite_authorize_ms': 40270,
      });
    });

    test('says when the suite log shows no authorization request', () {
      final r = record(
        suiteLog: const [
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 1},
        ],
      );
      expect(r['suite_log'], 'read');
      expect(r['suite_authorize_ms'], isNull);
      expect(r.containsKey('suite_authorize_ms'), isTrue);
    });

    test('tells an empty log from one that was not read', () {
      expect(record(suiteLog: const [])['suite_log'], 'empty');
      expect(record(suiteLog: null)['suite_log'], 'not_read');
      expect(record(suiteLog: null)['suite_authorize_ms'], isNull);
    });

    test('keeps the first marks and counts the rest', () {
      final marks = [
        for (var i = 0; i < maxSignInTimingMarks + 5; i++)
          (kind: 'sheetSeen', ms: i),
      ];
      final r = record(marks: marks);
      expect(r['browser'], hasLength(maxSignInTimingMarks));
      expect((r['browser']! as List).first, ['sheetSeen', 0]);
      expect(r['browser_dropped'], 5);
    });

    test('rejects an outcome outside the declared set', () {
      expect(() => record(outcome: 'maybe'), throwsArgumentError);
      for (final outcome in signInTimingOutcomes) {
        expect(record(outcome: outcome)['outcome'], outcome);
      }
    });

    test('stays under 1000 characters at its largest', () {
      final marks = [
        for (var i = 0; i < maxSignInTimingMarks; i++)
          (kind: 'w' * (maxSignInTimingKindLength + 10), ms: 99999999),
      ];
      final line =
          'OIDC_E2E_EVENT ${jsonEncode(record(marks: marks, module: 'm' * maxSignInTimingModuleLength))}';
      expect(line.length, lessThan(1000));
    });

    test('cuts a module name or a mark kind longer than its limit', () {
      final r = record(
        module: 'x' * (maxSignInTimingModuleLength + 20),
        marks: [(kind: 'k' * (maxSignInTimingKindLength + 5), ms: 1)],
      );
      expect(r['module'], hasLength(maxSignInTimingModuleLength));
      expect(
        ((r['browser']! as List).single as List).first,
        hasLength(maxSignInTimingKindLength),
      );
    });
  });
}
