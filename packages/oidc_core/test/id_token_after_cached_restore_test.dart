@TestOn('vm')
library;

// The ID token of a sign-in or refresh made right after a cache-first start.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _issuer = 'https://op.example.com';

/// The key the provider publishes.
final _providerKey = JsonWebKey.generate('RS256');

/// A second published key, for an algorithm the provider does not use for ID
/// Tokens.
final _ecKey = JsonWebKey.generate('ES256');

/// A key the provider does not publish.
final _otherKey = JsonWebKey.generate('RS256');

String _hash(String value) {
  final full = sha256.convert(ascii.encode(value)).bytes;
  return base64Url
      .encode(full.sublist(0, full.length ~/ 2))
      .replaceAll('=', '');
}

Map<String, dynamic> _claims({
  String subject = 'user-1',
  String? nonce,
  String? accessToken,
  String marker = 'x',
}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return {
    'iss': _issuer,
    'sub': subject,
    'aud': 'client-1',
    'exp': now + 3600,
    'iat': now,
    'marker': marker,
    'nonce': ?nonce,
    'at_hash': ?accessToken == null ? null : _hash(accessToken),
  };
}

String _sign(
  Map<String, dynamic> claims, {
  JsonWebKey? key,
  String algorithm = 'RS256',
}) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(key ?? _providerKey, algorithm: algorithm))
        .build()
        .toCompactSerialization();

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

  late _Provider provider;

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => provider.authorize(request);

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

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

final _metadata = OidcProviderMetadata.fromJson({
  'issuer': _issuer,
  'authorization_endpoint': '$_issuer/authorize',
  'token_endpoint': '$_issuer/token',
  'jwks_uri': '$_issuer/jwks',
  'userinfo_endpoint': '$_issuer/userinfo',
  'device_authorization_endpoint': '$_issuer/device',
  'id_token_signing_alg_values_supported': ['RS256'],
});

class _Provider {
  /// Holds the first UserInfo request, which the background check sends, and
  /// so keeps the check open.
  final backgroundCheck = Completer<void>();
  var _userInfoRequests = 0;

  void endBackgroundCheck() {
    if (!backgroundCheck.isCompleted) {
      backgroundCheck.complete();
    }
  }

  /// The ID token the next sign-in or refresh answers with, or `null` to answer
  /// without one.
  String? Function(String? nonce) idToken = (nonce) =>
      _sign(_claims(nonce: nonce, accessToken: 'at-new', marker: 'new'));

  String? nonce;
  bool keysAvailable = true;
  bool userInfoAvailable = true;
  int keyRequests = 0;

  /// How many of the next key requests lose their connection.
  int keyFailures = 0;

  OidcAuthorizeResponse authorize(OidcAuthorizeRequest request) {
    nonce = request.nonce;
    final implicit = !request.responseType.contains('code');
    return OidcAuthorizeResponse.fromJson({
      'state': request.state,
      if (!implicit) 'code': 'code-1',
      if (implicit) ...{
        'access_token': 'at-new',
        'token_type': 'Bearer',
        'expires_in': '3600',
        'id_token': idToken(nonce),
      },
    });
  }

  http.Client get client => MockClient((req) async {
    http.Response json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: const {'content-type': 'application/json'},
    );
    final path = req.url.path;
    if (path == '/jwks') {
      keyRequests++;
      if (!keysAvailable) {
        return http.Response('unavailable', 500);
      }
      if (keyFailures > 0) {
        keyFailures--;
        throw http.ClientException('Connection reset', req.url);
      }
      return json({
        'keys': [
          for (final key in [_providerKey, _ecKey])
            Map.of(key.toJson())..remove('d'),
        ],
      });
    }
    if (path == '/device') {
      return json({
        'device_code': 'device-1',
        'user_code': 'USER-CODE',
        'verification_uri': '$_issuer/activate',
        'expires_in': 600,
        'interval': 0,
      });
    }
    if (path == '/userinfo') {
      if (_userInfoRequests++ == 0) {
        await backgroundCheck.future;
      }
      return userInfoAvailable
          ? json({'sub': 'user-1'})
          : http.Response('{}', 500);
    }
    if (path == '/token') {
      return json({
        'access_token': 'at-new',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt-new',
        'id_token': ?idToken(
          req.bodyFields['grant_type'] == 'authorization_code' ? nonce : null,
        ),
      });
    }
    return http.Response('{}', 404);
  });
}

