// What a user sees when a page load can't get the key that encrypts the tokens:
// a manager over the encrypted store, from one page load to the next.
@TestOn('browser')
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _storagePrefix = 'key-outage';

class _Manager extends OidcUserManagerBase {
  _Manager(
    this.app, {
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

  final _App app;

  @override
  bool get isWeb => true;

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
    return OidcAuthorizeResponse.fromJson({
      'code': 'code',
      'state': request.state,
    });
  }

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

var _issuerCount = 0;

/// An app and its provider.
class _App {
  _App(this.mode, {required this.registersClient});

  final OidcInitMode mode;
  final bool registersClient;
  late _Manager manager;

  /// New per app, because the limit on key requests is per issuer.
  final String _issuer = 'https://op-${_issuerCount++}.example.com';
  final JsonWebKey _key = JsonWebKey.generate('ES256');
  int registrations = 0;
  String? nonce;

  /// Loads the page.
  Future<void> load({bool keyAvailable = true}) async {
    OidcWebCrypto.debugReset();
    OidcWebCrypto.debugForceUnavailable = !keyAvailable;
    manager = _Manager(
      this,
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'registration_endpoint': '$_issuer/register',
        'jwks_uri': '$_issuer/jwks',
        'id_token_signing_alg_values_supported': ['ES256'],
      }),
      clientCredentials: OidcClientAuthentication.none(
        clientId: registersClient ? 'not-registered' : 'client-1',
      ),
      store: const OidcWebStore(
        storagePrefix: _storagePrefix,
        encryption: OidcWebStoreEncryption.required,
      ),
      httpClient: MockClient(_answer),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('https://app.example.com/cb'),
        initMode: mode,
        dynamicClientRegistration: registersClient
            ? OidcDynamicClientRegistrationSettings(
                buildRequest: (_) => OidcClientRegistrationRequest(
                  redirectUris: [Uri.parse('https://app.example.com/cb')],
                ),
              )
            : null,
      ),
    );
    await manager.init();
  }

  Future<http.Response> _answer(http.Request request) async {
    final body = switch (request.url.path) {
      '/jwks' => {
        'keys': [_key.toJson()],
      },
      '/register' => {
        'client_id': 'client-${++registrations}',
        'token_endpoint_auth_method': 'none',
      },
      '/token' => {
        'access_token': 'at',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt',
        'id_token': _idToken(request.bodyFields['client_id']!),
      },
      final path => throw StateError('Unexpected request to $path'),
    };
    return http.Response(
      jsonEncode(body),
      request.url.path == '/register' ? 201 : 200,
      headers: {'content-type': 'application/json'},
    );
  }

  String _idToken(String client) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': _issuer,
        'sub': 'user',
        'aud': client,
        'exp': now + 3600,
        'iat': now,
        'nonce': nonce,
      }
      ..addRecipient(_key, algorithm: 'ES256');
    return builder.build().toCompactSerialization();
  }
}

/// The encrypted values, by their key in `localStorage`.
Map<String, String> _stored() {
  final storage = web.window.localStorage;
  return {
    for (var i = 0; i < storage.length; i++)
      if (storage.key(i)! case final key
          when key.startsWith('$_storagePrefix.secureTokens.'))
        key: storage.getItem(key)!,
  };
}

void main() {
  // Other test files share this origin's localStorage.
  void forgetStored() {
    final storage = web.window.localStorage;
    final keys = [for (var i = 0; i < storage.length; i++) storage.key(i)!];
    for (final key in keys) {
      if (key.startsWith('$_storagePrefix.')) {
        storage.removeItem(key);
      }
    }
    OidcWebCrypto.debugReset();
  }

  setUp(forgetStored);
  tearDown(forgetStored);

  for (final mode in OidcInitMode.values) {
    for (final registersClient in [false, true]) {
      final variant =
          '${mode.name}${registersClient ? ', registered client' : ''}';

      /// An app whose user is signed in and whose next page load, which has
      /// run, could not get the key.
      Future<_App> loadWithoutKey() async {
        final app = _App(mode, registersClient: registersClient);
        await app.load();
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        await app.manager.dispose();
        final before = _stored();
        expect(before, isNotEmpty);

        await app.load(keyAvailable: false);
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(_stored(), before);
        return app;
      }

      test('a page load without the key signs nobody in, and the next one with '
          'the key does, $variant', () async {
        final app = await loadWithoutKey();
        await app.manager.dispose();

        await app.load();
        expect(await app.manager.restoreSession(), isNotNull);
        expect(app.manager.currentUser, isNotNull);
        expect(app.registrations, registersClient ? 1 : 0);
        await app.manager.dispose();
      });

      test('restoreSession() signs in on the same page once the key is there, '
          '$variant', () async {
        final app = await loadWithoutKey();

        OidcWebCrypto.debugForceUnavailable = false;
        expect(await app.manager.restoreSession(), isNotNull);
        expect(app.manager.keptSession, isNull);
        expect(app.registrations, registersClient ? 1 : 0);
        await app.manager.dispose();
      });
    }
  }
}
