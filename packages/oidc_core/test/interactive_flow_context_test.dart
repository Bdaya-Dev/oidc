@TestOn('vm')
library;

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

/// Captures what the manager hands the platform layer for each browser flow,
/// and how it asks the platform to cancel this manager's interactive flows.
class _M extends OidcUserManagerBase {
  _M({required super.settings, super.id})
    : super(
        discoveryDocument: OidcProviderMetadata.fromJson(const {
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
          'token_endpoint': 'https://op.example.com/token',
          'end_session_endpoint': 'https://op.example.com/logout',
        }),
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: OidcMemoryStore(),
      );

  final authorizePreparations = <Map<String, dynamic>>[];
  final endSessionPreparations = <Map<String, dynamic>>[];
  final cancelledOwners = <String>[];

  /// When set, the end-session flow throws this (e.g. a platform timeout).
  Exception? endSessionError;

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    authorizePreparations.add(preparationResult);
    return null;
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    endSessionPreparations.add(preparationResult);
    if (endSessionError case final error?) throw error;
    return null;
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {'platform': 'value'};

  @override
  Future<void> cancelPlatformInteraction(String ownerId) async {
    cancelledOwners.add(ownerId);
  }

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

OidcUserManagerSettings _settings({
  OidcInteractiveFlowMode mode = OidcInteractiveFlowMode.queue,
  Duration? maxWait,
}) => OidcUserManagerSettings(
  redirectUri: Uri.parse('com.example.app://cb'),
  postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
  userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
  interactiveFlowMode: mode,
  interactiveFlowMaxWait: maxWait,
);

void main() {
  group('interactive flow context', () {
    test('the authorization flow carries the owner, mode and maxWait to the '
        'platform, next to what the platform prepared', () async {
      final m = _M(
        id: 'manager-a',
        settings: _settings(
          mode: OidcInteractiveFlowMode.reject,
          maxWait: const Duration(seconds: 7),
        ),
      );
      await m.init();
      addTearDown(m.dispose);

      await m.loginAuthorizationCodeFlow();

      final prep = m.authorizePreparations.single;
      expect(prep['platform'], 'value', reason: 'platform keys are kept');
      final ctx = OidcInteractiveFlowContext.of(prep);
      expect(ctx, isNotNull);
      expect(ctx!.ownerId, 'manager-a');
      expect(ctx.mode, OidcInteractiveFlowMode.reject);
      expect(ctx.maxWait, const Duration(seconds: 7));
    });

    test('defaults to the queue mode with no wait limit', () {
      final settings = OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
      );
      expect(settings.interactiveFlowMode, OidcInteractiveFlowMode.queue);
      expect(settings.interactiveFlowMaxWait, isNull);
      expect(settings.allowVisiblePromptNoneOnNative, isFalse);
    });

    test('a manager without an id still gets an owner of its own, distinct '
        'from every other manager', () {
      final a = _M(settings: _settings());
      final b = _M(settings: _settings());
      expect(a.interactionOwnerId, isNotEmpty);
      expect(a.interactionOwnerId, isNot(b.interactionOwnerId));
      expect(a.interactionOwnerId, a.interactionOwnerId, reason: 'stable');
      expect(_M(id: 'x', settings: _settings()).interactionOwnerId, 'x');
    });

    test('logout carries the owner to the end-session flow', () async {
      final m = _M(id: 'manager-b', settings: _settings());
      await m.init();
      addTearDown(m.dispose);
      // logout() is a no-op without a user, so seed one.
      // ignore: invalid_use_of_protected_member
      m.userSubject.add(
        await OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: DateTime.now().toUtc(),
            idToken: _unsignedIdToken,
            accessToken: 'at',
            tokenType: 'Bearer',
          ),
        ),
      );

      await m.logout();

      final ctx = OidcInteractiveFlowContext.of(
        m.endSessionPreparations.single,
      );
      expect(ctx?.ownerId, 'manager-b');
    });

