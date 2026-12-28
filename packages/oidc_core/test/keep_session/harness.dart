// A manager started over a stored session against a scripted provider, for
// the tests of what happens to that session.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'test_keys.dart';
import 'tls_error_web.dart' if (dart.library.io) 'tls_error_io.dart';

/// The key the provider signed the stored session with.
final JsonWebKey signingKey = JsonWebKey.fromJson(testKeyA)!;

/// A key the provider rotated to.
final JsonWebKey rotatedKey = JsonWebKey.fromJson(testKeyB)!;

/// Has [signingKey]'s kid, but the provider never published it.
final JsonWebKey forgedKey = JsonWebKey.fromJson(testKeyC)!;

/// Has [signingKey]'s kid, but can't have signed an RS256 token.
final JsonWebKey otherTypeKey = JsonWebKey.fromJson({
  // The example key of RFC 7517, appendix A.1.
  'kty': 'EC',
  'crv': 'P-256',
  'x': 'MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4',
  'y': '4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM',
  'kid': signingKey.keyId,
})!;

class TestManager extends OidcUserManagerBase {
  TestManager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  }) : super.lazy();

  /// Whether this is the web.
  bool web = false;

  /// The authorization requests made.
  int authorizations = 0;

  /// Holds the browser page of a sign-in open, and then lets it return a code.
  /// Without it the page returns nothing.
  Completer<void>? authorizationGate;

  /// The nonce of the last sign-in whose page returned a code.
  String? nonce;

  /// Runs once at the end of [forgetUser], like code in an app's override.
  Future<void> Function()? afterForgetUser;

  @override
  Future<void> forgetUser() async {
    await super.forgetUser();
    final after = afterForgetUser;
    afterForgetUser = null;
    await after?.call();
  }

  @override
  bool get isWeb => web;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    authorizations++;
    final gate = authorizationGate;
    if (gate == null) return null;
    await gate.future;
    nonce = request.nonce;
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
  ) async {
    endSessions.add(request);
    await endSessionGate?.future;
    if (endSessionError case final error?) throw error;
    return null;
  }

  final List<OidcEndSessionRequest> endSessions = [];

  /// While set, the browser page of a logout stays open.
  Completer<void>? endSessionGate;

  /// What the browser page of a logout ends with, for example a cancellation.
  OidcException? endSessionError;

  /// Makes `init()` fail after the stored session was restored.
  bool failsToAttach = false;

  @override
  void attachLifecycleListeners() {
    if (failsToAttach) {
      throw StateError('attach');
    }
    super.attachLifecycleListeners();
  }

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

/// What the `jwks_uri` does.
enum Keys {
  ok,
  rotated,
  forged,
  connectionError,
  tlsError,
  timeout,
  status503,
  status408,
  status429,
  notAKeySet,

  /// A key set without keys.
  empty,

  /// Only a key of another type, with the id of [signingKey].
  otherType,

  /// The discovery document has no `jwks_uri`.
  noUrl,
}

/// What the token endpoint does.
enum Refresh {
  ok,
  noIdToken,
  rotatedSigner,
  forgedSigner,
  connectionError,
  tlsError,
  timeout,
  status503,
  notATokenResponse,
  invalidGrant,
  invalidClient,
  bare400,
  status408,
  status429,

  /// A 503 whose body holds the OAuth error `invalid_grant`.
  status503WithInvalidGrant,

  /// A 429 whose body holds an OAuth error.
  status429WithError,

  /// A 400 with the OAuth error `temporarily_unavailable`.
  temporarilyUnavailable,
}

/// What the UserInfo endpoint does. Absent from the discovery document with
/// [off].
enum UserInfo { off, ok, hangs, rejectsStoredToken, rejectsEveryToken }

/// The stored session and the scripted provider.
class Scenario {
  Scenario({
    this.keys = Keys.ok,
    this.refresh = Refresh.ok,
    this.userInfo = UserInfo.off,
    this.accessTokenExpired = false,
    this.idTokenExpired = false,
    this.refreshToken = 'rt',
    this.storedSigner,
    this.storedClaims = const {},
    this.storedKeys = false,
    this.storedKeyDocument,
    this.offlineAuth = false,
    this.shouldRemoveInvalidToken,
    this.keyStore,
    this.hooks,
    this.getIdToken,
    this.getExpiresIn,
    this.isLoadedTokenAcceptable,
    this.staleDiscovery = false,
    this.clientCredentials = const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
    this.refreshClaims = const {},
    this.refreshOmits = const {},
  });

