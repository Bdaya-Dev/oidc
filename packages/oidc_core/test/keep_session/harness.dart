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

import 'tabs.dart';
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
    super.id,
  }) : super.lazy();

  /// Whether this is the web.
  bool web = false;

  /// While set, the locks this tab shares with the others.
  FakeLocks? locks;

  @override
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      locks?.run(name, action, takeOverAfter: takeOverAfter) ??
      action(() => true);

  /// Nobody is signed in here any more, and the store stays as it is.
  void dropUser() => userSubject.add(null);

  /// Publishes [user] as an app may do that has changed its attributes.
  void publish(OidcUser user) => userSubject.add(user);

  /// Checks and saves the current user once more, as a subclass may.
  Future<OidcUser?> saveCurrentUserAgain() =>
      validateAndSaveUser(user: currentUser!, metadata: discoveryDocument);

  /// Ends offline mode, as a subclass may that knows the provider is back.
  void leaveOfflineMode() =>
      exitOfflineMode(networkRestored: true, newToken: null);

  /// Who was signed in when each [OidcStoredSessionKeptEvent] was raised.
  final List<OidcUser?> signedInWhenKept = [];

  @override
  void emitEvent(OidcEvent event) {
    if (event is OidcStoredSessionKeptEvent) signedInWhenKept.add(currentUser);
    super.emitEvent(event);
  }

  /// The authorization requests made.
  int authorizations = 0;

  /// [exchangeToken], which only a subclass may call.
  Future<OidcTokenResponse> exchange(String token) =>
      exchangeToken(subjectToken: token);

  /// Answers an authorization request. Without it, the user closes the browser.
  OidcAuthorizeResponse Function(OidcAuthorizeRequest request)? onAuthorize;

  /// Holds the browser page of a sign-in open, and then lets it return a code.
  /// Without it the page returns nothing.
  Completer<void>? authorizationGate;

  /// The nonce of the last sign-in whose page returned a code.
  String? nonce;

  /// Runs once at the end of [forgetUser], like code in an app's override.
  Future<void> Function()? afterForgetUser;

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
    await authorizeGate?.future;
    if (authorizationGate case final gate?) {
      await gate.future;
      nonce = request.nonce;
      return OidcAuthorizeResponse.fromJson({
        'code': 'code',
        'state': request.state,
      });
    }
    return onAuthorize?.call(request);
  }

  /// While set, answers an authorization request with an address that the manager
  /// has to read itself.
  FutureOr<Uri> Function(OidcAuthorizeRequest request)? onRedirect;

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => switch (onRedirect) {
    final answer? => OidcAuthorizeRedirect.uri(await answer(request)),
    null => await super.getAuthorizationRedirect(
      metadata,
      request,
      options,
      preparationResult,
    ),
  };

  /// While set, the browser of a sign-in stays open.
  Completer<void>? authorizeGate;

  /// How often the manager set out to ask whether the ended session is gone.
  int confirmations = 0;

  @override
  Future<void> startEndSessionConfirmation(String? sessionState) {
    confirmations++;
    return super.startEndSessionConfirmation(sessionState);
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
    return onEndSession?.call(request);
  }

  /// Answers an end-session request. Without it, the user closes the browser.
  OidcEndSessionResponse Function(OidcEndSessionRequest request)? onEndSession;

  final List<OidcEndSessionRequest> endSessions = [];

  /// While set, the browser of a sign-out stays open.
  Completer<void>? endSessionGate;

  /// What the browser of a sign-out throws, because it doesn't open or because
  /// the user cancels.
  Exception? endSessionError;

  /// The user that an app's own [validateUser] doesn't accept.
  String? refusedSubject;

  @override
  List<Exception> validateUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
  }) => [
    ...super.validateUser(user: user, metadata: metadata, context: context),
    if (user.uid == refusedSubject) const OidcException('refused by the app'),
  ];

  /// Whether an app's own [validateAndSaveUser] turns refreshed users away.
  bool turnsRefreshedAway = false;

  /// What an app's own [validateAndSaveUser] is told.
  final List<OidcIdTokenValidationContext> contexts = [];

  @override
  Future<OidcUser?> validateAndSaveUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
    bool reactToUserInfoUnauthorized = false,
  }) {
    contexts.add(context);
    if (turnsRefreshedAway && context.source == OidcIdTokenSource.refresh) {
      return Future.value();
    }
    final saved = super.validateAndSaveUser(
      user: user,
      metadata: metadata,
      context: context,
      reactToUserInfoUnauthorized: reactToUserInfoUnauthorized,
    );
    return switch (afterValidateAndSave) {
      final after? => saved.then((user) => after().then((_) => user)),
      null => saved,
    };
  }

  /// Runs at the end of [validateAndSaveUser], like code in an app's override.
  Future<void> Function()? afterValidateAndSave;

  /// Runs once in an app's own [saveUser] or [cleanUpStore], before the
  /// manager's, or after it with [overrideRunsLast].
  Future<void> Function()? inOverride;
  bool overrideRunsLast = false;

  Future<void> _runInOverride() async {
    final run = inOverride;
    inOverride = null;
    await run?.call();
  }

  /// Whom an app's own [saveUser] was called for.
  final List<String?> saves = [];

  @override
  Future<void> saveUser(OidcUser user) async {
    saves.add(user.uid);
    if (!overrideRunsLast) await _runInOverride();
    for (var i = 0; i < overrideSaves; i++) {
      await super.saveUser(user);
    }
    if (overrideRunsLast) await _runInOverride();
  }

  /// How often an app's own [saveUser] calls the manager's.
  int overrideSaves = 1;

  @override
  Future<void> cleanUpStore({
    required Set<OidcStoreNamespace> toDelete,
    Set<String> preserveKeyPrefixes = const {},
  }) async {
    await _runInOverride();
    await super.cleanUpStore(
      toDelete: toDelete,
      preserveKeyPrefixes: preserveKeyPrefixes,
    );
  }

  /// Runs at the end of [loadCachedTokens], like code in an app's override.
  Future<void> Function()? afterLoad;

  @override
  Future<void> loadCachedTokens({bool forceRebuild = false}) {
    final loaded = super.loadCachedTokens(forceRebuild: forceRebuild);
    return switch (afterLoad) {
      final after? => loaded.then((_) => after()),
      null => loaded,
    };
  }

  /// How often [forgetUser] ran, as an app's override sees it.
  int forgets = 0;

  /// What an app's override does before it forgets the user.
  FutureOr<void> Function()? onForget;

  @override
  Future<void> forgetUser() {
    forgets++;
    final forgotten = switch (onForget?.call()) {
      final Future<void> before => before.then((_) => super.forgetUser()),
      _ => super.forgetUser(),
    };
    if (afterForgetUser case final after?) {
      afterForgetUser = null;
      return forgotten.then((_) => after());
    }
    return forgotten;
  }

  /// Makes `init()` fail after the stored session was restored.
  bool failsToAttach = false;

  @override
  void attachLifecycleListeners() {
    if (failsToAttach) {
      throw StateError('attach');
    }
    super.attachLifecycleListeners();
  }

  /// How often a redirect was prepared, which is where a browser opens the
  /// popup.
  int redirectsPrepared = 0;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    redirectsPrepared++;
    return const {};
  }

  /// While set, [dispose] waits for it before it closes anything.
  Completer<void>? disposeGate;

  @override
  Future<void> cancelPlatformInteraction(String ownerId) async =>
      disposeGate?.future;

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => logoutRequests.stream;

  /// The logout requests that the provider sends while the app runs.
  final logoutRequests =
      StreamController<OidcFrontChannelLogoutIncomingRequest>.broadcast();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => sessionMonitor?.stream ?? const Stream.empty();

  /// What the provider's session page reports, if there is one.
  StreamController<OidcMonitorSessionResult>? sessionMonitor;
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

  /// The discovery document has an `http` URL, which answers with the keys.
  httpUrl,

  /// Redirects to an `http` URL, which answers with the keys.
  httpRedirect,

  /// Answers with the keys, but after 12 seconds.
  slow,

  /// Answers with the keys in a body of more than 1 MiB.
  tooLarge,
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
enum UserInfo {
  off,
  ok,
  hangs,
  connectionError,
  status503,
  rejectsStoredToken,
  rejectsEveryToken,
}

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
    this.storesIdToken = true,
    this.storedKeys = false,
    this.storedKeyDocument,
    this.offlineAuth = false,
    this.isLoadedTokenAcceptable,
    this.shouldRemoveInvalidToken,
    this.keyStore,
    this.hooks,
    this.getIdToken,
    this.getExpiresIn,
    this.staleDiscovery = false,
    this.discoveryLoads = false,
    this.prompt = const [],
    this.refreshOnlyAtExpiry = false,
    this.revokeTokensOnLogout = true,
    this.httpTimeout = const Duration(seconds: 5),
    this.retryDelay = defaultOfflineRefreshRetryDelay,
    Map<String, dynamic> refreshClaims = const {},
    this.refreshIdToken,
    this.refreshOmits = const {},
    this.clientCredentials = const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
  }) : refreshClaims = {...refreshClaims};

  Keys keys;
  Refresh refresh;

  /// What a refresh answers without.
  Set<String> refreshOmits;

  final OidcClientAuthentication clientCredentials;
  UserInfo userInfo;
  final bool accessTokenExpired;
  final bool idTokenExpired;
  final String? refreshToken;

  /// The key that signed the stored id_token; [signingKey] when null.
  final JsonWebKey? storedSigner;

  /// Claims that replace the valid ones in the stored id_token.
  final Map<String, dynamic> storedClaims;

  /// Whether the stored session has an id_token. It has none when the provider
  /// sends none and the app supplies it.
  final bool storesIdToken;

  /// Whether a copy of the key set is stored.
  final bool storedKeys;

  /// What is stored as that copy, in place of the key set.
  final String? storedKeyDocument;

  final bool offlineAuth;
  final OidcIsLoadedTokenAcceptableCallback? isLoadedTokenAcceptable;
  final OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken;

  /// The app's own key store.
  final JsonWebKeyStore? keyStore;

  final OidcUserManagerHooks? hooks;
  final Future<String?> Function(OidcToken token)? getIdToken;
  final Duration? Function(OidcTokenResponse response)? getExpiresIn;

  /// Whether the stored discovery document is old enough to be fetched again.
  final bool staleDiscovery;

  /// Whether the provider can be reached for its discovery document.
  final bool discoveryLoads;

  /// The prompt every sign-in in the browser asks for.
  final List<String> prompt;

  /// Whether no refresh is made before the access token expires.
  final bool refreshOnlyAtExpiry;

  final bool revokeTokensOnLogout;

  /// How long a request may take; null, as by default, sets no limit.
  final Duration? httpTimeout;

  /// How long offline mode waits before each retry.
  final OidcOfflineRefreshRetryDelayCallback retryDelay;

  /// What a refresh answers as its id_token, in place of a signed one.
  String? refreshIdToken;

  /// Claims that replace the valid ones in a refreshed id_token.
  final Map<String, dynamic> refreshClaims;
}

