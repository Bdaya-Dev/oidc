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
}