/// A manager that restored a stored session and has its background check open.
Future<(_Manager, _Provider)> _restored({
  Future<String?> Function(OidcToken token)? getIdToken,
  OidcHttpRetrySettings? httpRetry,
  Duration jwksCacheMaxAge = const Duration(days: 1),
}) async {
  final provider = _Provider();
  final store = OidcMemoryStore();
  await store.init();
  final manager = _Manager(
    discoveryDocument: _metadata,
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
    store: store,
    httpClient: provider.client,
    settings: OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      getIdToken: getIdToken,
      httpRetry: httpRetry,
      jwksCacheMaxAge: jwksCacheMaxAge,
    ),
  )..provider = provider;
  await store.set(
    OidcStoreNamespace.secureTokens,
    key: OidcConstants_Store.currentToken,
    value: jsonEncode(
      OidcToken(
        creationTime: clock.now(),
        idToken: _sign(_claims(marker: 'stored')),
        accessToken: 'at-stored',
        refreshToken: 'rt-stored',
        tokenType: 'Bearer',
        expiresIn: const Duration(hours: 1),
      ).toJson(),
    ),
    managerId: manager.id,
  );
  await store.setMany(
    OidcStoreNamespace.secureTokens,
    values: {
      OidcConstants_Store.currentUserAttributes: jsonEncode({'kept': true}),
      OidcConstants_Store.currentUserInfo: jsonEncode({
        'sub': 'user-1',
        'name': 'Stored Name',
      }),
    },
    managerId: manager.id,
  );
  await manager.init();
  // Let the background check reach its held UserInfo request.
  await pumpEventQueue();
  expect(manager.currentUser?.claims['marker'], 'stored');
  return (manager, provider);
}

Future<String?> _storedToken(_Manager manager) => manager.store.get(
  OidcStoreNamespace.secureTokens,
  key: OidcConstants_Store.currentToken,
  managerId: manager.id,
);

/// Ends the background check and waits until it has signed the user in.
Future<void> _endBackgroundCheck(_Manager manager, _Provider provider) async {
  provider.endBackgroundCheck();
  // It waits for the check, and the stored access token is still fresh.
  expect(await manager.getAccessToken(), 'at-stored');
}

/// Refreshes while the background check is open. The refresh waits for the
/// check, so the check ends right after the call.
Future<OidcUser?> _refresh(_Manager manager, _Provider provider) {
  final refreshed = manager.refreshToken();
  provider.endBackgroundCheck();
  return refreshed;
}

final Map<String, Future<OidcUser?> Function(_Manager manager)> _signIns = {
  'implicit': (m) =>
      m.loginImplicitFlow(responseType: const ['id_token', 'token']),
  'code': (m) => m.loginAuthorizationCodeFlow(),
  'device': (m) => m.loginDeviceCodeFlow(),
  'password': (m) => m.loginPassword(username: 'u', password: 'p'),
};

String? _forged(String? nonce) => _sign(
  _claims(nonce: nonce, accessToken: 'at-new', marker: 'forged'),
  key: _otherKey,
);

String? _unsigned(String? nonce) {
  String part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  final claims = _claims(nonce: nonce, accessToken: 'at-new', marker: 'forged');
  return '${part({'alg': 'none'})}.${part(claims)}.';
}

/// Refreshes, expects the answer to be refused, and expects the restored user
/// and the stored session to have nothing of it but the new refresh token.
Future<void> _expectRefreshRejected(_Manager manager) async {
  await _expectRejected(
    manager,
    manager.refreshToken,
    storedAfter: (stored) => stored?.replaceAll('"rt-stored"', '"rt-new"'),
  );
  expect(manager.currentUser?.token.refreshToken, 'rt-new');
}