var _issuerCount = 0;

/// A manager over a [Scenario]. Call [start] inside [inFakeTime].
class Harness {
  Harness(
    this.scenario, {
    String? issuer,
    OidcMemoryStore? store,
    this.registersClient = false,
    this.endSessionEndpoint = true,
    this.managerId,
    this.frontChannelLogoutUri,
  }) : issuer = issuer ?? 'https://op-${_issuerCount++}.example.com',
       store = store ?? OidcMemoryStore();

  /// Whether the manager registers its client: `client-1` first, then
  /// `client-2` and so on.
  final bool registersClient;

  /// Whether the discovery document has an end session endpoint.
  final bool endSessionEndpoint;

  final String? managerId;
  final Uri? frontChannelLogoutUri;

  /// The registrations made.
  int registrations = 0;

  /// The clients that called the token endpoint.
  final List<String?> tokenClients = [];

  /// See [TestManager.sessionMonitor]. To be set before the manager is built.
  StreamController<OidcMonitorSessionResult>? sessionMonitor;

  /// The nonce for the ID token of an authorization code.
  String? codeNonce;

  /// Claims that replace the valid ones in that ID token.
  Map<String, dynamic> codeClaims = const {};

  /// While set, the whole answer to an authorization code.
  http.Response Function()? codeResponse;