  Keys keys;
  Refresh refresh;

  /// Claims that replace the valid ones in the id_token of a refresh.
  final Map<String, dynamic> refreshClaims;

  /// What a refresh answers without.
  Set<String> refreshOmits;

  final OidcClientAuthentication clientCredentials;
  final UserInfo userInfo;
  final bool accessTokenExpired;
  final bool idTokenExpired;
  final String? refreshToken;

  /// The key that signed the stored id_token; [signingKey] when null.
  final JsonWebKey? storedSigner;

  /// Claims that replace the valid ones in the stored id_token.
  final Map<String, dynamic> storedClaims;

  /// Whether a copy of the key set is stored.
  final bool storedKeys;

  /// What is stored as that copy, in place of the key set.
  final String? storedKeyDocument;

  final bool offlineAuth;
  final OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken;

  /// The app's own key store.
  final JsonWebKeyStore? keyStore;

  final OidcUserManagerHooks? hooks;
  final Future<String?> Function(OidcToken token)? getIdToken;
  final Duration? Function(OidcTokenResponse response)? getExpiresIn;
  final OidcIsLoadedTokenAcceptableCallback? isLoadedTokenAcceptable;

  /// Whether the stored discovery document is old enough to be fetched again.
  final bool staleDiscovery;
}

var _issuerCount = 0;

/// A manager over a [Scenario]. Call [start] inside [inFakeTime].
class Harness {
  Harness(this.scenario, {String? issuer})
    : issuer = issuer ?? 'https://op-${_issuerCount++}.example.com';

  final Scenario scenario;

  /// New per harness: the key refetch rate limit is static, per issuer.
  final String issuer;

  final OidcMemoryStore store = OidcMemoryStore();
  final List<OidcEvent> events = [];
  final List<OidcUser?> users = [];
  final List<String> requests = [];

  /// The end-session requests made.
  List<OidcEndSessionRequest> get endSessions => manager.endSessions;

  /// What the discovery endpoint answers with; null when it is unreachable.
  int? discoveryStatus;

  /// Whether the revocation endpoint is unreachable.
  bool revocationFails = false;

  /// While set, a revocation request waits for it.
  Completer<void>? revocationGate;

  /// The tokens sent to the revocation endpoint.
  final List<String> revoked = [];

  /// While set, a refresh request waits for it.
  Completer<void>? refreshGate;

  /// While set, a key set request waits for it.
  Completer<void>? keysGate;

  /// The refresh tokens sent to the token endpoint.
  final List<String> sentRefreshTokens = [];

  /// Whether each refresh token works once, and is replaced by a new one.
  bool rotating = false;
  var _rotations = 1;
  final Set<String> _spent = {};

  /// What the id_token of a sign-in holds.
  String signInSubject = 'user-2';
  JsonWebKey signInSigner = signingKey;

  /// While set, the token request of a sign-in waits for it.
  Completer<void>? signInGate;
  late TestManager manager;

  /// Where [prepare] stored the session.
  late OidcStore sessionStore = store;
  var _issued = 0;

  /// Runs before a request is answered.
  Future<void> Function(http.Request request)? onRequest;

  Uri get wellKnown => Uri.parse('$issuer/.well-known/openid-configuration');