/// Runs [signIn], expects it to fail, and expects the restored user and the
/// stored session to be untouched, but for what [storedAfter] changes.
Future<void> _expectRejected(
  _Manager manager,
  Future<OidcUser?> Function() signIn, {
  String? Function(String? stored)? storedAfter,
}) async {
  final restored = manager.currentUser;
  final before = await _storedToken(manager);
  final stored = storedAfter == null ? before : storedAfter(before);
  final published = <OidcUser?>[];
  final subscription = manager.userChanges().skip(1).listen(published.add);
  OidcUser? result;
  try {
    result = await signIn();
  } on Object catch (_) {
    // The flows differ in how they report the failure.
  }
  await pumpEventQueue();
  expect(result, isNull);
  expect(published, isEmpty);
  expect(manager.currentUser, same(restored));
  expect(await _storedToken(manager), stored);
  await subscription.cancel();
}

Future<void> _close(_Manager manager, _Provider provider) async {
  provider.endBackgroundCheck();
  await pumpEventQueue();
  await manager.dispose();
}

void main() {
  group('a sign-in while the background check is open', () {
    for (final MapEntry(key: flow, value: signIn) in _signIns.entries) {
      test('$flow: rejects an ID token signed with another key', () async {
        final (manager, provider) = await _restored();
        provider.idToken = _forged;
        await _expectRejected(manager, () => signIn(manager));
        await _close(manager, provider);
      });

      test('$flow: accepts a valid ID token for the same user', () async {
        final (manager, provider) = await _restored();
        final user = await signIn(manager);
        expect(user?.claims['marker'], 'new');
        expect(manager.currentUser, same(user));
        // Nothing of the restored user is taken over.
        expect(user?.attributes, isEmpty);
        expect(user?.userInfo, isNot(contains('name')));
        expect(await _storedToken(manager), contains('at-new'));
        await _close(manager, provider);
      });

      test('$flow: the refresh after it is verified', () async {
        final (manager, provider) = await _restored();
        await signIn(manager);
        final signedIn = manager.currentUser;
        final stored = await _storedToken(manager);
        provider.idToken = _forged;
        final refreshed = _refresh(manager, provider);
        if (flow == 'implicit') {
          // Its answer has no refresh token, and the restored user's isn't
          // taken over.
          expect(signedIn?.token.refreshToken, isNull);
          expect(await refreshed, isNull);
        } else {
          await expectLater(refreshed, throwsA(anything));
        }
        expect(manager.currentUser, same(signedIn));
        expect(await _storedToken(manager), stored);
        await _close(manager, provider);
      });
    }

    test('rejects an unsigned ID token', () async {
      final (manager, provider) = await _restored();
      provider.idToken = _unsigned;
      await _expectRejected(manager, () => _signIns['implicit']!(manager));
      await _close(manager, provider);
    });

    test('rejects an algorithm that is not allowed', () async {
      final (manager, provider) = await _restored();
      provider.idToken = (nonce) => _sign(
        _claims(nonce: nonce, accessToken: 'at-new', marker: 'forged'),
        key: _ecKey,
        algorithm: 'ES256',
      );
      await _expectRejected(manager, () => _signIns['implicit']!(manager));
      await _close(manager, provider);
    });

    test('fails when the keys cannot be loaded', () async {
      // No stored copy of the keys may stand in for them.
      final (manager, provider) = await _restored(
        jwksCacheMaxAge: Duration.zero,
      );
      provider.keysAvailable = false;
      await _expectRejected(manager, () => _signIns['code']!(manager));
      await _close(manager, provider);
    });
  });

  test(
    'keys stored by an earlier check verify while the key set is down',
    () async {
      final (manager, provider) = await _restored();
      provider.keysAvailable = false;
      final user = await _refresh(manager, provider);
      expect(user?.claims['marker'], 'new');
      provider.idToken = _forged;
      await expectLater(manager.refreshToken(), throwsA(anything));
      await _close(manager, provider);
    },
  );

  test('the verified user keeps the attributes and UserInfo', () async {
    final (manager, provider) = await _restored();
    provider.userInfoAvailable = false;
    final user = await _refresh(manager, provider);
    expect(user?.claims['marker'], 'new');
    expect(user?.attributes['kept'], isTrue);
    expect(user?.userInfo['name'], 'Stored Name');
    await _close(manager, provider);
  });

  group('the getIdToken override is the token that is verified', () {
    test('a bad override of a good response is rejected', () async {
      String? Function()? override;
      final (manager, provider) = await _restored(
        getIdToken: (_) async => override?.call(),
      );
      // Built when the sign-in asks for it, so it carries that sign-in's nonce.
      override = () => _forged(provider.nonce);
      await _expectRejected(manager, () => _signIns['code']!(manager));
      await _close(manager, provider);
    });

    test(
      'a bad override of a response without an ID token is rejected',
      () async {
        String? override;
        final (manager, provider) = await _restored(
          getIdToken: (_) async => override,
        );
        await _endBackgroundCheck(manager, provider);
        override = _forged(null);
        provider.idToken = (_) => null;
        await _expectRefreshRejected(manager);
        await _close(manager, provider);
      },
    );

    test("another user's valid override of a response without an ID token is "
        'rejected', () async {
      String? override;
      final (manager, provider) = await _restored(
        getIdToken: (_) async => override,
      );
      await _endBackgroundCheck(manager, provider);
      override = _sign(_claims(subject: 'user-2'));
      provider
        ..idToken = ((_) => null)
        // Its answer names user-1 and would refuse the override as well.
        ..userInfoAvailable = false;
      await _expectRefreshRejected(manager);
      await _close(manager, provider);
    });

    test('a good override of a bad response is accepted', () async {
      String? override;
      final (manager, provider) = await _restored(
        getIdToken: (_) async => override,
      );
      await pumpEventQueue();
      override = _sign(_claims(marker: 'override'));
      provider.idToken = _forged;
      final user = await _refresh(manager, provider);
      expect(user?.claims['marker'], 'override');
      await _close(manager, provider);
    });
  });

  group('a refresh after a cache-first start', () {
    test('rejects a new ID token signed with another key', () async {
      final (manager, provider) = await _restored();
      await _endBackgroundCheck(manager, provider);
      provider.idToken = _forged;
      await _expectRefreshRejected(manager);
      await _close(manager, provider);
    });

    test('loads the keys with the retry settings', () async {
      final (manager, provider) = await _restored(
        jwksCacheMaxAge: Duration.zero,
        httpRetry: OidcHttpRetrySettings(
          maxAttempts: 3,
          initialDelay: Duration.zero,
          maxDelay: const Duration(milliseconds: 1),
        ),
      );
      provider.keyFailures = 2;
      final user = await _refresh(manager, provider);
      expect(provider.keyFailures, 0);
      expect(user?.claims['marker'], 'new');
      await _close(manager, provider);
    });

    test('without a new ID token requests no keys', () async {
      final (manager, provider) = await _restored();
      provider
        ..idToken = ((_) => null)
        ..keysAvailable = false;
      final before = provider.keyRequests;
      final user = await _refresh(manager, provider);
      expect(user?.claims['marker'], 'stored');
      expect(user?.token.accessToken, 'at-new');
      expect(provider.keyRequests, before);
      await _close(manager, provider);
    });

    test('that follows one without an ID token is still verified', () async {
      final (manager, provider) = await _restored();
      provider.idToken = (_) => null;
      await _refresh(manager, provider);
      final copy = manager.currentUser;
      final stored = await _storedToken(manager);

      provider.idToken = _forged;
      await expectLater(manager.refreshToken(), throwsA(anything));
      expect(manager.currentUser, same(copy));
      expect(await _storedToken(manager), stored);
      await _expectRejected(manager, () => _signIns['implicit']!(manager));

      provider.idToken = (_) => _sign(_claims(marker: 'new'));
      final user = await manager.refreshToken();
      expect(user?.claims['marker'], 'new');
      await _close(manager, provider);
    });
  });
}
