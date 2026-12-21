import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_android/oidc_android.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// A fake native Android plugin. Each authorize/endSession call stays open
/// until the test (or [autoRedirect]) resolves it. Like the real plugin it is
/// "newest wins": a call arriving while one is open ends the open one with
/// `SUPERSEDED`, so a test can tell whether Dart ever sent two at once.
class _FakeHost extends OidcAndroidHostApi {
  _FakeHost({this.autoRedirect = false});

  /// Answer every call with a redirect that echoes its `state`, a few
  /// milliseconds later.
  final bool autoRedirect;

  final calls = <({String method, String url})>[];
  final open = <Completer<String?>>[];
  int cancelCalls = 0;
  int supersededCalls = 0;

  Future<String?> _start(String method, String url, String? redirect) {
    for (final c in open) {
      if (!c.isCompleted) {
        supersededCalls++;
        c.completeError(
          PlatformException(code: OidcNativeErrorCodes.superseded),
        );
      }
    }
    calls.add((method: method, url: url));
    final c = Completer<String?>();
    open.add(c);
    if (autoRedirect) {
      Timer(const Duration(milliseconds: 5), () {
        if (c.isCompleted) return;
        final state = Uri.parse(url).queryParameters['state'];
        c.complete('$redirect?state=$state');
      });
    }
    return c.future;
  }

  @override
  Future<String?> authorize(
    String url,
    String? redirectUri,
    String? callbackScheme,
    Map<String, Object?> options,
  ) => _start('authorize', url, redirectUri);

  @override
  Future<String?> endSession(
    String url,
    String? redirectUri,
    String? callbackScheme,
    Map<String, Object?> options,
  ) => _start('endSession', url, redirectUri);

  @override
  Future<void> cancel() async {
    cancelCalls++;
    for (final c in open) {
      if (!c.isCompleted) {
        c.completeError(
          PlatformException(code: OidcNativeErrorCodes.userCancelled),
        );
      }
    }
  }

  void finish(int index, String value) => open[index].complete(value);

  void fail(int index, String code) =>
      open[index].completeError(PlatformException(code: code, message: code));
}

final _metadata = OidcProviderMetadata.fromJson(const {
  'issuer': 'https://op.example.com',
  'authorization_endpoint': 'https://op.example.com/authorize',
  'token_endpoint': 'https://op.example.com/token',
  'end_session_endpoint': 'https://op.example.com/logout',
});

OidcAuthorizeRequest _request({String state = 's', bool silent = false}) =>
    OidcAuthorizeRequest(
      clientId: 'client-1',
      redirectUri: Uri.parse('com.example.app://callback'),
      responseType: const [
        OidcConstants_AuthorizationEndpoint_ResponseType.code,
      ],
      scope: const ['openid'],
      state: state,
      prompt: silent ? const ['none'] : null,
    );

Map<String, dynamic> _owner(
  String ownerId, {
  OidcInteractiveFlowMode mode = OidcInteractiveFlowMode.queue,
}) =>
    OidcInteractiveFlowContext(ownerId: ownerId, mode: mode).attachTo(const {});