  String idToken(
    JsonWebKey signer, {
    Map<String, dynamic> claims = const {},
    bool expired = false,
  }) {
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    return (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': issuer,
            'sub': 'user-1',
            'aud': 'client-1',
            'jti': '${_issued++}',
            'exp': expired ? now - 3600 : now + 3600,
            'iat': now - 7200,
            ...claims,
          }
          ..addRecipient(signer, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();
  }

  static String jwks(JsonWebKey key) => jsonEncode({
    'keys': [key.toJson()],
  });

  Future<http.Response> _answer(http.Request request) async {
    requests.add('${request.method} ${request.url.path}');
    await onRequest?.call(request);
    http.Response json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );
    Never down() =>
        throw http.ClientException('Connection refused', request.url);
    Future<http.Response> stall() async {
      await Future<void>.delayed(const Duration(seconds: 12));
      return http.Response('{}', 500);
    }

    switch (request.url.path) {
      case '/jwks':
        await keysGate?.future;
        return switch (scenario.keys) {
          Keys.ok => http.Response(jwks(signingKey), 200),
          Keys.rotated => http.Response(jwks(rotatedKey), 200),
          Keys.forged => http.Response(jwks(forgedKey), 200),
          Keys.connectionError => down(),
          Keys.tlsError => throwTlsError(request.url),
          Keys.timeout => await stall(),
          Keys.status503 => http.Response('{}', 503),
          Keys.status408 => http.Response('', 408),
          Keys.status429 => http.Response('', 429),
          Keys.otherType => http.Response(jwks(otherTypeKey), 200),
          Keys.notAKeySet => http.Response('<html>portal</html>', 200),
          Keys.empty => http.Response('{"keys":[]}', 200),
          Keys.noUrl => throw StateError('no jwks_uri was published'),
        };
      case '/revoke':
        revoked.add(request.bodyFields['token']!);
        await revocationGate?.future;
        if (revocationFails) down();
        return http.Response('', 200);
      case '/token':
        if (request.bodyFields['grant_type'] != 'refresh_token') {
          await signInGate?.future;
          return json({
            'access_token': 'at-pw',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'rt-pw',
            'id_token': idToken(
              signInSigner,
              claims: {'sub': signInSubject, 'nonce': ?manager.nonce},
            ),
          });
        }
        final sent = request.bodyFields['refresh_token']!;
        sentRefreshTokens.add(sent);
        final reused = rotating && !_spent.add(sent);
        await refreshGate?.future;
        if (reused) return json({'error': 'invalid_grant'}, 400);
        final next = rotating ? 'rt-${++_rotations}' : 'rt-2';
        http.Response tokens(JsonWebKey signer) => json(
          {
            'access_token': 'at-2',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': next,
            'id_token': idToken(signer, claims: scenario.refreshClaims),
          }..removeWhere((name, _) => scenario.refreshOmits.contains(name)),
        );
        return switch (scenario.refresh) {
          Refresh.ok => tokens(signingKey),
          Refresh.noIdToken => json({
            'access_token': 'at-2',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': next,
          }),
          Refresh.rotatedSigner => tokens(rotatedKey),
          Refresh.forgedSigner => tokens(forgedKey),
          Refresh.connectionError => down(),
          Refresh.tlsError => throwTlsError(request.url),
          Refresh.timeout => await stall(),
          Refresh.status503 => http.Response('', 503),
          Refresh.notATokenResponse => http.Response('<html></html>', 200),
          Refresh.invalidGrant => json({'error': 'invalid_grant'}, 400),
          Refresh.invalidClient => json({'error': 'invalid_client'}, 401),
          Refresh.bare400 => http.Response('', 400),
          Refresh.status408 => http.Response('', 408),
          Refresh.status429 => http.Response('', 429),
          Refresh.status503WithInvalidGrant => json({
            'error': 'invalid_grant',
          }, 503),
          Refresh.status429WithError => json({'error': 'slow_down'}, 429),
          Refresh.temporarilyUnavailable => json({
            'error': 'temporarily_unavailable',
          }, 400),
        };
      case '/userinfo':
        final old = (request.headers['authorization'] ?? '').endsWith(' at');
        if (scenario.userInfo == UserInfo.hangs) {
          await Completer<void>().future;
        }
        final rejects = switch (scenario.userInfo) {
          UserInfo.off || UserInfo.ok || UserInfo.hangs => false,
          UserInfo.rejectsStoredToken => old,
          UserInfo.rejectsEveryToken => true,
        };
        return rejects ? http.Response('', 401) : json({'sub': 'user-1'});
      case '/.well-known/openid-configuration':
        if (discoveryStatus case final status?) {
          return http.Response('', status);
        }
        down();
      default:
        return http.Response('{}', 200);
    }
  }

  /// Stores the session, builds the manager and runs `init()`.
  Future<void> start(OidcInitMode mode) async {
    await prepare(mode);
    await manager.init();
    await settle();
  }

  /// Signs in as another user.
  Future<OidcUser?> signInAsOther() =>
      manager.loginPassword(username: 'other', password: 'pw');