  final Scenario scenario;

  /// New per harness: the key refetch rate limit is static, per issuer.
  final String issuer;

  final OidcMemoryStore store;
  final List<OidcEvent> events = [];

  /// Why the stored session was kept, each time it was.
  List<OidcStoredSessionKeptReason> get kept => events
      .whereType<OidcStoredSessionKeptEvent>()
      .map((event) => event.reason)
      .toList();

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

  /// The clients that called the revocation endpoint.
  final List<String?> revocationClients = [];

  /// While set, a refresh request waits for it.
  Completer<void>? refreshGate;

  /// While set, a key set request waits for it.
  Completer<void>? keysGate;

  /// The refresh tokens sent to the token endpoint.
  final List<String> sentRefreshTokens = [];

  /// Whether each refresh token works once, and is replaced by a new one.
  bool rotating = false;

  /// While set, the whole answer to a refresh, in place of the scenario's.
  http.Response Function()? refreshResponse;

  /// Replaces members of the answer to a refresh.
  Map<String, Object?> refreshAnswer = const {};
  var _rotations = 1;
  final Set<String> _spent = {};

  /// Another tab sends [refreshToken], so that it doesn't work any more.
  void spend(String refreshToken) => _spent.add(refreshToken);

  /// While set, the refresh token of every answer to a refresh.
  String? nextRefreshToken;