Future<void> _settle() => pumpEventQueue();

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeHost host;
  late OidcAndroid platform;

  setUp(() {
    host = _FakeHost();
    platform = OidcAndroid(
      hostApi: host,
      coordinator: OidcInteractiveFlowCoordinator(),
    );
  });

  Future<OidcAuthorizeResponse?> authorize(
    String owner, {
    String state = 's',
    bool silent = false,
    OidcInteractiveFlowMode mode = OidcInteractiveFlowMode.queue,
  }) => platform.getAuthorizationResponse(
    _metadata,
    _request(state: state, silent: silent),
    const OidcPlatformSpecificOptions(),
    _owner(owner, mode: mode),
  );

  group('B1: a second flow never silently cancels the first', () {
    test('a flow of another manager waits; both complete with their own '
        'redirect', () async {
      final a = authorize('A', state: 'a');
      final b = authorize('B', state: 'b');
      await _settle();
      expect(host.calls, hasLength(1), reason: 'B waits for A');

      host.finish(0, 'com.example.app://callback?code=a&state=a');
      expect((await a)?.state, 'a');
      await _settle();
      expect(host.calls, hasLength(2));
      host.finish(1, 'com.example.app://callback?code=b&state=b');
      expect((await b)?.state, 'b');

      expect(host.supersededCalls, 0, reason: 'never two native calls');
      expect(host.cancelCalls, 0);
    });

    test(
      'the same manager replaces its own flow: the old call returns null',
      () async {
        final first = authorize('A', state: '1');
        await _settle();
        final second = authorize('A', state: '2');
        expect(await first, isNull);
        expect(host.cancelCalls, 1);
        await _settle();
        host.finish(1, 'com.example.app://callback?code=c&state=2');
        expect((await second)?.state, '2');
        expect(host.supersededCalls, 0);
      },
    );

    test(
      'a prompt=none flow fails at once while the browser is busy',
      () async {
        final a = authorize('A');
        await expectLater(
          authorize('B', silent: true),
          throwsA(
            isA<OidcInteractionInProgressException>().having(
              (e) => e.blockingOwnerId,
              'blockingOwnerId',
              'A',
            ),
          ),
        );
        await _settle();
        expect(host.calls, hasLength(1));
        host.finish(0, 'com.example.app://callback?code=a&state=s');
        await a;
      },
    );

    test('a native SUPERSEDED is a typed error, not a null', () async {
      final a = authorize('A');
      await _settle();
      host.fail(0, OidcNativeErrorCodes.superseded);
      await expectLater(a, throwsA(isA<OidcInteractionSupersededException>()));
    });
  });

  group('A3/B2: platform code mapping', () {
    test('TIMEOUT is an OidcFlowTimeoutException, not a null', () async {
      final a = authorize('A');
      await _settle();
      host.fail(0, OidcNativeErrorCodes.timeout);
      await expectLater(
        a,
        throwsA(
          isA<OidcFlowTimeoutException>().having(
            (e) => e.code,
            'code',
            'flow_timeout',
          ),
        ),
      );
    });

    test('USER_CANCELLED stays a null', () async {
      final a = authorize('A');
      await _settle();
      host.fail(0, OidcNativeErrorCodes.userCancelled);
      expect(await a, isNull);
    });

    test('end-session TIMEOUT is an OidcFlowTimeoutException too', () async {
      final f = platform.getEndSessionResponse(
        _metadata,
        OidcEndSessionRequest(
          postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
        ),
        const OidcPlatformSpecificOptions(),
        _owner('A'),
      );
      await _settle();
      host.fail(0, OidcNativeErrorCodes.timeout);
      await expectLater(f, throwsA(isA<OidcFlowTimeoutException>()));
    });
  });

  group('cancel', () {
    test('cancelInteraction(owner) drops a queued flow without closing the '
        'running one', () async {
      final a = authorize('A');
      final b = authorize('B');
      await platform.cancelInteraction('B');
      expect(await b, isNull);
      expect(host.cancelCalls, 0);
      await _settle();
      host.finish(0, 'com.example.app://callback?code=a&state=s');
      expect(await a, isNotNull);
    });

    test('cancelInteraction(owner) closes that owner running flow', () async {
      final a = authorize('A');
      await _settle();
      await platform.cancelInteraction('A');
      expect(host.cancelCalls, 1);
      expect(await a, isNull);
    });

    test(
      'cancelAllInteractions ends everything and calls the host cancel',
      () async {
        final a = authorize('A');
        final b = authorize('B');
        await _settle();
        await platform.cancelAllInteractions();
        expect(await a, isNull);
        expect(await b, isNull);
        expect(host.cancelCalls, greaterThanOrEqualTo(1));
        expect(host.calls, hasLength(1));
      },
    );
  });

  group('a queued flow waits for the app to be resumed', () {
    tearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );

    test('it does not start while the app is in the background', () async {
      platform = OidcAndroid(hostApi: host); // the production coordinator
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final a = authorize('A', state: 'a');
      final b = authorize('B', state: 'b');
      await _settle();
      expect(host.calls, hasLength(1));

      // The Custom Tab covers the app; the redirect arrives before the host
      // activity is back in front.
      binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
      host.finish(0, 'com.example.app://callback?code=a&state=a');
      expect((await a)?.state, 'a');
      await _settle();
      expect(host.calls, hasLength(1), reason: 'B waits for the resume');

      binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle();
      expect(host.calls, hasLength(2));
      host.finish(1, 'com.example.app://callback?code=b&state=b');
      expect((await b)?.state, 'b');
    });
  });

  group('owner-tagged native events', () {
    const eventChannel =
        'dev.flutter.pigeon.oidc_platform_interface.OidcNativeEventApi'
        '.streamNativeEvents';
    const codec = StandardMethodCodec();
    final messenger = binding.defaultBinaryMessenger;

    setUp(() {
      messenger.setMockMessageHandler(
        eventChannel,
        (_) async => codec.encodeSuccessEnvelope(null),
      );
    });
    tearDown(() => messenger.setMockMessageHandler(eventChannel, null));

    Future<void> push(String type, String flowId) async {
      await messenger.handlePlatformMessage(
        eventChannel,
        codec.encodeSuccessEnvelope(<String, Object?>{
          'type': type,
          'flowId': flowId,
        }),
        (_) {},
      );
      await _settle();
    }

    test('each event carries the owner of the flow that produced it', () async {
      final got = <(String?, String?)>[];
      final sub = platform.nativeBrowserEvents().listen(
        (e) => got.add((e.flowId, e.ownerId)),
      );
      await _settle();

      final a = authorize('A');
      await _settle();
      await push('opening', '1');
      host.finish(0, 'com.example.app://callback?code=a&state=s');
      await a;
      final b = authorize('B');
      await _settle();
      await push('opening', '2');
      await push('cancelled', '1'); // late event of A's flow
      host.finish(1, 'com.example.app://callback?code=b&state=s');
      await b;

      expect(got, [('1', 'A'), ('2', 'B'), ('1', 'A')]);
      await sub.cancel();
    });
  });

  test(
    'logout of three managers at once ends all three IdP sessions',
    () async {
      host = _FakeHost(autoRedirect: true);
      platform = OidcAndroid(
        hostApi: host,
        coordinator: OidcInteractiveFlowCoordinator(),
      );
      final managers = [
        for (final id in ['m1', 'm2', 'm3']) _PlatformManager(platform, id),
      ];
      for (final m in managers) {
        await m.init();
        await m.seedUser();
      }

      await Future.wait(managers.map((m) => m.logout()));

      expect(host.calls.map((c) => c.method), everyElement('endSession'));
      expect(host.calls, hasLength(3));
      expect(host.supersededCalls, 0, reason: 'no end-session was cut short');
      for (final m in managers) {
        expect(m.currentUser, isNull);
        expect(m.endSessionResults, [
          isNotNull,
        ], reason: '${m.id} got its own end-session redirect, not a null');
      }
      for (final m in managers) {
        await m.dispose();
      }
    },
  );
}

