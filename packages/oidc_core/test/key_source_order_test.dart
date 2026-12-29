@TestOn('vm')
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// manager.keyStore holds the app's own key sources and the provider's jwks_uri.
// A source that cannot be loaded must not hide the keys of the others.

JsonWebKey _newKey(String kid) => JsonWebKey.fromJson({
  ...JsonWebKey.generate('RS256').toJson(),
  'kid': kid,
})!;

final JsonWebKey _providerKey = _newKey('provider');
final JsonWebKey _appKey = _newKey('app');
// Has the provider's kid, but the provider never published it.
final JsonWebKey _wrongKey = _newKey('provider');

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.keyStore,
    super.httpClient,
  });

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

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

var _n = 0;

const _marker = 'SECRET-MARKER';

final Uri _deadUrl = Uri.parse('https://dead.example.com/keys');

void _expectNoMarker(List<LogRecord> records) {
  for (final r in records) {
    expect('${r.message} ${r.error}', isNot(contains(_marker)));
  }
}

/// What one key URL does.
enum _Url { providerKey, appKey, down }

/// A manager whose provider's `jwks_uri` is `provider`, with the app's key URL
/// registered before or after `init()`, and the URLs that were requested.
class _Setup {
  _Setup(this.manager, this.client, this.requested, this.issuer);

  final _Manager manager;
  final http.Client client;
  final List<Uri> requested;
  final String issuer;

  /// Verifies an id_token signed by `signer` against `manager.keyStore`.
  Future<void> verify(JsonWebKey signer) async {
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    final idToken =
        (JsonWebSignatureBuilder()
              ..jsonContent = {
                'iss': issuer,
                'sub': 'user-1',
                'aud': 'client-1',
                'exp': now + 3600,
                'iat': now,
              }
              ..addRecipient(signer, algorithm: 'RS256'))
            .build()
            .toCompactSerialization();
    await OidcUser.fromIdToken(
      keystore: manager.keyStore,
      allowedAlgorithms: const ['RS256'],
      httpClient: client,
      token: OidcToken(creationTime: clock.now(), idToken: idToken),
    );
  }
}

Future<_Setup> _setup({
  required _Url provider,
  _Url? before,
  _Url? after,
  JsonWebKey? addedKey,
  String? providerUrl,
  String appUrl = 'https://app.example.com/keys',
  bool deadUrlFirst = false,
}) async {
  // A new issuer per setup: the refetch rate limit is static, per issuer.
  final issuer = 'https://op-${_n++}.example.com';
  final jwksUri = Uri.parse(providerUrl ?? '$issuer/jwks');
  final requested = <Uri>[];
  final appUri = Uri.parse(appUrl);
  final client = MockClient((request) async {
    requested.add(request.url);
    if (request.url.host == _deadUrl.host) {
      throw http.ClientException('down: ${request.url}', request.url);
    }
    final answer = request.url.host == appUri.host ? before ?? after : provider;
    final key = switch (answer!) {
      _Url.providerKey => _providerKey,
      _Url.appKey => _appKey,
      _Url.down => null,
    };
    if (key == null) {
      throw http.ClientException('down: ${request.url}', request.url);
    }
    return http.Response(
      jsonEncode({
        'keys': [key.toJson()],
      }),
      200,
    );
  });
  final keyStore = JsonWebKeyStore();
  if (deadUrlFirst) keyStore.addKeySetUrl(_deadUrl);
  if (before != null) keyStore.addKeySetUrl(appUri);
  if (addedKey != null) keyStore.addKey(addedKey);
  final store = OidcMemoryStore();
  await store.init();
  final manager = _Manager(
    discoveryDocument: OidcProviderMetadata.fromJson({
      'issuer': issuer,
      'authorization_endpoint': '$issuer/authorize',
      'token_endpoint': '$issuer/token',
      'jwks_uri': '$jwksUri',
    }),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
    store: store,
    keyStore: keyStore,
    httpClient: client,
    settings: OidcUserManagerSettings(
      redirectUri: Uri.parse('app://cb'),
    ),
  );
  await manager.init();
  addTearDown(manager.dispose);
  if (after != null) manager.keyStore.addKeySetUrl(appUri);
  return _Setup(manager, client, requested, issuer);
}