    test('A2: a timed-out end-session is not reported as a logout: it '
        'throws and keeps the user', () async {
      final m = _M(id: 'manager-b', settings: _settings());
      await m.init();
      addTearDown(m.dispose);
      // logout() is a no-op without a user, so seed one.
      // ignore: invalid_use_of_protected_member
      m.userSubject.add(
        await OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: DateTime.now().toUtc(),
            idToken: _unsignedIdToken,
            accessToken: 'at',
            tokenType: 'Bearer',
          ),
        ),
      );

      m.endSessionError = const OidcFlowTimeoutException();

      await expectLater(m.logout(), throwsA(isA<OidcFlowTimeoutException>()));
      expect(m.currentUser, isNotNull, reason: 'the IdP session may live on');
    });

    test(
      'cancelInteraction() cancels only the flows of this manager',
      () async {
        final m = _M(id: 'manager-c', settings: _settings());
        await m.cancelInteraction();
        expect(m.cancelledOwners, ['manager-c']);
      },
    );

    test(
      'dispose() cancels the running and queued flows of this manager',
      () async {
        final m = _M(id: 'manager-d', settings: _settings());
        await m.init();
        await m.dispose();
        expect(m.cancelledOwners, ['manager-d']);
      },
    );

    test(
      'OidcInteractiveFlowContext.of ignores a foreign value under its key',
      () {
        expect(
          OidcInteractiveFlowContext.of({
            OidcInteractiveFlowContext.preparationResultKey: 'not a context',
          }),
          isNull,
        );
        expect(OidcInteractiveFlowContext.of(const {}), isNull);
      },
    );
  });

  group('typed interaction exceptions', () {
    test('OidcInteractionInProgressException is an OidcException but not an '
        'interaction-required one', () {
      const e = OidcInteractionInProgressException(blockingOwnerId: 'other');
      expect(e, isA<OidcException>());
      expect(e, isNot(isA<OidcInteractionRequiredException>()));
      expect(e.code, 'interaction_in_progress');
      expect(e.blockingOwnerId, 'other');
    });

    test(
      'OidcInteractionSupersededException carries the superseding owner',
      () {
        const e = OidcInteractionSupersededException(supersedingOwnerId: 'b');
        expect(e, isA<OidcException>());
        expect(e.code, 'interaction_superseded');
        expect(e.supersedingOwnerId, 'b');
      },
    );

    test('OidcBrowserLaunchException has its own code and names the cause', () {
      const e = OidcBrowserLaunchException();
      expect(e, isA<OidcException>());
      expect(e.code, 'browser_launch_failed');
      expect(e.toString(), contains('could not be opened'));
    });

    test('OidcFlowTimeoutException has a distinct code', () {
      const e = OidcFlowTimeoutException(timeout: Duration(seconds: 5));
      expect(e, isA<OidcException>());
      expect(e, isNot(isA<OidcInteractionRequiredException>()));
      expect(e.code, 'flow_timeout');
      expect(e.timeout, const Duration(seconds: 5));
    });

    test(
      'OidcFlowTimeoutException prints the timeout only when it is known',
      () {
        expect(
          const OidcFlowTimeoutException(
            timeout: Duration(seconds: 5),
          ).toString(),
          contains('(after 0:00:05.000000)'),
        );
        expect(
          const OidcFlowTimeoutException().toString(),
          isNot(contains('after')),
        );
      },
    );

    test('OidcSilentSignInUnavailableException IS an interaction-required '
        'exception, so existing catch blocks start an interactive login', () {
      const e = OidcSilentSignInUnavailableException();
      expect(e, isA<OidcInteractionRequiredException>());
      expect(e.kind, OidcTokenRefreshFailureKind.terminal);
      expect(e.code, 'silent_sign_in_unavailable');
      expect(e.errorResponse, isNull, reason: 'not an OP answer');
    });
  });
}

// header {"alg":"none"} . payload {"iss":"https://op.example.com","sub":"u",
// "aud":"client-1","exp":4102444800,"iat":1700000000} . (no signature)
const _unsignedIdToken =
    'eyJhbGciOiJub25lIn0.'
    'eyJpc3MiOiJodHRwczovL29wLmV4YW1wbGUuY29tIiwic3ViIjoidSIsImF1ZCI6ImNsaWVudC0xIiwiZXhwIjo0MTAyNDQ0ODAwLCJpYXQiOjE3MDAwMDAwMDB9.';
