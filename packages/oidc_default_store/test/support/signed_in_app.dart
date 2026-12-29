import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';

/// A manager over a store, from one start of the app to the next, and its
/// provider.
class SignedInApp {
  SignedInApp(
    this.mode, {
    required this.registersClient,
    required this.newStore,
    this.hasUserInfo = false,
  });

  OidcInitMode mode;

  /// Whether the client is registered dynamically: `client-1` first, then
  /// `client-2`.
  final bool registersClient;

  /// Creates the store at each start.
  final OidcStore Function() newStore;

  /// Whether the provider has a UserInfo endpoint.
  final bool hasUserInfo;

  /// Who signs in next.
  String subject = 'user';

  /// Whether the provider can't be reached.
  bool isOffline = false;

  /// While set, a request for the user info of [slowSubject] waits for it.
  Completer<void>? userInfoGate;
  String? slowSubject;

  late TestManager manager;

  /// New per app, because the limit on key requests is per issuer.
  final String _issuer = 'https://op-${_issuerCount++}.example.com';
  static var _issuerCount = 0;
  final JsonWebKey _key = JsonWebKey.generate('ES256');
  int registrations = 0;
  int _signIns = 0;

  /// The nonce of the last sign-in.
  String? nonce;

  /// Whether Android ends the app while the browser is open.
  bool interruptsSignIn = false;

  /// The redirects that arrived after that, by `state`.
  final redirects = <String, Uri>{};
  final events = <OidcEvent>[];

  final _arrivals = StreamController<void>.broadcast();

  /// Tells the running app that [redirects] has another one.
  void announceRedirect() => _arrivals.add(null);

  Future<void> start() async {
    manager = TestManager(
      this,
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'registration_endpoint': '$_issuer/register',
        'device_authorization_endpoint': '$_issuer/device',
        if (hasUserInfo) 'userinfo_endpoint': '$_issuer/userinfo',
        'jwks_uri': '$_issuer/jwks',
        'id_token_signing_alg_values_supported': ['ES256'],
      }),
      clientCredentials: OidcClientAuthentication.none(
        clientId: registersClient ? 'not-registered' : 'client-1',
      ),
      store: newStore(),
      httpClient: MockClient(_answer),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        initMode: mode,
        dynamicClientRegistration: registersClient
            ? OidcDynamicClientRegistrationSettings(
                buildRequest: (_) => OidcClientRegistrationRequest(
                  redirectUris: [Uri.parse('app://cb')],
                ),
              )
            : null,
      ),
    );
    events.clear();
    manager.events().listen(events.add);
    await manager.init();
  }

  Future<void> restart() async {
    await manager.dispose();
    await start();
  }

  /// Starts a sign-in that Android interrupts.
  Future<void> signInInterrupted() async {
    interruptsSignIn = true;
    await expectLater(
      manager.loginAuthorizationCodeFlow(),
      throwsA(isA<_Interrupted>()),
    );
    interruptsSignIn = false;
    expect(redirects, hasLength(1));
  }

  /// The refresh token of the user that the start signed in, once a check in
  /// the background is through. The n-th sign-in gets `rt-n`.
  Future<String?> signedInWith() async => manager.currentUser == null
      ? null
      : (await manager.restoreSession())?.token.refreshToken;

  Future<http.Response> _answer(http.Request request) async {
    if (isOffline) throw http.ClientException('offline');
    final body = switch (request.url.path) {
      '/jwks' => {
        'keys': [_key.toJson()],
      },
      '/register' => {
        'client_id': 'client-${++registrations}',
        'token_endpoint_auth_method': 'none',
      },
      '/device' => {
        'device_code': 'device',
        'user_code': 'code',
        'verification_uri': '$_issuer/activate',
        'expires_in': 600,
        'interval': 0,
      },
      // Whose access token it is, whoever has signed in since.
      '/userinfo' => await _userInfo(
        request.headers['authorization']!.split(' at-').last,
      ),
      '/token' => {
        'access_token': 'at-$subject',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt-${++_signIns}',
        'id_token': _idToken(
          request.bodyFields['client_id']!,
          nonce: request.bodyFields['grant_type'] == 'authorization_code'
              ? nonce
              : null,
        ),
      },
      final path => throw StateError('Unexpected request to $path'),
    };
    return http.Response(
      jsonEncode(body),
      request.url.path == '/register' ? 201 : 200,
      headers: {'content-type': 'application/json'},
    );
  }

  Future<Map<String, dynamic>> _userInfo(String subject) async {
    if (subject == slowSubject) await userInfoGate?.future;
    return {'sub': subject};
  }

  String _idToken(String client, {String? nonce}) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': _issuer,
        'sub': subject,
        'aud': client,
        'exp': now + 3600,
        'iat': now,
        'nonce': ?nonce,
      }
      ..addRecipient(_key, algorithm: 'ES256');
    return builder.build().toCompactSerialization();
  }
}

class TestManager extends OidcUserManagerBase {
  TestManager(
    this.app, {
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

  final SignedInApp app;

  @override
  bool get isWeb => false;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    app.nonce = request.nonce;
    final answer = {'code': 'code', 'state': request.state!};
    if (app.interruptsSignIn) {
      app.redirects[request.state!] = request.redirectUri.replace(
        queryParameters: answer,
      );
      throw const _Interrupted();
    }
    return OidcAuthorizeResponse.fromJson(answer);
  }

  @override
  Future<Map<String, Uri>> interruptedRedirects() async => {...app.redirects};

  @override
  Future<Set<String>> forgetInterruptedSignIns(Set<String> states) async => {
    for (final state in states)
      if (app.redirects.remove(state) != null) state,
  };

  @override
  Stream<void> interruptedRedirectArrivals() => app._arrivals.stream;

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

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

/// Stands in for the end of the process while the browser is open.
class _Interrupted implements Exception {
  const _Interrupted();
}