/// The fetch of [host] failed; not a verdict on the signature.
Matcher _loadFailureOf(String host) => throwsA(
  isA<http.ClientException>().having((e) => e.uri?.host, 'host', host),
);

final Matcher _signatureFailure = throwsA(
  isA<JoseException>().having(
    (e) => e.message,
    'message',
    'Could not decrypt/verify payload',
  ),
);

final Matcher _refusedHttp = throwsA(
  isA<JoseException>().having(
    (e) => e.message,
    'message',
    contains('must use https'),
  ),
);

void main() {
  test("an app key URL added after init() fails: the provider's keys still "
      'verify', () async {
    final s = await _setup(provider: _Url.providerKey, after: _Url.down);
    await s.verify(_providerKey);
  });

  test("the provider's jwks_uri fails: the app's key verifies", () async {
    final s = await _setup(provider: _Url.down, addedKey: _appKey);
    await s.verify(_appKey);
  });

  test("the provider's jwks_uri fails: an app key URL added after init() "
      'verifies', () async {
    final s = await _setup(provider: _Url.down, after: _Url.appKey);
    await s.verify(_appKey);
  });

  test('an app key URL registered before init() fails: the provider is still '
      'tried', () async {
    final s = await _setup(provider: _Url.providerKey, before: _Url.down);
    await s.verify(_providerKey);
  });

  test('every source fails: the first load failure is raised', () async {
    final s = await _setup(provider: _Url.down, after: _Url.down);
    await expectLater(
      s.verify(_providerKey),
      _loadFailureOf('app.example.com'),
    );
  });

  test('every source loads and none matches: a signature failure', () async {
    final s = await _setup(provider: _Url.providerKey, after: _Url.appKey);
    await expectLater(s.verify(_wrongKey), _signatureFailure);
  });

  test(
    'a source fails and the loaded keys do not match: a load failure',
    () async {
      final s = await _setup(provider: _Url.providerKey, after: _Url.down);
      await expectLater(
        s.verify(_wrongKey),
        _loadFailureOf('app.example.com'),
      );
    },
  );

  test('inside the app store: the first key URL is down and the second has '
      'the key', () async {
    final s = await _setup(
      provider: _Url.down,
      before: _Url.appKey,
      deadUrlFirst: true,
    );
    await s.verify(_appKey);
  });

  test(
    'inside the app store: a URL is down and no loaded key matches',
    () async {
      final s = await _setup(
        provider: _Url.providerKey,
        before: _Url.appKey,
        deadUrlFirst: true,
      );
      await expectLater(
        s.verify(_wrongKey),
        _loadFailureOf('dead.example.com'),
      );
    },
  );

  test('a refused http jwks_uri is not requested and stays refused', () async {
    final s = await _setup(
      provider: _Url.providerKey,
      providerUrl: 'http://op.example.com/jwks',
    );
    await expectLater(s.verify(_providerKey), _refusedHttp);
    expect(s.requested, isEmpty);
  });

  test('the log names the failed source without its query', () async {
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
    final s = await _setup(
      provider: _Url.providerKey,
      after: _Url.down,
      appUrl: 'https://app.example.com/keys?token=$_marker#$_marker',
    );

    await s.verify(_providerKey);

    final warnings = records.where((r) => r.level >= Level.WARNING).toList();
    expect(
      warnings.map((r) => '${r.message} ${r.error}'),
      contains(
        allOf(
          contains('https://app.example.com/keys'),
          contains('ClientException'),
        ),
      ),
    );
    _expectNoMarker(records);
  });

  test('a refused http app URL is not requested, and is logged', () async {
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
    final s = await _setup(
      provider: _Url.providerKey,
      before: _Url.appKey,
      appUrl: 'http://app.example.com/keys?token=$_marker',
    );

    await s.verify(_providerKey);
    await expectLater(
      s.verify(_appKey),
      throwsA(
        isA<JoseException>().having(
          (e) => e.message,
          'message',
          allOf(contains('must use https'), isNot(contains(_marker))),
        ),
      ),
    );

    expect(s.requested.where((u) => u.scheme == 'http'), isEmpty);
    expect(
      records.where(
        (r) => r.level >= Level.WARNING && '${r.error}'.contains('use https'),
      ),
      isNotEmpty,
    );
    _expectNoMarker(records);
  });
}
