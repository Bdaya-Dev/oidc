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
  group('suiteAuthorizationRequestsMs', () {
    test('has one time per authorization request, in log order', () {
      expect(
        suiteAuthorizationRequestsMs([
          {'msg': 'Test instance abc created', 'time': 100},
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 150},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 250},
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 260},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 900},
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 910},
        ]),
        [250, 900],
      );
    });

    test('counts the authorization blocks when no arrival line is there', () {
      expect(
        suiteAuthorizationRequestsMs([
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 260},
        ]),
        [260],
      );
    });

    test('is empty when no authorization request arrived', () {
      expect(
        suiteAuthorizationRequestsMs([
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 150},
          {'msg': 'Authorization endpoint response params', 'time': 160},
        ]),
        isEmpty,
      );
      expect(suiteAuthorizationRequestsMs(const []), isEmpty);
    });

    test('keeps a request whose time is missing or not a number', () {
      expect(
        suiteAuthorizationRequestsMs([
          {'msg': 'Incoming HTTP request to /test/abc/authorize'},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 'x'},
          {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 40},
        ]),
        [null, null, 40],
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
      List<Map<String, dynamic>> suiteLog = const [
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
      int signIn = 1,
    }) => signInTimingRecord(
      platform: 'ios',
      module: module,
      attempt: 1,
      signIn: signIn,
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
        'sign_in': 1,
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
        'suite_authorize_requests': 1,
        'suite_authorize_ms': 40270,
      });
    });

    test("takes the suite's request with the sign-in's own number", () {
      const suiteLog = [
        {
          'msg': 'Incoming HTTP request to /test/abc/authorize',
          'time': startedAtMs - 50000,
        },
        {
          'msg': 'Incoming HTTP request to /test/abc/authorize',
          'time': startedAtMs + 700,
        },
      ];
      final second = record(suiteLog: suiteLog, signIn: 2);
      expect(second['sign_in'], 2);
      expect(second['suite_authorize_requests'], 2);
      expect(second['suite_authorize_ms'], 700);
      expect(
        record(suiteLog: suiteLog, signIn: 3)['suite_authorize_ms'],
        isNull,
      );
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

    test('says when the suite log was empty or could not be read', () {
      final r = record(suiteLog: const []);
      expect(r['suite_log'], 'empty_or_unreadable');
      expect(r['suite_authorize_ms'], isNull);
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

  group('SignInTimings', () {
    final t0 = DateTime.utc(2026, 12, 27, 10);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    List<Map<String, Object?>> records(
      SignInTimings timings, {
      List<Map<String, dynamic>> suiteLog = const [],
      bool rerun = false,
    }) => timings.records(
      platform: 'ios',
      module: 'oidcc-client-test-signing-key-rotation',
      attempt: 1,
      suiteLog: suiteLog,
      rerun: rerun,
    );

    test('keeps each sign-in of a module apart', () {
      // The signing-key-rotation module signs in twice on one instance.
      final timings = SignInTimings()
        ..start(t0)
        ..add(OidcBrowserOpeningEvent(at: at(10), flowId: 'f1'))
        ..add(OidcBrowserRedirectReceivedEvent(at: at(3000), flowId: 'f1'))
        ..end(clientMs: 3200, loggedIn: true)
        ..start(at(5000))
        ..add(OidcBrowserOpeningEvent(at: at(5020), flowId: 'f2'))
        ..add(OidcBrowserRedirectReceivedEvent(at: at(6000), flowId: 'f2'))
        ..end(clientMs: 1100, loggedIn: false);
      final rs = records(
        timings,
        suiteLog: [
          {
            'msg': 'Incoming HTTP request to /test/abc/authorize',
            'time': t0.millisecondsSinceEpoch + 1500,
          },
          {
            'msg': 'Incoming HTTP request to /test/abc/authorize',
            'time': t0.millisecondsSinceEpoch + 5600,
          },
        ],
      );
      expect(rs, hasLength(2));
      expect(
        [
          for (final r in rs)
            [
              r['sign_in'],
              r['outcome'],
              r['client_ms'],
              r['browser'],
              r['suite_authorize_ms'],
            ],
        ],
        [
          [
            1,
            'logged_in',
            3200,
            [
              ['opening', 10],
              ['redirectReceived', 3000],
            ],
            1500,
          ],
          [
            2,
            'no_user',
            1100,
            [
              ['opening', 20],
              ['redirectReceived', 1000],
            ],
            600,
          ],
        ],
      );
    });

    test("keeps a sign-in's late event and drops a later logout's", () {
      final timings = SignInTimings()
        ..start(t0)
        ..add(OidcBrowserOpeningEvent(at: at(10), flowId: 'f1'))
        ..end(clientMs: 2000, loggedIn: true)
        // The final event of the sign-in's flow, after its Future completed.
        ..add(OidcBrowserRedirectReceivedEvent(at: at(1990), flowId: 'f1'))
        // The logout's own browser flow.
        ..add(OidcBrowserOpeningEvent(at: at(2500), flowId: 'logout'))
        ..add(OidcBrowserNativeWarningEvent(at: at(2600), code: 'sheetSeen'));
      expect(records(timings).single['browser'], [
        ['opening', 10],
        ['redirectReceived', 1990],
      ]);
    });

    test('marks a discarded attempt as a rerun', () {
      final timings = SignInTimings()
        ..start(t0)
        ..end(clientMs: 90000, loggedIn: false);
      expect(records(timings, rerun: true).single['outcome'], 'rerun');
      expect(records(timings).single['outcome'], 'no_user');
    });

    test('prints nothing for a sign-in that never ended', () {
      expect(records(SignInTimings()..start(t0)), isEmpty);
      expect(records(SignInTimings()), isEmpty);
    });
  });
}