/// A manager that routes its browser flows through [platform], the way
/// `OidcUserManager` routes them through `OidcPlatform.instance`.
class _PlatformManager extends OidcUserManagerBase {
  _PlatformManager(this.platform, String id)
    : super(
        id: id,
        discoveryDocument: _metadata,
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: OidcMemoryStore(),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://callback'),
          postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );

  final OidcAndroid platform;
  final endSessionResults = <OidcEndSessionResponse?>[];

  Future<void> seedUser() async => userSubject.add(
    await OidcUser.fromIdToken(
      token: OidcToken(
        creationTime: DateTime.now().toUtc(),
        idToken: _unsignedIdToken,
        accessToken: 'at',
        tokenType: 'Bearer',
      ),
    ),
  );

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => platform.getAuthorizationResponse(
    metadata,
    request,
    options,
    preparationResult,
  );

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final r = await platform.getEndSessionResponse(
      metadata,
      request,
      options,
      preparationResult,
    );
    endSessionResults.add(r);
    return r;
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => platform.prepareForRedirectFlow(options);

  @override
  Future<void> cancelPlatformInteraction(String ownerId) =>
      platform.cancelInteraction(ownerId);

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}

// {"alg":"none"} . {"iss":"https://op.example.com","sub":"u","aud":"client-1",
// "exp":4102444800,"iat":1700000000} . (no signature)
const _unsignedIdToken =
    'eyJhbGciOiJub25lIn0.'
    'eyJpc3MiOiJodHRwczovL29wLmV4YW1wbGUuY29tIiwic3ViIjoidSIsImF1ZCI6ImNsaWVudC0xIiwiZXhwIjo0MTAyNDQ0ODAwLCJpYXQiOjE3MDAwMDAwMDB9.';