  /// What the id_token of a sign-in holds, but for one with [codeNonce].
  String signInSubject = 'user-2';

  /// More claims of that ID token.
  Map<String, dynamic> signInClaims = const {};
  JsonWebKey signInSigner = signingKey;

  /// Replaces members of the answer to [signInAsOther].
  Map<String, Object?> signInAnswer = const {};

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
      case '/device':
        return json({
          'device_code': 'device',
          'user_code': 'user',
          'verification_uri': '$issuer/verify',
          'expires_in': 600,
          'interval': 5,
        });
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
          Keys.httpUrl => http.Response(jwks(signingKey), 200),
          Keys.httpRedirect when request.url.scheme == 'https' => http.Response(
            '',
            302,
            headers: {'location': '${request.url.replace(scheme: 'http')}'},
          ),
          Keys.httpRedirect => http.Response(jwks(signingKey), 200),
          Keys.slow => await stall().then(
            (_) => http.Response(jwks(signingKey), 200),
          ),
          Keys.tooLarge => http.Response(
            jwks(signingKey) + ' ' * (1024 * 1024),
            200,
          ),
        };
      case '/revoke':
        revoked.add(request.bodyFields['token']!);
        revocationClients.add(request.bodyFields['client_id']);
        await revocationGate?.future;
        if (revocationFails) down();
        return http.Response('', 200);
      case '/register':
        return json({
          'client_id': 'client-${++registrations}',
          'token_endpoint_auth_method': 'none',
          'registration_client_uri': '$issuer/register/client',
          'registration_access_token': 'rat',
        }, 201);
      case '/register/client':
        return json({
          'client_id': 'client-1',
          'token_endpoint_auth_method': 'none',
          'registration_access_token': 'rat-2',
        });
      case '/token':
        final client = request.bodyFields['client_id'];
        tokenClients.add(client);
        if (request.bodyFields['grant_type'] == 'authorization_code' &&
            manager.nonce == null) {
          if (codeResponse case final answer?) return answer();
          return json({
            'access_token': 'at-code',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'rt-code',
            'id_token': idToken(
              signingKey,
              claims: {'aud': client, 'nonce': codeNonce, ...codeClaims},
            ),
          });
        }
        if (request.bodyFields['grant_type'] != 'refresh_token') {
          await signInGate?.future;
          return json({
            'access_token': 'at-pw',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'rt-pw',
            'id_token': idToken(
              signInSigner,
              claims: {
                'sub': signInSubject,
                'nonce': ?manager.nonce,
                ...signInClaims,
              },
            ),
            ...signInAnswer,
          });
        }
        final sent = request.bodyFields['refresh_token']!;
        sentRefreshTokens.add(sent);
        final reused = rotating && _spent.contains(sent);
        if (refreshResponse == null &&
            const {
              Refresh.ok,
              Refresh.noIdToken,
              Refresh.rotatedSigner,
              Refresh.forgedSigner,
            }.contains(scenario.refresh)) {
          _spent.add(sent);
        }
        await refreshGate?.future;
        if (reused) return json({'error': 'invalid_grant'}, 400);
        if (refreshResponse case final answer?) return answer();
        final next =
            nextRefreshToken ?? (rotating ? 'rt-${++_rotations}' : 'rt-2');
        http.Response tokens(JsonWebKey signer) => json(
          {
            'access_token': 'at-2',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': next,
            'id_token':
                scenario.refreshIdToken ??
                idToken(signer, claims: scenario.refreshClaims),
            ...refreshAnswer,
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
        if (scenario.userInfo == UserInfo.connectionError) return down();
        if (scenario.userInfo == UserInfo.status503) {
          return http.Response('', 503);
        }
        final rejects = switch (scenario.userInfo) {
          UserInfo.rejectsStoredToken => old,
          UserInfo.rejectsEveryToken => true,
          _ => false,
        };
        final signedIn = (request.headers['authorization'] ?? '').endsWith(
          ' at-pw',
        );
        final byCode = (request.headers['authorization'] ?? '').endsWith(
          ' at-code',
        );
        return rejects
            ? http.Response('', 401)
            : json({
                'sub': signedIn
                    ? signInSubject
                    : byCode
                    ? codeClaims['sub'] ?? 'user-1'
                    : 'user-1',
              });
      case '/.well-known/openid-configuration':
        if (discoveryStatus case final status?) {
          return http.Response('', status);
        }
        return scenario.discoveryLoads ? json(_discovery) : down();
      default:
        return http.Response('{}', 200);
    }
  }

  String get _jwksUri => scenario.keys == Keys.httpUrl
      ? '${issuer.replaceFirst('https:', 'http:')}/jwks'
      : '$issuer/jwks';

  Map<String, dynamic> get _discovery => {
    'issuer': issuer,
    'authorization_endpoint': '$issuer/authorize',
    'device_authorization_endpoint': '$issuer/device',
    if (sessionMonitor != null) 'check_session_iframe': '$issuer/session',
    'token_endpoint': '$issuer/token',
    'revocation_endpoint': '$issuer/revoke',
    if (endSessionEndpoint) 'end_session_endpoint': '$issuer/logout',
    if (registersClient) 'introspection_endpoint': '$issuer/introspect',
    if (registersClient) 'registration_endpoint': '$issuer/register',
    if (scenario.keys != Keys.noUrl) 'jwks_uri': _jwksUri,
    if (scenario.userInfo != UserInfo.off)
      'userinfo_endpoint': '$issuer/userinfo',
    'id_token_signing_alg_values_supported': ['RS256'],
  };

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
    final jwksUri = _jwksUri;
    final now = '${clock.now().millisecondsSinceEpoch}';
    final target = sessionStore = secureStore ?? store;
    await target.init();
    if (withDiscovery) {
      await target.setMany(
        OidcStoreNamespace.discoveryDocument,
        managerId: managerId,
        values: {
          '$wellKnown': jsonEncode(_discovery),
          '$wellKnown::oidc_discovery_fetched_at': scenario.staleDiscovery
              ? '0'
              : now,
        },
      );
      // The keys are the same for every manager.
      await target.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: {
          if (scenario.storedKeys) jwksUri: jwks(signingKey),
          jwksUri: ?scenario.storedKeyDocument,
          if (scenario.storedKeys || scenario.storedKeyDocument != null)
            '$jwksUri::oidc_jwks_fetched_at': now,
        },
      );
    }
    await target.setMany(
      OidcStoreNamespace.secureTokens,
      managerId: managerId,
      values: _session(
        accessToken: 'at',
        accessTokenExpired: scenario.accessTokenExpired,
        refreshToken: scenario.refreshToken,
        idToken: scenario.storesIdToken
            ? idToken(
                scenario.storedSigner ?? signingKey,
                claims: scenario.storedClaims,
                expired: scenario.idTokenExpired,
              )
            : null,
      ),
    );
    _build(mode, target);
  }

  static Map<String, String> _session({
    required String accessToken,
    required bool accessTokenExpired,
    required String? refreshToken,
    required String? idToken,
  }) => {
    OidcConstants_Store.currentToken: jsonEncode(
      OidcToken(
        creationTime: clock.now().toUtc().subtract(
          accessTokenExpired ? const Duration(hours: 2) : Duration.zero,
        ),
        idToken: idToken,
        accessToken: accessToken,
        refreshToken: refreshToken,
        tokenType: 'Bearer',
        expiresIn: const Duration(hours: 1),
      ).toJson(),
    ),
  };

  /// Another tab saves its session, with the refresh token `rt-tab` and, unless
  /// [subject] is null, an ID token. Or exactly [token].
  Future<void> saveInAnotherTab({
    OidcToken? token,
    String accessToken = 'at-tab',
    bool accessTokenExpired = false,
    String? subject = 'user-1',
  }) => store.setMany(
    OidcStoreNamespace.secureTokens,
    managerId: managerId,
    values: token != null
        ? {OidcConstants_Store.currentToken: jsonEncode(token.toJson())}
        : _session(
            accessToken: accessToken,
            accessTokenExpired: accessTokenExpired,
            refreshToken: 'rt-tab',
            idToken: subject == null
                ? null
                : idToken(signingKey, claims: {'sub': subject}),
          ),
  );

  /// Starts a new manager over the store as the last one left it.
  Future<void> restart(
    OidcInitMode mode, {
    bool settle = true,
    void Function()? beforeInit,
  }) async {
    await manager.dispose();
    _build(mode, sessionStore);
    beforeInit?.call();
    await manager.init();
    if (settle) await this.settle();
  }

  void _build(OidcInitMode mode, OidcStore target) {
    manager = TestManager.lazy(
      id: managerId,
      discoveryDocumentUri: wellKnown,
      clientCredentials: registersClient
          ? const OidcClientAuthentication.none(clientId: 'not-registered')
          : scenario.clientCredentials,
      store: target,
      keyStore: scenario.keyStore,
      httpClient: MockClient(_answer),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        frontChannelLogoutUri: frontChannelLogoutUri,
        sessionManagementSettings: OidcSessionManagementSettings(
          enabled: sessionMonitor != null,
        ),
        initMode: mode,
        prompt: scenario.prompt,
        supportOfflineAuth: scenario.offlineAuth,
        revokeTokensOnLogout: scenario.revokeTokensOnLogout,
        httpTimeout: scenario.httpTimeout,
        offlineRefreshRetryDelay: scenario.retryDelay,
        isLoadedTokenAcceptable: scenario.isLoadedTokenAcceptable,
        shouldRemoveInvalidToken: scenario.shouldRemoveInvalidToken,
        hooks: scenario.hooks,
        getIdToken: scenario.getIdToken,
        getExpiresIn: scenario.getExpiresIn,
        dynamicClientRegistration: registersClient
            ? OidcDynamicClientRegistrationSettings(
                buildRequest: (metadata) => OidcClientRegistrationRequest(
                  redirectUris: [Uri.parse('app://cb')],
                ),
              )
            : null,
        refreshBefore: scenario.refreshOnlyAtExpiry
            ? (_) => null
            : defaultRefreshBefore,
      ),
    );
    manager.sessionMonitor = sessionMonitor;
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
      managerId: managerId,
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
      managerId: managerId,
    );
    if (raw == null) return null;
    return (jsonDecode(raw) as Map<String, dynamic>)['id_token'] as String?;
  }

  Future<bool> get sessionKept async => await storedRefreshToken() != null;

  bool get signedIn => manager.currentUser != null;
}

