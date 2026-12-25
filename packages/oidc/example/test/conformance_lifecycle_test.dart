@TestOn('vm')
library;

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

  group('late-sheet measurement (#518)', () {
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
    const domain = 'com.apple.AuthenticationServices.WebAuthenticationSession';

    // A then B with the second cancel on: A's completion fires right after
    // its cancel, its late sheet shows 2 s later and goes 600 ms after the
    // second cancel, and B signs in.
    final aThenB = [
      ev('5', 1000, 'opening'),
      ev('5', 1100, 'opened'),
      w('5', 1150, 'deferredCancelExpired', {'waitedMs': 0}),
      ev('5', 1150, 'cancelled'),
      w('5', 1170, 'settled'),
      ev('6', 1200, 'opening'),
      ev('6', 1210, 'opened'),
      w('5', 1300, 'sessionCompleted', {
        'flowState': 'retired',
        'outcome': 'error',
        'nativeDomain': domain,
        'nativeCode': 1,
      }),
      w('5', 3150, 'presentedChanged', {'sheets': 's1', 'activeFlowId': '6'}),
      w('5', 3150, 'lateSheetSeen', {'sheet': 's1', 'activeFlowId': '6'}),
      w('5', 3150, 'recancelled', {'sheet': 's1'}),
      w('6', 3160, 'sheetSeen'),
      w('5', 3750, 'lateSheetGone', {
        'sheet': 's1',
        'sinceSeenMs': 600,
        'sinceRecancelMs': 600,
      }),
      w('6', 9000, 'sessionCompleted', {
        'flowState': 'active',
        'outcome': 'callback',
      }),
    ];

    test('answers the three questions from one ordered trace', () {
      final s = lateSheetRunSummary(aThenB, bSignedIn: true, bMs: 8000);
      expect(s['a_flow'], '5');
      expect(s['b_flow'], '6');
      expect(s['b_started_after_a_settled'], isTrue);
      expect(s['a_completion_ms'], 150);
      expect(s['a_completion_state'], 'retired');
      expect(s['a_completion_code'], 1);
      expect(s['late_sheet_ms'], 2000);
      expect(s['late_sheet_active_flow'], '6');
      expect(s['completion_before_late_sheet'], isTrue);
      expect(s['recancelled'], isTrue);
      expect(s['sheet_result'], 'gone');
      expect(s['gone_after_recancel_ms'], 600);
      expect(s['b_sheet_seen_ms'], 2010);
      expect(s['b_completion_ms'], 7850);
      expect(s['b_completion_outcome'], 'callback');
      expect(s['b_signed_in'], isTrue);
    });

    test('reports a sheet that stays, and a run with no late sheet', () {
      final stays = lateSheetRunSummary([
        w('1', 0, 'deferredCancelExpired'),
        ev('1', 0, 'cancelled'),
        w('1', 900, 'lateSheetSeen', {'sheet': 's1'}),
        w('1', 30900, 'lateSheetStillPresent', {
          'sheet': 's1',
          'sinceSeenMs': 30000,
        }),
      ]);
      expect(stays['sheet_result'], 'stillPresent');
      expect(stays['still_present_after_ms'], 30000);
      expect(stays['recancelled'], isFalse);
      expect(stays['b_flow'], isNull);
      expect(stays['b_started_after_a_settled'], isNull);
      expect(stays['a_completion_ms'], isNull);
      expect(stays['completion_before_late_sheet'], isNull);

      final none = lateSheetRunSummary([
        w('1', 0, 'deferredCancelExpired'),
        ev('1', 0, 'cancelled'),
        w('1', 30000, 'noLateSheet', {'afterMs': 30000}),
      ]);
      expect(none['sheet_result'], 'none');
    });

    test('flags a run that never reached the forced ordering', () {
      final s = lateSheetRunSummary([
        ev('1', 0, 'opened'),
        w('1', 40, 'sheetSeen'),
        ev('1', 60, 'cancelled'),
      ]);
      expect(s['a_flow'], isNull);
      expect(s['sheet_result'], 'unresolved');
    });

    test('B opened before A settled is not the forced ordering', () {
      final s = lateSheetRunSummary([
        w('1', 0, 'deferredCancelExpired'),
        ev('1', 0, 'cancelled'),
        ev('2', 5, 'opened'),
        w('1', 10, 'settled'),
      ]);
      expect(s['b_started_after_a_settled'], isFalse);
    });

    test('places the completion relative to the cleanup dismissal', () {
      final s = lateSheetRunSummary([
        w('3', 0, 'deferredCancelExpired'),
        ev('3', 0, 'cancelled'),
        w('3', 60, 'lateSheetSeen', {'sheet': 's1'}),
        w('3', 30060, 'lateSheetStillPresent', {'sheet': 's1'}),
        {
          'type': 'cleanup',
          'flowId': '3',
          'timestampMs': 30100,
          'before': 3,
          'after': 0,
          'ms': 310,
        },
        w('3', 30400, 'sessionCompleted', {
          'flowState': 'retired',
          'outcome': 'error',
          'nativeCode': 1,
        }),
      ]);
      expect(s['cleanup_ms'], 30100);
      expect(s['a_completion_ms'], 30400);
      expect(s['completion_after_cleanup'], isTrue);
      expect(s['completion_before_late_sheet'], isFalse);
      expect(
        lateSheetTraceText([
          {
            'type': 'cleanup',
            'flowId': '3',
            'timestampMs': 0,
            'before': 3,
            'after': 0,
            'ms': 310,
          },
        ]).single,
        '+0ms 3:cleanup(before=3 after=0 ms=310)',
      );
    });

    test('option (c): times the deferred cancel, the dismissal and B', () {
      final s = deferredCancelRunSummary(
        [
          ev('7', 0, 'opening'),
          ev('7', 5, 'opened'),
          w('7', 60, 'cancelDeferred'),
          ev('8', 70, 'opening'),
          w('8', 70, 'waitingForDismissal'),
          w('7', 1260, 'sheetSeen'),
          ev('7', 1260, 'cancelled'),
          w('7', 1700, 'sessionCompleted', {'outcome': 'error'}),
          w('7', 1800, 'settled', {'waitedMs': 540, 'capped': false}),
          ev('8', 1801, 'opened'),
          w('8', 2400, 'sheetSeen'),
          {
            'type': 'cleanup',
            'flowId': '7',
            'timestampMs': 9000,
            'before': 0,
            'after': 0,
            'ms': 0,
          },
        ],
        bSignedIn: true,
        bMs: 6000,
      );
      expect(s['a_flow'], '7');
      expect(s['b_flow'], '8');
      expect(s['a_sheet_seen_ms'], 1200);
      expect(s['a_cancelled_ms'], 1200);
      expect(s['a_timed_out'], isFalse);
      expect(s['a_settle_ms'], 540);
      expect(s['a_settle_capped'], isFalse);
      expect(s['a_completion_ms'], 1640);
      expect(s['b_wait_ms'], 1731);
      expect(s['b_sheet_seen_ms'], 2340);
      expect(s['presented_at_cleanup'], 0);
      expect(s['b_signed_in'], isTrue);
    });

    test('option (c): a cancel that came after the sheet has no a_flow', () {
      final s = deferredCancelRunSummary([
        ev('1', 0, 'opened'),
        w('1', 40, 'sheetSeen'),
        ev('1', 60, 'cancelled'),
      ]);
      expect(s['a_flow'], isNull);
      expect(s['a_settle_ms'], isNull);
    });

    test('the trace text keeps the order and the measured fields', () {
      final lines = lateSheetTraceText(aThenB);
      expect(lines, hasLength(aThenB.length));
      expect(lines.first, '+0ms 5:opening');
      expect(
        lines[7],
        '+300ms 5:sessionCompleted(flowState=retired outcome=error '
        'nativeCode=1)',
      );
      expect(
        lines[12],
        '+2750ms 5:lateSheetGone(sheet=s1 sinceRecancelMs=600 '
        'sinceSeenMs=600)',
      );
    });
  });
}
