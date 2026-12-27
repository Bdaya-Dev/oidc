@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/api.dart'
    show LogoutStateOutcome, expectedLogoutStateOutcome;
import '../integration_test/conformance/lifecycle.dart';
import '../integration_test/conformance/manager.dart';
import '../integration_test/desktop_shared_port_e2e.dart'
    show canRunDesktopSharedPort, desktopSharedPortRedirectUri;
import '../integration_test/helpers.dart';
import '../integration_test/shared_e2e.dart' show canGenerateSessionState;

void main() {
  group('lifecyclePlanFor', () {
    test('logs out with the RP-initiated logout plan where the suite can '
        'generate a session state', () {
      final plan = lifecyclePlanFor(canGenerateSessionState: true);
      expect(plan.planName, 'oidcc-client-rp-initiated-logout-rp-basic');
      expect(plan.moduleName, 'oidcc-client-test-rp-init-logout');
      expect(plan.clientAuthType, 'client_secret_basic');
      expect(plan.logsOut, isTrue);
    });

    test('falls back to Basic logins for a host-less (private-use scheme) '
        'redirect URI', () {
      final native = Uri.parse('com.bdayadev.oidc.example:/oauth2redirect');
      expect(canGenerateSessionState(native), isFalse);
      final plan = lifecyclePlanFor(
        canGenerateSessionState: canGenerateSessionState(native),
      );
      expect(plan.planName, 'oidcc-client-basic-certification-test-plan');
      expect(plan.moduleName, 'oidcc-client-test');
      expect(plan.logsOut, isFalse);
    });

    test('desktop loopback redirects can log out', () {
      expect(
        canGenerateSessionState(Uri.parse('http://localhost:22434')),
        isTrue,
      );
    });
  });

  test('only android, ios and macos have the native flow queue', () {
    for (final p in ['android', 'ios', 'macos']) {
      expect(platformHasNativeFlowQueue(p), isTrue, reason: p);
    }
    for (final p in ['linux', 'windows', 'Web']) {
      expect(platformHasNativeFlowQueue(p), isFalse, reason: p);
    }
    expect(
      nativeQueuePlatforms.containsAll(['android', 'ios', 'macos']),
      isTrue,
    );
    // The names must be the ones getPlatformName() returns.
    expect(getPlatformName(), isNotEmpty);
  });

  test('native, desktop and web platforms cancel a running flow', () {
    for (final p in ['android', 'ios', 'macos', 'linux', 'windows']) {
      expect(platformCancelsRunningFlow(p), isTrue, reason: p);
    }
    // The web closes the popup, tab or iframe of the flow.
    expect(platformCancelsRunningFlow('Web'), isTrue);
    // Desktop loopback has no native browser queue (no native events).
    expect(platformHasNativeFlowQueue('linux'), isFalse);
  });

  test('only OidcFlowTimeoutException counts as the distinct timeout', () {
    expect(isDistinctFlowTimeout(const OidcFlowTimeoutException()), isTrue);
    expect(isDistinctFlowTimeout(null), isFalse, reason: 'null = cancel');
    expect(
      isDistinctFlowTimeout(
        const OidcException('The flow timed out after 8 seconds'),
      ),
      isFalse,
      reason: 'a plain OidcException is not distinct',
    );
  });

  test('signInSilent must open no browser except on web', () {
    expect(silentSignInMustOpenNoBrowser(isWeb: false), isTrue);
    expect(silentSignInMustOpenNoBrowser(isWeb: true), isFalse);
  });

  test('native events stayed per manager only when both saw some and none '
      'overlap', () {
    expect(nativeEventsStayedPerManager({'1'}, {'2'}), isTrue);
    expect(nativeEventsStayedPerManager({'1', '2'}, {'2'}), isFalse);
    expect(nativeEventsStayedPerManager({}, {'2'}), isFalse);
  });

  test('outcomes print as PASS/FAIL/SKIP and skipped ones do not fail', () {
    expect(const LifecycleOutcome.passed('a').toString(), 'PASS a');
    expect(const LifecycleOutcome.failed('b', 'x').toString(), 'FAIL b: x');
    const skipped = LifecycleOutcome.skipped('c', 'y');
    expect(skipped.toString(), 'SKIP c: y');
    expect(skipped.passed, isTrue);
  });

  test('conformanceOptionsWithFlowTimeout sets every platform timeout and '
      'keeps the ephemeral Apple sessions', () {
    final o = conformanceOptionsWithFlowTimeout(8);
    expect(o.android.flowTimeoutSeconds, 8);
    expect(o.ios.flowTimeoutSeconds, 8);
    expect(o.macos.flowTimeoutSeconds, 8);
    expect(o.linux.flowTimeoutSeconds, 8);
    expect(o.windows.flowTimeoutSeconds, 8);
    expect(o.web.flowTimeoutSeconds, 8);
    expect(o.ios.prefersEphemeralWebBrowserSession, isTrue);
    expect(o.macos.prefersEphemeralWebBrowserSession, isTrue);
  });

  test('conformanceManager takes an id, so several managers are distinct '
      'owners', () {
    OidcUserManager make(String id) => conformanceManager(
      'https://www.certification.openid.net/test/x/',
      id: id,
      clientId: 'c',
      clientSecret: 's',
      redirectUri: Uri.parse('com.bdayadev.oidc.example:/oauth2redirect'),
    );
    final a = make('a');
    final b = make('b');
    expect(a.interactionOwnerId, 'a');
    expect(b.interactionOwnerId, 'b');
    expect(a.settings.options, isNotNull);
  });

  test('the foreign and missing state logout modules expect a platform '
      'specific outcome', () {
    const other = 'oidcc-client-test-rp-init-logout-other-state';
    const none = 'oidcc-client-test-rp-init-logout-no-state';
    expect(
      expectedLogoutStateOutcome(other, platform: 'Web'),
      LogoutStateOutcome.timeout,
    );
    expect(
      expectedLogoutStateOutcome(none, platform: 'Web'),
      LogoutStateOutcome.timeout,
    );
    for (final p in ['linux', 'windows']) {
      expect(
        expectedLogoutStateOutcome(other, platform: p),
        LogoutStateOutcome.stateMismatch,
      );
      expect(
        expectedLogoutStateOutcome(none, platform: p),
        LogoutStateOutcome.returnsAtOnce,
      );
    }
    expect(
      expectedLogoutStateOutcome(
        'oidcc-client-test-rp-init-logout',
        platform: 'linux',
      ),
      LogoutStateOutcome.unconstrained,
    );
    expect(
      expectedLogoutStateOutcome(other, platform: 'macos'),
      LogoutStateOutcome.unconstrained,
    );
  });

  test('the shared-port scenarios run on linux, windows and macOS with a '
      'token, on a fixed port', () {
    for (final p in ['linux', 'windows', 'macos']) {
      expect(canRunDesktopSharedPort(platformName: p, token: 't'), isTrue);
      expect(canRunDesktopSharedPort(platformName: p, token: ''), isFalse);
    }
    for (final p in ['android', 'ios', 'Web']) {
      expect(canRunDesktopSharedPort(platformName: p, token: 't'), isFalse);
    }
    expect(desktopSharedPortRedirectUri().port, isNot(0));
  });

  group('native browser event lines', () {
    final at = DateTime.fromMillisecondsSinceEpoch(1766651505000);
    Map<String, dynamic> decode(String line) {
      expect(line, startsWith('$lifecycleEventMarker '));
      return jsonDecode(line.substring(lifecycleEventMarker.length + 1))
          as Map<String, dynamic>;
    }

    test('a warning keeps its code, flow, owner and native time', () {
      final line = lifecycleNativeEventLine(
        OidcBrowserNativeWarningEvent(
          code: 'deferredCancelExpired',
          at: at,
          flowId: '7',
          ownerId: 'lifecycle-dispose',
        ),
        scenario: 'dispose() mid-flow, then another manager signs in',
      );
      expect(decode(line), {
        'schema': 'oidc.e2e_event/1',
        'type': 'native_browser_event',
        'scenario': 'dispose() mid-flow, then another manager signs in',
        'event': 'warning',
        'flow_id': '7',
        'owner_id': 'lifecycle-dispose',
        'at_ms': 1766651505000,
        'code': 'deferredCancelExpired',
      });
    });

    test('opened records the session type', () {
      final json = decode(
        lifecycleNativeEventLine(
          OidcBrowserOpenedEvent(
            at: at,
            flowId: '1',
            sessionType: OidcNativeSessionType.ephemeral,
            captureMode: OidcRedirectCaptureMode.asWebAuthenticationSession,
          ),
          scenario: 's',
        ),
      );
      expect(json['event'], 'opened');
      expect(json['session_type'], 'ephemeral');
      expect(json.containsKey('owner_id'), isTrue);
      expect(json['owner_id'], isNull);
    });

    test('a timeout records the native error code', () {
      final json = decode(
        lifecycleNativeEventLine(
          OidcBrowserFlowFailedEvent(
            at: at,
            flowId: '2',
            error: const OidcNativeError(
              kind: OidcNativeErrorKind.platformError,
              raw: {'code': 'TIMEOUT', 'afterSeconds': 90},
            ),
          ),
          scenario: 's',
        ),
      );
      expect(json['event'], 'failed');
      expect(json['error'], 'TIMEOUT');
    });

    test('a failure without a code records the error kind', () {
      final json = decode(
        lifecycleNativeEventLine(
          OidcBrowserFlowFailedEvent(
            at: at,
            error: const OidcNativeError(
              kind: OidcNativeErrorKind.presentationContextNotProvided,
            ),
          ),
          scenario: 's',
        ),
      );
      expect(json['error'], 'presentationContextNotProvided');
    });

    test('opening, redirect and cancelled have their own names', () {
      String nameOf(OidcNativeBrowserEvent e) =>
          decode(lifecycleNativeEventLine(e, scenario: 's'))['event'] as String;
      expect(nameOf(OidcBrowserOpeningEvent(at: at)), 'opening');
      expect(
        nameOf(OidcBrowserRedirectReceivedEvent(at: at)),
        'redirectReceived',
      );
      expect(nameOf(OidcBrowserFlowCancelledEvent(at: at)), 'cancelled');
    });

    test('the line stays on one line and under the iOS log limit', () {
      final line = lifecycleNativeEventLine(
        OidcBrowserNativeWarningEvent(
          code: 'settleCapReached',
          at: at,
          flowId: '12',
          ownerId: 'lifecycle-after-dispose',
        ),
        scenario: 'cancelInteraction() hands over to a queued flow (popup)',
      );
      expect(line, isNot(contains('\n')));
      expect(utf8.encode(line).length, lessThan(1000));
    });

    test('the failure trace lists events in order with times relative to '
        'the first', () {
      final trace = lifecycleNativeEventTrace([
        OidcBrowserOpeningEvent(at: at, flowId: '3'),
        OidcBrowserOpenedEvent(
          at: at.add(const Duration(milliseconds: 40)),
          flowId: '3',
        ),
        OidcBrowserNativeWarningEvent(
          code: 'deferredCancelExpired',
          at: at.add(const Duration(milliseconds: 2100)),
          flowId: '3',
        ),
        OidcBrowserFlowFailedEvent(
          at: at.add(const Duration(seconds: 92)),
          flowId: '4',
          error: const OidcNativeError(
            kind: OidcNativeErrorKind.platformError,
            raw: {'code': 'TIMEOUT'},
          ),
        ),
      ]);
      expect(
        trace,
        '+0ms opening#3, +40ms opened#3, '
        '+2100ms warning:deferredCancelExpired#3, +92000ms failed:TIMEOUT#4',
      );
    });

    test('a long trace keeps the last events and says how many it dropped', () {
      final events = [
        for (var i = 0; i < 60; i++)
          OidcBrowserOpeningEvent(
            at: at.add(Duration(milliseconds: i)),
            flowId: '$i',
          ),
      ];
      final trace = lifecycleNativeEventTrace(events, keep: 20);
      expect(
        trace,
        startsWith('(40 earlier events dropped) +40ms opening#40, '),
      );
      expect(trace, endsWith('+59ms opening#59'));
      expect(
        lifecycleNativeEventTrace(events),
        startsWith('(10 earlier events dropped) +10ms opening#10, '),
      );
    });

    test('the failure detail puts the trace first, so a long stack trace '
        'cannot push it out of a truncated log', () {
      final detail = lifecycleFailureDetail(
        'threw OidcFlowTimeoutException\n#0 frame\n#1 frame',
        [OidcBrowserOpeningEvent(at: at, flowId: '1')],
      );
      expect(
        detail,
        'native events: +0ms opening#1\n'
        'threw OidcFlowTimeoutException\n#0 frame\n#1 frame',
      );
    });

    test('an empty trace says so', () {
      expect(
        lifecycleNativeEventTrace(<OidcNativeBrowserEvent>[]),
        'no native browser events',
      );
    });
  });

  group('cancel before the sheet (#518)', () {
    Map<String, Object?> w(
      String flow,
      int at,
      String code, [
      Map<String, Object?> more = const {},
    ]) => {
      'type': 'warning',
      'flowId': flow,
      'timestampMs': at,
      'code': code,
      ...more,
    };
    Map<String, Object?> ev(String flow, int at, String type) => {
      'type': type,
      'flowId': flow,
      'timestampMs': at,
    };

    // The shipped path, timed like the simulator run: A's sheet shows about
    // 100 ms after the cancel request, cancel() dismisses it, A settles and
    // B opens about 1.3 s after the request.
    final shipped = [
      ev('7', 0, 'opening'),
      ev('7', 5, 'opened'),
      w('7', 60, 'cancelDeferred'),
      ev('8', 70, 'opening'),
      w('8', 70, 'waitingForDismissal'),
      w('7', 164, 'sheetSeen', {'class': 'SFAuthenticationViewController'}),
      ev('7', 164, 'cancelled'),
      w('7', 1330, 'settled', {'waitedMs': 1166, 'capped': false}),
      ev('8', 1331, 'opened'),
      w('8', 1900, 'sheetSeen'),
    ];
    Map<String, Object?> summary(
      List<Map<String, Object?>> trace, {
      bool bSignedIn = true,
      int presentedAfter = 0,
    }) => cancelBeforeSheetSummary(
      trace,
      bSignedIn: bSignedIn,
      bMs: 3000,
      presentedAfter: presentedAfter,
      bError: bSignedIn ? null : 'TimeoutException',
    );

    test('times the wait for the sheet, the dismissal and B', () {
      final s = summary(shipped);
      expect(s['a_flow'], '7');
      expect(s['b_flow'], '8');
      expect(s['cancel_deferred'], isTrue);
      expect(s['a_sheet_seen_ms'], 104);
      expect(s['a_cancelled_ms'], 104);
      expect(s['a_wait_timed_out'], isFalse);
      expect(s['a_settle_ms'], 1166);
      expect(s['a_settle_capped'], isFalse);
      expect(s['stale_sheets'], 0);
      expect(s['b_started_after_a_settled'], isTrue);
      expect(s['b_wait_ms'], 1261);
      expect(cancelBeforeSheetProblems(s), isEmpty);
    });

    test('a cancel that came after the sheet still has to leave nothing', () {
      final s = summary([
        ev('1', 0, 'opened'),
        w('1', 40, 'sheetSeen'),
        ev('1', 60, 'cancelled'),
        w('1', 900, 'settled', {'waitedMs': 840, 'capped': false}),
        ev('2', 901, 'opened'),
      ]);
      expect(s['cancel_deferred'], isFalse);
      expect(s['a_sheet_seen_ms'], isNull);
      expect(cancelBeforeSheetProblems(s), isEmpty);
    });

    test('fails a run whose cancel did not wait for the sheet', () {
      final s = summary([
        ev('1', 0, 'opened'),
        w('1', 10, 'cancelDeferred'),
        ev('1', 20, 'cancelled'),
        w('1', 50, 'settled', {'waitedMs': 30, 'capped': false}),
        ev('2', 51, 'opened'),
        w('1', 150, 'staleSheetSeen'),
      ], presentedAfter: 3);
      expect(cancelBeforeSheetProblems(s), [
        "A's sheet never showed after the cancel request",
        'a late sheet showed after its flow had ended',
        '3 controllers were still presented after B finished',
      ]);
    });

    test('fails a run that gave up waiting, or where B is hurt', () {
      final s = summary([
        ev('1', 0, 'opened'),
        w('1', 10, 'cancelDeferred'),
        w('1', 60010, 'deferredCancelTimedOut', {'waitedMs': 60000}),
        ev('1', 60010, 'cancelled'),
        ev('2', 60020, 'opened'),
        w('1', 60050, 'settled', {'waitedMs': 40, 'capped': false}),
      ], bSignedIn: false);
      expect(cancelBeforeSheetProblems(s), [
        "A's sheet never showed after the cancel request",
        "the cancel gave up waiting for A's sheet",
        'B started before A settled',
        'B did not sign in (TimeoutException)',
      ]);
    });

    test('fails a run where A never opened or never settled', () {
      expect(cancelBeforeSheetProblems(summary(const [])), [
        "A's browser never opened",
      ]);
      expect(
        cancelBeforeSheetProblems(
          summary([ev('1', 0, 'opened'), ev('1', 50, 'cancelled')]),
        ),
        ['A never settled', "B's browser never opened"],
      );
    });

    test('the trace text keeps the order and the useful fields', () {
      final lines = coordinatorTraceText(shipped);
      expect(lines, hasLength(shipped.length));
      expect(lines.first, '+0ms 7:opening');
      expect(
        lines[5],
        '+164ms 7:sheetSeen(class=SFAuthenticationViewController)',
      );
      expect(lines[7], '+1330ms 7:settled(waitedMs=1166 capped=false)');
    });
  });
  group('a flow that ends with its sheet unseen', () {
    Map<String, Object?> w(
      String flow,
      String code, [
      Map<String, Object?> more = const {},
    ]) => {'type': 'warning', 'flowId': flow, 'code': code, ...more};
    Map<String, Object?> ev(String flow, String type) => {
      'type': type,
      'flowId': flow,
    };
    Map<String, Object?> summary(
      List<Map<String, Object?>> trace, {
      bool aTimedOut = true,
      bool bSignedIn = true,
      int presentedAfter = 0,
    }) => sheetSeenAtRetireSummary(
      trace,
      aTimedOut: aTimedOut,
      bSignedIn: bSignedIn,
      presentedAfter: presentedAfter,
      bError: bSignedIn ? null : 'TimeoutException',
    );

    test('passes when the extra look at retire saw the sheet', () {
      final s = summary([
        ev('3', 'opening'),
        ev('3', 'opened'),
        ev('3', 'timeout'),
        w('3', 'sheetSeen', {'via': 'retire'}),
        w('3', 'settled', {'waitedMs': 1100, 'capped': false}),
        ev('4', 'opening'),
        ev('4', 'opened'),
        w('4', 'sheetSeen'),
      ]);
      expect(s['a_flow'], '3');
      expect(s['b_flow'], '4');
      expect(s['a_seen_by_poll'], isFalse);
      expect(s['a_seen_at_retire_after_timeout'], isTrue);
      expect(s['b_sheet_seen'], isTrue);
      expect(sheetSeenAtRetireProblems(s), isEmpty);
    });

    test('fails when the look missed the sheet and B lost its own', () {
      // What a retire without the extra look produces: the settle tick sees
      // the dismissing sheet, A is stale-risk, and B's sheet is taken for A's.
      final s = summary([
        ev('3', 'opened'),
        ev('3', 'timeout'),
        w('3', 'sheetSeen'),
        w('3', 'settled', {'waitedMs': 1100, 'capped': false}),
        ev('4', 'opened'),
        w('3', 'staleSheetSeen'),
      ]);
      expect(s['a_seen_by_poll'], isFalse);
      expect(sheetSeenAtRetireProblems(s), [
        "the extra look when A retired did not see A's sheet",
        'a sheet was taken for a stale one',
        "B's sheet was not counted as B's",
      ]);
    });

    test(
      'fails when the hook did not hide the sheet or A did not time out',
      () {
        final s = summary(
          [
            ev('1', 'opened'),
            w('1', 'sheetSeen'),
            ev('1', 'cancelled'),
            ev('2', 'opened'),
            w('2', 'sheetSeen'),
          ],
          aTimedOut: false,
          bSignedIn: false,
          presentedAfter: 1,
        );
        expect(sheetSeenAtRetireProblems(s), [
          "the poll saw A's sheet: the hook did not hide it",
          "A's flow timeout did not end A",
          "the extra look when A retired did not see A's sheet",
          'B did not sign in (TimeoutException)',
          '1 controllers were still presented after B finished',
        ]);
      },
    );

    test('stops at a run where A never opened', () {
      expect(sheetSeenAtRetireProblems(summary(const [])), [
        "A's browser never opened",
      ]);
    });
  });
}