/// Runs [body] in fake time, a second at a time.
Future<void> inFakeTime(Future<void> Function() body, {int seconds = 600}) =>
    inSteps(
      body,
      step: const Duration(seconds: 1),
      limit: Duration(seconds: seconds),
      turns: 100,
    );

/// Lets the clock of [inFakeTime] go on while no timer runs, as when the device
/// sleeps.
late void Function(Duration duration) sleepDevice;

/// Runs [body] in fake time, one [step] at a time. Cancelling a key stream
/// completes on a root-zone future, so after each step the real microtask queue
/// gets up to [turns] turns. It waits for no real timer: browsers delay those,
/// which made each fake second slow.
///
/// Once nothing of [body] ran for 100 turns, it waits for a timer, and the steps
/// until that one fires get no turns. Three hours of fake time would take a
/// million, and `--chain-stack-traces` records a stack trace for each.
Future<void> inSteps(
  Future<void> Function() body, {
  required Duration step,
  required Duration limit,
  required int turns,
}) async {
  final fake = FakeAsync();
  var done = false;
  Object? error;
  StackTrace? stack;
  // The turns since anything of the body ran.
  var quiet = 0;
  final watched = ZoneSpecification(
    run: <R>(_, parent, zone, f) {
      quiet = 0;
      return parent.run(zone, f);
    },
    runUnary: <R, A>(_, parent, zone, f, a) {
      quiet = 0;
      return parent.runUnary(zone, f, a);
    },
    runBinary: <R, A, B>(_, parent, zone, f, a, b) {
      quiet = 0;
      return parent.runBinary(zone, f, a, b);
    },
  );
  sleepDevice = fake.elapseBlocking;
  fake.run(
    (_) => runZoned(
      () => unawaited(
        body().then(
          (_) => done = true,
          onError: (Object e, StackTrace st) {
            error = e;
            stack = st;
            done = true;
          },
        ),
      ),
      zoneSpecification: watched,
    ),
  );
  final steps = limit.inMicroseconds ~/ step.inMicroseconds;
  for (var s = 0; s <= steps && !done; s++) {
    if (s > 0) fake.elapse(step);
    for (var i = 0; i < turns && quiet < 100 && !done; i++) {
      quiet++;
      fake.flushMicrotasks();
      await null;
    }
  }
  if (error case final e?) Error.throwWithStackTrace(e, stack!);
  expect(done, isTrue, reason: 'It took longer than $limit.');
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
