@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/api.dart';
import '../integration_test/conformance/http_client.dart'
    hide conformanceEventMarker;

// #467: the harness used to gate an entire RP plan on
// `expect(successfulLogins, greaterThan(0))`, which only proves SOME module
// logged in. A negative module such as oidcc-client-test-missing-athash that
// WRONGLY logs in stays invisible to that aggregate as long as any other
// module in the plan still passes -- which is exactly how the implicit-flow
// at_hash gap shipped green in #447's CI.
//
// The fix asks the suite itself for each module's own verdict
// (`GET api/info/{id}`, TestInfoResponse.status/.result -- confirmed against
// real CI output and the suite's own OpenAPI document, see api.dart). These
// tests cover the pure classification of that verdict: which `status` values
// are terminal and which `result` values this harness accepts. Both are
// plain enums copied from TestModule.Status/TestModule.Result in the suite's
// Java source, so there is no live network call to fake here -- the thing
// worth pinning down offline is "does the mapping match the enum", not
// Dio's plumbing (already exercised, unmocked, by every CI run of
// runOidcConformanceTest).
void main() {
  group('isAcceptableConformanceResult', () {
    for (final result in ['PASSED', 'WARNING', 'REVIEW', 'SKIPPED']) {
      test('accepts $result', () {
        expect(isAcceptableConformanceResult(result), isTrue);
      });
    }

    for (final result in ['FAILED', 'UNKNOWN']) {
      test('rejects $result', () {
        expect(isAcceptableConformanceResult(result), isFalse);
      });
    }

    test('rejects null (never a verdict)', () {
      expect(isAcceptableConformanceResult(null), isFalse);
    });

    test(
      'rejects an unrecognised string rather than accepting it by default',
      () {
        // TestModule.Result is a closed Java enum; a value this harness has
        // never seen is far more likely to be a suite upgrade this code has not
        // been taught about yet than a new kind of success. Fail loud, not
        // open.
        expect(isAcceptableConformanceResult('SOME_FUTURE_RESULT'), isFalse);
      },
    );
  });

  group('isTerminalConformanceStatus', () {
    for (final status in ['FINISHED', 'INTERRUPTED']) {
      test('$status is terminal', () {
        expect(isTerminalConformanceStatus(status), isTrue);
      });
    }

    for (final status in [
      'NOT_YET_CREATED',
      'CREATED',
      'CONFIGURED',
      'RUNNING',
      'WAITING',
    ]) {
      test('$status is not terminal', () {
        expect(isTerminalConformanceStatus(status), isFalse);
      });
    }

    test('null is not terminal', () {
      expect(isTerminalConformanceStatus(null), isFalse);
    });
  });

  group('acceptableConformanceResults / terminalConformanceStatuses', () {
    // Guards the two sets against silently drifting apart from the functions
    // above (e.g. someone adds a value to the set but not the predicate, or
    // vice versa) since the harness's own failure-message text quotes the set
    // directly.
    test('every accepted result is reachable through the predicate', () {
      for (final result in acceptableConformanceResults) {
        expect(isAcceptableConformanceResult(result), isTrue, reason: result);
      }
    });

    test('every terminal status is reachable through the predicate', () {
      for (final status in terminalConformanceStatuses) {
        expect(isTerminalConformanceStatus(status), isTrue, reason: status);
      }
    });

    test("FAILED and INTERRUPTED (the suite's certification blockers) are not "
        'both accepted-as-result and terminal-as-status confused with each '
        'other', () {
      // FAILED is a RESULT value and must never be treated as a STATUS by
      // isTerminalConformanceStatus, nor should INTERRUPTED -- a STATUS --
      // ever be treated as an acceptable RESULT. The two enums share no
      // values today, but a typo'd lookup (passing a result where a status is
      // expected, or back) would otherwise fail silently rather than loudly.
      expect(isTerminalConformanceStatus('FAILED'), isFalse);
      expect(isAcceptableConformanceResult('INTERRUPTED'), isFalse);
    });
  });

  // A module is run again on a fresh instance only when the suite itself
  // proves it never saw the browser: anything else could replace a real
  // verdict with a luckier one.
  group('conformanceRerunReason', () {
    final noAuthorize = <Map<String, dynamic>>[
      {'msg': 'Setup Done', 'time': 1},
      {'msg': 'Discovery endpoint', 'startBlock': true, 'time': 2},
    ];
    final withAuthorize = <Map<String, dynamic>>[
      ...noAuthorize,
      {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 3},
    ];
    // What a REFUSED authorization request leaves: the dispatcher's arrival
    // line, then a failure, and no "Authorization endpoint" block (e.g. an
    // instance already FINISHED throwing "Illegal test state change", or
    // OIDCCClientTestDiscoveryIssuerMismatch throwing before the block).
    final refusedAuthorize = <Map<String, dynamic>>[
      ...noAuthorize,
      {'msg': 'Incoming HTTP request to /test/abc/authorize', 'time': 3},
      {
        'msg': 'Illegal test state change: FINISHED -> RUNNING',
        'result': 'FAILURE',
        'time': 4,
      },
    ];

    bool rerun({
      bool loggedIn = false,
      int attempt = 1,
      String? status = 'WAITING',
      List<Map<String, dynamic>>? log,
      Object? clientError,
      int? clientGaveUpAtMs,
      bool clientReceivedRedirect = false,
      int? loginStartedAtMs = 1798000000000,
      Duration? flowTimeout = const Duration(seconds: 90),
    }) =>
        conformanceRerunReason(
          loggedIn: loggedIn,
          attempt: attempt,
          suiteStatus: status,
          suiteLog: log ?? noAuthorize,
          clientError: clientError,
          clientGaveUpAtMs: clientGaveUpAtMs,
          clientReceivedRedirect: clientReceivedRedirect,
          loginStartedAtMs: loginStartedAtMs,
          flowTimeout: flowTimeout,
          tokenEndpoint: null,
        ) !=
        null;

    // Run 51688884935, ios (heavy), oidcc-client-test-scope-userinfo-claims:
    // the browser opened at +0.02s, the 90s flow timeout fired at +94.52s,
    // and the suite logged the authorization request 94.82s after the
    // client started the login. The instance stayed WAITING.
    const loginStart = 1798000000000;
    const gaveUp = loginStart + 94520;
    List<Map<String, dynamic>> authorizeAt(int ms) => [
      ...noAuthorize,
      {
        'msg': 'Incoming HTTP request to /test/abc/authorize?state=x',
        'time': loginStart + ms,
      },
      {
        'msg': 'Authorization endpoint',
        'startBlock': true,
        'time': loginStart + ms + 2,
      },
      {'msg': 'Redirecting back to client', 'time': loginStart + ms + 10},
    ];
    bool lateRerun({
      int arrivedAfterMs = 94820,
      Object? clientError = const OidcFlowTimeoutException(),
      int? clientGaveUpAtMs = gaveUp,
      bool clientReceivedRedirect = false,
      String status = 'WAITING',
    }) => rerun(
      log: authorizeAt(arrivedAfterMs),
      status: status,
      clientError: clientError,
      clientGaveUpAtMs: clientGaveUpAtMs,
      clientReceivedRedirect: clientReceivedRedirect,
    );

    test('run 51688884935 heavy: a request that reached the suite after the '
        'client gave up reruns', () {
      expect(lateRerun(), isTrue);
      expect(lateRerun(arrivedAfterMs: 94600), isTrue);
    });

    test('a request that arrived while the client was still listening never '
        'reruns, even after the flow timeout: the native timer starts after '
        'the login does, so the timeout alone is too early a cutoff', () {
      expect(lateRerun(arrivedAfterMs: 5000), isFalse);
      expect(lateRerun(arrivedAfterMs: 90000), isFalse);
      expect(lateRerun(arrivedAfterMs: 91000), isFalse);
    });

    test('the cutoff is the moment the client gave up: at it reruns, a '
        'millisecond before it does not', () {
      expect(lateRerun(arrivedAfterMs: 94520), isTrue);
      expect(lateRerun(arrivedAfterMs: 94519), isFalse);
    });

    test('a late request never reruns when the client did get a redirect, '
        'or did not time out', () {
      expect(lateRerun(clientReceivedRedirect: true), isFalse);
      expect(lateRerun(clientError: null), isFalse);
      expect(
        lateRerun(clientError: const ConformanceForcedStall('m')),
        isFalse,
      );
      expect(lateRerun(clientError: StateError('boom')), isFalse);
    });

    test('a late request never reruns without the moment the client gave '
        'up to measure it against', () {
      expect(lateRerun(clientGaveUpAtMs: null), isFalse);
    });

    test('a timeout that fired before the flow timeout had passed never '
        'reruns, with the request after it or with none', () {
      const early = loginStart + 2000;
      expect(lateRerun(arrivedAfterMs: 2500, clientGaveUpAtMs: early), isFalse);
      expect(
        rerun(
          clientError: const OidcFlowTimeoutException(),
          clientGaveUpAtMs: early,
        ),
        isFalse,
      );
    });

    test('a timeout with no known flow timeout is not rerun', () {
      expect(
        rerun(
          clientError: const OidcFlowTimeoutException(),
          clientGaveUpAtMs: gaveUp,
          flowTimeout: null,
        ),
        isFalse,
      );
    });

    test('a timeout within a second of the flow timeout counts as the whole '
        'of it', () {
      bool gaveUpAfter(int ms) => rerun(
        clientError: const OidcFlowTimeoutException(),
        clientGaveUpAtMs: loginStart + ms,
      );
      expect(gaveUpAfter(89000), isTrue);
      expect(gaveUpAfter(88999), isFalse);
    });

    test('the reason says which case applied', () {
      ConformanceRerunReason? reason(List<Map<String, dynamic>> log) =>
          conformanceRerunReason(
            loggedIn: false,
            attempt: 1,
            suiteStatus: 'WAITING',
            suiteLog: log,
            clientError: const OidcFlowTimeoutException(),
            clientGaveUpAtMs: gaveUp,
            clientReceivedRedirect: false,
            loginStartedAtMs: loginStart,
            flowTimeout: const Duration(seconds: 90),
            tokenEndpoint: null,
          );
      expect(reason(noAuthorize), ConformanceRerunReason.noRequest);
      expect(reason(authorizeAt(94820)), ConformanceRerunReason.lateRequest);
      expect(reason(authorizeAt(91000)), isNull);
      expect(ConformanceRerunReason.noRequest.id, 'no-request');
      expect(ConformanceRerunReason.lateRequest.id, 'late-request');
    });

    // Run 52735540781, ios (light),
    // oidcc-client-test-rp-init-logout-no-state: the redirect arrived, the
    // token request got no complete response in 45 s, and the suite's log had
    // the authorization request and nothing about a token request.
    group('a lost token request', () {
      final token = Uri.parse('https://suite.example/test/abc/token');
      ConformanceHttpTimeoutException timedOut({
        String method = 'POST',
        Uri? url,
        Duration timeout = const Duration(seconds: 45),
        Duration? elapsed,
      }) => ConformanceHttpTimeoutException(
        method,
        url ?? token,
        timeout,
        elapsed: elapsed ?? timeout,
      );
      ConformanceRerunReason? reason({
        Object? error,
        bool loggedIn = false,
        int attempt = 1,
        String? status = 'WAITING',
        List<Map<String, dynamic>>? log,
        Uri? tokenEndpoint,
      }) => conformanceRerunReason(
        loggedIn: loggedIn,
        attempt: attempt,
        suiteStatus: status,
        suiteLog: log ?? withAuthorize,
        clientError: error ?? timedOut(),
        clientGaveUpAtMs: gaveUp,
        clientReceivedRedirect: true,
        loginStartedAtMs: loginStart,
        flowTimeout: const Duration(seconds: 90),
        tokenEndpoint: tokenEndpoint ?? token,
      );

      test('reruns, under its own name', () {
        expect(reason(), ConformanceRerunReason.lostTokenRequest);
        expect(reason(log: refusedAuthorize), isNotNull);
        expect(
          ConformanceRerunReason.lostTokenRequest.id,
          'lost-token-request',
        );
      });

      test('not when the login succeeded, on a second attempt, or once the '
          'suite has moved on', () {
        expect(reason(loggedIn: true), isNull);
        expect(reason(attempt: 2), isNull);
        for (final status in ['FINISHED', 'INTERRUPTED', 'RUNNING', null]) {
          expect(reason(status: status), isNull, reason: '$status');
        }
      });

      test('only for a POST to exactly the token endpoint', () {
        expect(reason(error: timedOut(method: 'GET')), isNull);
        for (final url in [
          'https://suite.example/test/abc/userinfo',
          'https://suite.example/test/other/token',
          'https://elsewhere.example/test/abc/token',
          'https://suite.example/test/abc/token?x=1',
        ]) {
          expect(
            reason(error: timedOut(url: Uri.parse(url))),
            isNull,
            reason: url,
          );
        }
      });

      test('not without a token endpoint to compare with', () {
        expect(
          conformanceRerunReason(
            loggedIn: false,
            attempt: 1,
            suiteStatus: 'WAITING',
            suiteLog: withAuthorize,
            clientError: timedOut(),
            clientGaveUpAtMs: gaveUp,
            clientReceivedRedirect: true,
            loginStartedAtMs: loginStart,
            flowTimeout: const Duration(seconds: 90),
            tokenEndpoint: null,
          ),
          isNull,
        );
      });

      test('only after the whole time limit, and no shorter limit', () {
        expect(
          reason(error: timedOut(elapsed: const Duration(seconds: 44))),
          isNull,
        );
        expect(
          reason(error: timedOut(timeout: const Duration(seconds: 44))),
          isNull,
        );
      });

      test('not for any other error', () {
        for (final error in <Object>[
          StateError('boom'),
          TimeoutException('POST $token'),
          const OidcException('token request failed'),
        ]) {
          expect(reason(error: error), isNull, reason: '$error');
        }
      });

      test('not when a token request reached the suite', () {
        for (final entry in <Map<String, dynamic>>[
          {'msg': 'Incoming HTTP request to /test/abc/token', 'time': 5},
          {'msg': 'Incoming HTTP request to /test/a/alias/token', 'time': 5},
          {'msg': 'Incoming HTTP request to /test-mtls/abc/token?x=1'},
          {'msg': 'Token endpoint', 'startBlock': true, 'time': 5},
          {'msg': 'Token endpoint - Refresh Request', 'startBlock': true},
        ]) {
          expect(
            reason(log: [...withAuthorize, entry]),
            isNull,
            reason: '${entry['msg']}',
          );
        }
      });

      test('not when the suite log is unreadable or shows no authorization '
          'request', () {
        expect(reason(log: const []), isNull);
        expect(reason(log: noAuthorize), isNull);
      });
    });

    group('clientGaveUp', () {
      test("is the native timeout event's own time when there is one", () {
        final g = clientGaveUp(
          timeoutEventAtMs: gaveUp,
          loginStartedAtMs: loginStart,
          loginElapsed: const Duration(milliseconds: 95614),
        );
        expect(g?.atMs, gaveUp);
        expect(g?.source, 'native-timeout-event');
      });

      // The fallback, never the elapsed time on its own: on iOS it includes
      // the sheet settling (95614 ms in that run, past the 94520 ms event).
      test('falls back to the login start plus the stopwatch', () {
        final g = clientGaveUp(
          timeoutEventAtMs: null,
          loginStartedAtMs: loginStart,
          loginElapsed: const Duration(milliseconds: 10200),
        );
        expect(g?.atMs, loginStart + 10200);
        expect(g?.source, 'login-start-plus-elapsed');
      });

      test('is unknown without either', () {
        expect(
          clientGaveUp(
            timeoutEventAtMs: null,
            loginStartedAtMs: null,
            loginElapsed: Duration.zero,
          ),
          isNull,
        );
      });
    });

    group('summarizeNativeBrowserEvents', () {
      final at = DateTime.fromMillisecondsSinceEpoch(gaveUp);
      final timeout = OidcBrowserFlowFailedEvent(
        at: at,
        error: const OidcNativeError(
          kind: OidcNativeErrorKind.platformError,
          raw: {'code': OidcNativeErrorCodes.timeout, 'afterSeconds': 90},
        ),
      );

      test('finds the timeout event and its time', () {
        final summary = summarizeNativeBrowserEvents([
          OidcBrowserOpenedEvent(
            at: DateTime.fromMillisecondsSinceEpoch(loginStart + 20),
          ),
          timeout,
        ]);
        expect(summary.timeoutAtMs, gaveUp);
        expect(summary.receivedRedirect, isFalse);
      });

      test('another failure is not the timeout', () {
        final summary = summarizeNativeBrowserEvents([
          OidcBrowserFlowFailedEvent(
            at: at,
            error: const OidcNativeError(
              kind: OidcNativeErrorKind.platformError,
              raw: {'code': 'START_FAILED'},
            ),
          ),
        ]);
        expect(summary.timeoutAtMs, isNull);
      });

      test('sees a redirect', () {
        final summary = summarizeNativeBrowserEvents([
          OidcBrowserRedirectReceivedEvent(at: at),
          timeout,
        ]);
        expect(summary.receivedRedirect, isTrue);
      });

      test('web and desktop send no events: nothing is known', () {
        final summary = summarizeNativeBrowserEvents(const []);
        expect(summary.receivedRedirect, isFalse);
        expect(summary.timeoutAtMs, isNull);
      });
    });

    test("a plan's end is recorded with its rerun count", () {
      final line = conformancePlanDoneEvent(
        plan: 'oidcc-client-basic-certification-test-plan',
        planId: 'p1',
        platform: 'android',
        modules: 30,
        reruns: 1,
      );
      expect(line, startsWith('$conformanceEventMarker {'));
      expect(jsonDecode(line.substring(conformanceEventMarker.length + 1)), {
        'schema': 'oidc.e2e_event/1',
        'type': 'conformance_plan_done',
        'plan': 'oidcc-client-basic-certification-test-plan',
        'plan_id': 'p1',
        'platform': 'android',
        'modules': 30,
        'reruns': 1,
      });
    });

    test('the no-token smoke test is recorded too', () {
      final line = conformanceSmokeDoneEvent(platform: 'linux');
      expect(jsonDecode(line.substring(conformanceEventMarker.length + 1)), {
        'schema': 'oidc.e2e_event/1',
        'type': 'conformance_smoke_done',
        'platform': 'linux',
      });
    });

    test('a rerun is recorded as one structured event line', () {
      final line = conformanceRerunEvent(
        module: 'oidcc-client-test-scope-userinfo-claims',
        plan: 'oidcc-client-basic-certification-test-plan',
        platform: 'ios',
        instanceId: 'abc123',
        attempt: 1,
        reason: ConformanceRerunReason.lateRequest,
        loginStartedAtMs: loginStart,
        firstRequestAtMs: loginStart + 94820,
        gaveUp: (atMs: gaveUp, source: 'native-timeout-event'),
        flowTimeout: const Duration(seconds: 90),
      );
      expect(line, isNot(contains('\n')));
      expect(line, startsWith('$conformanceEventMarker {'));
      final json =
          jsonDecode(line.substring(conformanceEventMarker.length + 1))
              as Map<String, dynamic>;
      expect(json, {
        'schema': 'oidc.e2e_event/1',
        'type': 'conformance_rerun',
        'module': 'oidcc-client-test-scope-userinfo-claims',
        'plan': 'oidcc-client-basic-certification-test-plan',
        'platform': 'ios',
        'instance': 'abc123',
        'attempt': 1,
        'reason': 'late-request',
        'login_started_at_ms': loginStart,
        'first_request_at_ms': loginStart + 94820,
        'gave_up_at_ms': gaveUp,
        'gave_up_source': 'native-timeout-event',
        'flow_timeout_ms': 90000,
      });
      // The iOS unified log keeps a message only up to about 1 KB.
      expect(utf8.encode(line).length, lessThan(800));
    });

    test('a late request never reruns an instance that has a verdict', () {
      expect(lateRerun(status: 'FINISHED'), isFalse);
      expect(lateRerun(status: 'INTERRUPTED'), isFalse);
    });

    test("the flow timeout is read from the platform's own options", () {
      const options = OidcPlatformSpecificOptions(
        ios: OidcNativeOptionsApple(flowTimeoutSeconds: 90),
        android: OidcNativeOptionsAndroid(flowTimeoutSeconds: 45),
      );
      expect(flowTimeoutFor(options, 'ios'), const Duration(seconds: 90));
      expect(flowTimeoutFor(options, 'android'), const Duration(seconds: 45));
      expect(flowTimeoutFor(options, 'linux'), isNull);
      expect(flowTimeoutFor(null, 'ios'), isNull);
      expect(flowTimeoutFor(options, 'fuchsia'), isNull);
    });

    // One untimed entry could be the earliest, so a later timed one must not
    // stand in for it.
    test('the first arrival is unknown when an authorization entry has no '
        'time', () {
      expect(
        firstAuthorizationRequestAtMs([
          {'msg': 'Incoming HTTP request to /test/a/authorize'},
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 9},
        ]),
        isNull,
      );
    });

    test('the first arrival is the earliest authorization entry', () {
      expect(
        firstAuthorizationRequestAtMs(authorizeAt(94820)),
        loginStart + 94820,
      );
      expect(firstAuthorizationRequestAtMs(noAuthorize), isNull);
      expect(
        firstAuthorizationRequestAtMs([
          {'msg': 'Authorization endpoint', 'startBlock': true, 'time': 7},
          {'msg': 'Incoming HTTP request to /test/a/authorize', 'time': 9},
        ]),
        7,
      );
    });

    test('e2e-gap-audit defect 7: a client that threw a real error is never '
        'rerun, even when the suite saw no authorization request', () {
      expect(
        rerun(
          clientError: const OidcException(
            'Native authorize failed (START_FAILED): system sheet was not '
            'presented',
          ),
        ),
        isFalse,
      );
      expect(rerun(clientError: StateError('boom')), isFalse);
    });

    test("the stall's own signatures still rerun: no error, the flow "
        'timeout, and the forced stall', () {
      expect(rerun(), isTrue);
      expect(
        rerun(
          clientError: const OidcFlowTimeoutException(),
          clientGaveUpAtMs: 1798000000000 + 90000,
        ),
        isTrue,
      );
      expect(rerun(clientError: const ConformanceForcedStall('m')), isTrue);
    });

    test('reruns once when the instance is still WAITING and no '
        'authorization request ever arrived', () {
      expect(rerun(), isTrue);
    });

    test('never reruns once an authorization request was handled '
        '(every negative module ends like this)', () {
      expect(rerun(log: withAuthorize), isFalse);
    });

    test('a request the suite REFUSED still arrived, so no rerun', () {
      expect(suiteLogShowsAuthorizationRequest(refusedAuthorize), isTrue);
      expect(rerun(log: refusedAuthorize), isFalse);
    });

    test('the arrival line counts with a query string too', () {
      expect(
        suiteLogShowsAuthorizationRequest([
          {
            'msg': 'Incoming HTTP request to /test/abc/authorize?state=x',
            'time': 1,
          },
        ]),
        isTrue,
      );
    });

    test('other endpoints arriving do not count', () {
      expect(
        suiteLogShowsAuthorizationRequest([
          {'msg': 'Incoming HTTP request to /test/abc/jwks', 'time': 1},
          {
            'msg': [
              'Incoming HTTP request to /test/abc',
              '.well-known/openid-configuration',
            ].join('/'),
            'time': 2,
          },
        ]),
        isFalse,
      );
    });

    for (final (status, result) in [
      ('FINISHED', 'FAILED'),
      ('FINISHED', 'PASSED'),
      ('INTERRUPTED', 'FAILED'),
    ]) {
      test('never reruns an instance that has a verdict '
          '($status/$result), whatever its log shows', () {
        expect(rerun(status: status), isFalse);
      });
    }

    test('an unknown status (summary unreadable) proves nothing', () {
      expect(rerun(status: null), isFalse);
    });

    test('never reruns a rerun', () {
      expect(maxModuleReruns, 1);
      expect(rerun(attempt: 2), isFalse);
    });

    test('never reruns a login that succeeded', () {
      expect(rerun(loggedIn: true), isFalse);
    });

    test('an unreadable (empty) log proves nothing, so no rerun', () {
      expect(rerun(log: const []), isFalse);
    });

    test('a log line that merely mentions authorization is not a request '
        'block', () {
      expect(
        suiteLogShowsAuthorizationRequest([
          {'msg': 'Authorization endpoint response params', 'time': 1},
        ]),
        isFalse,
      );
    });
  });

  // #469: on iOS the per-module failure line is the only harness output in
  // the job log, so it has to say by itself whether the suite ever received
  // the authorization request -- the question a stuck `status=WAITING`
  // negative module could not answer.
  group('describeSuiteLogForFailure', () {
    Map<String, dynamic> block(String msg, int time) => {
      'msg': msg,
      'startBlock': true,
      'time': time,
    };

    test('says so when the suite never received an authorization '
        'request', () {
      final digest = describeSuiteLogForFailure([
        {'msg': 'Setup Done', 'time': 1000},
        block('Discovery endpoint', 2000),
        block('Jwks endpoint', 2500),
      ]);
      expect(digest, contains('NO authorization request received'));
      expect(digest, contains('Discovery endpoint'));
      expect(digest, contains('Jwks endpoint'));
    });

    test('times every request block from the first authorization '
        'request', () {
      final digest = describeSuiteLogForFailure([
        block('Discovery endpoint', 9000),
        block('Authorization endpoint', 10000),
        {'msg': 'Created authorization code', 'time': 10100},
        block('Jwks endpoint', 15020),
      ]);
      expect(digest, isNot(contains('NO authorization request')));
      expect(digest, contains('Discovery endpoint@-1.00s'));
      expect(digest, contains('Authorization endpoint@+0.00s'));
      expect(digest, contains('Jwks endpoint@+5.02s'));
    });

    test('ends with the last entries, error included', () {
      final digest = describeSuiteLogForFailure([
        block('Authorization endpoint', 0),
        {'msg': 'one', 'time': 1},
        {'msg': 'two', 'time': 2},
        {
          'msg': 'Got unexpected HTTP call',
          'result': 'FAILURE',
          'error': 'boom',
          'time': 3,
        },
      ], tailLength: 2);
      expect(digest, contains('last 2:'));
      expect(digest, isNot(contains('one')));
      expect(digest, contains('two'));
      expect(digest, contains('[FAILURE]@+0.00s Got unexpected HTTP call'));
      expect(digest, contains('error: boom'));
    });

    test('places the first authorization request against the client login '
        'start when that is known', () {
      final entries = [
        block('Discovery endpoint', 100000),
        block('Authorization endpoint', 150000),
      ];
      expect(
        describeSuiteLogForFailure(entries, clientLoginStartedAtMs: 100250),
        contains(
          'first authorization request arrived 49.75s after the client '
          'started the login',
        ),
      );
      expect(
        describeSuiteLogForFailure(entries),
        isNot(contains('after the client started the login')),
      );
    });

    test('an empty log is reported, not hidden', () {
      expect(
        describeSuiteLogForFailure(const []),
        'suite log: empty or unreadable',
      );
    });
  });
}