  /// Stores the session and builds the manager.
  Future<void> prepare(
    OidcInitMode mode, {
    bool withDiscovery = true,
    OidcStore? secureStore,
  }) async {
    final jwksUri = '$issuer/jwks';
    final now = '${clock.now().millisecondsSinceEpoch}';
    final target = sessionStore = secureStore ?? store;
    await target.init();
    if (withDiscovery) {
      await target.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: {
          '$wellKnown': jsonEncode({
            'issuer': issuer,
            'authorization_endpoint': '$issuer/authorize',
            'token_endpoint': '$issuer/token',
            'revocation_endpoint': '$issuer/revoke',
            'end_session_endpoint': '$issuer/logout',
            if (scenario.keys != Keys.noUrl) 'jwks_uri': jwksUri,
            if (scenario.userInfo != UserInfo.off)
              'userinfo_endpoint': '$issuer/userinfo',
            'id_token_signing_alg_values_supported': ['RS256'],
          }),
          '$wellKnown::oidc_discovery_fetched_at': scenario.staleDiscovery
              ? '0'
              : now,
          if (scenario.storedKeys) jwksUri: jwks(signingKey),
          jwksUri: ?scenario.storedKeyDocument,
          if (scenario.storedKeys || scenario.storedKeyDocument != null)
            '$jwksUri::oidc_jwks_fetched_at': now,
        },
      );
    }
    await target.setMany(
      OidcStoreNamespace.secureTokens,
      values: {
        OidcConstants_Store.currentToken: jsonEncode(
          OidcToken(
            creationTime: clock.now().toUtc().subtract(
              scenario.accessTokenExpired
                  ? const Duration(hours: 2)
                  : Duration.zero,
            ),
            idToken: idToken(
              scenario.storedSigner ?? signingKey,
              claims: scenario.storedClaims,
              expired: scenario.idTokenExpired,
            ),
            accessToken: 'at',
            refreshToken: scenario.refreshToken,
            tokenType: 'Bearer',
            expiresIn: const Duration(hours: 1),
          ).toJson(),
        ),
      },
    );
    _build(mode, target);
  }

  /// Starts a new manager over the store as the last one left it.
  Future<void> restart(OidcInitMode mode, {bool settle = true}) async {
    await manager.dispose();
    _build(mode, sessionStore);
    await manager.init();
    if (settle) await this.settle();
  }

  void _build(OidcInitMode mode, OidcStore target) {
    manager = TestManager.lazy(
      discoveryDocumentUri: wellKnown,
      clientCredentials: scenario.clientCredentials,
      store: target,
      keyStore: scenario.keyStore,
      httpClient: MockClient(_answer),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        initMode: mode,
        supportOfflineAuth: scenario.offlineAuth,
        httpTimeout: const Duration(seconds: 5),
        shouldRemoveInvalidToken: scenario.shouldRemoveInvalidToken,
        hooks: scenario.hooks,
        getIdToken: scenario.getIdToken,
        getExpiresIn: scenario.getExpiresIn,
        isLoadedTokenAcceptable: scenario.isLoadedTokenAcceptable,
      ),
    );
    manager.events().listen(events.add);
    manager.userChanges().listen(users.add);
  }

  /// Lets a background pass finish.
  Future<void> settle() => Future<void>.delayed(const Duration(seconds: 30));

  /// The stored refresh token, `''` for a session without one, or null when
  /// no session is stored.
  Future<String?> storedRefreshToken() async {
    final raw = await sessionStore.get(
      OidcStoreNamespace.secureTokens,
      key: OidcConstants_Store.currentToken,
    );
    if (raw == null) return null;
    final token = jsonDecode(raw) as Map<String, dynamic>;
    return token['refresh_token'] as String? ?? '';
  }

  /// The stored id_token.
  Future<String?> storedIdToken() async {
    final raw = await sessionStore.get(
      OidcStoreNamespace.secureTokens,
      key: OidcConstants_Store.currentToken,
    );
    if (raw == null) return null;
    return (jsonDecode(raw) as Map<String, dynamic>)['id_token'] as String?;
  }

  Future<bool> get sessionKept async => await storedRefreshToken() != null;

  bool get signedIn => manager.currentUser != null;
}

