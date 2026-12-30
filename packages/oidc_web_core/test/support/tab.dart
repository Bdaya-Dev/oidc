import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _issuer = 'https://op.example.com';
final _key = JsonWebKey.generate('ES256');

/// The keys of a stored session.
const sessionKeys = {
  OidcConstants_Store.currentToken,
  OidcConstants_Store.currentUserInfo,
  OidcConstants_Store.currentUserAttributes,
};

/// A provider that signs in everybody, and the storage the tabs of its app
/// share.
class Provider {
  Provider(this.storagePrefix, {this.registersClients = false});

  final String storagePrefix;

  /// Whether the app registers a client with it.
  final bool registersClients;

  /// The `client_id` and refresh token of each token request.
  final tokenRequests = <(String?, String?)>[];
  int _registrations = 0;

  /// The registrations it has made.
  int get registrations => _registrations;

  OidcWebStore get store => OidcWebStore(storagePrefix: storagePrefix);

  /// What another tab, or this one after a reload, would have.
  Future<OidcUserManagerWeb> openTab() async {
    final manager = OidcUserManagerWeb(
      discoveryDocument: OidcProviderMetadata.fromJson(const {
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'registration_endpoint': '$_issuer/register',
        'jwks_uri': '$_issuer/jwks',
        'id_token_signing_alg_values_supported': ['ES256'],
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'client',
      ),
      store: store,
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('https://app.example.com/cb'),
        // So that a loaded session is checked when this returns.
        initMode: OidcInitMode.blockingValidate,
        dynamicClientRegistration: registersClients
            ? OidcDynamicClientRegistrationSettings(
                buildRequest: (_) => OidcClientRegistrationRequest(
                  redirectUris: [Uri.parse('https://app.example.com/cb')],
                ),
              )
            : null,
      ),
      httpClient: MockClient(_answer),
    );
    addTearDown(manager.dispose);
    await manager.init();
    return manager;
  }

  Future<http.Response> _answer(http.Request request) async {
    final path = request.url.path;
    return http.Response(
      jsonEncode(switch (path) {
        '/jwks' => {
          'keys': [_key.toJson()],
        },
        '/register' => {
          'client_id': 'client-${++_registrations}',
          'token_endpoint_auth_method': 'none',
        },
        '/token' => tokensFor(request.bodyFields),
        _ => throw StateError('Unexpected request to $path'),
      }),
      path == '/register' ? 201 : 200,
      headers: {'content-type': 'application/json'},
    );
  }

  /// New tokens for a token request with [fields].
  Map<String, Object> tokensFor(Map<String, String> fields) {
    final client = fields['client_id'];
    tokenRequests.add((client, fields['refresh_token']));
    final count = tokenRequests.length;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final idToken = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': _issuer,
        'sub': 'user',
        'aud': client,
        'exp': now + 3600,
        'iat': now,
      }
      ..addRecipient(_key, algorithm: 'ES256');
    return {
      'access_token': 'at$count',
      'token_type': 'Bearer',
      'expires_in': 3600,
      'refresh_token': 'rt$count',
      'id_token': idToken.build().toCompactSerialization(),
    };
  }

  /// The stored text of a token, as it is.
  String? raw(String key) => web.window.localStorage.getItem(_name(key));

  void putRaw(String key, String value) =>
      web.window.localStorage.setItem(_name(key), value);

  String _name(String key) => '$storagePrefix.secureTokens.$key';

  /// The session keys that have a value.
  Set<String> get storedSession => {
    for (final key in sessionKeys)
      if (raw(key) != null) key,
  };

  /// Empties what the tabs share.
  void forgetStored() {
    for (final storage in [
      web.window.localStorage,
      web.window.sessionStorage,
    ]) {
      final names = [for (var i = 0; i < storage.length; i++) storage.key(i)!];
      for (final name in names) {
        if (name.startsWith('$storagePrefix.')) {
          storage.removeItem(name);
        }
      }
    }
  }
}