/// Runs [body] in fake time. Cancelling a key stream completes on a root-zone
/// future, so each step also lets the real microtask queue run. It waits for no
/// real timer: browsers delay those, which made each fake second slow.
Future<void> inFakeTime(
  Future<void> Function() body, {
  int seconds = 600,
}) async {
  final fake = FakeAsync();
  var done = false;
  Object? error;
  StackTrace? stack;
  fake.run(
    (_) => unawaited(
      body().then(
        (_) => done = true,
        onError: (Object e, StackTrace st) {
          error = e;
          stack = st;
          done = true;
        },
      ),
    ),
  );
  Future<void> drain() async {
    for (var i = 0; i < 100 && !done; i++) {
      fake.flushMicrotasks();
      await null;
    }
  }

  await drain();
  for (var s = 0; s < seconds && !done; s++) {
    fake.elapse(const Duration(seconds: 1));
    await drain();
  }
  if (error case final e?) Error.throwWithStackTrace(e, stack!);
  expect(done, isTrue);
}

/// Starts [scenario] in [mode] and hands the harness to [check].
Future<void> withStarted(
  Scenario scenario,
  OidcInitMode mode,
  Future<void> Function(Harness h) check,
) => inFakeTime(() async {
  final h = Harness(scenario);
  await h.start(mode);
  await check(h);
  await h.manager.dispose();
});

/// The table rows, by name.
Map<String, Scenario Function()> startUpRows({bool offlineAuth = false}) {
  Scenario s({
    Keys keys = Keys.ok,
    Refresh refresh = Refresh.ok,
    UserInfo userInfo = UserInfo.off,
    bool accessTokenExpired = false,
    bool idTokenExpired = false,
    String? refreshToken = 'rt',
    JsonWebKey? storedSigner,
    Map<String, dynamic> storedClaims = const {},
    bool storedKeys = false,
  }) => Scenario(
    keys: keys,
    refresh: refresh,
    userInfo: userInfo,
    accessTokenExpired: accessTokenExpired,
    idTokenExpired: idTokenExpired,
    refreshToken: refreshToken,
    storedSigner: storedSigner,
    storedClaims: storedClaims,
    storedKeys: storedKeys,
    offlineAuth: offlineAuth,
  );
  Scenario keys(Keys k) => s(keys: k);
  Scenario refresh(Refresh r) =>
      s(refresh: r, accessTokenExpired: true, storedKeys: true);
  Scenario userInfo(Refresh r) =>
      s(refresh: r, userInfo: UserInfo.rejectsStoredToken);

  return {
    'keys: connection error': () => keys(Keys.connectionError),
    'keys: TLS failure': () => keys(Keys.tlsError),
    'keys: timeout': () => keys(Keys.timeout),
    'keys: HTTP error': () => keys(Keys.status503),
    'keys: bad body': () => keys(Keys.notAKeySet),
    'not current: stale copy without the rotated key': () => s(
      keys: Keys.connectionError,
      storedKeys: true,
      storedSigner: rotatedKey,
    ),
    'not current: stale copy, same kid, another key': () => s(
      keys: Keys.connectionError,
      storedKeys: true,
      storedSigner: forgedKey,
    ),
    'signature definitely wrong': () => s(storedSigner: forgedKey),
    'refresh: network': () => refresh(Refresh.connectionError),
    'refresh: TLS failure': () => refresh(Refresh.tlsError),
    'refresh: timeout': () => refresh(Refresh.timeout),
    'refresh: 5xx': () => refresh(Refresh.status503),
    'refresh: 2xx that is not a token response': () =>
        refresh(Refresh.notATokenResponse),
    'refresh: invalid_grant': () => refresh(Refresh.invalidGrant),
    'refresh: invalid_client': () => refresh(Refresh.invalidClient),
    'refresh: bare 4xx': () => refresh(Refresh.bare400),
    'expired ID token, no refresh token': () =>
        s(idTokenExpired: true, refreshToken: null),
    'wrong claim': () => s(storedClaims: {'aud': 'someone-else'}),
    'UserInfo 401, then invalid_grant': () => userInfo(Refresh.invalidGrant),
    'UserInfo 401, then temporary': () => userInfo(Refresh.status503),
    'UserInfo 401, then other refusal': () => userInfo(Refresh.invalidClient),
    'UserInfo 401, refresh works, 401 again': () =>
        s(userInfo: UserInfo.rejectsEveryToken),
    'UserInfo 401, no refresh token': () =>
        s(userInfo: UserInfo.rejectsStoredToken, refreshToken: null),
  };
}
