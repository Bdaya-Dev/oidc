import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:async/async.dart';
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:oidc_core/oidc_core.dart';

import '../models/key_verdict.dart';
import '../utils/retry_after.dart';
import '../utils/retry_http_client.dart';
import '../utils/timeout_http_client.dart';
import '../utils/unverified_identity.dart';

final _logger = Logger('OidcUserManagerBase');

/// The outcome of ONE refresh-token exchange driven through the shared
/// in-flight latch inside [OidcUserManagerBase].
///
/// Exactly one of `user` / `failureKind` is non-null, except for the neutral
/// all-null outcome returned when the manager was disposed mid-flight (which
/// every consumer treats as "do nothing"). `error` / `stackTrace` carry the
/// original failure so a caller that must THROW (rather than swallow, as the
/// automatic paths do) can preserve the diagnostics.
typedef _OidcRefreshOutcome = ({
  OidcUser? user,
  OidcTokenRefreshFailureKind? failureKind,
  Object? error,
  StackTrace? stackTrace,
});

/// A sign-in or sign-out of an earlier page or an earlier run of the app, and the
/// redirect that answers it.
typedef _RedirectResult = ({OidcState state, Uri response});

/// What became of a [_RedirectResult].
enum _RedirectOutcome {
  /// It has signed a user in or out.
  done,

  /// It can never work.
  failed,

  /// It can't be finished yet.
  waits,

  /// Another tab or another manager has it.
  taken,
}

/// Why a persisted client registration cannot simply be re-used as it is.
enum _OidcClientRegistrationStaleness {
  /// Usable as-is: it still matches what this build registers for and its
  /// `client_secret` (if any) is live.
  current,

  /// The staleness fingerprint no longer matches what this build would
  /// register for. A replacement must be issued, but the entry itself is still
  /// a working credential — it is the fallback when that replacement cannot be
  /// obtained.
  superseded,

  /// RFC 7591 §3.2.1 `client_secret_expires_at` is in the past. The OP has
  /// retired the credential, so this can never authenticate again and is never
  /// used as a fallback — a replacement must be registered.
  ///
  /// The entry is still left on disk: it is the only copy of the RFC 7592 §3
  /// `registration_access_token`, which is what an app needs to retire the
  /// OP-side client with [OidcEndpoints.deleteClientConfiguration], and a
  /// replacement overwrites it in place anyway.
  secretExpired,
}

/// A persisted client registration that could be parsed and converted, paired
/// with the credentials it converts to and why (if at all) it is stale.
///
/// Carrying the credentials keeps the conversion inside the read path's discard
/// logic, so a cached entry that cannot become credentials is dropped rather
/// than thrown on.
///
/// `fingerprint` is the `registered_for` digest the record carries (null for a
/// record written without one). It is kept so an RFC 7592 update can re-persist
/// the record with the fingerprint it was ISSUED for: an update edits the same
/// client, it does not change what this build asks to be registered for.
typedef _OidcCachedClientRegistration = ({
  OidcClientRegistrationResponse response,
  OidcClientAuthentication credentials,
  String? fingerprint,
  _OidcClientRegistrationStaleness staleness,
});

/// A [JsonWebKeyStore] that always offers the `oct` verification key of the
/// CURRENT `client_secret`, on top of everything registered in [inner].
///
/// RFC 7518 §3.2 (with OpenID Connect Core §16.19) makes the `client_secret`
/// octets the verification key of an HS*-signed id_token. Under RFC 7591
/// dynamic registration that secret is not known until `init()` has resolved
/// the registration, and [JsonWebKeyStore] offers no way to remove a key once
/// added — so a store built eagerly from the constructor-supplied seed would
/// leave a secret that was never registered able to verify id_tokens forever.
/// Deriving it at lookup time makes "only the credentials the manager is
/// actually running as can verify" hold BY CONSTRUCTION, instead of depending
/// on every site that replaces the credentials remembering to rebuild the
/// store.
class _OidcClientSecretKeyStore extends JsonWebKeyStore {
  _OidcClientSecretKeyStore({
    required this.inner,
    required this.currentClientSecret,
    required this.discoveryJwksUri,
  });

  /// The store the app supplied (or the manager's own). Every mutation is
  /// forwarded here, so keys an app registers after construction keep working.
  final JsonWebKeyStore inner;

  final String? Function() currentClientSecret;

  /// The `jwks_uri` of the discovery document in use.
  ///
  /// It is looked up here and never added to [inner], which cannot remove a
  /// source: a `jwks_uri` the provider has retired would stay, and its errors
  /// would stop verification before the current one was tried.
  final Uri? Function() discoveryJwksUri;

  String? _derivedFrom;
  JsonWebKeyStore? _derived;

  @override
  void addKey(JsonWebKey? key) => inner.addKey(key);

  @override
  void addKeySet(JsonWebKeySet keys) => inner.addKeySet(keys);

  @override
  void addKeySetUrl(Uri url) => inner.addKeySetUrl(url);

  @override
  Stream<JsonWebKey?> findJsonWebKeys(
    JoseHeader header,
    String operation,
  ) async* {
    final secret = currentClientSecret();
    final jwksUri = discoveryJwksUri();
    final signed = header.algorithm != 'none';
    // `alg: none` resolves to a single `null` candidate; letting every source
    // answer it would merely duplicate that candidate.
    final sources = [
      if (secret != null && signed) _keyStoreFor(secret),
      inner,
      if (jwksUri != null && signed) JsonWebKeyStore()..addKeySetUrl(jwksUri),
    ];
    // A source that can't be loaded must not hide the keys of the others. Its
    // error is raised only after them: a caller that found no matching key then
    // sees a failed load, as the missing source may hold the key.
    Object? failure;
    StackTrace? failureStackTrace;
    for (final source in sources) {
      try {
        await for (final key in source.findJsonWebKeys(header, operation)) {
          yield key;
        }
      } on Object catch (e, st) {
        final name = identical(source, inner)
            ? 'your keyStore'
            : 'the jwks_uri ${OidcInternalUtilities.redactUriForLog(jwksUri!)}';
        _logger.warning(
          'A key source could not be loaded: $name.',
          OidcInternalUtilities.errorForLog(e),
          st,
        );
        failure ??= e;
        failureStackTrace ??= st;
      }
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure, failureStackTrace!);
    }
  }

  JsonWebKeyStore _keyStoreFor(String secret) {
    final cached = _derived;
    if (cached != null && secret == _derivedFrom) {
      return cached;
    }
    _derivedFrom = secret;
    return _derived = JsonWebKeyStore()
      ..addKey(
        JsonWebKey.fromJson({
          'kty': 'oct',
          'k': base64Url.encode(utf8.encode(secret)).replaceAll('=', ''),
          'use': 'sig',
        }),
      );
  }
}

/// This class manages a single user's authentication status.
///
/// It's preferred to maintain only a single instance of this class.
///
/// ## Life cycle
///
/// The class is abstract: a subclass supplies the platform parts (opening the
/// browser, monitoring the session, front channel logout). Flutter apps use
/// `OidcUserManager` from `package:oidc`, which has a sample you can copy.
///
/// 1. Create the manager, then call [init] once. It restores a cached user,
///    and loads the discovery document when you used
///    [OidcUserManagerBase.lazy].
/// 2. Read the user with [currentUser], or listen to [userChanges] and
///    [events].
/// 3. Sign in with [loginAuthorizationCodeFlow], [loginPassword],
///    [loginDeviceCodeFlow], [loginHybridFlow] or [loginImplicitFlow].
/// 4. Tokens are refreshed automatically before they expire (see
///    [OidcUserManagerSettings.refreshBefore]). Call [refreshToken] to refresh
///    on demand, or [getAccessToken] to get a token that is valid now.
/// 5. Sign out with [logout], which ends the session at the provider. Use
///    [forgetUser] to only clear the local session.
/// 6. Call [dispose] when the manager is no longer needed.
///
/// {@category Get started}
/// {@category User manager}
abstract class OidcUserManagerBase {
  /// Create a new UserManager from [OidcProviderMetadata].
  ///
  /// if [discoveryDocument] is not available,
  /// consider using the [OidcUserManagerBase.lazy] constructor.
  OidcUserManagerBase({
    required OidcProviderMetadata discoveryDocument,
    required OidcClientAuthentication clientCredentials,
    required this.store,
    required this.settings,
    this.httpClient,
    JsonWebKeyStore? keyStore,
    this.id,
  }) : discoveryDocumentUri = null,
       currentDiscoveryDocument = discoveryDocument,
       _clientCredentials = clientCredentials,
       _keyStore = keyStore;

  /// Create a new UserManager that delays getting the discovery document until
  /// [init] is called.
  OidcUserManagerBase.lazy({
    required Uri this.discoveryDocumentUri,
    required OidcClientAuthentication clientCredentials,
    required this.store,
    required this.settings,
    this.httpClient,
    JsonWebKeyStore? keyStore,
    this.id,
  }) : _clientCredentials = clientCredentials,
       _keyStore = keyStore;

  /// Whether this manager runs in a browser.
  ///
  /// Used to pick between web and native behavior, for example when
  /// serializing the platform options of a redirect flow.
  bool get isWeb;

  /// An optional identifier that tells this manager apart from others that
  /// share the same [store].
  ///
  /// It is passed as the `managerId` when reading and writing the store, and
  /// it is kept in the flow state so a response is only handled by the manager
  /// that started the flow. Set a stable value when an app runs more than one
  /// manager.
  final String? id;

  static int _anonymousOwnerCounter = 0;

  /// Identifies this manager's interactive browser flows to the platform.
  ///
  /// It is [id] when one was given, otherwise a value unique to this instance.
  /// The native plugins use it to queue flows of different managers one after
  /// another, to let a new flow replace the same manager's previous one, and
  /// to deliver each native browser event only to the manager whose flow
  /// produced it (see [OidcInteractiveFlowMode]). Two managers created with the
  /// same [id] count as one owner.
  late final String interactionOwnerId =
      id ?? 'oidc-manager-${_anonymousOwnerCounter++}';

  /// The [OidcInteractiveFlowContext] for the next browser flow, built from
  /// [settings].
  @protected
  OidcInteractiveFlowContext get interactiveFlowContext =>
      OidcInteractiveFlowContext(
        ownerId: interactionOwnerId,
        mode: settings.interactiveFlowMode,
        maxWait: settings.interactiveFlowMaxWait,
      );

  /// [prepareForRedirectFlow] plus this manager's [interactiveFlowContext].
  Map<String, dynamic> _prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => interactiveFlowContext.attachTo(prepareForRedirectFlow(options));

  /// Cancels this manager's interactive browser flow: the running one is
  /// closed and a waiting one leaves the queue. Their calls (for example
  /// [loginAuthorizationCodeFlow] or [logout]) end with a `null` result, as if
  /// the user had closed the browser. Flows of other managers are not touched.
  ///
  /// What is closed depends on the platform:
  ///  * Android, iOS and macOS: the browser session. On Android the Custom Tab
  ///    or Auth Tab is dismissed by bringing the app back to the front, so a
  ///    flow queued behind it starts without the user closing a stale tab.
  ///  * Linux and Windows (and macOS in loopback mode): the flow's loopback
  ///    listener. The browser tab the app opened stays open.
  ///  * Web: the flow's popup, tab or hidden iframe. A popup or tab stays open
  ///    if a `Cross-Origin-Opener-Policy` header has cut it off from the app.
  ///    While the request is still being prepared, it closes once that is done.
  ///
  /// Does nothing when no flow of this manager is open.
  Future<void> cancelInteraction() =>
      cancelPlatformInteraction(interactionOwnerId);

  /// Asks the platform to cancel the running and queued interactive flows of
  /// [ownerId]. A no-op by default; `OidcUserManager` forwards it to the
  /// platform plugin.
  @protected
  Future<void> cancelPlatformInteraction(String ownerId) async {}

  OidcClientAuthentication _clientCredentials;

  /// The client authentication information.
  ///
  /// When [OidcUserManagerSettings.dynamicClientRegistration] is enabled, this
  /// is REPLACED during [init] by the credentials derived from the registration
  /// response; the constructor-supplied value is only the pre-registration seed.
  OidcClientAuthentication get clientCredentials => _clientCredentials;

  @protected
  set clientCredentials(OidcClientAuthentication value) =>
      _clientCredentials = value;

  /// The http client to use when sending requests
  final http.Client? httpClient;

  /// The client every request of this manager goes through: [httpClient] as
  /// given, or, when [OidcUserManagerSettings.httpTimeout] is set, a wrapper
  /// that bounds each request at that timeout.
  ///
  /// When [OidcUserManagerSettings.httpRetry] is set, that client is wrapped
  /// once more. The outer wrapper sends every request once; only the
  /// discovery and JWKS fetches use its retrying view. Each attempt goes
  /// through the timeout wrapper, so each one gets its own timeout.
  @protected
  late final http.Client? requestClient = () {
    final bounded = switch (settings.httpTimeout) {
      null => httpClient,
      final timeout => OidcTimeoutHttpClient(
        timeout: timeout,
        inner: httpClient,
      ),
    };
    return switch (settings.httpRetry) {
      null => bounded,
      final retry => OidcRetryHttpClient(retry: retry, inner: bounded),
    };
  }();

  /// The store responsible for setting/getting cached values.
  final OidcStore store;

  /// The id_token verification options.
  JsonWebKeyStore? _keyStore;

  /// The key store id_token signatures are verified against.
  ///
  /// This wraps the store handed to the constructor (or a fresh one): the
  /// symmetric HS* key is derived from [clientCredentials] on every lookup, so
  /// the RFC 7591 registration applied during [init] retires the seed's key
  /// immediately, with no ordering dependency between [setupKeyStore] and
  /// [ensureClientRegistration]. See [_OidcClientSecretKeyStore].
  late final JsonWebKeyStore keyStore = _OidcClientSecretKeyStore(
    inner: _keyStore ??= JsonWebKeyStore(),
    currentClientSecret: () => clientCredentials.clientSecret,
    discoveryJwksUri: () => _discoveryJwksUri,
  );

  /// Set by [setupKeyStore].
  Uri? _discoveryJwksUri;

  OidcDPoPManager? _dpopManager;

  /// The DPoP (RFC 9449) proof manager when DPoP is enabled
  /// (`settings.dpop != null`); otherwise null.
  ///
  /// Lazily created and reused for the manager's lifetime so that refresh
  /// proofs are signed with the SAME key as the original token request (the
  /// refresh token is sender-constrained to it).
  @protected
  OidcDPoPManager? get dpopManager {
    final dpopSettings = settings.dpop;
    if (dpopSettings == null) {
      return null;
    }
    return _dpopManager ??= OidcDPoPManager.generate(dpopSettings);
  }

  /// Mints an RFC 9449 DPoP proof JWT for a protected-resource request, or
  /// `null` when DPoP is not enabled (`settings.dpop == null`) or there is no
  /// access token to bind the `ath` claim to.
  ///
  /// Without this, enabling [OidcUserManagerSettings.dpop] sender-constrains the
  /// token but leaves the application unable to prove possession on its own API
  /// calls — it would have to fall back to a plain `Bearer` header and silently
  /// discard the guarantee. Send the pair instead:
  ///
  /// ```dart
  /// final accessToken = await manager.getAccessToken();
  /// final proof = await manager.createDPoPProof(uri: uri, method: 'GET');
  /// final headers = {
  ///   'Authorization': proof == null
  ///       ? 'Bearer $accessToken'
  ///       : 'DPoP $accessToken',
  ///   if (proof != null) 'DPoP': proof,
  /// };
  /// ```
  ///
  /// If the resource server answers `401` with `error="use_dpop_nonce"` and a
  /// `DPoP-Nonce` header, feed that nonce back with [cacheDPoPNonce] and mint a
  /// fresh proof for a single retry.
  ///
  /// [uri] is the full request URI (RFC 9449 §4.2 `htu`; query and fragment are
  /// stripped for you), [method] the HTTP method (`htm`). [accessToken]
  /// overrides the token bound by the `ath` claim; it defaults to the current
  /// user's access token, so pass whatever [getAccessToken] returned to be sure
  /// the proof and the header agree after a refresh.
  Future<String?> createDPoPProof({
    required Uri uri,
    String method = 'GET',
    String? accessToken,
  }) async {
    final manager = dpopManager;
    if (manager == null) {
      return null;
    }
    final boundAccessToken = accessToken ?? currentUser?.token.accessToken;
    if (boundAccessToken == null) {
      return null;
    }
    return manager.createResourceProof(
      method: method,
      uri: uri,
      accessToken: boundAccessToken,
    );
  }

  /// Caches a `DPoP-Nonce` supplied by a resource server so the next proof
  /// minted by [createDPoPProof] for [uri] carries it (RFC 9449 §8).
  ///
  /// No-op when DPoP is not enabled. Nonces are cached per endpoint, because the
  /// authorization server and each resource server issue independent ones.
  void cacheDPoPNonce(Uri uri, String nonce) {
    dpopManager?.setNonceFor(uri, nonce);
  }

  /// The RFC 7638 thumbprint of this session's DPoP proof key — the value the
  /// authorization server binds the token to as `cnf.jkt` — or `null` when DPoP
  /// is not enabled.
  ///
  /// Useful for asserting that an issued access token is actually bound to this
  /// manager's key.
  String? get dpopThumbprint => dpopManager?.thumbprint;

  /// The settings used in this manager.
  final OidcUserManagerSettings settings;

  /// Holds the current user and replays it to new [userChanges] listeners.
  @protected
  final userSubject = OidcValueStream<OidcUser?>(null);

  /// The controller behind [events]. Subclasses add events with [emitEvent].
  @protected
  final eventsController = StreamController<OidcEvent>.broadcast();

  /// Whether [dispose] has been called on this manager.
  ///
  /// Async work started before disposal — most notably an in-flight automatic
  /// refresh whose (possibly delayed) token response only lands after
  /// [dispose] — checks this so its completion raises no event, publishes no
  /// user and forgets nobody. All it still does is save the new refresh token,
  /// because the one it sent may be used up ([_settleOvertakenRefresh]).
  bool _isDisposed = false;

  /// Whether [dispose] has been called on this manager.
  bool get isDisposed => _isDisposed;

  /// Emits [event] on [eventsController], unless [dispose] was called.
  ///
  /// Mirrors [OidcValueStream.add]'s documented close-tolerance: an emit that
  /// races [dispose] (e.g. from an async refresh that outlived the manager) is
  /// ignored rather than throwing `Bad state: Cannot add new events after
  /// calling close`. All event emissions on this class route through here.
  @protected
  void emitEvent(OidcEvent event) {
    if (_isDisposed || eventsController.isClosed) {
      logger.finest(
        'Ignoring ${event.runtimeType} emitted after the manager was disposed.',
      );
      return;
    }
    eventsController.add(event);
  }

  /// Tracks when offline mode was entered, null if not in offline mode
  DateTime? offlineModeStartedAt;

  /// Gets the last time the manager successfully communicated with the server.
  /// This can be useful for displaying "Last synced" information in the UI.
  /// Returns null if no successful server contact has been made yet.
  DateTime? lastSuccessfulServerContact;

  /// Counter for consecutive refresh failures
  int consecutiveRefreshFailures = 0;

  /// #154: the in-flight refresh, shared between [handleTokenExpiring],
  /// [handleTokenExpired], (#421) [getAccessToken] / [signInSilent] and
  /// [refreshToken], unless that one is called with parameters of its own. On
  /// resume both the `expiring` and `expired` timers can be overdue and fire
  /// together; latching every handler onto this single future guarantees the
  /// refresh token is exchanged exactly once (no double refresh) and lets the
  /// expired handler defer its forget decision to the refresh outcome instead
  /// of racing it.
  ///
  /// #421: the silent-acquisition entry points join the SAME latch, so N
  /// parallel API calls that all discover a stale access token perform ONE
  /// token exchange between them. That matters against an OP that rotates
  /// refresh tokens — required for public clients by RFC 9700 §2.2.2 ("Refresh
  /// tokens for public clients MUST be sender-constrained or use refresh token
  /// rotation") — because rotation invalidates the previous refresh token on
  /// every exchange, so a second concurrent exchange presents an invalidated
  /// token and the AS "will revoke the active refresh token" (§4.14.2),
  /// forcing a fresh authorization grant.
  ///
  /// Only calls for the same session join it ([_isOfThisSession]). Whoever signs
  /// in next has a refresh token of their own, and would wait for a request that
  /// may never be answered.
  ///
  /// `null` when no refresh is currently running, or when the running one can't
  /// be joined any more ([_endSharing]).
  _SharedRefresh? _sharedRefresh;

  /// The refreshes that still may bring a new token.
  final List<_OpenRefresh> _openRefreshes = [];

  /// The refreshes that nobody can join, such as one with parameters of its own.
  /// Each one completes when all that follows from its result is done, such as
  /// scheduling a retry.
  final Map<_Refresh, Completer<void>> _unsharedRefreshes = {};

  /// The end of the [_unsharedRefreshes] that send a refresh token of the session
  /// of [token], or null when there is none.
  Future<void>? _endOfUnsharedRefreshes(OidcToken token) {
    final held = token.refreshToken;
    final ends = [
      if (held != null)
        for (final MapEntry(key: refresh, value: ended)
            in _unsharedRefreshes.entries)
          if (_refreshTokenLine(held).contains(refresh.sent)) ended.future,
    ];
    return ends.isEmpty ? null : Future.wait(ends);
  }

  /// Waits for the refreshes that sent [refreshToken] as well. Those that were
  /// refused have left [_openRefreshes], so two never wait for each other. After
  /// [_takeOverAfter] this goes on without them: one may never be answered.
  Future<void> _waitForOpenRefreshes(String refreshToken) async {
    _OpenRefresh? next() => _openRefreshes
        .where((refresh) => refresh.sent == refreshToken)
        .firstOrNull;
    Future<void> all() async {
      for (var open = next(); open != null; open = next()) {
        await open.done.future;
      }
    }

    if (next() != null) {
      await _pause(_takeOverAfter, orUntil: all());
    }
  }

  /// Marks a refresh with [refreshToken] as open until [_closeRefresh].
  _OpenRefresh _openRefresh(String refreshToken) {
    final open = _OpenRefresh(refreshToken);
    _openRefreshes.add(open);
    return open;
  }

  void _closeRefresh(_OpenRefresh open) {
    if (_openRefreshes.remove(open)) {
      open.done.complete();
    }
  }

  /// The single pending retry of a refresh, armed by [_scheduleOfflineRetry]
  /// after a failure that offline mode absorbed, whoever asked for that refresh,
  /// or for the end of a wait that the provider asked for, see
  /// [_waitsForProvider].
  ///
  /// There is at most one per manager. Scheduling a retry replaces the
  /// previous one, and [_cancelOfflineRetry] runs on a successful refresh, when
  /// offline mode ends, when the user changes or is forgotten, and on
  /// [dispose]. Without
  /// this ownership every failed refresh (including the ones
  /// [getAccessToken] triggers) started another retry timer that never
  /// stopped, so a long outage multiplied the requests sent to the token
  /// endpoint.
  Timer? _offlineRetryTimer;

  /// The token [_offlineRetryTimer] will retry. A pending retry only applies
  /// while this is still the current user's token.
  OidcToken? _offlineRetryToken;

  /// Bumped on every schedule and cancel, so a retry callback that was
  /// already queued when its timer got replaced or cancelled does nothing.
  int _offlineRetryGeneration = 0;

  /// The token of each retry that is due. The timer runs in the zone of the
  /// refresh that failed. Its retry must not, or every one of them would keep
  /// the zones of all earlier ones alive.
  ///
  /// It keeps a retry that is due before start-up has ended, until
  /// [attachLifecycleListeners] listens to it.
  final _dueRetries = StreamController<OidcToken>();

  /// The retry after a refresh at start-up that offline mode absorbed. It is
  /// scheduled once the user of the stored session is signed in, which may take
  /// longer than its delay, see [_settleOfflineMode].
  ({OidcToken token, Duration delay})? _retryAfterStart;

  /// When the last refresh started. While an offline retry is pending and the
  /// cached access token has already expired, [getAccessToken] goes to the
  /// server again once this is at least [_expiredTokenRetryInterval] old.
  DateTime? _lastRefreshAttemptAt;

  /// How often [getAccessToken] may try the token endpoint during offline
  /// backoff when it can only hand back an expired token. This keeps the
  /// request rate at about 120 an hour however often the app calls, and gets a
  /// fresh token within this interval once the server is reachable again.
  static const _expiredTokenRetryInterval = Duration(seconds: 30);

  /// The shortest delay [calculateRetryDelay] returns, so a custom
  /// [OidcUserManagerSettings.offlineRefreshRetryDelay] that returns zero or a
  /// negative duration can't retry in a tight loop.
  static const _minOfflineRefreshRetryDelay = Duration(seconds: 1);

  /// The longest delay of one timer. A browser holds at most 2^31-1 ms, about
  /// 24.8 days, and fires a longer one at once.
  static const _maxTimerDelay = Duration(days: 24);

  /// When the token endpoint last asked to wait with `Retry-After`, for how
  /// long, and the failure it came with.
  ({DateTime since, Duration wait, OidcException error})? _retryAfter;

  /// How much of [_retryAfter] is left. A clock that was set back ends it, so
  /// that it can't last for ever.
  Duration get _retryAfterLeft {
    final asked = _retryAfter;
    if (asked == null) {
      return Duration.zero;
    }
    final passed = clock.now().difference(asked.since);
    if (passed.isNegative || passed >= asked.wait) {
      _retryAfter = null;
      return Duration.zero;
    }
    return asked.wait - passed;
  }

  /// Remembers how long the provider asks to wait in [error], the failure of a
  /// refresh. A failure that doesn't say so leaves an earlier wait in place.
  void _noteRetryAfter(Object error) {
    if (error is! OidcException || _failedCallback(error) != null) {
      return;
    }
    if (error.rawResponse case final response?) {
      if (oidcRetryAfter(response) case final wait?) {
        _retryAfter = (since: clock.now(), wait: wait, error: error);
      }
    }
  }

  /// The failure behind [_retryAfter] again, for a refresh that isn't sent
  /// because the provider asked to wait.
  OidcException _waitingForProvider() {
    final asked = _retryAfter!;
    final until = asked.since.add(asked.wait).toUtc().toIso8601String();
    return OidcException.raw(
      message:
          'The access token has expired and was not refreshed, because the '
          'provider asked to wait. Retry after $until.',
      extra: asked.error.extra,
      errorResponse: asked.error.errorResponse,
      internalException: asked.error,
      rawRequest: asked.error.rawRequest,
      rawResponse: asked.error.rawResponse,
      kind: OidcTokenRefreshFailureKind.transient,
    );
  }

  /// How long a refused refresh looks for the session of another tab, which
  /// saves it only once it has loaded the keys and the user info.
  static const _newerSessionWait = Duration(seconds: 10);

  /// The time between two looks.
  static const _newerSessionPause = Duration(milliseconds: 500);

  /// The pauses that are running, by their timer.
  final Map<Timer, Completer<void>> _pauses = {};

  /// Waits for [duration], or until [orUntil] is done or the session ends.
  Future<void> _pause(Duration duration, {Future<void>? orUntil}) {
    final done = Completer<void>();
    late final Timer timer;
    timer = Timer(duration, () => _endPause(timer));
    _pauses[timer] = done;
    orUntil?.then((_) => _endPause(timer)).ignore();
    return done.future;
  }

  void _endPause(Timer timer) {
    timer.cancel();
    _pauses.remove(timer)?.complete();
  }

  /// Ends every pause at once, because the session has ended.
  void _endPauses() => _pauses.keys.toList().forEach(_endPause);

  /// #201: while a cache-first background revalidation owns the refresh of the
  /// just-restored (possibly already-expired) cached token, the expiry-driven
  /// auto-refresh ([handleTokenExpiring] / [handleTokenExpired]) is suppressed.
  ///
  /// On a cache-first cold start the restored expired user is surfaced through
  /// [userChanges], which arms the token-events timers; those fire immediately
  /// for an expired token and would kick off `_autoRefresh` — a SECOND
  /// `/token` exchange racing the background revalidation's own
  /// `startupLoad` refresh. Two concurrent refresh-token exchanges can trip an
  /// OP's RFC 9700 refresh-rotation reuse detection and revoke the whole token
  /// family (a real logout on an ordinary reopen). This flag lets the single
  /// background pass own that first refresh; it is cleared once the pass
  /// settles, after which normal on-expiry auto-refresh resumes.
  ///
  /// It is false for the session of a later sign-in, whose refresh is not the
  /// background pass's business.
  bool get _cacheFirstRevalidationInFlight =>
      _cacheFirstRevalidationFuture != null;

  /// The background pass currently running, set in [_tryCacheFirstInit] and
  /// cleared in [_scheduleBackgroundRevalidation]'s `finally`.
  _SessionWork<void>? _cacheFirstRevalidation;

  /// The [_scheduleBackgroundRevalidation] future currently running, as long as
  /// the session it checks hasn't ended.
  ///
  /// #421/#422/#423: [handleTokenExpiring] / [handleTokenExpired] are gated on
  /// the bool above, but [getAccessToken] and [signInSilent] are NOT — they
  /// join the SAME shared [_sharedRefresh] latch used by the expiry
  /// timers and the plain manual refresh, which the background revalidation's
  /// refresh (driven through [loadCachedTokens] -> the raw, un-coalesced
  /// [_refreshToken]) never populates. So while a background revalidation is
  /// running, [getAccessToken] / [signInSilent] would see no in-flight
  /// [_sharedRefresh] and start a SECOND, competing `/token` exchange
  /// that presents the SAME refresh token the revalidation is already
  /// exchanging — exactly the RFC 9700 §4.14.2 rotation-reuse hazard
  /// [_cacheFirstRevalidationInFlight] exists to prevent for the timer paths.
  /// [_joinCacheFirstRevalidationIfInFlight] closes that gap: those two entry
  /// points await this future (joining the single in-flight revalidation and
  /// reusing whatever it concludes — refreshed, retained, or forgotten user)
  /// instead of starting their own exchange.
  Future<void>? get _cacheFirstRevalidationFuture =>
      switch (_cacheFirstRevalidation) {
        final work? when _isOfThisSession(work) => work.future,
        _ => null,
      };

  /// Whether no sign-out and no sign-in has ended the session of [work] since.
  bool _isOfThisSession(_SessionWork<Object?> work) =>
      work.cleared == _clearedCount && work.signedIn == _sessionInUse;

  /// How often the stored session was cleared by a sign-out. That ends every
  /// background pass under way.
  int _clearedCount = 0;

  /// The number of whatever began last. Sign-ins, background passes and
  /// sign-outs are numbered together, so of any two the lower one began first.
  int _lastNumber = 0;

  /// The number of the newest sign-out. Every sign-in that began before it is
  /// over. It says nothing about [_clearedCount], because a [logout] may still
  /// fail and leave the user signed in. A revocation is a sign-out only once it
  /// has succeeded, and then as of its call.
  int _newestSignOut = 0;

  /// When that sign-out began. The sign-ins of earlier runs of the app have no
  /// number, so the time tells for them, see [_beganBefore].
  DateTime? _newestSignOutBegan;

  /// The sign-ins that this manager has open in the browser, by their `state`.
  final Map<String, _SessionAttempt> _openSignIns = {};

  /// The numbers of this manager's [logout]s, by their `state`. Also of those
  /// that have ended: one that failed can still be finished in the browser.
  final Map<String, int> _ownLogouts = {};

  /// The sign-ins under way.
  final Set<_SessionAttempt> _signInsUnderWay = {};

  /// The front-channel logouts for this manager since it started, and the one
  /// that was stored then. The answers that [_finishRedirectSignIn] uses were
  /// there before the first kind, and may have been before the other.
  final List<OidcFrontChannelLogoutIncomingRequest> _providerLogouts = [];

  /// Numbers a sign-out that begins now. It ends nothing before
  /// [_countSignOut].
  _OpenLogout _newSignOut({OidcUser? user}) =>
      _OpenLogout(began: clock.now(), number: ++_lastNumber, user: user);

  /// Makes [signOut] end every sign-in that began before it.
  _OpenLogout _countSignOut(_OpenLogout signOut) {
    if (signOut.number > _newestSignOut) {
      _newestSignOut = signOut.number;
      _newestSignOutBegan = signOut.began;
    }
    return signOut;
  }

  /// How many removals of a stored session are still running. Each may still
  /// delete what is saved now, see [_savedMeanwhile].
  int _removalsRunning = 0;

  /// The removals whose session is over although the store may still have it:
  /// each sign-out, and any other one that takes too long. Work that begins for
  /// such a session is over as well. That says nothing about whoever has signed
  /// in since, whose session has another number.
  final Set<_Removal> _endingRemovals = {};

  /// Whether one of the [_endingRemovals] is of [session], a [_sessionInUse].
  bool _isEnded(int session) =>
      _endingRemovals.any((it) => it.session == session);

  /// Whether the session in use [_isEnded].
  bool get _isSessionEnded => _isEnded(_sessionInUse);

  /// The background passes that are loading the stored session.
  final Set<_SessionAttempt> _loadsUnderWay = {};

  /// The newest session that was saved while the one before was still being
  /// deleted, which may delete the new one too. See [_saveAgain]. Null again once
  /// it has ended itself.
  _SavedMeanwhile? _savedMeanwhile;

  /// How often an interactive sign-in saved a session.
  int _signedInCount = 0;

  /// While a sign-in saves its session: the [_signedInCount] of the earlier one,
  /// which is in use until the new user is published, and after that if the
  /// sign-in fails.
  int? _sessionBeforeSignIn;

  /// The [_signedInCount] of the session in use. Whatever isn't a sign-in works
  /// for the one that is in use when it begins, and ends with that one.
  int get _sessionInUse => _sessionBeforeSignIn ?? _signedInCount;

  /// The number of the interactive sign-in that published its user last. It does
  /// so after the session is saved, and not at all when the app fails it.
  int _newestSignIn = 0;

  /// The newest sign-in that has ended the older ones. One that nobody has asked
  /// for doesn't, see [_SilentCall]: somebody may be signing in in another
  /// window.
  _SessionAttempt? _olderSignInsEndedBy;

  /// Whether the current code belongs to a sign-in that a newer one has ended.
  /// Whatever it still gets from the provider is for nobody.
  bool get _isReplaced => switch ((_attempt, _olderSignInsEndedBy)) {
    (final attempt?, final newer?) when attempt.isSignIn => attempt.beganBefore(
      newer,
    ),
    _ => false,
  };

  /// The last [logout] that began, until it ends or somebody signs in.
  _OpenLogout? _openLogout;

  /// The zone key of the [_OpenLogout] that the current code brings to its end.
  final Object _logoutKey = Object();

  _OpenLogout? get _endingLogout =>
      switch (Zone.current[_logoutKey] as _OpenLogout?) {
        final logout? when logout.active => logout,
        _ => null,
      };

  /// Set while [_changeSession] runs. Never completes with an error.
  Future<void>? _sessionChange;

  /// The zone key of the [_Run] of the [_changeSession] that the current code
  /// was started by.
  final Object _changeKey = Object();

  /// Whether the current code was started by a [_changeSession] that is still
  /// running, for example by an app's own [saveUser]. It must not wait for it.
  bool get _isInsideChange =>
      (Zone.current[_changeKey] as _Run?)?.active ?? false;

  /// The [_changeSession] that the current code has to wait for.
  ///
  /// Only a sign-in that is saved ends the earlier session, so a background
  /// pass waits for this before it sends, saves, deletes or reports anything.
  /// It does so in a loop of its own, so that nothing can start in between:
  /// `while (_otherSessionChange != null) await _otherSessionChange;`
  Future<void>? get _otherSessionChange =>
      _isInsideChange ? null : _sessionChange;

  /// Runs [body], in which a sign-in saves its session and publishes its user,
  /// or a background pass writes or deletes the stored session. One at a time,
  /// so that a pass never changes the session of a sign-in that was saved
  /// meanwhile, also in a store that finishes a later write first.
  Future<T> _changeSession<T>(Future<T> Function() body) async {
    if (_isInsideChange) {
      return body();
    }
    final previous = _sessionChange;
    final done = Completer<void>();
    _sessionChange = done.future;
    final run = _Run(attempt: _attempt, watch: _watch);
    try {
      await previous;
      return await runZoned(body, zoneValues: {_changeKey: run});
    } finally {
      run.active = false;
      if (identical(_sessionChange, done.future)) {
        _sessionChange = null;
      }
      done.complete();
    }
  }

  /// [_changeSession] for a [body] that does nothing but [_lockStore] allows.
  Future<void> _changeStored(Future<void> Function() body) =>
      _changeSession(() => _lockStore(body));

  /// The sign-in or background pass the current code runs for, if any. A zone
  /// value, so it reaches [saveUser] and the other overridable members without
  /// a change to their signatures.
  ///
  /// A timer or an unawaited call keeps the zone after the attempt has ended.
  /// From then on it is like any other call of the app. A [_changeSession] that
  /// the attempt started stays part of it, also when it had to wait for so long
  /// that the attempt has ended.
  _SessionAttempt? get _attempt {
    final attempt = Zone.current[this] as _SessionAttempt?;
    if (attempt == null || !attempt.ended) {
      return attempt;
    }
    final change = Zone.current[_changeKey] as _Run?;
    return change != null && change.active && identical(change.attempt, attempt)
        ? attempt
        : null;
  }

  /// Whether something happened that the current attempt must not undo. Once
  /// true it writes, deletes and publishes nothing more.
  bool get _overtaken {
    if (_lost != null) {
      return true;
    }
    final attempt = _attempt;
    if (attempt == null) {
      return false;
    }
    return (_isDisposed && !attempt.isSignIn && !attempt.isOfApp) ||
        _sessionEnded;
  }

  /// Whether a sign-out or a sign-in ended the session of the current attempt,
  /// here or in another tab. [dispose] doesn't: the stored session is still
  /// good.
  bool get _sessionEnded {
    if (_lost != null) {
      return true;
    }
    final attempt = _attempt;
    if (attempt == null) {
      return false;
    }
    // A sign-in wins over every background pass, so only a sign-out stops it.
    return _signedOut ||
        (!attempt.isSignIn && attempt.signedIn != _sessionInUse);
  }

  /// Whether a sign-out ended the session of the current attempt, here or in
  /// another tab.
  bool get _signedOut {
    if (_lost == _StoredSession.none) {
      return true;
    }
    final attempt = _attempt;
    if (attempt == null) {
      return false;
    }
    // Nobody has asked for a silent sign-in, so a sign-out that began before it
    // and signs out meanwhile ends it too.
    final isCleared = attempt.cleared != _clearedCount;
    return attempt.isSignIn
        ? _signOutBegan || (attempt.isSilent && isCleared)
        : isCleared;
  }

  /// Whether a sign-out began since the current attempt did. A [logout] may
  /// still be running, or have failed.
  bool get _signOutBegan {
    final attempt = _attempt;
    return attempt != null && attempt.number <= _newestSignOut;
  }

  /// Runs [body] as a new attempt, which a sign-out overtakes. A sign-in that
  /// began earlier has the [number] and the [cleared] of that moment. A
  /// background pass that starts while a sign-out is still deleting is overtaken
  /// by it as well, unless somebody has signed in since.
  Future<T> _runAttempt<T>(
    Future<T> Function() body, {
    required bool isSignIn,
    int? number,
    int? cleared,
    DateTime? began,
    bool isSilent = false,
    bool cameBack = false,
    bool isOfApp = false,
  }) {
    final overtaken = !isSignIn && _isSessionEnded;
    final attempt = _SessionAttempt(
      cleared: overtaken ? -1 : cleared ?? _clearedCount,
      number: number ?? (overtaken ? -1 : ++_lastNumber),
      signedIn: _sessionInUse,
      isSignIn: isSignIn,
      began: began ?? clock.now(),
      isSilent: isSilent,
      cameBack: cameBack,
      isOfApp: isOfApp,
    );
    if (isSignIn) {
      _signInsUnderWay.add(attempt);
    }
    return runZoned(
      body,
      zoneValues: {
        this: attempt,
        // What another tab did to the session of the caller is not about it.
        _watchKey: null,
        // A sign-in that an override of [forgetUser] makes during the manager's
        // own cleanup isn't part of that cleanup.
        _cleanupKey: null,
        _silentCallKey: null,
      },
    ).whenComplete(() {
      attempt.ended = true;
      if (_signInsUnderWay.remove(attempt)) {
        unawaited(_settleLogoutRequest());
      }
    });
  }

  /// The zone key of the [_SilentCall] that the current code signs in for.
  final Object _silentCallKey = Object();

  /// The zone key of the [_StoreWatch] that the current code runs under.
  final Object _watchKey = Object();

  /// Where to note that the store holds another session than the one the current
  /// code works on, if it is a refresh or the loading of the stored session.
  ///
  /// Like [_attempt], it says nothing about a timer or an unawaited call that
  /// goes on when that work is over.
  _StoreWatch? get _watch {
    final watch = Zone.current[_watchKey] as _StoreWatch?;
    if (watch == null || watch.active) {
      return watch;
    }
    final change = Zone.current[_changeKey] as _Run?;
    return change != null && change.active && identical(change.watch, watch)
        ? watch
        : null;
  }

  /// What another tab did to the session the current code works on, or null
  /// when that is still the one to work on.
  _StoredSession? get _lost => _watch?.lost;

  /// Whether this manager has read or saved its session in the store. If it has
  /// not, for example because the last write failed, an empty store doesn't mean
  /// that somebody signed out in another tab.
  bool _sessionIsStored = false;

  /// The last token this manager saved, as JSON. While the store holds it, no
  /// other tab has saved a session. A sign-out doesn't clear it: the write may
  /// still be under way then.
  String? _savedToken;

  /// The token of the stored session this manager loaded last, as JSON.
  String? _loadedToken;

  /// Whether an empty store means that somebody signed out in another tab. Not
  /// in an app without tabs, whose store may lose what it held: the one on
  /// Android deletes what it can't decrypt. Nor when this tab may have deleted
  /// the session itself, see [_saveAgain].
  bool get _emptyStoreIsSignOut =>
      isWeb && _sessionIsStored && _savedMeanwhile?.signedIn != _sessionInUse;

  /// Runs [body] as a new sign-in. Never as part of the caller's: a hook of a
  /// sign-in may sign the user out and start another one.
  Future<T> _asSignIn<T>(Future<T> Function() body) {
    final call = switch (Zone.current[_silentCallKey] as _SilentCall?) {
      final call? when call.active => call,
      _ => null,
    };
    return _runAttempt(
      body,
      isSignIn: true,
      number: call?.number,
      cleared: call?.cleared,
      isSilent: call != null,
    );
  }

  /// Runs [body] as part of the sign-in under way, or as a new one.
  Future<T> _withinSignIn<T>(Future<T> Function() body) =>
      (_attempt?.isSignIn ?? false) ? body() : _asSignIn(body);

  /// Runs [body] as a new background pass, never as part of the caller's.
  Future<T> _asBackgroundPass<T>(Future<T> Function() body) =>
      _runAttempt(body, isSignIn: false);

  /// Runs [save], with which the app itself saves [user]. If that user is or was
  /// signed in here, it works for that session like a background pass: it saves
  /// and publishes nothing once somebody has signed in or out since. Any other
  /// user is a new one, whom the app signs in.
  Future<T?> _asSaveOfApp<T>(OidcUser user, Future<T> Function() save) {
    final isKnown =
        (_wasSignedIn[user.token] ?? false) || _isOfCurrentSession(user);
    if (_attempt != null || !isKnown || _isLeftOver(user)) {
      return save();
    }
    return _runAttempt(
      () async {
        while (_otherSessionChange != null) {
          await _otherSessionChange;
        }
        if (_overtaken || (currentUser != null && !_isOfCurrentSession(user))) {
          logger.info('A user was not saved, because the session has ended.');
          return null;
        }
        return save();
      },
      isSignIn: false,
      isOfApp: true,
    );
  }

  /// The token in [raw], a stored token as JSON, or null when there is none or
  /// it can't be read.
  OidcToken? _readToken(String? raw) {
    if (raw == null) {
      return null;
    }
    try {
      return OidcToken.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object catch (e) {
      logger.warning('Reading the stored token failed (${e.runtimeType}).');
      return null;
    }
  }

  /// How long [logout] waits for its tokens to be revoked. A provider may never
  /// answer, and there is no [OidcUserManagerSettings.httpTimeout] by default.
  static const _revocationWait = Duration(seconds: 10);

  /// How long [logout] waits for a browser to fail when the browser won't bring
  /// anything back. Platforms report at once that they can't open one.
  static const _browserWait = Duration(seconds: 1);

  /// Waits for [revocation], but not for ever. It goes on after that.
  Future<void> _waitForRevocation(Future<void> revocation) =>
      revocation.timeout(
        _revocationWait,
        onTimeout: () => logger.warning(
          'The provider has not answered the revocation of the tokens; '
          'continuing with logout.',
        ),
      );

  /// Revokes the tokens of a session that ended, as far as the provider allows:
  /// first the refresh token, which for many providers ends both. [metadata] is
  /// the provider they came from, the manager's own when null. Never throws, and
  /// sends no token twice: a [logout] and a refresh it overtakes may both have
  /// the same ones.
  ///
  /// Those of the current user are left alone, unless [keepsCurrent] is false.
  Future<void> _revokeUnused({
    required String? refreshToken,
    required String? accessToken,
    OidcProviderMetadata? metadata,
    bool keepsCurrent = true,
  }) async {
    await _revokeUnusedToken(
      refreshToken,
      OidcConstants_RevocationParameters_TokenType.refreshToken,
      metadata: metadata,
      keepsCurrent: keepsCurrent,
    );
    await _revokeUnusedToken(
      accessToken,
      OidcConstants_RevocationParameters_TokenType.accessToken,
      metadata: metadata,
      keepsCurrent: keepsCurrent,
    );
  }

  /// The tokens that were sent to be revoked, or are about to be, since the last
  /// sign-in.
  final Set<String> _revokedTokens = {};

  /// Revokes [token] with [send], or as [metadata] says without it.
  Future<void> _revokeUnusedToken(
    String? token,
    String tokenTypeHint, {
    bool keepsCurrent = true,
    OidcProviderMetadata? metadata,
    Future<void> Function(String token)? send,
  }) async {
    final current = keepsCurrent ? currentUser?.token : null;
    if (token == null ||
        // The provider gave it out again at the next sign-in.
        token == current?.accessToken ||
        token == current?.refreshToken ||
        !_revokedTokens.add(token)) {
      return;
    }
    try {
      if (send != null) {
        await send(token);
        return;
      }
      final document = metadata ?? discoveryDocument;
      final endpoint = resolveEndpoint(
        document,
        OidcConstants_ProviderMetadata.revocationEndpoint,
      );
      if (endpoint == null) {
        return;
      }
      await _sendRevocation(
        token,
        tokenTypeHint,
        metadata: document,
        endpoint: endpoint,
        credentials: _requestCredentials,
      );
    } on Object catch (e) {
      logger.warning('Revoking an unused token failed (${e.runtimeType}).');
    }
  }

  Future<OidcRevocationResponse?> _sendRevocation(
    String token,
    String tokenTypeHint, {
    required OidcProviderMetadata metadata,
    required Uri endpoint,
    required OidcClientAuthentication credentials,
    OidcPlatformSpecificOptions? options,
    Map<String, dynamic>? extraBodyFields,
    Map<String, String>? headers,
  }) => (settings.hooks?.revocation).execute(
    request: OidcRevocationHookRequest(
      metadata: metadata,
      revocationEndpoint: endpoint,
      credentials: credentials,
      headers: {...?settings.extraRevocationHeaders, ...?headers},
      request: OidcRevocationRequest(
        token: token,
        tokenTypeHint: tokenTypeHint,
        extra: {
          ...?extraBodyFields,
          ...?settings.extraRevocationParameters,
        },
      ),
      options: getPlatformOptions(options),
      client: requestClient,
    ),
    defaultExecution: (hookRequest) => OidcEndpoints.revokeToken(
      revocationEndpoint: hookRequest.revocationEndpoint,
      request: hookRequest.request,
      client: hookRequest.client,
      credentials: hookRequest.credentials,
      headers: hookRequest.headers,
    ),
  );

  /// The zone key of the [_Run] that the current code was started by.
  final Object _runKey = Object();

  /// Runs [body], work that uses the session's refresh token, and marks
  /// everything it starts.
  Future<T> _asRun<T>(Future<T> Function() body) {
    // An app can refresh with a token of its own inside such work. When that
    // refresh is over, what it started is still inside the work around it.
    // Work that is over isn't kept: an app may set its next refresh timer in a
    // hook, which would make the chain longer with every refresh.
    final run = _Run(outer: (Zone.current[_runKey] as _Run?)?.running);
    return runZoned(
      body,
      zoneValues: {_runKey: run},
    ).whenComplete(() => run.active = false);
  }

  /// Whether the current code was started by such work that is still running:
  /// an `init()`, the cache-first check, a [restoreSession] or a refresh. It
  /// includes the hooks, settings callbacks and [saveUser] the work runs, and
  /// the calls and timers they start. Such code must not wait for the work,
  /// which may be waiting for it, nor send the refresh token the work is using.
  ///
  /// The same goes for code started by a [_changeSession]. All other work may
  /// be waiting for the change, and a refresh of the earlier session would be
  /// saved over the one of the sign-in.
  bool get _isInsideRun =>
      _isInsideChange || (Zone.current[_runKey] as _Run?)?.running != null;

  /// How many pieces of such work the current code is inside of. Only for tests.
  @visibleForTesting
  int get debugRunDepth {
    var depth = 0;
    for (var r = Zone.current[_runKey] as _Run?; r != null; r = r.outer) {
      depth++;
    }
    return depth;
  }

  /// Remembers [token] as a refresh token that the current work has sent or got.
  void _noteRefreshToken(String? token) {
    if (token != null) {
      (Zone.current[_runKey] as _Run?)?.refreshTokens.add(token);
    }
  }

  /// Whether the current code was started by work still running that has sent or
  /// got [refreshToken]. Many providers accept each one only once.
  bool _isRefreshTokenOfRun(String refreshToken) {
    for (
      var run = (Zone.current[_runKey] as _Run?)?.running;
      run != null;
      run = run.outer?.running
    ) {
      if (run.refreshTokens.contains(refreshToken)) {
        return true;
      }
    }
    return false;
  }

  /// Awaits an in-flight cache-first background revalidation
  /// ([_tryCacheFirstInit] / [_scheduleBackgroundRevalidation]), if one is
  /// currently running, so the caller joins its outcome instead of starting a
  /// second, competing refresh-token exchange.
  ///
  /// A no-op when no revalidation is in flight — including when one has
  /// already settled by the time this is called (the captured future is
  /// simply already-completed) — and safe to call after [dispose] (the
  /// revalidation future never throws; see [_scheduleBackgroundRevalidation]'s
  /// own all-swallowing `try`/`catch`, mirrored by [loadCachedTokens] and
  /// [_refreshToken]). That guarantee depends on the `try` wrapping the
  /// `await initFuture` at the very top of
  /// [_scheduleBackgroundRevalidation] too, not just the revalidation logic
  /// after it — `init()` itself can fail (e.g. a subclass's
  /// [attachLifecycleListeners] override throwing synchronously), and a
  /// failed `initFuture` must still hit that `catch`/`finally` like any other
  /// error, or this future would stay permanently errored and every future
  /// join would rethrow it forever.
  ///
  /// Reads [_cacheFirstRevalidationFuture] into a local variable synchronously
  /// (no `await` before the read) so a concurrent settle-and-clear by
  /// [_scheduleBackgroundRevalidation]'s `finally` block can never race this
  /// check: either this call observes the field before it is nulled (and
  /// awaits the real future) or after (and no-ops), never a torn read.
  ///
  /// Returns `true` when an actual in-flight revalidation was joined (as
  /// opposed to a no-op because none was running), so a caller can tell "a
  /// renewal attempt equivalent to mine just happened" apart from "nothing
  /// was in flight, proceed as usual".
  ///
  /// Private (not `@protected`): this is plumbing internal to
  /// [getAccessToken] / [signInSilent], not something a platform subclass
  /// needs to override or call — kept off the extendable surface deliberately
  /// (see the source-breaking-for-subclassers advisory on #421-424).
  Future<bool> _joinCacheFirstRevalidationIfInFlight() async {
    final revalidation = _cacheFirstRevalidationFuture;
    if (revalidation == null || _isInsideRun) {
      return false;
    }
    await revalidation;
    return true;
  }

  /// Returns true if the manager is currently in offline mode.
  bool get isInOfflineMode => offlineModeStartedAt != null;

  /// The logger of this manager.
  @protected
  Logger get logger => _logger;

  /// Gets a stream that reflects the current data of the user.
  ///
  /// It replays [currentUser] to every new listener, including BEFORE [init]
  /// completes, when [currentUser] is still the initial `null`. A listener
  /// attached that early therefore cannot tell "not initialized yet" from
  /// "signed out"; use [userChangesAfterInit] when that distinction matters.
  Stream<OidcUser?> userChanges() => userSubject.stream;

  /// Like [userChanges], but holds its first emission until [init] has
  /// completed, so every `null` it emits means "signed out" rather than "not
  /// initialized yet".
  ///
  /// Safe to subscribe before calling [init] — for example alongside
  /// [events], which must be subscribed before [init] to observe a failure
  /// (such as an `invalid_grant`) while the cached session is restored. Each
  /// listener then receives:
  ///
  /// 1. nothing while [init] is in flight (intermediate values set during
  ///    [init] are not replayed);
  /// 2. [currentUser] as it stands once [init] completes;
  /// 3. every subsequent change, exactly like [userChanges].
  ///
  /// A listener that subscribes after [init] has completed gets [currentUser]
  /// immediately. If [init] fails, the error is emitted and the stream closes.
  /// If the manager is disposed before [init] completes, the stream closes
  /// without emitting. Like [userChanges], the returned stream can be listened
  /// to more than once.
  Stream<OidcUser?> userChangesAfterInit() => Stream<OidcUser?>.multi((
    controller,
  ) {
    if (_isDisposed) {
      // Already disposed before this listener even attached: [dispose] will
      // never run again to release it, so settle immediately instead of
      // registering a waiter.
      unawaited(controller.close());
      return;
    }

    // Every add/addError/close below is guarded on `controller.isClosed`:
    // [dispose] closes a waiting controller synchronously, but the listener
    // only observes that (as a done event) later — or never, while paused —
    // so nothing else may touch the controller once it is closed.
    StreamSubscription<OidcUser?>? forwarding;
    final waiter = _UserChangesAfterInitWaiter(
      onInitDone: () {
        if (controller.isClosed) {
          return;
        }
        if (_isDisposed) {
          unawaited(controller.close());
          return;
        }
        forwarding = userSubject.stream.listen(
          (user) {
            if (!controller.isClosed) {
              controller.add(user);
            }
          },
          onError: (Object e, StackTrace st) {
            if (!controller.isClosed) {
              controller.addError(e, st);
            }
          },
          onDone: () {
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          },
        );
      },
      onInitFailed: (e, st) {
        if (controller.isClosed) {
          return;
        }
        controller.addError(e, st);
        unawaited(controller.close());
      },
      onDisposed: () {
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );

    controller.onCancel = () {
      // Dropping the waiter is all it takes to release this listener: the
      // manager's single [initFuture] attachment only reaches listeners
      // through [_userChangesAfterInitWaiters].
      _userChangesAfterInitWaiters.remove(waiter);
      return forwarding?.cancel();
    };

    if (_initSettledForUserChangesAfterInit) {
      // [init] already settled: nothing to wait for, so this listener never
      // enters [_userChangesAfterInitWaiters] at all.
      final error = _initErrorForUserChangesAfterInit;
      if (error != null) {
        waiter.onInitFailed(
          error,
          _initErrorStackTraceForUserChangesAfterInit ?? StackTrace.empty,
        );
      } else {
        waiter.onInitDone();
      }
      return;
    }
    _userChangesAfterInitWaiters.add(waiter);
  });

  /// [userChangesAfterInit] listeners still waiting on [initFuture].
  ///
  /// This set is the ONLY place a waiting listener (and the controller its
  /// callbacks close over) is referenced from: nothing is attached to
  /// [initFuture] on a listener's behalf. A listener that cancels is removed
  /// here and becomes garbage straight away, even if [init] never runs or
  /// never settles. [init]'s own memoized body drains the set when it
  /// finishes (see [_settleUserChangesAfterInitWaiters]), and [dispose]
  /// drains whatever is left.
  ///
  /// Earlier revisions attached callbacks to a long-lived future — first a
  /// per-listener `Future.any([initFuture, <a future completed only by
  /// dispose>])`, then a per-listener `initFuture.then`, then a single
  /// manager-owned `initFuture.then`. The per-listener ones kept a cancelled
  /// listener reachable until that future completed (for the manager's whole
  /// lifetime, or for as long as [init] had not run). Any of them can lose an
  /// [init] failure: [initFuture] belongs to the zone the manager was
  /// constructed in, and a future's error is never delivered to a handler
  /// registered in a different error zone (it is reported as uncaught in the
  /// future's zone instead). And attaching an error handler at all would mark
  /// a failed, un-awaited [init] as handled. Settling from inside [init]
  /// avoids every one of these: the error is caught where it is thrown, then
  /// rethrown untouched.
  final Set<_UserChangesAfterInitWaiter> _userChangesAfterInitWaiters = {};

  /// Whether [init]'s memoized body has finished. Once `true`, new
  /// [userChangesAfterInit] listeners are answered straight away from the
  /// recorded outcome instead of waiting.
  bool _initSettledForUserChangesAfterInit = false;
  Object? _initErrorForUserChangesAfterInit;
  StackTrace? _initErrorStackTraceForUserChangesAfterInit;

  /// Records [init]'s outcome and drains [_userChangesAfterInitWaiters].
  ///
  /// Called exactly once, from inside [init]'s memoized body, just before
  /// [initFuture] completes. Tolerates an empty set (every waiter cancelled,
  /// or [dispose] already drained them) and a disposed manager.
  void _settleUserChangesAfterInitWaiters(Object? error, StackTrace? st) {
    _initSettledForUserChangesAfterInit = true;
    _initErrorForUserChangesAfterInit = error;
    _initErrorStackTraceForUserChangesAfterInit = st;
    for (final waiter in _userChangesAfterInitWaiters.toList()) {
      // Skip a waiter removed (cancelled) by an earlier one's callbacks.
      if (!_userChangesAfterInitWaiters.remove(waiter)) {
        continue;
      }
      if (error != null) {
        waiter.onInitFailed(error, st ?? StackTrace.empty);
      } else {
        waiter.onInitDone();
      }
    }
  }

  /// The number of [userChangesAfterInit] listeners currently waiting on
  /// [initFuture].
  ///
  /// Exposed only for tests, to assert this returns to 0 once listeners
  /// settle or cancel instead of being retained for the manager's lifetime.
  @visibleForTesting
  int get debugPendingUserChangesAfterInitListenerCount =>
      _userChangesAfterInitWaiters.length;

  /// Gets a stream of events related to the current manager.
  Stream<OidcEvent> events() => eventsController.stream;

  /// Native browser-layer events (`OidcNativeBrowserEvent` subtypes) to forward
  /// into [events]. The platform manager overrides this to surface Custom Tabs
  /// / `ASWebAuthenticationSession` observability; empty by default (e.g. on
  /// web/desktop).
  @protected
  Stream<OidcEvent> listenToNativeBrowserEvents() => const Stream.empty();

  /// The redirects of interrupted sign-ins that the platform keeps, by the
  /// `state` of the sign-in each one answers. Such a sign-in was started by an
  /// earlier run of the app, which the system ended while the user was in the
  /// browser.
  ///
  /// It may contain sign-ins of other managers. The platform goes on keeping
  /// all of them until [forgetInterruptedSignIns]. [init] calls this, and so
  /// does every event of [interruptedRedirectArrivals].
  ///
  /// Empty by default. A platform manager overrides it.
  @protected
  Future<Map<String, Uri>> interruptedRedirects() async => const {};

  /// Makes the platform forget the sign-ins with these [states]: it deletes the
  /// redirect it keeps for one, and doesn't keep one that arrives later.
  ///
  /// Returns the ones whose redirect it still had, each to one caller only. The
  /// manager uses a redirect only when it gets its `state` back, so two managers
  /// never use the same authorization code.
  ///
  /// Does nothing by default. A platform manager overrides it together with
  /// [interruptedRedirects].
  @protected
  Future<Set<String>> forgetInterruptedSignIns(Set<String> states) async =>
      const {};

  /// Fires when [interruptedRedirects] has another redirect, for example because
  /// the user finished the sign-in only after the app was running again.
  ///
  /// Never fires by default.
  @protected
  Stream<void> interruptedRedirectArrivals() => const Stream.empty();

  /// The current authenticated user.
  OidcUser? get currentUser => userSubject.value;

  /// The stored session that the last start-up or retry kept without signing
  /// anybody in, or null when there is none.
  OidcStoredSessionKeptEvent? get keptSession => _keptSession;
  OidcStoredSessionKeptEvent? _keptSession;

  /// The last sign-in that came back by redirect and failed, or null when there
  /// is none: one in the same tab on the web, or one during which Android ended
  /// the app. The sign-ins that a call of the app is waiting for throw there
  /// instead.
  ///
  /// Look at it after [init], which completes all the same, with the user of the
  /// earlier session if there is one. It is null again as soon as somebody signs
  /// in or out, and [userChanges] emits then, also when nobody was signed in.
  OidcRedirectSignInFailedEvent? get failedRedirectSignIn =>
      _failedRedirectSignIn;
  OidcRedirectSignInFailedEvent? _failedRedirectSignIn;

  /// Tries the stored session again, after it was kept because it could not be
  /// used (see [keptSession]), and returns the signed-in user, or null when
  /// there still is none.
  ///
  /// A sign-in that came back by redirect waits when the store can't be read
  /// (see [OidcStoredSessionKeptReason.storeUnavailable]). It is finished first
  /// then, and signs its user in instead.
  ///
  /// It does what [init] does with a stored session, so it can sign the user
  /// in, keep the session again or delete it. Nothing calls it by itself: call
  /// it when the network is back, when the app is resumed or from a button.
  /// Calls made while one is running share its result. With a user already
  /// signed in, it returns that user without a request. Called from a hook or
  /// settings callback of the `init()`, check, refresh or call that is using
  /// the stored session, from [saveUser], or from anything they start, it
  /// returns [currentUser] at once.
  ///
  /// Throws an [OidcException] before [init]. When [init] failed, it throws what
  /// [init] failed with; build a new manager then. An error of the store keeps
  /// the session, see [keptSession]. After [dispose] it returns null.
  Future<OidcUser?> restoreSession() async {
    if (_isDisposed) {
      return null;
    }
    if (!didInit) {
      ensureInit();
    }
    // The work under way is already trying the session.
    if (_isInsideRun) {
      return currentUser;
    }
    await initFuture;
    await _joinCacheFirstRevalidationIfInFlight();
    if (currentUser case final user?) {
      return user;
    }
    ensureInit();
    return _restoreInFlight ??=
        _asRun(
          () => _asBackgroundPass(() async {
            final logoutWaits = await loadLogoutRequests();
            if (!await _finishWaitingSignIns() && !logoutWaits) {
              await loadCachedTokens();
            }
            await _settleLogoutRequest();
            return currentUser;
          }),
        ).whenComplete(() {
          _restoreInFlight = null;
        });
  }

  Future<OidcUser?>? _restoreInFlight;

  /// Whether [init] got as far as opening the store.
  bool _storeReady = false;

  /// Whether the last read of [OidcStoreNamespace.secureTokens] failed.
  ///
  /// A write could then replace what couldn't be read, so only a sign-in that
  /// the user started may write. A read or a write that works ends this.
  bool _secureStoreUnreadable = false;

  /// Runs [read], a read of [OidcStoreNamespace.secureTokens], and remembers
  /// whether it worked.
  Future<T> _readSecure<T>(Future<T> Function() read) async {
    try {
      final result = await read();
      _secureStoreUnreadable = false;
      return result;
    } on Object {
      _secureStoreUnreadable = true;
      rethrow;
    }
  }

  /// Reads the secure store again if the last read failed. Returns whether it
  /// can be read now.
  Future<bool> _secureStoreReadable() async {
    if (!_secureStoreUnreadable) {
      return true;
    }
    try {
      await _readSecure(
        () => store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: id,
        ),
      );
      return true;
    } on Object catch (e, st) {
      _logStoreFailure('The secure store still cannot be read.', e, st);
      return false;
    }
  }

  /// Runs before anything that writes to the secure store without a sign-in
  /// the user started. Throws while the store can't be read.
  Future<void> _requireSecureStore() async {
    if (await _secureStoreReadable() && _clientMissing) {
      await ensureClientRegistration();
    }
    if (_secureStoreUnreadable) {
      logAndThrow(
        'The secure store could not be read, so nothing is written to it '
        'and no request is sent. Try again later, or let the user sign in.',
      );
    }
  }

  /// Runs before a sign-in writes anything or needs the client.
  Future<void> _prepareSignIn({
    List<String>? prompt,
    Map<String, dynamic>? extraParameters,
  }) async {
    if (!_secureStoreUnreadable && !_clientMissing) {
      return;
    }
    final extraPrompt = extraParameters?[OidcConstants_AuthParameters.prompt];
    if ([...?prompt, ...?extraPrompt?.toString().split(' ')].contains('none')) {
      return _requireSecureStore();
    }
    if (_clientMissing) {
      return _resolveClientRegistration(registerWhenUnreadable: true);
    }
    if (_storedClientRegistration == null || await _secureStoreReadable()) {
      return;
    }
    // Read again: the app can forget or update it meanwhile.
    if (_storedClientRegistration case final registration?) {
      // The sign-in's first write may make the store start over, and the
      // registration has to survive that.
      await _persistClientRegistration(
        _requireClientRegistrationIssuer(),
        registration.response,
        fingerprint: registration.fingerprint,
      );
    }
  }

  /// The errors that came from a refresh request, as opposed to the checks
  /// around it.
  final Expando<bool> _refreshRequestErrors = Expando<bool>();

  /// The errors that came from writing the session to the store.
  final Expando<bool> _sessionWriteErrors = Expando<bool>();

  /// How logs and events call [OidcUserManagerHooks.token].
  static const _tokenHookName = 'hooks.token';

  /// The names of the app's callbacks that threw, by the error they threw.
  final Expando<String> _callbackErrors = Expando<String>();

  /// The name of the app's callback that threw [error], or null when it came
  /// from elsewhere.
  String? _failedCallback(Object error) => oidcMarkOf(_callbackErrors, error);

  /// Throws [e], which the app's callback [name] threw, marked as such.
  Never _throwCallbackError(String name, Object e, StackTrace st) {
    // Only the type: a callback gets tokens, and its error can quote them.
    logger.warning("The app's $name callback threw a ${e.runtimeType}.");
    final error = oidcMarkable(e, st);
    _callbackErrors[error] = name;
    Error.throwWithStackTrace(error, st);
  }

  /// What the app's callback [name] answers to [ask].
  T _askCallback<T>(String name, T Function() ask) {
    try {
      return ask();
    } on Object catch (e, st) {
      _throwCallbackError(name, e, st);
    }
  }

  /// Whether [error] says why a session could not be used, as opposed to
  /// finding something wrong with it.
  bool _saysNothingAboutSession(Object error) =>
      _failedCallback(error) != null ||
      oidcIsMarked(_sessionWriteErrors, error) ||
      error is OidcKeySetUnavailableException ||
      oidcIsMarked(oidcKeysNotCurrent, error) ||
      oidcIsMarked(oidcAnswerRejected, error) ||
      oidcIsMarked(_refreshRequestErrors, error);

  /// Whether [error] is the provider's `invalid_grant`, the only answer to a
  /// refresh that ends the session.
  bool _isInvalidGrant(Object? error) =>
      error is OidcException &&
      error.errorResponse?.error == 'invalid_grant' &&
      // The app's callback may throw an error of a request of its own.
      _failedCallback(error) == null &&
      // Some statuses are temporary whatever the body says.
      OidcOfflineAuthErrorHandler.categorizeError(error) ==
          OfflineAuthErrorType.authenticationError;

  /// The reason to keep a stored session that failed with [error], or null when
  /// [error] is a definite answer that removes it.
  OidcStoredSessionKeptEvent? _reasonToKeep(Object error) {
    if (!_saysNothingAboutSession(error)) {
      return null;
    }
    // First, because the callback may throw an error of a request of its own.
    if (_failedCallback(error) case final callback?) {
      return OidcStoredSessionKeptEvent.now(
        reason: OidcStoredSessionKeptReason.checkFailed,
        failedCallback: callback,
      );
    }
    final status = error is OidcException
        ? error.rawResponse?.statusCode
        : null;
    final code = error is OidcException ? error.errorResponse?.error : null;
    final OidcStoredSessionKeptReason reason;
    if (oidcIsMarked(_sessionWriteErrors, error)) {
      reason = OidcStoredSessionKeptReason.storeWriteFailed;
    } else if (error is OidcKeySetUrlRefusedException) {
      reason = OidcStoredSessionKeptReason.keyUrlRefused;
    } else if (error is OidcKeySetUnavailableException ||
        oidcIsMarked(oidcNoKeys, error)) {
      reason = OidcStoredSessionKeptReason.keysUnavailable;
    } else if (oidcIsMarked(oidcKeysNotCurrent, error)) {
      reason = OidcStoredSessionKeptReason.keysNotCurrent;
    } else if (oidcIsMarked(oidcAnswerRejected, error)) {
      reason = OidcStoredSessionKeptReason.newIdTokenRejected;
    } else if (_isInvalidGrant(error)) {
      return null;
    } else {
      reason = switch (OidcOfflineAuthErrorHandler.categorizeError(error)) {
        OfflineAuthErrorType.authenticationError ||
        OfflineAuthErrorType.clientError =>
          OidcStoredSessionKeptReason.refreshRefused,
        _ => OidcStoredSessionKeptReason.refreshUnavailable,
      };
    }
    return OidcStoredSessionKeptEvent.now(
      reason: reason,
      oauthErrorCode: code,
      httpStatusCode: status,
    );
  }

  /// What to report when a stored session is kept although [error] is a definite
  /// answer that removes it by default.
  OidcStoredSessionKeptEvent _keptAlthoughRejected(Object error) =>
      OidcStoredSessionKeptEvent.now(
        reason: OidcStoredSessionKeptReason.sessionRejected,
        oauthErrorCode: error is OidcException
            ? error.errorResponse?.error
            : null,
        httpStatusCode: error is OidcException
            ? error.rawResponse?.statusCode
            : null,
      );

  /// Raises the pre-logout event and then deletes the stored session. It doesn't
  /// wait for ever: a start and the next sign-in wait for this. The removal goes
  /// on after that, unless [isReplaced] by then.
  Future<void> _removeStoredSession({
    required Set<String> keys,
    required OidcUser? user,
    required String rawToken,
    required Future<bool> Function() isReplaced,
  }) async {
    if (await isReplaced()) {
      return;
    }
    _announceEnd(user, stored: rawToken);
    _keptSession = null;
    _savedMeanwhile = null;
    _rotatedRefreshTokens.clear();
    try {
      await _asRemoval(
        (_) => _lockStore(() async {
          if (!await isReplaced()) {
            await store.removeMany(
              OidcStoreNamespace.secureTokens,
              keys: keys,
              managerId: id,
            );
          }
        }),
      ).timeout(_storedStateCleanupBound);
    } on Object catch (e, st) {
      _logStoreFailure(
        'Failed to remove the invalid stored session; a token may still be on '
        'disk.',
        e,
        st,
      );
    }
  }

  /// Logs [message] at severe level and throws it as an [OidcException].
  ///
  /// [extra], [error] and [stackTrace] are attached to the exception.
  @protected
  Never logAndThrow(
    String message, {
    Map<String, dynamic> extra = const {},
    Object? error,
    StackTrace? stackTrace,
  }) {
    final safeMessage = OidcInternalUtilities.redactUrlsInText(message);
    final ex = OidcException(
      safeMessage,
      extra: extra,
      internalException: error,
      internalStackTrace: stackTrace,
    );
    logger.severe(
      safeMessage,
      OidcInternalUtilities.errorForLog(error ?? ex),
      stackTrace ?? StackTrace.current,
    );
    throw ex;
  }

  /// Throws an [OidcException] unless [init] has been called and a usable
  /// discovery document is loaded.
  @protected
  void ensureInit() {
    if (!didInit) {
      logAndThrow(
        "discoveryDocument hasn't been fetched yet, "
        'please call init() first.',
      );
    }
    // `didInit` only says init() was called, not that it finished or
    // succeeded. A rejected discovery document (e.g. an issuer mismatch) is
    // never kept, so nothing may be built from what is left.
    if (currentDiscoveryDocument == null) {
      logAndThrow(
        _initSettled
            ? 'No usable discovery document: init() failed to load or '
                  'validate it.'
            : 'The discovery document is not loaded yet: init() is still '
                  'running; await init() first.',
      );
    }
  }

  /// Returns the part of [options] that is stored with a redirect flow, so the
  /// flow can be finished after the page reloads.
  ///
  /// On the web this holds the `webLaunchMode`, otherwise it is empty.
  @protected
  Map<String, dynamic> getSerializableOptions(
    OidcPlatformSpecificOptions options,
  ) => {
    if (isWeb) 'webLaunchMode': options.web.navigationMode.name,
  };

  /// Returns the authorization response.
  /// may throw an [OidcException].
  ///
  /// The manager calls [getAuthorizationRedirect]; this method is only reached
  /// through its default implementation, by a subclass that does not override
  /// it. A response parsed here cannot be JARM-verified, since the platform has
  /// no key store; override [getAuthorizationRedirect] to support JARM.
  @protected
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  );

  /// Runs the interactive authorization request and returns what the platform
  /// came back with, or `null` when the user cancelled it.
  /// may throw an [OidcException].
  ///
  /// Return [OidcAuthorizeRedirect.uri] with the raw redirect: the manager
  /// then parses it and verifies a JARM `response` JWT with its [keyStore] and
  /// HTTP client. The default implementation calls [getAuthorizationResponse]
  /// and wraps its result in [OidcAuthorizeRedirect.parsed], so a subclass
  /// written before this method existed keeps working as it did.
  @protected
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final response = await getAuthorizationResponse(
      metadata,
      request,
      options,
      preparationResult,
    );
    return response == null ? null : OidcAuthorizeRedirect.parsed(response);
  }

  /// The algorithms a JARM `response` JWT may be signed with: the OP's
  /// `authorization_signing_alg_values_supported`, or, when it doesn't
  /// advertise one, its `id_token_signing_alg_values_supported`. `none` is
  /// removed later, whatever the list says.
  @visibleForTesting
  static List<String>? jarmSigningAlgorithms(OidcProviderMetadata metadata) {
    final advertised =
        metadata.src[OidcConstants_ProviderMetadata
            .authorizationSigningAlgValuesSupported];
    if (advertised is List && advertised.isNotEmpty) {
      return advertised.map((e) => e.toString()).toList();
    }
    return metadata.idTokenSigningAlgValuesSupported;
  }

  /// Turns [redirect] into a response, verifying a JARM `response` JWT
  /// against the provider keys. This is the one place an interactive
  /// authorization response is parsed; [loadStateResult] uses the same key
  /// arguments for a stored one.
  ///
  /// When [request] asked for a JARM `response_mode`, a redirect without a
  /// `response` JWT is refused (see [OidcJarmResponseMissingException]).
  Future<OidcAuthorizeResponse?> _resolveAuthorizeRedirect(
    OidcAuthorizeRedirect? redirect,
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
  ) async {
    if (redirect == null) {
      return null;
    }
    try {
      return await redirect.resolve(
        keyStore: keyStore,
        allowedAlgorithms: jarmSigningAlgorithms(metadata),
        expectedAudience: clientCredentials.clientId,
        client: requestClient,
        jarmExpiryTolerance: settings.expiryTolerance,
        requestedResponseMode: request
            .toMap()[OidcConstants_AuthParameters.responseMode]
            ?.toString(),
      );
    } on OidcException {
      rethrow;
    } catch (e, st) {
      // The Flutter facade wrapped anything else the platform's own parse
      // threw the same way.
      throw OidcException(
        'Failed to authorize user',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  /// Returns the end session response for an RP initiated logout request.
  /// may throw an [OidcException].
  @protected
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  );

  /// Prepares the platform for a redirect based flow.
  ///
  /// The manager adds its interactive flow context to the returned data. The
  /// result is later passed back as `preparationResult` to
  /// [getAuthorizationResponse] and [getEndSessionResponse].
  @protected
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  );

  /// Listens to incoming front channel logout requests.
  /// returns an empty stream on non-supported platforms.
  @protected
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  );

  /// starts monitoring the session status.
  @protected
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  });

  /// Returns [optionsOverride] if given, otherwise
  /// [OidcUserManagerSettings.options], otherwise default options.
  @protected
  OidcPlatformSpecificOptions getPlatformOptions([
    OidcPlatformSpecificOptions? optionsOverride,
  ]) {
    return optionsOverride ??
        settings.options ??
        const OidcPlatformSpecificOptions();
  }

  /// Attempts to login the user via the AuthorizationCodeFlow.
  ///
  /// If somebody else than [currentUser] signs in, they replace that user, and
  /// an [OidcPreLogoutEvent] for the earlier one comes first. If the sign-in
  /// fails, [currentUser] stays signed in. The same goes for the other ways to
  /// sign in, but not for [signInSilent].
  ///
  /// [originalUri] is the uri you want to be redirected to after authentication is done,
  /// if null, it defaults to `redirectUri`.
  /// On web `samePage`, `redirect.html` returns only to addresses of its own
  /// site. Check an address from outside your app before you navigate to it.
  Future<OidcUser?> loginAuthorizationCodeFlow({
    OidcProviderMetadata? discoveryDocumentOverride,
    Uri? redirectUriOverride,
    Uri? originalUri,
    List<String>? scopeOverride,
    List<String>? promptOverride,
    List<String>? uiLocalesOverride,
    String? displayOverride,
    List<String>? acrValuesOverride,
    dynamic extraStateData,
    bool includeIdTokenHintFromCurrentUser = true,
    String? idTokenHintOverride,
    String? loginHint,
    Duration? maxAgeOverride,
    Map<String, dynamic>? extraParameters,
    Map<String, dynamic>? extraTokenParameters,
    Map<String, String>? extraTokenHeaders,
    OidcPlatformSpecificOptions? options,
    List<String>? responseTypeOverride,
  }) => _asSignIn(() async {
    ensureInit();
    final discoveryDocument =
        discoveryDocumentOverride ?? this.discoveryDocument;
    final platformOptions = getPlatformOptions(options);
    // Before the first wait: a browser opens a popup only right after a click.
    final prep = _prepareForRedirectFlow(platformOptions);
    await _prepareSignIn(
      prompt: promptOverride ?? settings.prompt,
      extraParameters: {
        ...?settings.extraAuthenticationParameters,
        ...?extraParameters,
      },
    );
    // Taken once: the authorization request below is built from — and
    // persisted against — this `client_id`, and the code it returns is
    // exchanged with these same credentials in [tryGetAuthResponse]. Under
    // dynamic client registration this is the identity [init] resolved, or the
    // line above when the store couldn't be read then, and it does not move for
    // the manager's lifetime.
    final credentials = clientCredentials;
    // RFC 9126 Pushed Authorization Requests: decide up front whether this flow
    // pushes, because that selects where the DPoP authorization-code binding
    // (`dpop_jkt`, RFC 9449 §10) is emitted — on the direct authorization
    // request (below, via `prepareAuthorizationCodeFlowRequest`) or on the
    // back-channel PAR request body. The two are mutually exclusive so the code
    // is never double-bound.
    final shouldPushAuthorizationRequest =
        switch (settings.pushedAuthorizationRequestsMode) {
          OidcPushedAuthorizationRequestsMode.never => false,
          OidcPushedAuthorizationRequestsMode.always => true,
          OidcPushedAuthorizationRequestsMode.auto =>
            discoveryDocument.requirePushedAuthorizationRequestsOrDefault,
        };
    final dpop = dpopManager;
    final simpleReq = OidcSimpleAuthorizationCodeFlowRequest(
      clientId: credentials.clientId,
      originalUri: originalUri,
      redirectUri: redirectUriOverride ?? effectiveRedirectUri,
      scope: scopeOverride ?? effectiveScope,
      prompt: promptOverride ?? settings.prompt,
      display: displayOverride ?? settings.display,
      extraStateData: extraStateData,
      uiLocales: uiLocalesOverride ?? settings.uiLocales,
      acrValues: acrValuesOverride ?? settings.acrValues,
      idTokenHint:
          idTokenHintOverride ??
          (includeIdTokenHintFromCurrentUser ? currentUser?.idToken : null),
      loginHint: loginHint,
      extraTokenHeaders: {
        ...?settings.extraTokenHeaders,
        ...?extraTokenHeaders,
      },
      extraTokenParameters: {
        ...?settings.extraTokenParameters,
        ...?extraTokenParameters,
      },
      extraParameters: {
        ...?settings.extraAuthenticationParameters,
        ...?extraParameters,
      },
      maxAge: maxAgeOverride ?? settings.maxAge,
      resource: settings.resource,
      requestObjectSettings: settings.requestObject,
      options: getSerializableOptions(platformOptions),
      managerId: id,
    );
    // this function adds state, state data, nonce to the store
    // the state/state data is only until we get a response (success or fail).
    // the nonce is until the user logs out.
    final requestContainer =
        await OidcEndpoints.prepareAuthorizationCodeFlowRequest(
          input: simpleReq,
          metadata: discoveryDocument,
          store: store,
          // RFC 9449 §10: when DPoP is enabled and this flow does NOT use PAR,
          // bind the authorization code to the DPoP key by carrying its
          // thumbprint as `dpop_jkt` on the (direct) authorization request. The
          // PAR path binds via the pushed request body below instead, so exactly
          // one of the two branches emits it.
          dpopJkt:
              !shouldPushAuthorizationRequest &&
                  dpop != null &&
                  dpop.settings.bindAuthorizationCode
              ? dpop.thumbprint
              : null,
        );
    _secureStoreUnreadable = false;
    // Hybrid flow (OIDC Core §3.3): the request differs from a plain code flow
    // only in `response_type`. Everything the exchange needs -- PKCE verifier,
    // nonce, state, and the DPoP binding above -- was just prepared and stored
    // identically, so overriding the response type here (rather than building a
    // parallel request path) keeps hybrid on exactly the same machinery.
    //
    // Applied BEFORE the PAR push below, so a pushed hybrid request carries the
    // real response type instead of `code`.
    if (responseTypeOverride != null) {
      requestContainer.request.responseType = responseTypeOverride;
    }
    // RFC 9126 Pushed Authorization Requests: when enabled, POST the prepared
    // request to the PAR endpoint (back channel, authenticated) and continue
    // the front channel by reference (`request_uri`). state/nonce/PKCE were
    // already persisted by prepareAuthorizationCodeFlowRequest above, so local
    // validation is unchanged (RFC 9126 §6).
    if (shouldPushAuthorizationRequest) {
      final parEndpoint = resolveEndpoint(
        discoveryDocument,
        OidcConstants_ProviderMetadata.pushedAuthorizationRequestEndpoint,
      );
      if (parEndpoint == null) {
        logAndThrow(
          'Pushed Authorization Requests are required/enabled but the '
          'authorization server did not advertise a '
          '`pushed_authorization_request_endpoint`.',
        );
      }
      final parResponse = await OidcEndpoints.pushAuthorizationRequest(
        pushedAuthorizationRequestEndpoint: parEndpoint,
        request: requestContainer.request,
        credentials: credentials,
        client: requestClient,
        // RFC 9449 §10: bind the authorization code to the DPoP key by sending
        // its thumbprint as `dpop_jkt` on the (back-channel) PAR request.
        extraBodyFields: dpop != null && dpop.settings.bindAuthorizationCode
            ? {OidcConstants_AuthParameters.dpopJkt: dpop.thumbprint}
            : null,
      );
      // Continue the authorization request by reference; generateUri now emits
      // only `client_id` + `request_uri` (RFC 9126 §4).
      requestContainer.request.requestUri = parResponse.requestUri;
    }
    return tryGetAuthResponse(
      grantType: OidcConstants_GrantType.authorizationCode,
      request: requestContainer.request,
      options: platformOptions,
      metadata: discoveryDocument,
      prep: prep,
    );
  });

  /// Attempts to login the user via resource owner's credentials.
  Future<OidcUser?> loginPassword({
    required String username,
    required String password,
    List<String>? scopeOverride,
    OidcProviderMetadata? discoveryDocumentOverride,
    Map<String, dynamic>? extraBodyFields,
    Map<String, String>? extraTokenHeaders,
  }) => _asSignIn(() async {
    final discoveryDocument =
        discoveryDocumentOverride ?? this.discoveryDocument;

    await _prepareSignIn();
    final credentials = clientCredentials;
    final tokenResp = await (settings.hooks?.token).execute(
      request: OidcTokenHookRequest(
        metadata: discoveryDocument,
        tokenEndpoint: resolveEndpoint(
          discoveryDocument,
          OidcConstants_ProviderMetadata.tokenEndpoint,
        )!,
        request: OidcTokenRequest.password(
          username: username,
          password: password,
          scope: scopeOverride ?? effectiveScope,
          clientId: credentials.clientId,
          extra: {...?settings.extraTokenParameters, ...?extraBodyFields},
        ),
        credentials: credentials,
        headers: {
          ...?settings.extraTokenHeaders,
          ...?extraTokenHeaders,
        },
        client: requestClient,
        options: settings.options,
      ),
      defaultExecution: (hookRequest) {
        return OidcEndpoints.token(
          tokenEndpoint: hookRequest.tokenEndpoint,
          credentials: hookRequest.credentials,
          headers: hookRequest.headers,
          dpopManager: dpopManager,
          request: hookRequest.request,
          client: hookRequest.client,
        );
      },
    );

    _attempt?.hasAnswer = true;
    return createUserFromToken(
      token: OidcToken.fromResponse(
        tokenResp,
        overrideExpiresIn: settings.getExpiresIn?.call(tokenResp),
        sessionState: null,
      ),
      attributes: null,
      userInfo: null,
      nonce: null,
      metadata: discoveryDocument,
    );
  });

  /// Attempts to login the user via the OAuth2 Device Authorization Grant.
  ///
  /// This adapts RFC 8628.
  ///
  /// The [onVerification] callback can be used by UIs/CLIs to display the
  /// verification URI/user code to the end-user.
  Future<OidcUser?> loginDeviceCodeFlow({
    List<String>? scopeOverride,
    OidcProviderMetadata? discoveryDocumentOverride,
    Map<String, dynamic>? extraTokenParameters,
    Map<String, String>? extraTokenHeaders,
    FutureOr<void> Function(OidcDeviceAuthorizationResponse response)?
    onVerification,
  }) => _asSignIn(() async {
    ensureInit();

    final metadata = discoveryDocumentOverride ?? discoveryDocument;
    final tokenEndpoint = resolveEndpoint(
      metadata,
      OidcConstants_ProviderMetadata.tokenEndpoint,
    );
    if (tokenEndpoint == null) {
      logAndThrow("This provider doesn't provide a token endpoint");
    }

    final deviceAuthorizationEndpoint = resolveEndpoint(
      metadata,
      OidcConstants_ProviderMetadata.deviceAuthorizationEndpoint,
    );
    if (deviceAuthorizationEndpoint == null) {
      logAndThrow(
        "This provider doesn't provide the device_authorization_endpoint",
      );
    }

    await _prepareSignIn();
    final credentials = clientCredentials;
    final deviceResp = await OidcEndpoints.deviceAuthorization(
      deviceAuthorizationEndpoint: deviceAuthorizationEndpoint,
      credentials: credentials,
      request: OidcDeviceAuthorizationRequest(
        scope: scopeOverride ?? effectiveScope,
      ),
      client: requestClient,
    );

    await onVerification?.call(deviceResp);

    final deadline = clock.now().add(deviceResp.expiresIn);
    var pollInterval =
        deviceResp.interval ??
        OidcConstants_DeviceAuthorizationPolling.defaultInterval;

    while (clock.now().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      try {
        final pollCredentials = clientCredentials;
        final tokenResp = await (settings.hooks?.token).execute(
          request: OidcTokenHookRequest(
            metadata: metadata,
            tokenEndpoint: tokenEndpoint,
            request: OidcTokenRequest.deviceCode(
              deviceCode: deviceResp.deviceCode,
              clientId: pollCredentials.clientId,
              scope: scopeOverride ?? effectiveScope,
              extra: {
                ...?settings.extraTokenParameters,
                ...?extraTokenParameters,
              },
            ),
            credentials: pollCredentials,
            headers: {
              ...?settings.extraTokenHeaders,
              ...?extraTokenHeaders,
            },
            client: requestClient,
            options: settings.options,
          ),
          defaultExecution: (hookRequest) {
            return OidcEndpoints.token(
              tokenEndpoint: hookRequest.tokenEndpoint,
              credentials: hookRequest.credentials,
              headers: hookRequest.headers,
              dpopManager: dpopManager,
              request: hookRequest.request,
              client: hookRequest.client,
            );
          },
        );

        _attempt?.hasAnswer = true;
        final token = OidcToken.fromResponse(
          tokenResp,
          overrideExpiresIn: settings.getExpiresIn?.call(tokenResp),
          sessionState: tokenResp.sessionState,
        );

        // If an id_token is not returned, we cannot construct an OIDC user.
        if (!token.isOidc) {
          throw const OidcException(
            "Server didn't return the id_token. Ensure `openid` scope is included.",
          );
        }

        return await createUserFromToken(
          token: token,
          nonce: null,
          attributes: null,
          userInfo: null,
          metadata: metadata,
        );
      } on OidcException catch (e) {
        final code = e.errorResponse?.error;
        switch (code) {
          case OidcConstants_DeviceAuthorizationErrors.authorizationPending:
            continue;
          case OidcConstants_DeviceAuthorizationErrors.slowDown:
            pollInterval +=
                OidcConstants_DeviceAuthorizationPolling.slowDownIncrement;
            continue;
          case OidcConstants_DeviceAuthorizationErrors.accessDenied:
          case OidcConstants_DeviceAuthorizationErrors.expiredToken:
            return null;
          default:
            rethrow;
        }
      }
    }

    return null;
  });

  /// Sends [request] to the authorization endpoint and, if a response comes
  /// back, hands it to [handleSuccessfulAuthResponse] for [grantType].
  ///
  /// Returns null when the platform returns no response, for example when the
  /// user closes the browser, and when a sign-out or a newer sign-in ends this
  /// one before its response is used, or a logout of the provider ends it before
  /// its user is signed in. Throws an [OidcException] when the provider
  /// returns an error, when the `state` of the response is neither that of
  /// [request] nor the one a hook or an extra parameter has replaced it with,
  /// or when its `iss` parameter does not match the provider's issuer.
  @protected
  Future<OidcUser?> tryGetAuthResponse({
    required OidcAuthorizeRequest request,
    required String grantType,
    required OidcPlatformSpecificOptions options,
    required OidcProviderMetadata metadata,
    required Map<String, dynamic> prep,
  }) async {
    // Everything of this sign-in is stored under this one. A hook may change the
    // state of [request].
    final ownState = request.state;
    if ((_overtaken || _isReplaced) && !isWeb) {
      // Signed out, or in by another call, while the request was prepared, so no
      // browser has to open. On the web its window is open already.
      await _dropOwnState(ownState);
      return null;
    }
    // Only the authorization step is inside this `try`: RFC 9207 `iss` is a
    // parameter of AUTHORIZATION responses (including their error responses),
    // so the mix-up check in the `catch` must never see an error from the
    // token endpoint, whose responses carry no `iss`.
    final OidcAuthorizeResponse? response;
    // The browser is done, so whatever happens next ends this sign-in.
    var isAnswered = false;
    final expectedStates = {ownState};
    final attempt = _attempt;
    if ((ownState, attempt) case (final state?, final attempt?)) {
      _openSignIns[state] = attempt;
      attempt.state = state;
    }
    try {
      response = await (settings.hooks?.authorization).execute(
        defaultExecution: (request) async {
          // The provider answers with what is sent, which a hook or an extra
          // parameter may have changed.
          final sent = request.request.toMap();
          expectedStates.add(
            sent[OidcConstants_AuthParameters.state]?.toString(),
          );
          // A hook may ask again after an answer that it can't use. Then the user
          // signs in after the logouts that have come so far.
          if (attempt != null) {
            attempt.hasAnswer = false;
            if (!attempt.isSilent) attempt.logouts.clear();
          }
          final redirect = await getAuthorizationRedirect(
            request.metadata,
            request.request,
            request.options,
            request.preparationResult,
          );
          isAnswered = redirect != null;
          // Reading the answer may have to wait for the provider's keys.
          attempt?.hasAnswer = isAnswered;
          return _resolveAuthorizeRedirect(
            redirect,
            request.metadata,
            request.request,
          );
        },
        request: OidcAuthorizationHookRequest(
          metadata: metadata,
          request: request,
          options: options,
          preparationResult: prep,
        ),
      );
    } on OidcException catch (e) {
      //failed to authorize.
      if (_overtaken || _isReplaced) {
        // Signed out, or in by another call, while the browser was open. How the
        // wait for it ended doesn't matter any more.
        await _dropOwnState(ownState, reason: 'ended');
        return null;
      }
      final response = e.errorResponse;
      if (response == null) {
        if (isAnswered) {
          // On the web the redirect page has stored the answer as well.
          await _dropOwnState(ownState, reason: 'failed');
        }
        rethrow;
      }
      // An empty state is a missing one (RFC 6749 appendix A.5).
      final state = switch (response.state) {
        '' => null,
        final state => state,
      };
      await _checkStateOfAnswer(state, expectedStates, ownState: ownState);
      // The app gets the error from this call. On the web the redirect page also
      // stores the answer for the next start, and may do so only after the app,
      // in another tab, has got here. Without the state an answer isn't used, so
      // the state goes too.
      await _dropOwnState(ownState, reason: 'failed');
      if (state != null && state != ownState) {
        await store.setStateResponseData(state: state, stateData: null);
      }
      // RFC 9207 mix-up attack defense, mirroring handleSuccessfulAuthResponse:
      // an authorization ERROR response is just as capable of originating
      // from the wrong AS as a successful one, so it gets the same `iss`
      // check before the original server-error is allowed to propagate.
      final responseIss = response.iss;
      final expectedIssuer = metadata.issuer;
      // §2.4: a client MUST reject a response that omits `iss` when the AS
      // advertises support via `authorization_response_iss_parameter_supported`.
      if (metadata.authorizationResponseIssParameterSupportedOrDefault &&
          responseIss == null) {
        logAndThrow(
          'The authorization server advertises '
          '`authorization_response_iss_parameter_supported` but the '
          'authorization error response is missing the `iss` parameter '
          '(RFC 9207 §2.4); refusing as a possible mix-up attack.',
        );
      }
      // When `iss` is present it MUST match the provider issuer (string compare,
      // not Uri normalization — RFC 9207 §2.4). A no-op for OPs that omit it and
      // do not advertise support.
      if (responseIss != null &&
          expectedIssuer != null &&
          responseIss.toString() != expectedIssuer.toString()) {
        logAndThrow(
          'Authorization error response `iss` does not match the provider '
          'issuer; possible mix-up attack (RFC 9207).',
        );
      }
      rethrow;
    } finally {
      _openSignIns.remove(ownState);
    }
    if (response == null) {
      return null;
    }
    attempt?.hasAnswer = true;
    if (_overtaken || _isReplaced) {
      // Signed out, or in by another call, while the browser was open. The code
      // stays unused.
      await _dropOwnState(ownState, reason: 'ended');
      return null;
    }
    final state = response.state;
    await _checkStateOfAnswer(state, expectedStates, ownState: ownState);

    //since we already have a response, remove it from the store.
    if (state != null) {
      await store.setStateResponseData(state: state, stateData: null);
    }
    // The token exchange happens outside the try above, so a token endpoint
    // error propagates unchanged.
    return handleSuccessfulAuthResponse(
      response: response,
      grantType: grantType,
      metadata: metadata,
    );
  }

  /// Fails the sign-in stored under [ownState] when the [state] of its answer is
  /// none of the [expected] ones. What is stored under that one belongs to
  /// another request, and stays.
  ///
  /// An answer without a state is left to the caller: an error may come without.
  Future<void> _checkStateOfAnswer(
    String? state,
    Set<String?> expected, {
    required String? ownState,
  }) async {
    if (state == null || expected.contains(state)) {
      return;
    }
    await _dropOwnState(ownState, reason: 'failed');
    logAndThrow("Didn't receive correct state value.");
  }

  /// Removes what a sign-in or [logout] that has ended has stored under
  /// [ownState]. It never throws, and doesn't wait for ever for the store.
  Future<void> _dropOwnState(
    String? ownState, {
    String reason = 'signed-out',
  }) async {
    if (ownState case final state?) {
      await _removeStoredState(state, reason: reason).timeout(
        _storedStateCleanupBound,
        onTimeout: () => logger.warning(
          'Removing the $reason stored state is taking too long; continuing in '
          'the background.',
        ),
      );
    }
  }

  /// Logs the user in with the Hybrid flow (OpenID Connect Core §3.3).
  ///
  /// The authorization endpoint returns an id_token in the front channel
  /// ALONGSIDE the code. That id_token is validated before the exchange --
  /// `nonce` must match, `c_hash` must be present and bind the returned code,
  /// and `at_hash` must be present and bind the front-channel access_token
  /// whenever one was returned -- and only then is the code redeemed. The user is built from the TOKEN ENDPOINT response;
  /// the front-channel tokens are a binding check, never the final credentials.
  ///
  /// This is not the implicit flow and is not deprecated: the code exchange
  /// still happens over the back channel with PKCE, and the credentials this
  /// method RETURNS always come from the token endpoint.
  ///
  /// That is not the same as "no token crosses the front channel". `code
  /// token` and `code id_token token` put an access token in the redirect by
  /// definition (§3.3.2.1), where it can reach browser history, `Referer`
  /// headers and proxy logs. `at_hash` binding is enforced for `code id_token
  /// token`, but if you want nothing but the code in the front channel, use
  /// `code id_token` -- the default here. [loginImplicitFlow] by contrast keeps
  /// the front-channel tokens and never calls the token endpoint.
  ///
  /// [responseType] must contain `code`; that is what makes a response hybrid
  /// rather than implicit. Valid values are `code id_token`, `code token`, and
  /// `code id_token token` (§3.3.2.1). Passing one without `code` is rejected,
  /// because it would silently degrade to implicit -- the exact confusion this
  /// method exists to remove.
  Future<OidcUser?> loginHybridFlow({
    List<String> responseType = const [
      OidcConstants_AuthorizationEndpoint_ResponseType.code,
      OidcConstants_AuthorizationEndpoint_ResponseType.idToken,
    ],
    OidcProviderMetadata? discoveryDocumentOverride,
    Uri? redirectUriOverride,
    Uri? originalUri,
    List<String>? scopeOverride,
    List<String>? promptOverride,
    List<String>? uiLocalesOverride,
    String? displayOverride,
    List<String>? acrValuesOverride,
    dynamic extraStateData,
    bool includeIdTokenHintFromCurrentUser = true,
    String? idTokenHintOverride,
    String? loginHint,
    Duration? maxAgeOverride,
    Map<String, dynamic>? extraParameters,
    Map<String, dynamic>? extraTokenParameters,
    Map<String, String>? extraTokenHeaders,
    OidcPlatformSpecificOptions? options,
  }) {
    const idToken = OidcConstants_AuthorizationEndpoint_ResponseType.idToken;
    const token = OidcConstants_AuthorizationEndpoint_ResponseType.token;
    // A response type may be one space-delimited element (`['code id_token']`).
    final effectiveTypes = responseType.expand((e) => e.split(' ')).toSet();
    if (!effectiveTypes.contains(
      OidcConstants_AuthorizationEndpoint_ResponseType.code,
    )) {
      logAndThrow(
        'Hybrid flow requires `code` in response_type (OIDC Core §3.3.2.1); '
        'got "${responseType.join(' ')}". Without it no code is returned, '
        'there is nothing to exchange, and the flow is implicit -- use '
        'loginImplicitFlow if that is what you meant.',
      );
    }
    // `code` alone is a plain authorization-code flow, not hybrid: nothing
    // comes back in the front channel, so validateFrontChannelIdToken has
    // nothing to check and this method silently becomes
    // loginAuthorizationCodeFlow. Rejecting it closes the degradation the
    // branch above guards in the other direction.
    if (!effectiveTypes.contains(idToken) && !effectiveTypes.contains(token)) {
      logAndThrow(
        'Hybrid flow requires `id_token` and/or `token` alongside `code` '
        '(OIDC Core §3.3.2.1); got "${responseType.join(' ')}". With `code` '
        'alone nothing is returned in the front channel and this is a plain '
        'authorization-code flow -- call loginAuthorizationCodeFlow instead.',
      );
    }
    return loginAuthorizationCodeFlow(
      discoveryDocumentOverride: discoveryDocumentOverride,
      redirectUriOverride: redirectUriOverride,
      originalUri: originalUri,
      scopeOverride: scopeOverride,
      promptOverride: promptOverride,
      uiLocalesOverride: uiLocalesOverride,
      displayOverride: displayOverride,
      acrValuesOverride: acrValuesOverride,
      extraStateData: extraStateData,
      includeIdTokenHintFromCurrentUser: includeIdTokenHintFromCurrentUser,
      idTokenHintOverride: idTokenHintOverride,
      loginHint: loginHint,
      maxAgeOverride: maxAgeOverride,
      extraParameters: extraParameters,
      extraTokenParameters: extraTokenParameters,
      extraTokenHeaders: extraTokenHeaders,
      options: options,
      responseTypeOverride: responseType,
    );
  }

  /// Starts an implicit flow login (OIDC Core §3.2).
  ///
  /// A [responseType] of just `id_token` is fine. Response types that contain
  /// `token` (`token`, `id_token token`) return the access token in the
  /// front channel; RFC 9700 §2.1.2 says clients SHOULD NOT do that unless
  /// access token injection is prevented, and OAuth 2.1 omits
  /// `response_type=token` entirely. A warning is logged when `token` is
  /// requested.
  ///
  /// Prefer [loginAuthorizationCodeFlow] with PKCE where the provider supports
  /// it.
  Future<OidcUser?> loginImplicitFlow({
    required List<String> responseType,
    OidcProviderMetadata? discoveryDocumentOverride,
    Uri? redirectUriOverride,
    Uri? originalUri,
    List<String>? scopeOverride,
    List<String>? promptOverride,
    List<String>? uiLocalesOverride,
    String? displayOverride,
    List<String>? acrValuesOverride,
    dynamic extraStateData,
    bool includeIdTokenHintFromCurrentUser = true,
    String? idTokenHintOverride,
    String? loginHint,
    Duration? maxAgeOverride,
    Map<String, dynamic>? extraParameters,
    OidcPlatformSpecificOptions? options,
  }) => _asSignIn(() async {
    ensureInit();
    // A response type may arrive space-delimited in a single element
    // (`['id_token token']`), so classify the effective set of values.
    if (responseType
        .expand((e) => e.split(' '))
        .contains(OidcConstants_AuthorizationEndpoint_ResponseType.token)) {
      logger.warning(
        'loginImplicitFlow requested response type "${responseType.join(' ')}" '
        'which returns an access token in the front channel. RFC 9700 §2.1.2 '
        'discourages this; prefer loginAuthorizationCodeFlow with PKCE.',
      );
    }
    final doc = discoveryDocumentOverride ?? discoveryDocument;
    final platformOptions = getPlatformOptions(options);
    final prep = _prepareForRedirectFlow(platformOptions);
    await _prepareSignIn(
      prompt: promptOverride ?? settings.prompt,
      extraParameters: {
        ...?settings.extraAuthenticationParameters,
        ...?extraParameters,
      },
    );

    final simpleReq = OidcSimpleImplicitFlowRequest(
      responseType: responseType,
      clientId: clientCredentials.clientId,
      originalUri: originalUri,
      redirectUri: redirectUriOverride ?? effectiveRedirectUri,
      scope: scopeOverride ?? effectiveScope,
      prompt: promptOverride ?? settings.prompt,
      display: displayOverride ?? settings.display,
      extraStateData: extraStateData,
      uiLocales: uiLocalesOverride ?? settings.uiLocales,
      acrValues: acrValuesOverride ?? settings.acrValues,
      idTokenHint:
          idTokenHintOverride ??
          (includeIdTokenHintFromCurrentUser ? currentUser?.idToken : null),
      loginHint: loginHint,
      extraParameters: {
        ...?settings.extraAuthenticationParameters,
        ...?extraParameters,
      },
      maxAge: maxAgeOverride ?? settings.maxAge,
      options: getSerializableOptions(platformOptions),
    );
    final request = await OidcEndpoints.prepareImplicitFlowRequest(
      input: simpleReq,
      metadata: doc,
      store: store,
    );
    _secureStoreUnreadable = false;
    return tryGetAuthResponse(
      request: request,
      grantType: OidcConstants_GrantType.implicit,
      options: platformOptions,
      metadata: doc,
      prep: prep,
    );
  });

  /// This simply forgets the current user.
  ///
  /// [userChanges] then emits `null`, and the stored session is deleted, also one
  /// that was kept without signing anybody in (see [keptSession]). A dynamic
  /// client registration stays stored, and so does what a sign-in that begins
  /// after this call has stored.
  ///
  /// A sign-in that is open in the browser ends: its call returns null. On
  /// Android it isn't finished by a later run of the app either.
  ///
  /// Calling it is a sign-out wherever the call is made from, including your
  /// hooks, settings callbacks and [saveUser]. Work that is still running
  /// doesn't sign the user back in. A call from a hook of older work also signs
  /// out a user who signed in meanwhile.
  ///
  /// It doesn't revoke the tokens the user had; [logout], [revokeRefreshToken]
  /// and [revokeAccessToken] do. The new tokens of a refresh or a sign-in that
  /// is still running are revoked, because nobody gets to use them, as far as
  /// the provider supports it (see
  /// [OidcUserManagerSettings.revokeTokensOnLogout]).
  ///
  /// NOTE: this is different than [logout], since this method doesn't initiate
  /// any logout flows.
  ///
  /// The user is signed out of the app even when the store fails to remove the
  /// tokens. The store's error is then thrown, here and from [logout], and means
  /// that a token may still be on disk. When the store takes longer than five
  /// seconds, [userChanges] emits `null` by then, and this call goes on until
  /// the store has answered.
  Future<void> forgetUser() async {
    if (_endingLogout case final logout?) {
      // An app's override may have taken its time before it called this.
      if (!await _signedInSinceLogout()) {
        final cleared = _clearStoredSession(countAsSignOut: true);
        // A start waits for one that came back by redirect, and has to end.
        await (logout.cameBack
            ? cleared.timeout(_storedStateCleanupBound)
            : cleared);
      }
      return;
    }
    final cleanup = Zone.current[_cleanupKey] as _CleanUp?;
    if (cleanup == null || !cleanup.active) {
      // The app signing the user out, from wherever it calls.
      await _clearStoredSession(countAsSignOut: true);
      return;
    }
    if (_overtaken) {
      cleanup.isSkipped = true;
      return;
    }
    if (!cleanup.isLogout && (_attempt?.isSignIn ?? true)) {
      await _clearStoredSession(countAsSignOut: true);
      return;
    }
    // A background pass deletes without counting as a sign-out, and not at all
    // once something newer happened. Nor does a logout of the provider end the
    // session of a sign-in that was saved since.
    await _changeSession(() async {
      if (_overtaken || cleanup.signedIn != _sessionInUse) {
        return;
      }
      // A start and the next sign-in wait for this, but a store may never end a
      // removal. By then [_asRemoval] has signed the user out.
      await _clearStoredSession(
        countAsSignOut: cleanup.isLogout,
        endsSignIns: false,
      ).timeout(_storedStateCleanupBound);
    });
  }

  /// The zone key of [_cleanUpUser].
  final Object _cleanupKey = Object();

  /// Calls [forgetUser], or the app's override of it, as the manager's own
  /// cleanup of a session that can't go on rather than as a sign-out.
  ///
  /// A call made after the cleanup returned is a sign-out again, also from
  /// something the override started.
  ///
  /// With [isLogout], the provider has ended the session while the app runs. The
  /// work for it is over then too, but not the sign-ins under way. [isOther]
  /// tells whether a stored token as JSON is of a session to leave alone.
  ///
  /// Returns false when nothing was done, because something had overtaken the
  /// caller.
  Future<bool> _cleanUpUser({
    bool isLogout = false,
    bool Function(String? stored)? isOther,
  }) async {
    final cleanup = _CleanUp(
      user: currentUser,
      refreshTokens: _refreshTokensOf(currentUser?.token),
      loaded: _loadedToken,
      signedIn: _sessionInUse,
      isLogout: isLogout,
      isOther: isOther,
    );
    try {
      await runZoned(forgetUser, zoneValues: {_cleanupKey: cleanup});
      return !cleanup.isSkipped;
    } finally {
      cleanup.active = false;
    }
  }

  /// Raises the pre-logout event, deletes the stored session and publishes
  /// nobody. Sends nothing to the provider. Returns what was stored.
  ///
  /// With [countAsSignOut], the background passes under way are over, and so are
  /// the sign-ins that began before, unless [endsSignIns] is false.
  Future<Map<String, String>> _clearStoredSession({
    required bool countAsSignOut,
    bool endsSignIns = true,
  }) async {
    _cancelOfflineRetry();
    if (!countAsSignOut) {
      // This ends no sign-in at all.
      return _asRemoval(
        (removal) => _deleteStoredSession(removal, isSignOut: false),
      );
    }
    final logout = _endingLogout;
    // A [logout] has its number from when it began. A sign-in since then is
    // newer.
    final signOut = endsSignIns ? logout ?? _countSignOut(_newSignOut()) : null;
    _clearedCount++;
    // Nothing else tells the app then: there is no user who is signed out.
    final tellsNobody =
        signOut != null && _failedRedirectSignIn != null && currentUser == null;
    if (signOut != null) {
      _failedRedirectSignIn = null;
      _dropWaitingSignIns(before: signOut.began);
    }
    _endPauses();
    _endTurns();
    if (currentUser?.token case final token?) {
      // The app may also forget the user while the browser of a logout is open.
      _noteEnded(token, {?logout, ?_openLogout, ..._openRevocations});
    }
    // It could sign in whoever is signing out.
    unawaited(sessionSub?.cancel());
    sessionSub = null;
    try {
      try {
        return await _asRemoval(
          (removal) => _deleteStoredSession(removal, isSignOut: endsSignIns),
          endsWork: true,
        );
      } finally {
        if (signOut != null) {
          await _endSignInsBefore(signOut.began);
        }
      }
    } finally {
      if (tellsNobody && currentUser == null && !_isDisposed) {
        userSubject.add(null);
      }
    }
  }

  /// Runs [remove], which deletes the stored session.
  ///
  /// A store may never end that. So once [_storedStateCleanupBound] has passed,
  /// the session counts as ended all the same, as it does from the beginning
  /// with [endsWork]: no work that begins then may bring it back, nor may what is
  /// loading it. Only the caller goes on, and so does the work for whoever has
  /// signed in since. The removal goes on too, and what it deletes of a session
  /// that was saved meanwhile is written again.
  Future<T> _asRemoval<T>(
    Future<T> Function(_Removal removal) remove, {
    bool endsWork = false,
  }) async {
    final session = _sessionInUse;
    final caller = _attempt;
    final removal = _Removal(session);
    if (endsWork) {
      _endingRemovals.add(removal);
    }
    _removalsRunning++;
    final limit = Timer(_storedStateCleanupBound, () {
      _endingRemovals.add(removal);
      for (final load in _loadsUnderWay) {
        if (load.signedIn == session && !identical(load, caller)) {
          load.cleared = -1;
        }
      }
      removal.atLimit?.call();
    });
    try {
      return await remove(removal);
    } finally {
      limit.cancel();
      _removalsRunning--;
      _endingRemovals.remove(removal);
      if (_savedMeanwhile != null) {
        // Not awaited: that write may have to wait for the app.
        unawaited(_saveAgain());
      }
    }
  }

  /// Notes [token], of a session that ends, for those of [signOuts] under way
  /// that were to end it.
  void _noteEnded(OidcToken token, Set<_OpenLogout> signOuts) {
    final refreshToken = switch (token.refreshToken) {
      final held? => _latestRefreshToken(held),
      null => null,
    };
    for (final signOut in signOuts) {
      if (_isToEnd(token, signOut)) {
        signOut.ended.add((
          refreshToken: refreshToken,
          accessToken: token.accessToken,
        ));
      }
    }
  }

  /// Whether [signOut] ends the session of [token], the stored one or the
  /// current user's. A revocation leaves somebody else's to the tab that has
  /// saved it. One of the same person ends, because nothing tells a new sign-in
  /// in another tab from a refresh there.
  bool _isToEnd(OidcToken token, _OpenLogout signOut) {
    final user = signOut.user;
    if (user == null) {
      return true;
    }
    return identical(token, currentUser?.token)
        ? _currentUserFor(user) != null
        : _isSessionOf(user, jsonEncode(token.toJson()));
  }

  /// Writes the session [_savedMeanwhile] once more, if a removal that ran at
  /// the same time has deleted it and nothing newer happened. A sign-in doesn't
  /// wait for the removal instead, because a store may never end one.
  Future<void> _saveAgain() async {
    var isLast = false;
    try {
      await _changeStored(() async {
        // Otherwise this runs once more after the next one has ended.
        isLast = _removalsRunning == 0;
        final saved = _savedMeanwhile;
        if (saved == null) {
          return;
        }
        bool isOver() =>
            saved.cleared != _clearedCount || saved.signedIn != _signedInCount;
        final stored = await store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: id,
        );
        if (stored != null || isOver()) {
          return;
        }
        final token =
            jsonDecode(saved.values[OidcConstants_Store.currentToken]!)
                as Map<String, dynamic>;
        if (token[OidcConstants_AuthParameters.refreshToken]
            case final String held) {
          // A refresh since may have found no session to save the new one in.
          token[OidcConstants_AuthParameters.refreshToken] =
              _latestRefreshToken(held);
        }
        // What the removal has left may still be there.
        await _putSession({
          ...saved.values,
          OidcConstants_Store.currentToken: jsonEncode(token),
        }, isOtherPerson: true);
        if (saved.cleared != _clearedCount) {
          await _removeAgain(saved.values.keys.toSet());
        }
      });
    } on Object catch (e, st) {
      _logStoreFailure('Saving the new session again failed.', e, st);
    } finally {
      if (isLast) {
        _savedMeanwhile = null;
      }
    }
  }

  /// Removes [keys] of the stored session, as a part of a [_changeSession]. The
  /// next sign-in waits for that one, so after a while this throws a
  /// [TimeoutException]. The removal goes on then.
  Future<void> _removeAgain(Set<String> keys) => _asRemoval(
    (_) => store.removeMany(
      OidcStoreNamespace.secureTokens,
      keys: keys,
      managerId: id,
    ),
  ).timeout(_storedStateCleanupBound);

  /// Whether [state] was stored before [signOut].
  static bool _beganBefore(DateTime signOut, OidcState state) =>
      _storedAt(state).isBefore(signOut);

  /// When [state] was stored. One from the future is older than anything else:
  /// the clock has been set back since.
  static DateTime _storedAt(OidcState state) =>
      state.createdAt.isAfter(clock.now())
      ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
      : state.createdAt;

  /// Whether a sign-out that [began] then ends the sign-in of [state], or the
  /// sign-in [signIn] ends that sign-in or sign-out.
  ///
  /// The number tells for one that this manager has begun. Its state only has the
  /// time when it was stored, and it began before that.
  bool _isEndedBy(DateTime began, OidcState state, {_SessionAttempt? signIn}) {
    if (state.managerId != id) {
      return false;
    }
    switch (state) {
      case OidcAuthorizeState():
        return switch (_openSignIns[state.id]) {
          final open? =>
            signIn == null
                ? open.number <= _newestSignOut
                : open.beganBefore(signIn),
          null => _beganBefore(began, state),
        };
      case OidcEndSessionState():
        if (signIn == null) {
          return false;
        }
        return switch (_ownLogouts[state.id]) {
          final number? when !signIn.cameBack => number < signIn.number,
          _ => _beganBefore(began, state),
        };
      default:
        return false;
    }
  }

  /// Ends the sign-ins in the browser that a sign-out which [began] then ends, or
  /// the sign-ins and sign-outs that began before the sign-in [signIn]. Also
  /// those of an earlier run of the app: deletes what they have stored and makes
  /// the platform forget them. Later ones go on, and so do those of other
  /// managers.
  ///
  /// So a person who goes back to a page they have left, and finishes there,
  /// doesn't undo what they did since.
  ///
  /// Never throws.
  Future<void> _endSignInsBefore(
    DateTime began, {
    _SessionAttempt? signIn,
  }) async {
    final ended = <String>{};
    try {
      // The code verifiers first. A sign-in stores its state before its
      // verifier, so one that begins meanwhile isn't taken for a verifier
      // without a sign-in. They are stored without the id of the manager.
      for (final key in await store.getAllKeys(
        OidcStoreNamespace.secureTokens,
      )) {
        if (key.startsWith(_codeVerifierKeyPrefix)) {
          ended.add(key.substring(_codeVerifierKeyPrefix.length));
        }
      }
    } on Object catch (e, st) {
      _logStoreFailure('Reading the stored code verifiers failed.', e, st);
    }
    try {
      final states = await store.getMany(
        OidcStoreNamespace.state,
        keys: await store.getAllKeys(OidcStoreNamespace.state),
      );
      for (final MapEntry(:key, value: raw) in states.entries) {
        final state = _tryReadState(raw);
        if (state != null && _isEndedBy(began, state, signIn: signIn)) {
          ended.add(key);
        } else if (state != null) {
          ended.remove(key);
        }
      }
    } on Object catch (e) {
      if (signIn != null) {
        // They may be newer.
        logger.warning('Ending what is older failed (${e.runtimeType}).');
        return;
      }
      logger.warning(
        'Reading the sign-ins under way failed (${e.runtimeType}), so what '
        'they have stored is deleted too.',
      );
    }
    if (ended.isEmpty) {
      return;
    }
    Future<void> remove(OidcStoreNamespace namespace, Set<String> keys) async {
      try {
        await store.removeMany(namespace, keys: keys);
      } on Object catch (e, st) {
        _logStoreFailure(
          'Deleting an ended sign-in or sign-out failed.',
          e,
          st,
        );
      }
    }

    // At the same time, because one of them may fail or never end, and a
    // sign-in can't be finished once any of them is gone.
    await Future.wait([
      remove(OidcStoreNamespace.secureTokens, {
        for (final state in ended) '$_codeVerifierKeyPrefix$state',
      }),
      // Also on the web, where a page may still wait for the answer: the redirect
      // page sends it one without looking for the state.
      remove(OidcStoreNamespace.state, ended),
      remove(OidcStoreNamespace.stateResponse, ended),
      if (!isWeb) _forgetAtPlatform(ended),
    ]);
  }

  /// [_endSignInsBefore] for a sign-out that asks the provider first, which it
  /// doesn't keep waiting for long.
  ///
  /// The end of the sign-out does the same, but may never come: the system can
  /// end the app while the browser is open. On the web the next page gets there,
  /// so nothing is done here.
  Future<void> _endSignInsAtOnce(DateTime signOut) async {
    if (isWeb) {
      return;
    }
    await _endSignInsBefore(signOut).timeout(
      _storedStateCleanupBound,
      onTimeout: () => logger.warning(
        'Deleting what the ended sign-ins have stored is taking too long; '
        'continuing in the background.',
      ),
    );
  }

  /// The work of [_clearStoredSession]. What the sign-ins under way have stored
  /// is left alone.
  ///
  /// Without [isSignOut], a session that another tab has saved instead of the
  /// current user's is left alone too. The app's [forgetUser] may have taken its
  /// time since the manager decided to delete that one, and may have published
  /// nobody before.
  ///
  /// When [removal] takes too long, nobody is published by then.
  Future<Map<String, String>> _deleteStoredSession(
    _Removal removal, {
    required bool isSignOut,
  }) async {
    final cleanup = isSignOut ? null : Zone.current[_cleanupKey] as _CleanUp?;
    // Whoever signs in from now on is not the one who is signed out.
    final user = cleanup?.user ?? currentUser;
    final signedIn = _signedInCount;
    final logout = _endingLogout;
    final line = cleanup?.user == null
        ? _refreshTokensOf(user?.token)
        : cleanup!.refreshTokens;
    bool isOfUser(String? token) =>
        _compareStored(token, line: line, user: user, held: user?.token) ==
        _StoredSession.own;
    // Whether this tab goes on with the session of another one since: with that
    // whole session, or with its refresh token for the same user. Or with one of
    // its own, from a sign-in that didn't wait any longer. A logout of the
    // provider also ends what has become of the session.
    bool hasTakenOver() => switch (cleanup?.isOther) {
      final isOther? => isOther(jsonEncode(currentUser?.token.toJson())),
      null =>
        cleanup?.user != null &&
            (signedIn != _signedInCount ||
                _loadedToken != cleanup!.loaded && !isOfUser(_loadedToken) ||
                !line.containsAll({?user?.token.refreshToken})),
    };
    var isAnnounced = false;
    void announce({String? stored}) {
      // Then nothing is deleted, and whoever is signed in now stays.
      final goesOn =
          currentUser != null &&
          !identical(currentUser!.token, user?.token) &&
          hasTakenOver();
      if (isAnnounced || goesOn || (user == null && stored == null)) {
        return;
      }
      isAnnounced = true;
      if (logout?.announced case final told?) {
        _announced = told;
      }
      _announceEnd(user, stored: stored);
    }

    // Whether the user was signed out without waiting any longer. Whoever is
    // there after that with other tokens is newer.
    var isLate = false;
    void publish() {
      if (!isLate && _savedMeanwhile?.signedIn == signedIn && !hasTakenOver()) {
        // It was saved while an earlier session was being deleted, and ends now.
        _savedMeanwhile = null;
      }
      if (currentUser case final current?
          when identical(current.token, user?.token) ||
              (!isLate && signedIn == _signedInCount && !hasTakenOver())) {
        _publishNobody();
      }
    }

    removal.atLimit = () async {
      // The store may not even have been read by now.
      announce();
      // So that the app still finds the user when it hears of it.
      await Future<void>.value();
      publish();
      isLate = true;
    };
    var stored = const <String, String>{};
    try {
      stored = await _readSecure(
        () => store.getMany(
          OidcStoreNamespace.secureTokens,
          keys: {OidcConstants_Store.currentToken},
          managerId: id,
        ),
      );
    } on Object catch (e) {
      // It may still be possible to delete it.
      logger.warning('Reading the stored session failed (${e.runtimeType}).');
    }
    var rawToken = stored[OidcConstants_Store.currentToken];
    // Whether a revocation leaves it to another tab.
    bool isOfOtherTab(String? stored) =>
        logout != null &&
        switch (_readToken(stored)) {
          final token? => !_isToEnd(token, logout),
          null => false,
        };
    // Whether it is the session of somebody who has signed in since.
    final isNewer =
        _savedMeanwhile?.signedIn != signedIn &&
        rawToken == _savedMeanwhile?.values[OidcConstants_Store.currentToken];
    if (rawToken != null && (isNewer || isOfOtherTab(rawToken))) {
      stored = const {};
      rawToken = null;
    }
    if (logout != null) {
      // Another tab may have saved it, or an earlier page. Its refresh token
      // may have been replaced by one that couldn't be saved.
      if (_readToken(rawToken) case final token?) {
        _noteEnded(token, {logout});
      }
    }
    announce(stored: rawToken);
    if (signedIn == _signedInCount) {
      _sessionIsStored = false;
      _rotatedRefreshTokens.clear();
    }
    // An app may also refresh with a token of its own while it cleans up, and
    // that session is to be deleted too.
    bool isReplaced(String? stored) =>
        (stored != _savedToken || hasTakenOver()) && !isOfUser(stored);
    try {
      await runZoned(
        () => cleanUpStore(
          toDelete: {
            OidcStoreNamespace.secureTokens,
          },
          // The dynamic client registration is app-instance identity, not user
          // identity: forgetting the user (including on a terminal refresh
          // failure) must not orphan the client at the OP and mint a fresh one
          // on the next launch. Which sign-ins under way a sign-out ends is
          // decided by [_endSignInsBefore].
          preserveKeyPrefixes: const {
            clientRegistrationKeyPrefix,
            _codeVerifierKeyPrefix,
          },
        ),
        // Not a parameter: apps override [cleanUpStore].
        zoneValues: {
          _isReplacedKey: switch (isSignOut) {
            true => logout?.user == null ? null : isOfOtherTab,
            false => cleanup?.isOther ?? (user == null ? null : isReplaced),
          },
        },
      );
      // Only now: a kept session that can't be deleted is still there.
      _keptSession = null;
      // Before the app hears of it, which may start a sign-in then.
      await logout?.onDeleted?.call();
    } finally {
      publish();
    }
    return stored;
  }

  /// [forgetUser] for a sign-out nobody asked for, whose failure has no caller
  /// to go to: [_cleanUpUser].
  Future<void> _forgetUserAndLog({bool isLogout = false}) async {
    try {
      await _cleanUpUser(isLogout: isLogout);
    } on Object catch (e, st) {
      _logStoreFailure(
        'Signed out, but the store failed to remove the session; a token may '
        'still be on disk.',
        e,
        st,
      );
    }
  }

  // Only the error type is logged: the message may quote what is stored.
  void _logStoreFailure(String message, Object error, StackTrace stackTrace) =>
      logger.warning(message, error.runtimeType, stackTrace);

  /// Revokes the current user's access token.
  ///
  /// This method sends a revocation request to the authorization server's
  /// revocation endpoint to invalidate the access token. The token will no
  /// longer be valid for accessing protected resources.
  ///
  /// **Parameters:**
  /// - [discoveryDocumentOverride]: Optional discovery document to use instead
  ///   of the default one
  /// - [options]: Platform-specific options for the revocation request
  /// - [forgetUser]: Whether to forget the current user after successful
  ///   revocation (defaults to `true`)
  /// - [overrideAccessToken]: Specific access token to revoke instead of the
  ///   current user's token
  /// - [revocationEndpointOverride]: Custom revocation endpoint URL to use
  /// - [extraBodyFields]: Additional fields to include in the revocation request body
  /// - [headers]: Additional HTTP headers to include in the request
  ///
  /// **Behavior:**
  /// - Returns early if no current user exists
  /// - Returns early if no access token is available to revoke
  /// - Returns early if the authorization server doesn't provide a revocation endpoint
  /// - Calls [forgetUser] automatically after successful revocation when [forgetUser] is `true`.
  ///   This also ends every sign-in that began before the call. Whoever signs in
  ///   after the call stays signed in, but a [signInSilent] doesn't count: its
  ///   user is signed out too
  /// - Signs nobody out when the revocation fails: a sign-in or a refresh under
  ///   way goes on
  /// - When it signs the user out, also revokes the token that a refresh has
  ///   brought in place of the user's own meanwhile. If that fails, it is logged
  /// - Uses hooks system to allow customization of the revocation process
  ///
  /// **Example:**
  /// ```dart
  /// // Revoke current user's access token
  /// await userManager.revokeAccessToken();
  ///
  /// // Revoke specific token without forgetting user
  /// await userManager.revokeAccessToken(
  ///   overrideAccessToken: 'specific_token',
  ///   forgetUser: false,
  /// );
  /// ```
  Future<void> revokeAccessToken({
    OidcProviderMetadata? discoveryDocumentOverride,
    OidcPlatformSpecificOptions? options,
    bool forgetUser = true,
    String? overrideAccessToken,
    Uri? revocationEndpointOverride,
    Map<String, dynamic>? extraBodyFields,
    Map<String, String>? headers,
  }) async {
    final currentUser = this.currentUser;
    if (currentUser == null) {
      return;
    }
    final token = overrideAccessToken ?? currentUser.token.accessToken;
    if (token == null) {
      return; // no access token to revoke.
    }
    ensureInit();
    final discoveryDocument =
        discoveryDocumentOverride ?? this.discoveryDocument;

    final revocationEndpoint =
        revocationEndpointOverride ??
        resolveEndpoint(
          discoveryDocument,
          OidcConstants_ProviderMetadata.revocationEndpoint,
        );
    if (revocationEndpoint == null) {
      return; // no revocation endpoint, nothing to do.
    }

    await _revoke(
      token,
      OidcConstants_RevocationParameters_TokenType.accessToken,
      isOfSession: token == currentUser.token.accessToken,
      metadata: discoveryDocument,
      revocationEndpoint: revocationEndpoint,
      options: options,
      extraBodyFields: extraBodyFields,
      headers: headers,
      forgetUser: forgetUser,
    );
  }

  /// The revocations under way that end in a sign-out, see [_revoke]. Each until
  /// it ends or somebody signs in who began after it.
  final Set<_OpenLogout> _openRevocations = {};

  /// Revokes [token], for [revokeAccessToken] and [revokeRefreshToken].
  ///
  /// With [forgetUser], it is a sign-out once it has succeeded, and then as of
  /// now: it ends every sign-in that began before, also one that was saved
  /// meanwhile. Whoever began to sign in later stays, and so does somebody else
  /// from another tab, see [_isToEnd]. Until then, and when it fails, everything
  /// goes on.
  ///
  /// If [isOfSession], and not a token the app has from elsewhere, the sign-out
  /// also revokes the one that has replaced it meanwhile, as [logout] does.
  Future<void> _revoke(
    String token,
    String tokenTypeHint, {
    required bool isOfSession,
    required OidcProviderMetadata metadata,
    required Uri revocationEndpoint,
    required OidcPlatformSpecificOptions? options,
    required Map<String, dynamic>? extraBodyFields,
    required Map<String, String>? headers,
    required bool forgetUser,
  }) async {
    Future<OidcRevocationResponse?> send(String token) => _sendRevocation(
      token,
      tokenTypeHint,
      metadata: metadata,
      endpoint: revocationEndpoint,
      credentials: clientCredentials,
      options: options,
      extraBodyFields: extraBodyFields,
      headers: headers,
    );
    Future<void> revokeNewer(_OpenLogout signOut) async {
      // A copy: somebody may sign in meanwhile.
      for (final (:refreshToken, :accessToken) in [...signOut.ended]) {
        final isRefreshToken =
            tokenTypeHint ==
            OidcConstants_RevocationParameters_TokenType.refreshToken;
        await _revokeUnusedToken(
          isRefreshToken ? refreshToken : accessToken,
          tokenTypeHint,
          send: send,
        );
      }
    }

    if (!forgetUser) {
      await send(token);
      return;
    }
    final signOut = _newSignOut(user: currentUser);
    _openRevocations.add(signOut);
    try {
      if (await send(token) == null) {
        // Without a response the revocation failed.
        return;
      }
      _countSignOut(signOut);
      _revokedTokens.add(token);
      try {
        await _endLogout(signOut, _forgetAfterLogout);
      } finally {
        // Also when a newer user stays signed in.
        await _endSignInsAtOnce(signOut.began);
        if (isOfSession) {
          await _waitForRevocation(revokeNewer(signOut));
        }
      }
    } finally {
      _openRevocations.remove(signOut);
    }
  }

  /// Revokes the current user's refresh token.
  ///
  /// This method sends a revocation request to the authorization server's
  /// revocation endpoint to invalidate the refresh token. The token will no
  /// longer be valid for obtaining new access tokens.
  ///
  /// **Parameters:**
  /// - [discoveryDocumentOverride]: Optional discovery document to use instead
  ///   of the default one
  /// - [options]: Platform-specific options for the revocation request
  /// - [forgetUser]: Whether to forget the current user after successful
  ///   revocation (defaults to `true`)
  /// - [overrideRefreshToken]: Specific refresh token to revoke instead of the
  ///   current user's token
  /// - [revocationEndpointOverride]: Custom revocation endpoint URL to use
  /// - [extraBodyFields]: Additional fields to include in the revocation request body
  /// - [headers]: Additional HTTP headers to include in the request
  ///
  /// **Behavior:**
  /// - Returns early if no current user exists
  /// - Returns early if no refresh token is available to revoke
  /// - Returns early if the authorization server doesn't provide a revocation endpoint
  /// - Calls [forgetUser] automatically after successful revocation when [forgetUser] is `true`.
  ///   This also ends every sign-in that began before the call. Whoever signs in
  ///   after the call stays signed in, but a [signInSilent] doesn't count: its
  ///   user is signed out too
  /// - Signs nobody out when the revocation fails: a sign-in or a refresh under
  ///   way goes on
  /// - When it signs the user out, also revokes the token that a refresh has
  ///   brought in place of the user's own meanwhile. If that fails, it is logged
  /// - Uses hooks system to allow customization of the revocation process
  ///
  /// **Example:**
  /// ```dart
  /// // Revoke current user's refresh token
  /// await userManager.revokeRefreshToken();
  ///
  /// // Revoke specific token with custom headers
  /// await userManager.revokeRefreshToken(
  ///   overrideRefreshToken: 'specific_refresh_token',
  ///   headers: {'Custom-Header': 'value'},
  /// );
  /// ```
  Future<void> revokeRefreshToken({
    OidcProviderMetadata? discoveryDocumentOverride,
    OidcPlatformSpecificOptions? options,
    bool forgetUser = true,
    String? overrideRefreshToken,
    Uri? revocationEndpointOverride,
    Map<String, dynamic>? extraBodyFields,
    Map<String, String>? headers,
  }) async {
    final currentUser = this.currentUser;
    if (currentUser == null) {
      return;
    }
    final held = currentUser.token.refreshToken;
    final token =
        overrideRefreshToken ??
        (held == null ? null : _latestRefreshToken(held));
    if (token == null) {
      return; // no refresh token to revoke.
    }
    ensureInit();
    final discoveryDocument =
        discoveryDocumentOverride ?? this.discoveryDocument;

    final revocationEndpoint =
        revocationEndpointOverride ??
        resolveEndpoint(
          discoveryDocument,
          OidcConstants_ProviderMetadata.revocationEndpoint,
        );
    if (revocationEndpoint == null) {
      return; // no revocation endpoint, nothing to do.
    }

    await _revoke(
      token,
      OidcConstants_RevocationParameters_TokenType.refreshToken,
      isOfSession: _refreshTokensOf(currentUser.token).contains(token),
      metadata: discoveryDocument,
      revocationEndpoint: revocationEndpoint,
      options: options,
      extraBodyFields: extraBodyFields,
      headers: headers,
      forgetUser: forgetUser,
    );
  }

  /// Logs out the current user and calls [forgetUser] if successful.
  ///
  /// Like [forgetUser], it can be called from your hooks, settings callbacks and
  /// [saveUser]: the refresh or sign-in that runs them doesn't sign the user
  /// back in.
  ///
  /// It ends a sign-in under way at once. Whoever signs in after that stays
  /// signed in, also while the browser of the logout is still open: the logout
  /// then ends without forgetting anybody. A [signInSilent] doesn't count,
  /// because the user did nothing: the logout forgets its user too.
  ///
  /// A refresh goes on until the user is forgotten, because the user stays
  /// signed in when the logout fails, for example because no browser can be
  /// opened. The tokens it got are revoked once the logout has gone through, and
  /// so are those of the stored session, when another tab has saved a newer one.
  ///
  /// It accepts only the answer to a logout of the same manager, or one without
  /// a `state`, because some providers don't send it back. After any other
  /// answer it throws an [OidcException], and the user stays signed in.
  ///
  /// With nobody signed in, it ends a session that was kept (see [keptSession]).
  /// That one is deleted first, so it is gone even when the logout fails after
  /// that. Without one, nothing is sent and no browser opens.
  ///
  /// Without a post-logout redirect address the browser brings nothing back.
  /// The user is then forgotten as soon as the browser is open, and also when
  /// the provider has no end session endpoint.
  Future<void> logout({
    String? logoutHint,
    Map<String, dynamic>? extraParameters,
    OidcPlatformSpecificOptions? options,
    Uri? postLogoutRedirectUriOverride,
    Uri? originalUri,
    dynamic extraStateData,
    List<String>? uiLocalesOverride,
    OidcProviderMetadata? discoveryDocumentOverride,
  }) async {
    final knownDocument = discoveryDocumentOverride ?? currentDiscoveryDocument;
    // An init() that failed after opening the store may have left a session
    // behind, which has to be removable all the same.
    if (!(_storeReady && _initSettled)) {
      ensureInit();
    }
    // Counted first: no sign-in under way may bring the session back.
    final logout = _openLogout = _countSignOut(_newSignOut());
    final currentUser = this.currentUser;
    // Remembered now, because a refresh may replace them at any time.
    final held = currentUser?.token.refreshToken;
    final refreshToken = held == null ? null : _latestRefreshToken(held);
    final accessToken = currentUser?.token.accessToken;
    if (settings.revokeTokensOnLogout) {
      _revokedTokens.addAll({?refreshToken, ?accessToken});
    }
    OidcToken? waiting;
    String? waitingRefreshToken;
    if (currentUser == null) {
      final remembered = {..._rotatedRefreshTokens};
      // A session that is waiting goes first, so that nothing below can leave
      // it behind.
      final stored = await _clearStoredSession(countAsSignOut: true);
      waiting = _readToken(stored[OidcConstants_Store.currentToken]);
      if (waiting?.refreshToken case final held?) {
        // The stored one is used up when its replacement couldn't be saved.
        waitingRefreshToken = _refreshTokenLine(held, remembered).last;
      }
      if (waiting == null || knownDocument == null) {
        return;
      }
      if (_clientMissing) {
        await ensureClientRegistration();
      }
    } else if (knownDocument == null) {
      await forgetUser();
      return;
    }
    final discoveryDocument = knownDocument;
    final platformOptions = getPlatformOptions(options);
    final prep = _prepareForRedirectFlow(platformOptions);
    if (waiting == null) {
      // After [prep], which has to come before anything that waits.
      await _endSignInsAtOnce(logout.began);
    }
    // Best-effort token revocation (RFC 7009) before ending the session, so the
    // refresh and access tokens are invalidated server-side on logout. This is
    // a no-op when the OP advertises no `revocation_endpoint`, and it MUST NEVER
    // block logout: any failure is logged and swallowed. `forgetUser: false`
    // keeps the session intact so the end-session flow below can run.
    if (waiting != null) {
      if (settings.revokeTokensOnLogout) {
        await _waitForRevocation(
          _revokeUnused(
            refreshToken: waitingRefreshToken,
            accessToken: waiting.accessToken,
            metadata: discoveryDocument,
          ),
        );
      }
    } else if (settings.revokeTokensOnLogout) {
      Future<void> revoke() async {
        try {
          await revokeRefreshToken(
            forgetUser: false,
            overrideRefreshToken: refreshToken,
            discoveryDocumentOverride: discoveryDocument,
          );
        } on Object catch (e, st) {
          logger.warning(
            'Best-effort refresh-token revocation on logout failed; '
            'continuing with logout.',
            OidcInternalUtilities.errorForLog(e),
            st,
          );
        }
        try {
          await revokeAccessToken(
            forgetUser: false,
            overrideAccessToken: accessToken,
            discoveryDocumentOverride: discoveryDocument,
          );
        } on Object catch (e, st) {
          logger.warning(
            'Best-effort access-token revocation on logout failed; '
            'continuing with logout.',
            OidcInternalUtilities.errorForLog(e),
            st,
          );
        }
      }

      await _waitForRevocation(revoke());
    }
    final postLogoutRedirectUri =
        postLogoutRedirectUriOverride ?? effectivePostLogoutRedirectUri;

    final stateData = postLogoutRedirectUri == null
        ? null
        : OidcEndSessionState(
            postLogoutRedirectUri: postLogoutRedirectUri,
            originalUri: originalUri,
            options: getSerializableOptions(platformOptions),
            data: extraStateData,
            managerId: id,
            // Captured now, while `currentUser` is still populated: a web
            // `samePage` navigation fully reloads the browser at
            // `postLogoutRedirectUri`, so `handleEndSessionResponse` runs
            // there with no `currentUser` to read it from. Only persisted
            // when session management is enabled -- nothing else reads it.
            sessionState: settings.sessionManagementSettings.enabled
                ? currentUser?.token.sessionState ?? waiting?.sessionState
                : null,
          );
    if (stateData != null) {
      _ownLogouts[stateData.id] = logout.number;
      await store.setStateData(
        state: stateData.id,
        stateData: stateData.toStorageString(),
      );
      if (_isReplacedBySignIn(logout)) {
        // That sign-in may not have found it, see [_endSignInsBefore].
        await _dropOwnState(stateData.id, reason: 'replaced');
      }
    }

    /// Ends the logout with [forget], then revokes the tokens that a refresh
    /// has brought since those above were.
    Future<void> finish(Future<void> Function() forget) async {
      try {
        await _endLogout(logout, forget);
      } finally {
        await _waitForRevocation(_revokeEnded(logout, discoveryDocument));
      }
    }

    final resultFuture = getEndSessionResponse(
      discoveryDocument,
      OidcEndSessionRequest(
        clientId: _requestCredentials.clientId,
        postLogoutRedirectUri: postLogoutRedirectUri,
        uiLocales: uiLocalesOverride ?? settings.uiLocales,
        // Always send id_token_hint: it's the RP-initiated-logout mechanism
        // OPs use to identify/authenticate the logout request, independent
        // of whether a post_logout_redirect_uri was also requested.
        idTokenHint: currentUser?.idToken ?? waiting?.idToken,
        extra: extraParameters,
        logoutHint: logoutHint,
        state: stateData?.id,
      ),
      platformOptions,
      prep,
    );
    if (stateData == null) {
      // They won't come back with a result, so this only waits to see whether
      // the browser opens.
      try {
        await resultFuture.timeout(_browserWait, onTimeout: () => null);
      } on Object catch (e, st) {
        if (discoveryDocument.endSessionEndpoint != null) {
          rethrow;
        }
        // There was no page to open. The app can still forget the user.
        logger.warning(
          'The provider has no end session endpoint, so its own session goes '
          'on after this logout.',
          e.runtimeType,
          st,
        );
      }
      await finish(_forgetAfterLogout);

      return;
    }
    final result = await resultFuture;
    if (result == null) {
      if (isWeb &&
          platformOptions.web.navigationMode ==
              OidcPlatformSpecificOptions_Web_NavigationMode.samePage) {
        //wait for a result after redirect.
        return;
      }
      // The user is signed out here either way. Finishing it later in the browser
      // must not sign out whoever has signed in since.
      await _dropOwnState(stateData.id, reason: 'canceled');
      await finish(_forgetAfterLogout);
      return;
    }
    await finish(() async {
      final state = result.state;
      if (state != null && !_ownLogouts.containsKey(state)) {
        // The answer to an earlier logout of this manager will do as well.
        final stored = await store.getStateData(state);
        final other = stored == null
            ? null
            : OidcState.fromStorageString(stored);
        if (other is! OidcEndSessionState || other.managerId != id) {
          logAndThrow("Didn't receive correct state value.");
        }
      }
      await handleEndSessionResponse(result: result);
    });
  }

  /// Brings [logout] to its end with [forget], in which the user is forgotten.
  Future<void> _endLogout(
    _OpenLogout logout,
    Future<void> Function() forget,
  ) async {
    try {
      await runZoned(forget, zoneValues: {_logoutKey: logout});
    } finally {
      logout.active = false;
      if (identical(_openLogout, logout)) {
        _openLogout = null;
      }
    }
  }

  /// Revokes the tokens of the sessions that [logout] has ended.
  Future<void> _revokeEnded(
    _OpenLogout logout,
    OidcProviderMetadata metadata,
  ) async {
    if (!settings.revokeTokensOnLogout) {
      return;
    }
    for (final session in logout.ended) {
      await _revokeUnused(
        refreshToken: session.refreshToken,
        accessToken: session.accessToken,
        metadata: metadata,
      );
    }
  }

  /// Whether somebody has signed in here since [signOut] began. A sign-in that
  /// nobody has asked for doesn't count, see [_SilentCall].
  bool _isReplacedBySignIn(_OpenLogout signOut) =>
      (_olderSignInsEndedBy?.number ?? 0) > signOut.number;

  /// Whether somebody has signed in since the [logout] began that the current
  /// code brings to its end. Their sign-in is the newer action, so it stays.
  Future<bool> _signedInSinceLogout() async {
    final logout = _endingLogout;
    if (logout == null) {
      return false;
    }
    while (_otherSessionChange != null) {
      await _otherSessionChange;
    }
    return _isReplacedBySignIn(logout) ||
        switch (currentUser?.token) {
          // This tab goes on with a session that another one has saved.
          final token? => !_isToEnd(token, logout),
          null => false,
        };
  }

  /// [forgetUser] at the end of a [logout], unless somebody has signed in.
  Future<void> _forgetAfterLogout() async {
    if (await _signedInSinceLogout()) {
      logger.info(
        'The sign-out forgets nobody: a newer sign-in has replaced it.',
      );
      return;
    }
    await forgetUser();
  }

  /// Finishes a logout from the end session [result].
  ///
  /// It checks the returned state, ignores states that belong to another
  /// manager, and then calls [forgetUser], unless somebody has signed in since
  /// the [logout] began. It throws when the state is not found in the store, or
  /// when it is not an end session state.
  @protected
  Future<void> handleEndSessionResponse({
    required OidcEndSessionResponse result,
  }) async {
    //found result!
    final resState = result.state;
    if (resState == null) {
      await _forgetAfterLogout();
      return;
    }
    final resStateData = await store.getStateData(resState);
    if (resStateData == null) {
      if (_endingLogout != null && _ownLogouts.containsKey(resState)) {
        // A newer sign-in has ended the request, here or in another tab. The
        // provider has signed the user out all the same.
        await _forgetAfterLogout();
        return;
      }
      logAndThrow("Didn't receive correct state value.");
    }
    final parsedState = OidcState.fromStorageString(resStateData);
    if (parsedState.managerId != id) {
      return; // this state is not for this manager.
    }
    // Never throws, and ends in time: the sign-out has to go on even when the
    // store cannot remove anything. Waited for, so that it can't overwrite what a
    // sign-in started right after this stores.
    Future<void>? removal;
    Future<void> removeState() => removal ??=
        _removeStoredState(
          resState,
          reason: 'finished sign-out',
          // A result left behind would sign out whoever signs in next.
          keepForRetry: false,
        ).timeout(
          _storedStateCleanupBound,
          onTimeout: () => logger.warning(
            'Cleaning up after a finished sign-out is taking too long; '
            'continuing in the background.',
          ),
        );
    if (parsedState is! OidcEndSessionState) {
      await removeState();
      logAndThrow('received wrong state type (${parsedState.runtimeType}).');
    }
    // OIDC Session Management 1.0 §3.1: ask the OP iframe once whether the
    // session we just ended is still its current one. Awaited before
    // `forgetUser()` only so the regular monitor is stopped first (see
    // `startEndSessionConfirmation`); the probe itself runs in the background
    // and reports through `events()`, so logout never waits on the OP. A newer
    // session has a monitor of its own, which has to go on.
    if (!await _signedInSinceLogout()) {
      await startEndSessionConfirmation(parsedState.sessionState);
    }
    // The session goes first. So another tab that starts meanwhile finds the
    // answer and finishes the sign-out too, or it finds no session.
    _endingLogout?.onDeleted = removeState;
    final forgotten = _forgetAfterLogout();
    try {
      // A store may never end that removal.
      await forgotten.timeout(_storedStateCleanupBound, onTimeout: () {});
    } finally {
      await removeState();
    }
    await forgotten;
  }

  /// The in-flight post-logout probe started by
  /// [startEndSessionConfirmation], if any.
  // Cancelled by `_cancelEndSessionConfirmation` (via a local copy, which the
  // lint cannot follow).
  // ignore: cancel_subscriptions
  StreamSubscription<OidcMonitorSessionResult>? _endSessionConfirmationSub;

  /// Fires [OidcEndSessionConfirmationOutcome.timedOut] for
  /// [_endSessionConfirmationSub].
  Timer? _endSessionConfirmationTimer;

  /// Starts one background `check_session_iframe` probe (OpenID Connect
  /// Session Management 1.0 §3.1) for [sessionState], the session that an
  /// RP-initiated logout just ended, and reports what the OP answered as an
  /// [OidcEndSessionConfirmationEvent] on [events].
  ///
  /// Returns as soon as the probe is started; the returned future never waits
  /// for the OP's answer and never completes with an error, so callers can
  /// await it and then [forgetUser] without blocking logout on the OP.
  ///
  /// Gated exactly like [listenToUserSessionIfSupported]: a no-op unless
  /// [OidcSessionManagementSettings.enabled] is `true`, the OP advertises a
  /// `check_session_iframe`, and [sessionState] is non-null.
  ///
  /// The regular monitor ([sessionSub]) is cancelled BEFORE the probe starts.
  /// On web every monitor listens to the same `window.onMessage` and shares
  /// one iframe id, so a still-alive regular monitor would receive the
  /// probe's `changed` answer and react to it as a mid-session change --
  /// calling `_reAuthorizeUser`, i.e. a `prompt=none` sign-in in the middle of
  /// logout. The probe's own answer is only reported, never acted on (see
  /// [OidcEndSessionConfirmationEvent] for why §3.1's `prompt=none` rule does
  /// not apply after an RP-initiated logout).
  @protected
  Future<void> startEndSessionConfirmation(String? sessionState) async {
    if (!settings.sessionManagementSettings.enabled) {
      return;
    }
    final checkSessionIframe = discoveryDocument.checkSessionIframe;
    if (checkSessionIframe == null || sessionState == null) {
      logger.fine(
        "can't check the ended session at the OP due to lack of "
        'sessionState (${sessionState == null ? 'absent' : 'present'}) or '
        'checkSessionIframe ($checkSessionIframe)',
      );
      return;
    }
    final regularMonitor = sessionSub;
    sessionSub = null;
    await _cancelEndSessionConfirmation();
    try {
      await regularMonitor?.cancel();
    } on Object catch (e, st) {
      logger.warning(
        'Failed to stop the session monitor.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
    }
    if (isDisposed) {
      return;
    }

    void report(
      OidcEndSessionConfirmationOutcome outcome, {
      OidcMonitorSessionResult? result,
      Object? error,
      StackTrace? stackTrace,
    }) {
      unawaited(_cancelEndSessionConfirmation());
      emitEvent(
        OidcEndSessionConfirmationEvent.now(
          outcome: outcome,
          sessionState: sessionState,
          result: result,
          error: error,
          stackTrace: stackTrace,
        ),
      );
    }

    try {
      final sub = _endSessionConfirmationSub =
          monitorSessionStatus(
            checkSessionIframe: checkSessionIframe,
            request: OidcMonitorSessionStatusRequest(
              clientId: clientCredentials.clientId,
              sessionState: sessionState,
              interval: settings.sessionManagementSettings.interval,
            ),
          ).listen(
            (result) => report(switch (result) {
              OidcValidMonitorSessionResult(changed: true) =>
                OidcEndSessionConfirmationOutcome.changed,
              OidcValidMonitorSessionResult(changed: false) =>
                OidcEndSessionConfirmationOutcome.unchanged,
              // `error`, or any value outside Session Management 1.0
              // §3.2's three (OidcUnknownMonitorSessionResult).
              _ => OidcEndSessionConfirmationOutcome.error,
            }, result: result),
            onError: (Object e, StackTrace st) {
              logger.warning(
                'Post-logout check_session_iframe probe failed.',
                OidcInternalUtilities.errorForLog(e),
                st,
              );
              report(
                OidcEndSessionConfirmationOutcome.error,
                error: e,
                stackTrace: st,
              );
            },
            onDone: () {
              // The platform has no session monitoring (every non-web
              // platform returns an empty stream): nothing was asked, so
              // nothing is reported.
              logger.fine(
                'Post-logout check_session_iframe probe ended without an '
                'answer; no confirmation event emitted.',
              );
              unawaited(_cancelEndSessionConfirmation());
            },
          );
      _endSessionConfirmationTimer = Timer(
        settings.sessionManagementSettings.endSessionConfirmationTimeout,
        () {
          if (identical(_endSessionConfirmationSub, sub)) {
            report(OidcEndSessionConfirmationOutcome.timedOut);
          }
        },
      );
    } on Object catch (e, st) {
      // A platform `monitorSessionStatus` that throws synchronously must not
      // make logout fail.
      logger.warning(
        'Post-logout check_session_iframe probe could not start.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      report(
        OidcEndSessionConfirmationOutcome.error,
        error: e,
        stackTrace: st,
      );
    }
  }

  /// Stops the post-logout probe (its hidden iframe and timer), if any.
  Future<void> _cancelEndSessionConfirmation() async {
    _endSessionConfirmationTimer?.cancel();
    _endSessionConfirmationTimer = null;
    final sub = _endSessionConfirmationSub;
    _endSessionConfirmationSub = null;
    try {
      await sub?.cancel();
    } on Object catch (e, st) {
      logger.warning(
        'Failed to stop the post-logout probe.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
    }
  }

  /// You enter this function with an /authorize response.
  ///
  /// this function expects the [store] to still have
  /// - current state
  /// - state data
  /// - nonce
  ///
  /// this function calls [createUserFromToken] after validating the response,
  /// and parsing the state.
  ///
  /// it also clears the store after it's done.
  @protected
  Future<OidcUser?> handleSuccessfulAuthResponse({
    required OidcAuthorizeResponse response,
    required String grantType,
    required OidcProviderMetadata metadata,
  }) => _withinSignIn(() async {
    final receivedStateKey = response.state;
    if (receivedStateKey == null) {
      logAndThrow(
        "Server didn't return state parameter, even though it was sent.",
      );
    }

    try {
      final ahead = _hasReadAhead.remove(receivedStateKey);
      final stateDataStr =
          ahead?.state ?? await store.getStateData(receivedStateKey);
      if (stateDataStr == null) {
        logger.info(
          'A sign-in was not finished, because its state is no longer stored. '
          'A sign-out or a newer sign-in in another tab ends it like this.',
        );
        return null;
      }
      final stateData = OidcState.fromStorageString(stateDataStr);
      if (stateData is! OidcAuthorizeState) {
        //impossible case.
        logAndThrow('received wrong state type (${stateData.runtimeType}).');
      }
      if (stateData.managerId != id) {
        return null; // this state is not for this manager.
      }
      // RFC 9207 mix-up attack defense.
      final responseIss = response.iss;
      final expectedIssuer = metadata.issuer;
      // §2.4: a client MUST reject a response that omits `iss` when the AS
      // advertises support via `authorization_response_iss_parameter_supported`.
      if (metadata.authorizationResponseIssParameterSupportedOrDefault &&
          responseIss == null) {
        logAndThrow(
          'The authorization server advertises '
          '`authorization_response_iss_parameter_supported` but the '
          'authorization response is missing the `iss` parameter '
          '(RFC 9207 §2.4); refusing as a possible mix-up attack.',
        );
      }
      // When `iss` is present it MUST match the provider issuer (string compare,
      // not Uri normalization — RFC 9207 §2.4). A no-op for OPs that omit it and
      // do not advertise support.
      if (responseIss != null &&
          expectedIssuer != null &&
          responseIss.toString() != expectedIssuer.toString()) {
        logAndThrow(
          'Authorization response `iss` does not match the provider issuer; '
          'possible mix-up attack (RFC 9207).',
        );
      }
      if (grantType == OidcConstants_GrantType.implicit) {
        //implicit grant gets the token directly from the response.
        final implicitTokenResponse = OidcTokenResponse.fromJson(response.src);
        if (implicitTokenResponse.accessToken != null ||
            implicitTokenResponse.idToken != null) {
          final token = OidcToken.fromResponse(
            implicitTokenResponse,
            overrideExpiresIn: settings.getExpiresIn?.call(
              implicitTokenResponse,
            ),
            sessionState: response.sessionState,
          );
          return await createUserFromToken(
            token: token,
            userInfo: null,
            attributes: null,
            nonce: stateData.nonce,
            metadata: metadata,
            // This id_token comes straight from the authorization endpoint, so
            // `at_hash` is REQUIRED when an access_token came with it
            // (`id_token token`, OIDC Core §3.2.2.10) and `c_hash` is REQUIRED
            // when a `code` did (§3.3.2.11). For `id_token` alone neither
            // applies. Both are judged from THIS response's tokens: a
            // signed-in user's token still holds the previous access_token.
            context: OidcIdTokenValidationContext(
              source: OidcIdTokenSource.authorizationEndpoint,
              authorizationCode: response.code,
              accessToken: implicitTokenResponse.accessToken,
              maxAge: stateData.maxAge,
            ),
          );
        }
      }

      final tokenEndpoint = resolveEndpoint(
        metadata,
        OidcConstants_ProviderMetadata.tokenEndpoint,
      );
      if (tokenEndpoint == null) {
        logAndThrow(
          "This provider doesn't provide a token endpoint",
        );
      }
      // an authorization code flow MUST have a code as a response,
      // otherwise an OidcException should have been thrown before entering
      // this function.
      final code = response.code;
      if (code == null) {
        logAndThrow(
          "Server didn't send code even though the authorization code flow was used.",
        );
      }

      // OpenID Connect Core §3.3.2 (Hybrid flow): when the authorization
      // endpoint ALSO returned an id_token in the front channel, validate it
      // before exchanging the code — `nonce` must match, `c_hash` must be
      // present and bind the returned `code`, and `at_hash` must be present and
      // bind the front-channel access_token whenever one was returned.
      final frontChannelIdToken = response.idToken;
      if (frontChannelIdToken != null) {
        await validateFrontChannelIdToken(
          idToken: frontChannelIdToken,
          accessToken: response.accessToken,
          code: code,
          nonce: stateData.nonce,
          metadata: metadata,
          maxAge: stateData.maxAge,
        );
      }

      // #324 item 20: the PKCE `code_verifier` lives in the `secureTokens`
      // namespace (encrypted / secure-storage-backed) keyed by the state id.
      // #404: that is its only source. Neither the plaintext `state` payload
      // nor the authorization response may supply it — the response arrives as
      // redirect parameters, so honoring one there would let whoever shaped the
      // redirect pick the verifier that completes the exchange, which is the
      // binding PKCE exists to enforce (RFC 7636 §1). Absent (a flow started
      // before 2.0.0 and still inside the stale-state window) means no
      // `code_verifier` is sent and the OP answers `invalid_grant`, which
      // surfaces as a clean re-login.
      final storedCodeVerifier = ahead != null
          ? ahead.codeVerifier
          : await _readSecure(
              () => store.getStateCodeVerifier(receivedStateKey),
            );

      //request the token.
      final credentials = clientCredentials;
      final tokenResp = await (settings.hooks?.token).execute(
        request: OidcTokenHookRequest(
          metadata: metadata,
          tokenEndpoint: tokenEndpoint,
          credentials: credentials,
          headers: stateData.extraTokenHeaders,
          request: OidcTokenRequest.authorizationCode(
            redirectUri: response.redirectUri ?? stateData.redirectUri,
            codeVerifier: storedCodeVerifier,
            extra: stateData.extraTokenParams,
            clientId: credentials.clientId,
            code: code,
          ),
          client: requestClient,
          options: settings.options,
        ),
        defaultExecution: (hookRequest) {
          return OidcEndpoints.token(
            tokenEndpoint: hookRequest.tokenEndpoint,
            credentials: hookRequest.credentials,
            headers: hookRequest.headers,
            dpopManager: dpopManager,
            request: hookRequest.request,
            client: hookRequest.client,
          );
        },
      );

      final token = OidcToken.fromResponse(
        tokenResp,
        overrideExpiresIn: settings.getExpiresIn?.call(tokenResp),
        sessionState: response.sessionState,
      );
      return await createUserFromToken(
        token: token,
        nonce: stateData.nonce,
        attributes: null,
        userInfo: null,
        metadata: metadata,
        context: OidcIdTokenValidationContext(
          authorizationCode: code,
          maxAge: stateData.maxAge,
        ),
      );
    } finally {
      //remove the state + state response since we already handled it.
      //
      // A storage failure here must not replace the flow's result (or its
      // original error), so each step is guarded and logged. The state key goes
      // last, and only when the others succeeded: the stale-state sweep
      // enumerates state keys, so a failed delete leaves it behind and the
      // cleanup stays retryable.
      var dependentsRemoved = true;
      Future<void> cleanUp(Future<void> Function() step) async {
        try {
          await step();
        } on Object catch (cleanupError, cleanupStack) {
          dependentsRemoved = false;
          logger.warning(
            'Failed to clean up the authorization state; '
            'it is left for the stale-state sweep.',
            // A store error can quote the key, so only its type is logged.
            cleanupError.runtimeType,
            cleanupStack,
          );
        }
      }

      await cleanUp(
        () => store.setStateResponseData(
          state: receivedStateKey,
          stateData: null,
        ),
      );
      // #324 item 20: drop the secureTokens `code_verifier` for this state too,
      // so the secret does not outlive the flow that consumed it.
      await cleanUp(
        () => store.setStateCodeVerifier(
          state: receivedStateKey,
          codeVerifier: null,
        ),
      );
      if (dependentsRemoved) {
        await cleanUp(
          () => store.setStateData(state: receivedStateKey, stateData: null),
        );
      }
    }
  });

  /// Resolves the allowlist of JWS algorithms an id_token's `alg` header may
  /// use during signature verification.
  ///
  /// When [OidcUserManagerSettings.allowedIdTokenAlgorithms] is set, it
  /// **overrides** (replaces) the OP-advertised
  /// `id_token_signing_alg_values_supported` (defense-in-depth: the RP stops
  /// trusting the OP's self-declared list). When null (the default), the
  /// OP-advertised list is used unchanged. This is the single point where the
  /// pin overrides the OP-advertised list.
  @protected
  List<String>? resolveAllowedIdTokenAlgorithms(
    OidcProviderMetadata metadata,
  ) =>
      settings.allowedIdTokenAlgorithms ??
      metadata.idTokenSigningAlgValuesSupported;

  /// Handles a token; either from cache, in which case the [nonce] will be null
  /// , or from an auth response, in which case [nonce] will not be null.
  ///
  /// This function creates an [OidcUser] by validating the token, and then
  /// passing the result to [validateAndSaveUser].
  ///
  /// If [token] is the answer to a refresh, the result is [currentUser] with the
  /// new token. When the [token] carries no id_token, the current one is kept and
  /// marked as such (see [OidcToken.idTokenRetainedFromPriorResponse]).
  ///
  /// The answer to a sign-in needs an id_token, also while somebody is signed in.
  /// If it is [currentUser]'s, that user gets the new token. If it is of somebody
  /// else, the result is a new user with nothing of the earlier one, and
  /// [validateAndSaveUser] replaces that one.
  ///
  /// [context] describes the response [token] came from and is passed to
  /// [validateAndSaveUser] (it is unused when [validateAndSave] is false).
  /// When its [OidcIdTokenValidationContext.accessToken] is `null`, it is
  /// filled in from [token], so `at_hash` is compared with the access_token of
  /// this response rather than one the current user kept from an earlier one.
  /// See [OidcIdTokenValidationContext].
  @protected
  Future<OidcUser?> createUserFromToken({
    required OidcToken token,
    required String? nonce,
    required Map<String, dynamic>? attributes,
    required Map<String, dynamic>? userInfo,
    required OidcProviderMetadata metadata,
    OidcUser? currentUserOverride,
    bool validateAndSave = true,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
    // When true, the user is (re)built from scratch via [OidcUser.fromIdToken]
    // (verifying the id_token signature) instead of replacing the token on the
    // existing [currentUser]. Used by cache-first background revalidation, whose
    // locally-restored user was deserialized WITHOUT verification.
    bool ignoreCurrentUser = false,
  }) async {
    if (_isReplaced) {
      // Before it is compared with the newer user, whose account may be another.
      _settleEndedSignIn(token, metadata: metadata);
      return null;
    }
    var currentUser = ignoreCurrentUser
        ? null
        : (currentUserOverride ?? this.currentUser);
    // Replacing the token of an unverified user would leave the new id_token
    // unverified too, and would tie a sign-in to that user's `sub`.
    // A user without keys is the restored one, or a copy of it.
    if ((_attempt?.isSignIn ?? false) && currentUser?.keystore == null) {
      currentUser = null;
    }
    OidcUser? newUser;
    final String? idTokenOverride;
    try {
      idTokenOverride = await settings.getIdToken?.call(token);
    } on Object catch (e, st) {
      if (_attempt?.isSignIn ?? false) {
        rethrow;
      }
      _throwCallbackError('getIdToken', e, st);
    }
    if (currentUser != null &&
        _maySwitchUser(currentUser, idTokenOverride ?? token.idToken)) {
      // Built from scratch: nothing of the earlier user is carried over.
      currentUser = null;
    }
    try {
      if (currentUser == null) {
        newUser = await OidcUser.fromIdToken(
          token: token,
          // Constrain id_token signature verification to the algorithms the OP
          // advertises for ID Tokens (id_token_signing_alg_values_supported),
          // not the token-endpoint client-authentication algorithms. An explicit
          // `allowedIdTokenAlgorithms` pin overrides the OP-advertised list.
          allowedAlgorithms: resolveAllowedIdTokenAlgorithms(metadata),
          keystore: keyStore,
          attributes: attributes,
          userInfo: userInfo,
          idTokenOverride: idTokenOverride,
          cacheStore: store,
          jwksCacheMaxAge: settings.jwksCacheMaxAge,
          httpClient: requestClient,
        );
        if ((_attempt?.isSilent ?? false) &&
            _isAnotherPerson(this.currentUser, newUser)) {
          // Only a sign-in that somebody asked for replaces the user.
          _rejectAnswer(_silentSwitch);
        }
      } else {
        final reusesExistingIdToken =
            idTokenOverride == null && token.idToken == null;
        newUser = await currentUser.replaceToken(
          token,
          idTokenOverride: idTokenOverride,
          cacheStore: store,
          allowExpiredIdToken: reusesExistingIdToken,
          jwksCacheMaxAge: settings.jwksCacheMaxAge,
          httpClient: requestClient,
        );
        if (_hasLostKey(newUser)) {
          // The answer brought no new id_token, and the one from the store can't
          // be checked any more.
          final lost = _lostKey!;
          Error.throwWithStackTrace(lost.error, lost.stackTrace);
        }
        // A user restored from the store has no key store, so it is built again
        // with the keys, whether the id_token is new or the one it had.
        if (currentUser.keystore == null &&
            (!reusesExistingIdToken || identical(currentUser, _restoredUser))) {
          newUser = await OidcUser.fromIdToken(
            token: newUser.token,
            idTokenOverride: newUser.idToken,
            keystore: keyStore,
            allowedAlgorithms: resolveAllowedIdTokenAlgorithms(metadata),
            attributes: newUser.attributes,
            userInfo: newUser.userInfo,
            cacheStore: store,
            jwksCacheMaxAge: settings.jwksCacheMaxAge,
            httpClient: requestClient,
          );
        }
        // OpenID Connect Core §12.2: a freshly-issued id_token MUST keep the same
        // `sub` (and `iss`) as the prior one — refuse a possible account swap on
        // refresh. Skipped when the existing id_token is reused (no new token).
        if (!reusesExistingIdToken) {
          final oldClaims = currentUser.parsedIdToken.claims;
          final newClaims = newUser.parsedIdToken.claims;
          if (oldClaims.subject != null &&
              newClaims.subject != oldClaims.subject) {
            _rejectAnswer(
              'Refreshed id_token `sub` does not match the existing user; '
              'refusing a possible account swap.',
            );
          }
          if (oldClaims.issuer != null &&
              newClaims.issuer != oldClaims.issuer) {
            _rejectAnswer(
              'Refreshed id_token `iss` does not match the existing user.',
            );
          }
        }
        if (attributes != null) {
          newUser = newUser.setAttributes(attributes);
        }
        if (userInfo != null) {
          newUser = newUser.withUserInfo(userInfo);
        }
      }

      final idTokenNonce =
          newUser.parsedIdToken.claims[OidcConstants_AuthParameters.nonce]
              as String?;
      if (nonce != null && idTokenNonce != nonce) {
        logAndThrow(
          'Server returned a wrong id_token nonce, might be a replay attack.',
        );
      }
    } on Object catch (e, st) {
      // The error in [_lostKey] is about the stored id_token, not the answer.
      if (context.source != OidcIdTokenSource.refresh ||
          identical(e, _lostKey?.error)) {
        rethrow;
      }
      Error.throwWithStackTrace(_asRejection(e), st);
    }
    if (_attempt != null) {
      _wasSignedIn[newUser.token] ??= false;
    }
    if (validateAndSave) {
      return validateAndSaveUser(
        user: newUser,
        metadata: metadata,
        // `newUser.token` merges [token] into the current user's token, so it
        // can hold an access_token from an earlier response. The hash rules
        // must see this response's own access_token.
        context: context.accessToken != null || token.accessToken == null
            ? context
            : OidcIdTokenValidationContext(
                source: context.source,
                authorizationCode: context.authorizationCode,
                accessToken: token.accessToken,
                maxAge: context.maxAge,
              ),
      );
    } else {
      return newUser;
    }
  }

  /// Whether the answer with [idToken] is of a sign-in, not of a refresh, and
  /// isn't surely of [current].
  ///
  /// The token isn't checked yet. If it names somebody else, it is checked as if
  /// nobody was signed in, and otherwise [current] has to be right as well.
  /// Without one nothing tells who has signed in, so the sign-in fails then.
  bool _maySwitchUser(OidcUser current, String? idToken) {
    final attempt = _attempt;
    if (attempt == null || !attempt.isSignIn) {
      return false;
    }
    if (idToken == null) {
      return true;
    }
    final (:subject, :issuer, sid: _) = oidcUnverifiedIdentity(
      jsonEncode({OidcConstants_AuthParameters.idToken: idToken}),
    );
    final claims = current.parsedIdToken.claims;
    return subject != null &&
        (subject != claims.subject || issuer != claims.issuer);
  }

  static const _silentSwitch = 'A silent sign-in brought another user.';

  /// Whether [earlier] is signed in and is somebody else than [user].
  static bool _isAnotherPerson(OidcUser? earlier, OidcUser user) {
    if (earlier == null) {
      return false;
    }
    final (own, other) = (
      user.parsedIdToken.claims,
      earlier.parsedIdToken.claims,
    );
    return own.subject != other.subject || own.issuer != other.issuer;
  }

  /// The token of the session that [_announceEnd] has told the app about last,
  /// until somebody is signed in or stays. That session may still be there: the
  /// store takes its time to delete it, or fails to.
  OidcToken? _announced;

  /// Tells the app that a session is about to end: the one of [user] or, without
  /// a user, the one of [stored], its token as JSON. Once for each session,
  /// whatever else ends it at the same time.
  ///
  /// The app hears of it only once the current code waits for something.
  void _announceEnd(OidcUser? user, {required String? stored}) {
    final token = user?.token ?? _readToken(stored);
    if (_isAnnounced(token)) {
      return;
    }
    _announced = token;
    final unverified = user == null
        ? oidcUnverifiedIdentity(stored!)
        : (subject: null, issuer: null, sid: null);
    emitEvent(
      OidcPreLogoutEvent.now(
        currentUser: user,
        unverifiedSubject: unverified.subject,
        unverifiedIssuer: unverified.issuer,
      ),
    );
  }

  /// Whether [_announceEnd] has told the app about the session of [token]. One
  /// without an access token and a refresh token has its ID token only.
  bool _isAnnounced(OidcToken? token) => switch ((token, _announced)) {
    (final token?, final announced?) =>
      token.accessToken == announced.accessToken &&
          token.refreshToken == announced.refreshToken &&
          token.idToken == announced.idToken,
    _ => false,
  };

  /// The session of somebody else that the sign-in of [user] ends, whose own
  /// session is saved but not published yet. Null when there is none, or when a
  /// sign-out has begun to end it.
  ///
  /// That is the current user's session or, with nobody signed in, the one that
  /// was in the store before, [stored]. If that one is surely not the current
  /// user's, another tab has replaced them and has ended their session already.
  _ReplacedSession? _replacedBy(
    OidcUser user,
    ({String json, OidcToken? token})? stored,
  ) {
    final current = currentUser;
    if (current != null &&
        (stored == null || _isSamePerson(current, stored.json) != false)) {
      return _isAnotherPerson(current, user) && !_isAnnounced(current.token)
          ? (user: current, stored: stored?.json, token: stored?.token)
          : null;
    }
    return stored != null &&
            _isSamePerson(user, stored.json) == false &&
            !_isAnnounced(stored.token)
        ? (user: null, stored: stored.json, token: stored.token)
        : null;
  }

  /// Revokes the tokens of [replaced], the session that the sign-in of [user]
  /// has ended, as [logout] does. Not awaited, tried once, and never for the
  /// same person at the provider, who may be two users of the app: for some
  /// providers that would end the new session as well.
  ///
  /// Only the provider that issued them gets to see them. An app may have changed
  /// its provider since, or may sign in at another one just this time.
  void _revokeReplaced(
    OidcUser user,
    _ReplacedSession replaced, {
    required OidcProviderMetadata metadata,
  }) {
    if (!settings.revokeTokensOnLogout) {
      return;
    }
    // The whole issuer: several tenants or realms can share a host.
    final issuer = user.parsedIdToken.claims.issuer;
    bool isOfProvider(Uri? other) => issuer != null && other == issuer;
    final (user: earlier, :stored, :token) = replaced;
    final ended = [
      if (earlier != null &&
          _isSamePerson(user, jsonEncode(earlier.token.toJson())) != true &&
          isOfProvider(earlier.parsedIdToken.claims.issuer))
        earlier.token,
      if (stored != null &&
          _isSamePerson(user, stored) == false &&
          isOfProvider(oidcUnverifiedIdentity(stored).issuer))
        ?token,
    ];
    // Mostly the same ones twice, and the next sign-in forgets what was sent.
    final refreshTokens = {for (final it in ended) ?it.refreshToken};
    final accessTokens = {for (final it in ended) ?it.accessToken};
    Future<void> revoke() async {
      for (final refreshToken in refreshTokens) {
        await _revokeUnused(
          refreshToken: refreshToken,
          accessToken: null,
          metadata: metadata,
        );
      }
      for (final accessToken in accessTokens) {
        await _revokeUnused(
          refreshToken: null,
          accessToken: accessToken,
          metadata: metadata,
        );
      }
    }

    unawaited(revoke());
  }

  /// Whether [refreshToken] is the session's own: the stored one, the one the
  /// current user holds, or one that either has replaced.
  Future<bool> _isStoredRefreshToken(String refreshToken) async {
    final latest = _latestRefreshToken(refreshToken);
    if (latest == currentUser?.token.refreshToken) {
      return true;
    }
    final stored = await _readSecure(
      () => store.get(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentToken,
        managerId: id,
      ),
    );
    final held = _readToken(stored)?.refreshToken;
    return held != null && latest == _latestRefreshToken(held);
  }

  /// The zone key of the [_Rejection] that [validateAndSaveUser] notes a
  /// rejected user in.
  final Object _rejectionKey = Object();

  /// The errors of [_failOnRejection], which [refreshToken] answers with null.
  final Expando<bool> _rejectedUsers = Expando<bool>();

  /// Runs [create], which builds the user of a refresh answer, and throws when
  /// the answer was rejected. Without an error the caller would send the same
  /// refresh token again.
  Future<OidcUser?> _failOnRejection(
    Future<OidcUser?> Function() create,
  ) async {
    final rejection = _Rejection();
    final user = await runZoned(
      create,
      zoneValues: {_rejectionKey: rejection},
    );
    final error = rejection.error;
    if (user == null && error != null && !_overtaken) {
      final rejected = OidcException(
        'The ID token of the refresh response was rejected.',
        internalException: error,
      );
      oidcTokenRejected[rejected] = true;
      _rejectedUsers[rejected] = true;
      Error.throwWithStackTrace(_asRejection(rejected), StackTrace.current);
    }
    return user;
  }

  /// [error] from building the user of a refresh answer, marked as a
  /// rejection when the answer failed a check: that is neither an outage nor a
  /// fault of the stored session. Anything else stays as it is: keys that
  /// couldn't check the answer, a key store that threw, an override with a bug.
  Object _asRejection(Object error) {
    if (oidcIsMarked(oidcTokenRejected, error)) {
      oidcAnswerRejected[error] = true;
    }
    return error;
  }

  /// [logAndThrow] for a refresh answer that failed a check.
  Never _rejectAnswer(String message) {
    try {
      logAndThrow(message);
    } on Object catch (e, st) {
      oidcTokenRejected[e] = true;
      Error.throwWithStackTrace(e, st);
    }
  }

  /// The user the cache-first start restored, which nobody has checked.
  OidcUser? _restoredUser;

  /// The stored id_token that was signed with a key other than those the
  /// provider publishes, and the error that said so.
  ({String idToken, Object error, StackTrace stackTrace})? _lostKey;

  /// Whether [user] is unchecked and has the id_token in [_lostKey].
  bool _hasLostKey(OidcUser? user) =>
      user != null &&
      user.keystore == null &&
      user.idToken == _lostKey?.idToken;

  /// The user of the stored session [token], unchecked, when [error] says that
  /// the provider doesn't publish the key that signed its id_token and there is
  /// a refresh token to try. Otherwise null.
  ///
  /// Also null when the key set URL of the provider was refused, or any when the
  /// provider names none. A new id_token couldn't be checked either, so a refresh
  /// would only use up the token.
  Future<OidcUser?> _userWithLostKey(
    Object error,
    StackTrace stackTrace, {
    required OidcToken token,
    required Map<String, dynamic>? attributes,
    required Map<String, dynamic>? userInfo,
  }) async {
    final idToken = oidcUnknownSignerOf(error);
    if (idToken == null || token.refreshToken == null) {
      return null;
    }
    final refused = oidcMarkOf(oidcRefusedKeyUrls, error);
    final providerUrl = _discoveryJwksUri;
    if (refused != null &&
        (providerUrl == null || refused.contains(providerUrl))) {
      return null;
    }
    // Keys that may be out of date mean that no forced refetch was allowed yet.
    // What an earlier one said about the same id_token still counts then.
    if (idToken != _lostKey?.idToken ||
        !oidcIsMarked(oidcKeysNotCurrent, error)) {
      _lostKey = (idToken: idToken, error: error, stackTrace: stackTrace);
    }
    return OidcUser.fromIdToken(
      token: token,
      idTokenOverride: idToken,
      attributes: attributes,
      userInfo: userInfo,
    );
  }

  /// The refresh tokens that replaced one a user in memory or the store still
  /// holds, by the token they replaced. Dropped when the session ends, and on
  /// [dispose]. See [_saveRotatedRefreshToken].
  final Map<String, String> _rotatedRefreshTokens = {};

  /// How many replaced refresh tokens are remembered. Only for tests.
  @visibleForTesting
  int get debugRememberedRefreshTokenCount => _rotatedRefreshTokens.length;

  /// The refresh tokens of the session that holds [held], the newest last:
  /// those it replaced, itself, and those that replaced it. A user in memory
  /// always holds the newest one, the store may be behind.
  List<String> _refreshTokenLine(String held, [Map<String, String>? replaced]) {
    final known = replaced ?? _rotatedRefreshTokens;
    final line = [held];
    for (var next = known[held]; next != null; next = known[next]) {
      line.add(next);
    }
    String? replacedBy(String token) =>
        known.keys.where((old) => known[old] == token).firstOrNull;
    for (var old = replacedBy(held); old != null; old = replacedBy(old)) {
      line.insert(0, old);
    }
    return line;
  }

  /// The refresh tokens that the session of [token] has had.
  Set<String> _refreshTokensOf(OidcToken? token) =>
      switch (token?.refreshToken) {
        final held? => {..._refreshTokenLine(held)},
        null => const {},
      };

  /// The refresh token of [answer], when it is one that replaces [sent].
  static String? _newRefreshToken(
    OidcTokenResponse? answer, {
    required String sent,
  }) => switch (answer?.refreshToken) {
    final token? when token.isNotEmpty && token != sent => token,
    _ => null,
  };

  /// The access token of [answer], when it is another one than [held] has.
  static String? _newAccessToken(OidcTokenResponse? answer, OidcToken? held) =>
      answer?.accessToken == held?.accessToken ? null : answer?.accessToken;

  /// The refresh token to use where [refreshToken] is held.
  String _latestRefreshToken(String refreshToken) =>
      _refreshTokenLine(refreshToken).last;

  /// Saves the refresh token [rotated] in the stored session, and nothing else
  /// from the answer it came with. It replaces the last one of [line], which was
  /// sent. The store may still hold an earlier one, when saving a later one
  /// failed. [user] is whose session it is.
  ///
  /// [held], [user] and the current user get [rotated] too, whether or not it
  /// can be saved.
  Future<void> _saveRotatedRefreshToken({
    required String rotated,
    required List<String> line,
    required OidcUser? user,
    OidcToken? held,
  }) async {
    _replaceRefreshToken(line.last, rotated, held: held, user: user);
    try {
      await _changeStored(() async {
        // On the web the whole session, as in [_putSession]: if this tab hangs
        // before the write, another one may save somebody else's.
        final session = await _readBeforeWrite({
          OidcConstants_Store.currentToken,
          if (isWeb) ...{
            OidcConstants_Store.currentUserInfo,
            OidcConstants_Store.currentUserAttributes,
          },
        });
        final stored = session[OidcConstants_Store.currentToken];
        // Somebody else's session, a newer one, or none, is left alone.
        _noteStored(stored, line: {...line, rotated}, user: user);
        if (stored == null ||
            _sessionEnded ||
            !line.contains(_readToken(stored)?.refreshToken) ||
            !_isSessionOf(user, stored)) {
          return;
        }
        final token = jsonEncode({
          ...jsonDecode(stored) as Map<String, dynamic>,
          OidcConstants_AuthParameters.refreshToken: rotated,
        });
        await store.setMany(
          OidcStoreNamespace.secureTokens,
          values: {...session, OidcConstants_Store.currentToken: token},
          managerId: id,
        );
        if (_savedMeanwhile case final saved?) {
          // [_saveAgain] may come after [dispose], which forgets what replaced
          // a refresh token.
          _savedMeanwhile = (
            values: {...saved.values, OidcConstants_Store.currentToken: token},
            cleared: saved.cleared,
            signedIn: saved.signedIn,
          );
        }
        await _undoWriteAfterSignOut(session.keys.toSet());
      });
    } on Object catch (e) {
      // The caller gets the refresh's own error, not the store's.
      logger.warning('Saving the new refresh token failed (${e.runtimeType}).');
      _sessionIsStored = false;
    }
  }

  /// Remembers that [newer] replaced the refresh token [old], and gives it to
  /// [held], [user] and the current user.
  void _replaceRefreshToken(
    String old,
    String newer, {
    required OidcToken? held,
    required OidcUser? user,
  }) {
    if (!_isDisposed) {
      // The old one is spent, also when the new one can't be saved.
      _rotatedRefreshTokens
        ..remove(newer)
        ..[old] = newer;
    }
    // Changed in place, because a new user would look like a refresh or a
    // sign-in to the listeners of [userChanges].
    for (final token in {held, user?.token, currentUser?.token}) {
      if (token?.refreshToken case final own?) {
        token!.refreshToken = _latestRefreshToken(own);
      }
    }
  }

  /// Whether [rawToken], a stored token as JSON, belongs to [user], also when
  /// there is nothing to compare.
  bool _isSessionOf(OidcUser? user, String rawToken) =>
      _isSamePerson(user, rawToken) ?? true;

  /// Whether [rawToken], a stored token as JSON, belongs to [user], or null when
  /// there is nothing to compare.
  ///
  /// It compares the ID tokens that came from the provider, because the one of
  /// [OidcUserManagerSettings.getIdToken] isn't stored. There is nothing to
  /// compare when one is missing, or without a user, in a refresh with a token
  /// of the app.
  bool? _isSamePerson(OidcUser? user, String rawToken) {
    final held = user?.token.idToken;
    if (held == null || _readToken(rawToken)?.idToken == null) {
      return null;
    }
    final stored = oidcUnverifiedIdentity(rawToken);
    final own = oidcUnverifiedIdentity(
      jsonEncode({OidcConstants_AuthParameters.idToken: held}),
    );
    if (stored.subject != own.subject) {
      return false;
    }
    if (own.subject == null) {
      return null;
    }
    // Compared as a Uri: the same issuer may be written in another way, such as
    // with its port.
    return stored.issuer == own.issuer;
  }

  /// The stored session as JSON, or null when there is none.
  Future<String?> _readStoredToken() => _readSecure(
    () => store.get(
      OidcStoreNamespace.secureTokens,
      key: OidcConstants_Store.currentToken,
      managerId: id,
    ),
  );

  /// Compares [raw], the stored token as JSON, with the session of [user] that
  /// has the refresh tokens [line].
  ///
  /// The refresh token doesn't show a newer session when the provider keeps it.
  /// With [held], a stored access token that was issued after it shows one,
  /// unless it is the one that the current code replaces.
  _StoredSession _compareStored(
    String? raw, {
    required Set<String?> line,
    required OidcUser? user,
    OidcToken? held,
  }) {
    if (raw == null) {
      return _emptyStoreIsSignOut ? _StoredSession.none : _StoredSession.own;
    }
    final stored = _readToken(raw);
    if (stored == null) {
      return _StoredSession.own;
    }
    final isSamePerson = _isSamePerson(user, raw);
    if (line.contains(stored.refreshToken) ||
        (stored.refreshToken == null && isSamePerson != false)) {
      return held != null &&
              stored.accessToken != null &&
              stored.accessToken != held.accessToken &&
              stored.accessToken != _watch?.replaces &&
              stored.creationTime.isAfter(held.creationTime)
          ? _StoredSession.renewed
          : _StoredSession.own;
    }
    return switch (isSamePerson) {
      true => _StoredSession.renewed,
      false => _StoredSession.other,
      null => _StoredSession.unknown,
    };
  }

  /// Notes in [_watch] when [raw] is no longer the session that the current code
  /// is about to save.
  void _noteStored(
    String? raw, {
    required Set<String?> line,
    required OidcUser? user,
    OidcToken? held,
  }) {
    if (_watch case final watch? when watch.active) {
      final found = _compareStored(raw, line: line, user: user, held: held);
      if (found != _StoredSession.own) {
        watch
          ..lost = found
          ..stored = _readToken(raw);
      }
    }
  }

  /// Reads the store for [refresh], and notes what it holds. A store that can't
  /// be read doesn't stop the refresh.
  Future<_StoredSession> _lookAtStore(_Refresh refresh) async {
    String? raw;
    var isRead = false;
    Future<void> read() async {
      try {
        raw = await _readStoredToken();
        isRead = true;
      } on Object catch (e, st) {
        _logStoreFailure('Reading the store before a refresh failed.', e, st);
      }
      refresh.sinceRead = clock.stopwatch()..start();
    }

    // Then an empty store says nothing: this tab may be about to write the
    // session again.
    final mayBeDeleted = _savedMeanwhile != null;
    await read();
    // Also waits for a session that is being saved, so that it isn't taken for
    // one of another tab.
    await _requireNotOvertaken(atStart: refresh.atStart);
    if (raw == null && mayBeDeleted) {
      await read();
      await _requireNotOvertaken(atStart: refresh.atStart);
    }
    // Another refresh of this manager may have replaced it meanwhile.
    final line = _refreshTokenLine(refresh.sent);
    if (line.last != refresh.sent) {
      refresh.line = line;
    }
    refresh.stored = _readToken(raw);
    var found = isRead
        ? _compareStored(
            raw,
            line: {...refresh.line, ...line},
            user: refresh.user,
            held: refresh.held,
          )
        : _StoredSession.own;
    if (found == _StoredSession.unknown &&
        _refreshTokensOf(
          refresh.user?.token,
        ).contains(refresh.stored?.refreshToken)) {
      // Without ID tokens to compare. The refresh that this one waited for has
      // saved it.
      found = _StoredSession.renewed;
    }
    return refresh.found = found;
  }

  /// Runs [body] when it is this tab's turn to refresh the session. Nothing in
  /// [body] may refresh the session again, it would wait for itself. The calls
  /// an app makes in a hook return before they get here.
  ///
  /// The turn ends with [body], or with the session: whoever signs in next must
  /// not wait for a request that may never be answered.
  Future<T> _takeTurn<T>(Future<T> Function(_Turn turn) body) async {
    final result = Completer<T>();
    // An error is for whoever waits for it below.
    result.future.ignore();
    try {
      await runExclusively(_turnName, (isExclusive) async {
        final turn = _Turn(isExclusive);
        result.complete(
          runZoned(
            () => body(turn),
            zoneValues: {_watchKey: turn},
          ).whenComplete(() => turn.active = false),
        );
        final sessionEnded = Completer<void>();
        _openTurns.add(sessionEnded);
        await Future.any([
          result.future.then<void>((_) {}, onError: (_) {}),
          sessionEnded.future,
        ]);
        _openTurns.remove(sessionEnded);
      }, takeOverAfter: _takeOverAfter);
    } on Object catch (e, st) {
      if (!result.isCompleted) {
        // Nothing was sent, like a request that fails.
        final error = oidcMarkable(e, st);
        _refreshRequestErrors[error] = true;
        Error.throwWithStackTrace(error, st);
      }
    }
    return result.future;
  }

  /// The turns this manager has now, each to complete when its session ends.
  final Set<Completer<void>> _openTurns = {};

  /// Gives the turns back, because a sign-out or a sign-in ended the session.
  /// Not after [dispose], when the new refresh token is still saved.
  void _endTurns() {
    for (final turn in _openTurns) {
      turn.complete();
    }
    _openTurns.clear();
    _ownRefreshes.keys
        .where((refresh) => refresh.isOfSession)
        .toList()
        .forEach((refresh) => _ownRefreshes.remove(refresh)!.complete());
  }

  /// The same in every tab of the app, and nothing that tells others about it.
  String get _turnName => _lockName('refresh', [
    discoveryDocument.issuer?.toString(),
    clientCredentials.clientId,
    id,
  ]);

  static String _lockName(String purpose, List<String?> of) =>
      'oidc.$purpose.${sha256.convert(utf8.encode(jsonEncode(of)))}';

  /// How long a tab may keep the stored session to itself before another one
  /// goes on, see [_lockStore].
  ///
  /// Reading and writing it takes milliseconds, and the browser gives the lock
  /// back when its tab is closed, left or crashes
  /// ([Web Locks, 2.6](https://w3c.github.io/web-locks/)). So
  /// this only runs out when a tab hangs or is suspended with the lock. Chrome
  /// [freezes no tab](https://developer.chrome.com/blog/freezing-on-energy-saver)
  /// that holds one, but the standard doesn't say so for all browsers. A
  /// person may be waiting to be signed out by then, so it is a few seconds and
  /// not as long as [_takeOverAfter].
  ///
  /// Timers of a hidden tab may be up to a minute late. That makes a hidden tab
  /// wait longer, and never one that somebody looks at.
  static const _storeLockWait = Duration(seconds: 3);

  /// Runs [body], which reads and writes the stored session, while no other tab
  /// does. So nothing that another tab does gets in between a read and the write
  /// that depends on it, and what was done last stays.
  ///
  /// [body] only uses the store: no request, no code of the app, no event, and
  /// no other lock, not even this one again. Whoever needs a turn to refresh as
  /// well takes that first, so two tabs never wait for each other.
  ///
  /// This never fails or hangs because of the lock. After twice [_storeLockWait]
  /// [body] runs without it: a sign-out has to end, and the new refresh token of
  /// a refresh has to be saved.
  Future<void> _lockStore(Future<void> Function() body) async {
    final began = Completer<void>();
    Future<void>? work;
    // Its error is for the caller. Whoever holds the lock only has to know when
    // the work is done, also when it began without the lock.
    Future<void> run() {
      if (work == null) {
        work = body();
        began.complete();
      }
      return work!.then((_) {}, onError: (_) {});
    }

    Future<void> takeTurn() async {
      try {
        await runExclusively(
          _lockName('store', [id]),
          (_) => run(),
          takeOverAfter: _storeLockWait,
        );
      } on Object catch (e, st) {
        _logStoreFailure('Locking the stored session failed.', e, st);
        await run();
      }
    }

    unawaited(takeTurn());
    if (work == null) {
      await began.future.timeout(_storeLockWait * 2, onTimeout: run);
    }
    return work;
  }

  /// Reads [keys] of the stored session for a write or a removal that depends on
  /// them, which [_lockStore] keeps other tabs out of.
  Future<Map<String, String>> _readBeforeWrite(Set<String> keys) async {
    Future<Map<String, String>> read() => _readSecure(
      () => store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: keys,
        managerId: id,
      ),
    );
    final sinceRead = clock.stopwatch()..start();
    final stored = await read();
    if (isWeb && sinceRead.elapsed > _storeLockWait ~/ 2) {
      // This tab was suspended, or the store is slow. Another tab may have gone
      // on without the lock, or is about to.
      return read();
    }
    return stored;
  }

  /// How long a tab may take for a refresh before another one takes over. It
  /// makes up to three requests: for the tokens, the keys and the user info.
  Duration get _takeOverAfter {
    const usual = Duration(seconds: 30);
    final longest =
        (settings.httpTimeout ?? Duration.zero) * 3 +
        const Duration(seconds: 5);
    return longest > usual ? longest : usual;
  }

  /// Whether [error] is the refusal of a refresh token that the store doesn't
  /// hold any more, because another tab of the app saved a newer session.
  /// [held] are the refresh tokens this manager had for the session.
  ///
  /// When this tab wasn't the only one to refresh, the other one may still be
  /// about to save it. So this looks again for up to [_newerSessionWait] then,
  /// unless a sign-out, a sign-in or [dispose] ends the session, or [isOver]
  /// says that the answer doesn't matter any more. A session that still has
  /// [accessToken], the one it had here, isn't complete: the other tab saves its
  /// new refresh token first.
  Future<bool> _storesNewerSession(
    Object? error, {
    required Iterable<String?> held,
    required String? accessToken,
    bool Function()? isOver,
  }) async {
    if (!_isInvalidGrant(error)) {
      return false;
    }
    final waited = clock.stopwatch()..start();
    // Counted as well, because the clock may be set back.
    final most = oidcIsMarked(_refusedAlone, error!)
        ? 0
        : _newerSessionWait.inMilliseconds ~/ _newerSessionPause.inMilliseconds;
    var isIncomplete = false;
    for (var pauses = 0; ; pauses++) {
      if (_overtaken || (isOver?.call() ?? false)) {
        return false;
      }
      isIncomplete = false;
      try {
        final stored = _readToken(await _readStoredToken());
        if (stored == null) {
          // Signed out in another tab.
          return false;
        }
        if (!held.nonNulls
            .expand(_refreshTokenLine)
            .contains(stored.refreshToken)) {
          if (accessToken == null || stored.accessToken != accessToken) {
            return true;
          }
          isIncomplete = true;
        }
      } on Object catch (e, st) {
        _logStoreFailure('Reading the stored session again failed.', e, st);
      }
      if (pauses >= most || waited.elapsed >= _newerSessionWait) {
        // The other tab was closed before it saved the rest.
        return isIncomplete;
      }
      await _pause(_newerSessionPause);
    }
  }

  /// Whether the current user still has the refresh token [sent]. By the token,
  /// because an app may set another user object meanwhile.
  bool _currentUserHolds(String sent) =>
      switch (currentUser?.token.refreshToken) {
        final held? => _latestRefreshToken(held) == sent,
        null => false,
      };

  /// The current user, as the result of a call that was made for [user]. Null
  /// when somebody else is signed in by now: that call must not get their
  /// tokens.
  OidcUser? _currentUserFor(OidcUser? user) {
    final current = currentUser;
    if (user == null || current == null || identical(user, current)) {
      return current;
    }
    // Without ID tokens of the provider, the app's own ones tell.
    final isSame =
        _isSamePerson(user, jsonEncode(current.token.toJson())) ??
        (user.claims.subject != null &&
            user.claims.subject == current.claims.subject);
    return isSame ? current : null;
  }

  /// Makes [refresh], and follows other tabs that changed the session
  /// meanwhile. The result is the user of the answer, or, if that wasn't used,
  /// who is signed in now.
  ///
  /// With [freshFor], a session that another tab has renewed is used without a
  /// request when its access token is valid for longer.
  Future<({bool isAnswer, OidcUser? user})> _refreshSession(
    _Refresh refresh, {
    required Future<OidcUser?> Function(OidcTokenResponse answer) build,
    Map<String, dynamic>? extraBodyFields,
    Duration? freshFor,
  }) async {
    var fresh = freshFor;
    refresh.refusals.addAll(_refusals);
    _refreshesUnderWay.add(refresh);
    try {
      while (true) {
        final result = await _sendRefresh(
          refresh,
          build: build,
          extraBodyFields: extraBodyFields,
          freshFor: fresh,
        );
        switch (result.end) {
          case _RefreshEnd.answered:
            return (isAnswer: true, user: result.user);
          case _RefreshEnd.turnLost:
            break;
          case _RefreshEnd.refused:
            final (:error, :stackTrace) = refresh.refusals[refresh.sent]!;
            if (refresh.atStart || refresh.decided.contains(refresh.sent)) {
              Error.throwWithStackTrace(error, stackTrace);
            }
            // Outside of the turn, because this may load a stored session. A
            // user who stays with a newer refresh token is refreshed then.
            await _settleRefusedUser(refresh.sent, error);
          case _RefreshEnd.changedElsewhere
              when refresh.atStart && _watch != null:
            // Whoever loads the stored session starts over.
            _watch!.lost = refresh.found;
            throw const OidcException(
              'Another tab changed the stored session.',
            );
          case _RefreshEnd.changedElsewhere
              when !await _followOtherTab(refresh):
            fresh = null;
          case _RefreshEnd.changedElsewhere || _RefreshEnd.over:
            // After a sign-out has begun, the user is still the current one until
            // the store is empty.
            final isOver = _isDisposed || (_signedOut && _isSessionEnded);
            return (
              isAnswer: false,
              user: isOver ? null : _currentUserFor(refresh.user),
            );
        }
      }
    } finally {
      _refreshesUnderWay.remove(refresh);
    }
  }

  /// The refreshes that this manager is making, and those that wait for their
  /// turn.
  final Set<_Refresh> _refreshesUnderWay = {};

  /// Notes [refusal], the answer to [refused], for the other refreshes of the
  /// session: none of them sends that refresh token any more.
  void _noteRefusal(_Refresh refused, _Refusal refusal) {
    for (final other in _refreshesUnderWay) {
      if (!identical(other, refused) &&
          other.isOfSession &&
          other.metadata.issuer == refused.metadata.issuer &&
          (refused.isOfSession ||
              _refreshTokenLine(other.sent).contains(refused.sent))) {
        other.refusals[refused.sent] = refusal;
      }
    }
  }

  /// Does here what another tab did to the session of [refresh]: signs the user
  /// out, or signs in with the stored session.
  ///
  /// Returns false when a renewed session can't be used for now. The user stays
  /// then, and the refresh has to be made. After a definite answer against it,
  /// such as the app's own, the user is signed out.
  Future<bool> _followOtherTab(_Refresh refresh) async {
    await _waitForOpenRefreshes(refresh.sent);
    while (_otherSessionChange != null) {
      await _otherSessionChange;
    }
    final before = currentUser;
    if (_overtaken ||
        !_currentUserHolds(_latestRefreshToken(refresh.sent)) ||
        // Another refresh of this manager renewed it.
        (refresh.found == _StoredSession.renewed &&
            before!.token.accessToken == refresh.stored?.accessToken)) {
      return true;
    }
    if (refresh.found == _StoredSession.none) {
      _signOutAsInStore();
      return true;
    }
    final unused = await _takeOverStoredSession();
    final userStays =
        refresh.found == _StoredSession.renewed &&
        identical(currentUser?.token, before!.token) &&
        (unused == null || _mayBeUsedLater(unused));
    if (userStays) {
      return false;
    }
    if (unused != null) {
      _reportKept(unused);
    }
    if (identical(currentUser?.token, before!.token)) {
      // This session is gone. The one of somebody else can't be used now, or
      // there is a definite answer against the renewed one.
      _publishNobody();
    }
    return true;
  }

  /// Publishes nobody, because somebody signed out in another tab. The store is
  /// left alone: a sign-in there may be saving a session already.
  void _signOutAsInStore() {
    _cancelOfflineRetry();
    _clearedCount++;
    _endPauses();
    _endTurns();
    _keptSession = null;
    _sessionIsStored = false;
    _rotatedRefreshTokens.clear();
    if (currentUser case final user?) {
      emitEvent(OidcPreLogoutEvent.now(currentUser: user));
      _publishNobody();
    }
  }

  /// Decides about the current user after the provider refused the session's own
  /// refresh token [sent] with [error], an `invalid_grant`. Every refresh that
  /// was refused, or would be, waits for the same decision.
  ///
  /// The user is signed out, unless another refresh has renewed the session, or
  /// another tab saves another one, whoever's it is. When that one is the same
  /// person's and can't be used now, the user stays, with its refresh token.
  Future<void> _settleRefusedUser(String sent, Object error) {
    Future<void> decide() async {
      try {
        await _decideAboutRefusedUser(sent, error);
      } finally {
        unawaited(_refusedUsers.remove(sent));
        _refusals.remove(sent);
        _forgotten.remove(sent);
        for (final waiting in _refreshesUnderWay) {
          waiting.decided.add(sent);
        }
      }
    }

    return _refusedUsers[sent] ??= decide();
  }

  /// The decisions under way, by the refused refresh token.
  final Map<String, Future<void>> _refusedUsers = {};

  /// The refresh tokens that were just refused, until it is decided what
  /// happens to the user. A refresh asked for in the meantime doesn't send one
  /// again, see [_Refresh.refusals].
  final Map<String, _Refusal> _refusals = {};

  /// Those of [_refusals] whose user is being signed out, because the store had
  /// no newer session. One that is saved from then on can be used at once.
  final Set<String> _forgotten = {};

  /// Marks the refusal of a refresh token that no other tab can have used at the
  /// same time.
  final Expando<bool> _refusedAlone = Expando<bool>();

  Future<void> _decideAboutRefusedUser(String sent, Object error) async {
    await _waitForOpenRefreshes(sent);
    final newer = await _storesNewerSession(
      error,
      held: [sent],
      accessToken: currentUser?.token.accessToken,
      isOver: () => !_currentUserHolds(sent),
    );
    if (!newer) {
      _forgotten.add(sent);
    }
    while (_otherSessionChange != null) {
      await _otherSessionChange;
    }
    if (_overtaken || !_currentUserHolds(sent)) {
      return;
    }
    if (!newer) {
      if (settings.supportOfflineAuth) {
        // Not done yet when the app gave the refused token itself.
        _endOfflineMode();
      }
      return _forgetUserAndLog();
    }
    final unused = await _takeOverStoredSession();
    final user = _currentUserHolds(sent) ? currentUser : null;
    if (unused != null && user != null && _mayKeepUser(user, unused)) {
      return _keepUser(user, unused, refused: sent);
    }
    if (unused != null) {
      _reportKept(unused);
    }
    if (user != null) {
      _publishNobody();
    }
  }

  /// Whether [user] can stay although the newer session [unused] couldn't be
  /// used: it is the same person's, and nothing definite speaks against it.
  bool _mayKeepUser(OidcUser user, _UnusedSession unused) =>
      _mayBeUsedLater(unused) &&
      switch (unused.rawToken) {
        null => true,
        final rawToken => _isSamePerson(user, rawToken) ?? false,
      };

  /// Whether nothing definite speaks against [unused], such as the app's own
  /// [OidcUserManagerSettings.isLoadedTokenAcceptable].
  bool _mayBeUsedLater(_UnusedSession unused) =>
      // Reading it failed. The next refresh reads it before anything is sent.
      unused.rawToken == null || _reasonToKeep(unused.error) != null;

  /// Gives [user], whose own refresh token was [refused], the one of the newer
  /// session [unused], and goes on as after any refresh that failed.
  void _keepUser(
    OidcUser user,
    _UnusedSession unused, {
    required String refused,
  }) {
    if (_readToken(unused.rawToken)?.refreshToken case final stored?) {
      _replaceRefreshToken(
        refused,
        // A refresh while it was loaded may have replaced it.
        _latestRefreshToken(stored),
        held: user.token,
        user: user,
      );
    }
    handleOfflineEligibleFailure(
      error: unused.error,
      fallbackToken: user.token,
      scheduleRetry: true,
      onRetryScheduled: (delay) => _scheduleOfflineRetry(user.token, delay),
    );
  }

  /// Signs in with the session that another tab has saved, and ends offline
  /// mode. The session wasn't there yet when this tab failed to reach the
  /// provider, so the other tab has reached it since. Unless loading it failed
  /// in the same way again.
  ///
  /// A session that is kept without being used is returned and not reported: the
  /// user may stay.
  Future<_UnusedSession?> _takeOverStoredSession() async {
    final before = currentUser?.token;
    _UnusedSession? unused;
    await _loadStoredSession(
      forceRebuild: true,
      userMayStay: true,
      onUnused: (session) => unused = session,
    );
    final token = currentUser?.token;
    if (token != null &&
        !identical(token, before) &&
        !_isOfflineRetryPendingFor(token)) {
      recordSuccessfulServerContact(newToken: token);
    }
    return unused;
  }

  void _reportKept(_UnusedSession session) {
    _keptSession = session.kept;
    emitEvent(session.kept);
  }

  /// Revokes the [tokens] of a sign-in that was ended before anybody got them.
  ///
  /// When a newer sign-in has ended it, only if that one is surely of somebody
  /// else, for the same reason as in [_settleOvertakenRefresh].
  void _settleEndedSignIn(
    OidcToken tokens, {
    required OidcProviderMetadata metadata,
  }) {
    if (_isReplaced &&
        !_overtaken &&
        _isSamePerson(currentUser, jsonEncode(tokens.toJson())) != false) {
      return;
    }
    // Not awaited, as in [_settleOvertakenRefresh].
    unawaited(
      _revokeUnused(
        refreshToken: tokens.refreshToken,
        accessToken: tokens.accessToken,
        metadata: metadata,
      ),
    );
  }

  /// Takes care of the new tokens of a refresh that was overtaken, each null
  /// when there is no new one. After a sign-out or a sign-in [rotated], the
  /// refresh token, is nobody's, so it is revoked. [dispose] ends no session:
  /// the stored one needs it for the next start.
  ///
  /// Nothing is revoked when the same person has a newer session from another
  /// tab, or may have one: for some providers that would end it as well.
  ///
  /// A sign-out, or somebody else who has signed in, also revokes [accessToken],
  /// as [logout] does with the one the app had: not every provider ends it
  /// together with the refresh token.
  ///
  /// [metadata] is the provider that issued them, if not the manager's own.
  Future<void> _settleOvertakenRefresh({
    required String? rotated,
    required String? accessToken,
    required List<String> line,
    required OidcUser? user,
    OidcProviderMetadata? metadata,
  }) async {
    if (rotated != null && !_sessionEnded) {
      await _saveRotatedRefreshToken(
        rotated: rotated,
        line: line,
        user: user,
      );
    }
    if (_lost case _StoredSession.renewed || _StoredSession.unknown) {
      return;
    }
    // Not awaited: nobody is helped by waiting, and there may be no answer.
    // The user it was for may still hold it, but that session is over: another
    // tab ended it, or the sign-out hasn't got to publishing nobody.
    final isCurrentOver =
        _lost != null || (_signedOut && _attempt?.signedIn == _sessionInUse);
    final isEnded =
        _signedOut ||
        _lost == _StoredSession.other ||
        (_sessionEnded &&
            user != null &&
            currentUser != null &&
            _currentUserFor(user) == null);
    unawaited(
      _revokeUnused(
        refreshToken: _sessionEnded ? rotated : null,
        accessToken: isEnded && settings.revokeTokensOnLogout
            ? accessToken
            : null,
        metadata: metadata,
        keepsCurrent: !isCurrentOver,
      ),
    );
  }

  /// Ends a refresh that must not be sent any more, because its session ended
  /// or the manager was disposed. Runs right before the request, so that it
  /// also covers the time an app's hook takes.
  ///
  /// The session is also about to end when a [logout] has begun. A refresh
  /// [atStart] is sent all the same: nobody has checked the user yet, who stays
  /// signed in when the [logout] fails.
  Future<void> _requireNotOvertaken({bool atStart = false}) async {
    while (_otherSessionChange != null) {
      await _otherSessionChange;
    }
    if (_overtaken || (_signOutBegan && !atStart)) {
      throw const OidcException(
        'The refresh was not sent, because its session is no longer in use.',
      );
    }
  }

  /// Persists the token, user info and attributes of [user] in the secure
  /// tokens namespace of the [store].
  ///
  /// [currentUser] is still the earlier one while this runs, so an override
  /// that needs a token takes it from [user]. It can't refresh:
  /// [getAccessToken], [refreshToken] and [signInSilent] return `null` at once
  /// instead of waiting or sending a request, except that [getAccessToken]
  /// still returns the earlier user's token if that is fresh. Calling [logout]
  /// or [forgetUser] here is a sign-out: [user] doesn't get signed in.
  ///
  /// When this throws during a sign-in, that sign-in has failed. If [user] is
  /// stored by then, the earlier session is put back, or removed as well when
  /// that doesn't work, as far as the store still takes changes.
  ///
  /// An app may also call this with a user that is or was signed in here. Nothing
  /// is saved when somebody else has signed in since, or when a sign-in or
  /// sign-out ends the session before the user is saved. The same goes for
  /// something that a hook left running, such as a timer, and that has kept a
  /// user whose session has ended since.
  @protected
  Future<void> saveUser(OidcUser user) async {
    if (_overtaken) {
      return;
    }
    if (_isLeftOver(user)) {
      logger.info('A user was not saved, because the session has ended.');
      return;
    }
    await _asSaveOfApp(user, () async {
      await _writeSession(_sessionOf(user), user);
      // Not before: a session that was kept is still there if the write fails.
      _keptSession = null;
    });
  }

  /// Whether a user with these tokens was signed in here, or saved by a sign-in.
  /// False when a sign-in or a background pass has only made that user so far.
  final Expando<bool> _wasSignedIn = Expando<bool>();

  /// Publishes that nobody is signed in, and ends offline mode with the user.
  void _publishNobody() {
    userSubject.add(null);
    _endOfflineModeOfNobody();
  }

  /// Ends offline mode if nobody is signed in: no cached tokens are used any
  /// more. That says nothing about whether the provider can be reached.
  void _endOfflineModeOfNobody() {
    if (currentUser == null) {
      exitOfflineMode(networkRestored: false, newToken: null);
    }
  }

  /// Signs in [user], whose session is stored.
  void _publishUser(OidcUser user) {
    _wasSignedIn[user.token] = true;
    _setUser(user);
    _settleOfflineMode(user.token, source: OidcIdTokenSource.storedSession);
  }

  /// Makes [user] the current one. Whatever the app was told about the end of
  /// their session before, that session is in use now: a user comes back when
  /// the store couldn't delete it.
  void _setUser(OidcUser user) {
    _announced = null;
    userSubject.add(user);
  }

  /// Whether the current code is what some work left running when it ended, and
  /// [user] is of a session that has ended too. A user that such code has made
  /// itself is a new one.
  bool _isLeftOver(OidcUser user) {
    final work = Zone.current[this] as _SessionAttempt?;
    final wasSignedIn = _wasSignedIn[user.token];
    if (work == null || _attempt != null || wasSignedIn == null) {
      return false;
    }
    final mayStillBeSaved =
        !wasSignedIn &&
        (work.isSignIn
            // Nobody has seen its user, because the app didn't wait for it.
            ? work.number > _newestSignOut &&
                  work.cleared == _clearedCount &&
                  work.signedIn == _signedInCount
            // The stored session is kept without being used.
            : currentUser == null && _keptSession != null);
    return !mayStillBeSaved && !_isOfCurrentSession(user);
  }

  /// Whether [user] has tokens of the current user's session, which may have
  /// been refreshed since.
  bool _isOfCurrentSession(OidcUser user) {
    final current = currentUser?.token;
    if (current == null || identical(current, user.token)) {
      return current != null;
    }
    if (_isSamePerson(user, jsonEncode(current.toJson())) == false) {
      return false;
    }
    return switch (user.token.refreshToken) {
      final held? => _currentUserHolds(_latestRefreshToken(held)),
      null =>
        current.accessToken == user.token.accessToken &&
            current.idToken == user.token.idToken,
    };
  }

  /// What is stored for the session of [user].
  Map<String, String> _sessionOf(OidcUser user) {
    final token = user.token.toJson();
    if (user.token.refreshToken case final held?) {
      // A user still in memory may hold a token that has been replaced since.
      token[OidcConstants_AuthParameters.refreshToken] = _latestRefreshToken(
        held,
      );
    }
    return {
      OidcConstants_Store.currentToken: jsonEncode(token),
      OidcConstants_Store.currentUserInfo: jsonEncode(user.userInfo),
      OidcConstants_Store.currentUserAttributes: jsonEncode(user.attributes),
    };
  }

  /// Writes [values], the session of [user], and marks the error when that
  /// fails. A refresh, and the loading of the stored session, write nothing over
  /// what another tab has done meanwhile, and nothing that is stored already.
  Future<void> _writeSession(Map<String, String> values, OidcUser user) =>
      _changeStored(() async {
        final isSignIn = _attempt?.isSignIn ?? false;
        var isStored = false;
        if (!isSignIn && (_watch?.active ?? false)) {
          try {
            final stored = await _readBeforeWrite(values.keys.toSet());
            isStored = values.keys.every((key) => stored[key] == values[key]);
            _noteStored(
              stored[OidcConstants_Store.currentToken],
              line: _refreshTokensOf(user.token),
              user: user,
              held: user.token,
            );
          } on Object catch (e, st) {
            _logStoreFailure('Reading the store before a write failed.', e, st);
          }
        } else if (!isSignIn && await _hasBeenReplaced(user)) {
          _attempt?.notSaved = user.token;
          return;
        }
        if (isStored || (!isSignIn && _overtaken)) {
          return;
        }
        var isOtherPerson = false;
        Map<String, String>? earlier;
        if (isSignIn) {
          earlier = await _prepareUndo(values.keys.toSet());
          isOtherPerson = _isOfOtherPerson(user, earlier);
        }
        _noteSaved(values, isSignIn: isSignIn);
        _sessionIsStored = false;
        _savedToken = values[OidcConstants_Store.currentToken];
        // After a failed read, this write may make the store start over. Not
        // writing would lose the new refresh token.
        final registration = _secureStoreUnreadable
            ? _storedClientRegistration
            : null;
        try {
          await _markWriteErrors(
            () => _putSession(
              values,
              isOtherPerson: isOtherPerson,
              stored: earlier,
              registration: {
                if (registration != null)
                  ..._clientRegistrationRecord(
                    _requireClientRegistrationIssuer(),
                    registration.response,
                    fingerprint: registration.fingerprint,
                  ),
              },
            ),
          );
        } on Object {
          await _undoSave();
          rethrow;
        }
        _sessionIsStored = true;
        _secureStoreUnreadable = false;
        if (isSignIn && !_sessionEnded) {
          _signedInCount++;
          _endPauses();
          _endTurns();
          _rotatedRefreshTokens.clear();
          _retryAfter = null;
        }
        await _undoWriteAfterSignOut(values.keys.toSet());
      });

  /// Remembers [values], a session that is about to be written, while an earlier
  /// one is still being deleted: that of a sign-in, what becomes of it later, or
  /// what a background pass brings after its session has ended.
  void _noteSaved(Map<String, String> values, {required bool isSignIn}) {
    // A user whom the app itself saves during a sign-out doesn't stay.
    final isNew = isSignIn
        ? !_sessionEnded
        : _attempt != null && _isSessionEnded;
    if (!isNew && (isSignIn || _savedMeanwhile?.signedIn != _sessionInUse)) {
      return;
    }
    final session = isSignIn ? _signedInCount + 1 : _sessionInUse;
    // From now on the store has one to work with again.
    _endingRemovals.removeWhere((it) => it.session == session);
    _savedMeanwhile = _removalsRunning == 0
        ? null
        : (values: values, cleared: _clearedCount, signedIn: session);
  }

  /// Whether [user], whom the app itself saves, is or was signed in here, and the
  /// store has the session of somebody else who has signed in since, here or in
  /// another tab.
  Future<bool> _hasBeenReplaced(OidcUser user) async {
    if (!(_wasSignedIn[user.token] ?? false) && !_isOfCurrentSession(user) ||
        !await _isAnotherPersonStored(user)) {
      return false;
    }
    logger.info('A user was not saved: somebody else has signed in since.');
    return true;
  }

  /// Whether the store holds the session of somebody else than [user]. False
  /// when nothing tells whose it is.
  Future<bool> _isAnotherPersonStored(OidcUser user) async {
    try {
      const key = OidcConstants_Store.currentToken;
      final stored = (await _readBeforeWrite({key}))[key];
      return stored != null && _isSamePerson(user, stored) == false;
    } on Object catch (e, st) {
      _logStoreFailure('Reading the store before a write failed.', e, st);
      return false;
    }
  }

  /// Writes [values], a whole session, over the stored one.
  ///
  /// The app can end after any key. So that two people's values are never side
  /// by side, those of [isOtherPerson] are blanked before the new token is
  /// written, and the new ones follow it. Blanked and not removed, because a
  /// store that can't delete has to take a new session too.
  ///
  /// Another tab goes on without the lock after [_storeLockWait], so a step that
  /// would change nothing is left out. [stored] is what the store holds, if that
  /// is known. Only on the web is a value that it lacks an empty one, see
  /// [_isOfOtherPerson].
  ///
  /// [registration], what is stored for the client, goes with the first write,
  /// the one that may make the store start over. It is no part of the session,
  /// so [_undoSave] leaves it there.
  Future<void> _putSession(
    Map<String, String> values, {
    required bool isOtherPerson,
    Map<String, String>? stored,
    Map<String, String> registration = const {},
  }) async {
    const token = OidcConstants_Store.currentToken;
    var first = registration;
    Future<void> put(Map<String, String> part) {
      final all = {...first, ...part};
      first = const {};
      return store.setMany(
        OidcStoreNamespace.secureTokens,
        values: all,
        managerId: id,
      );
    }

    const blank = {
      OidcConstants_Store.currentUserInfo: '{}',
      OidcConstants_Store.currentUserAttributes: '{}',
    };
    bool isBlank(Map<String, String> session, {String? missing = '{}'}) =>
        blank.keys.every((key) => (session[key] ?? missing) == '{}');
    final wasBlank =
        stored != null && isBlank(stored, missing: isWeb ? '{}' : null);
    if (!isOtherPerson || (wasBlank && isBlank(values))) {
      return put(values);
    }
    if (!wasBlank) {
      await put(blank);
    }
    // On the web the whole session each time: if this tab hangs before a write,
    // another one may have saved the earlier person's session once more.
    await put({if (isWeb) ...blank, token: values[token]!});
    if (!isBlank(values)) {
      await put(isWeb ? {...blank, ...values} : ({...values}..remove(token)));
    }
  }

  /// Whether [stored], the session in the store, may be of somebody else than
  /// [user]. It is null when it couldn't be read.
  ///
  /// Values that are missing may still be there. A store that keeps them in a
  /// new place moves the old ones over, and when that fails, it tries again at
  /// the next start. It leaves out those that have been written by then. On the
  /// web they stay in one place, so nothing stored means nobody's session.
  bool _isOfOtherPerson(OidcUser user, Map<String, String>? stored) {
    if (stored == null) {
      return true;
    }
    if (stored.isEmpty) {
      return !isWeb;
    }
    final token = stored[OidcConstants_Store.currentToken];
    return token == null || _isSamePerson(user, token) != true;
  }

  /// Reads [keys] of the stored session, which the sign-in under way is about to
  /// replace, and remembers for [_undoSave] how things were. Returns the
  /// session, or null when it can't be read.
  Future<Map<String, String>?> _prepareUndo(Set<String> keys) async {
    const token = OidcConstants_Store.currentToken;
    final cleared = _clearedCount;
    Map<String, String>? read;
    try {
      read = await _readBeforeWrite(keys);
    } on Object catch (e, st) {
      _logStoreFailure('Reading the store before a sign-in failed.', e, st);
    }
    final earlier = read;
    final attempt = _attempt!;
    if (attempt.undoSave != null) {
      // Saved once more by the app. The session before the first time counts.
      return earlier;
    }
    if (earlier?[token] case final json?) {
      final replaced = _readToken(json);
      if (replaced?.refreshToken case final held?) {
        // The stored one is used up when its replacement couldn't be saved.
        replaced!.refreshToken = _latestRefreshToken(held);
      }
      attempt.replaced = (json: json, token: replaced);
    }
    final newest = _newestSignIn;
    final (kept, isStored, savedToken, signedIn, retryAfter, meanwhile) = (
      _keptSession,
      _sessionIsStored,
      _savedToken,
      _signedInCount,
      _retryAfter,
      _savedMeanwhile,
    );
    final rotated = {..._rotatedRefreshTokens};
    final wasEnded = _isEnded(signedIn);
    bool isSignedOut() => wasEnded || cleared != _clearedCount;

    // Returns whether the store holds the earlier session.
    Future<bool> restore() async {
      try {
        final stored = await _readBeforeWrite(keys);
        if (earlier != null && keys.every((it) => stored[it] == earlier[it])) {
          return true;
        }
        if (stored[token] != _savedToken && stored[token] != earlier?[token]) {
          // Another tab has saved a session since, or the earlier one is still
          // there but couldn't be read before.
          return false;
        }
        if (earlier != null && earlier[token] != null && !isSignedOut()) {
          try {
            await _putSession(earlier, isOtherPerson: true);
            if (!isSignedOut()) {
              return true;
            }
            // Its removal may be over already.
          } on Object catch (e, st) {
            _logStoreFailure('The earlier session is lost.', e, st);
          }
        }
        await _removeAgain(keys);
      } on Object catch (e, st) {
        _logStoreFailure('Undoing a sign-in that failed did not work.', e, st);
      }
      return false;
    }

    attempt.undoSave = () async {
      if (_newestSignIn != newest) {
        // The app's own [saveUser] has signed somebody in, who stays.
        return;
      }
      // What works on the earlier session may go on, and that is the one which
      // [_saveAgain] saves, if any.
      _signedInCount = signedIn;
      _savedMeanwhile = meanwhile;
      if (await restore() && !isSignedOut()) {
        _keptSession = kept;
        _sessionIsStored = isStored;
        _savedToken = savedToken;
        _retryAfter = retryAfter;
        _rotatedRefreshTokens.addAll(rotated);
      }
    };
    return earlier;
  }

  /// Puts the session back that the sign-in under way has replaced in the store,
  /// because it fails before its user is published. The next start would sign
  /// them in otherwise.
  ///
  /// The earlier session comes back whole, or else nothing of either stays. Not
  /// when the store fails for this as well. Never throws. Part of the same
  /// [_changeSession] as the write.
  Future<void> _undoSave() async {
    final attempt = _attempt;
    final undo = attempt?.undoSave;
    attempt?.undoSave = null;
    await undo?.call();
  }

  /// Runs [write], a write of the session, and marks its error.
  Future<void> _markWriteErrors(Future<void> Function() write) async {
    try {
      await write();
    } on Object catch (e, st) {
      final error = oidcMarkable(e, st);
      _sessionWriteErrors[error] = true;
      Error.throwWithStackTrace(error, st);
    }
  }

  /// The errors that [saveUser] threw, an app's override of it included.
  final Expando<bool> _saveErrors = Expando<bool>();

  /// Runs [save], a [saveUser] for new tokens, and marks its error.
  Future<void> _markSaveErrors(Future<void> Function() save) async {
    try {
      await save();
    } on Object catch (e, st) {
      final error = oidcMarkable(e, st);
      _saveErrors[error] = true;
      Error.throwWithStackTrace(error, st);
    }
  }

  /// Removes [keys] again after a write, if a sign-out ran while they were being
  /// written: it has to stay in effect. Part of the same [_changeSession] as the
  /// write, so no later sign-in was saved since.
  ///
  /// While a [logout] has not deleted the session, it can still fail, and its
  /// user stays signed in then. So the session that a sign-in replaced is
  /// written back.
  Future<void> _undoWriteAfterSignOut(Set<String> keys) async {
    if (!_signedOut) {
      return;
    }
    if (currentUser case final user? when _attempt?.cleared == _clearedCount) {
      await _putSession(_sessionOf(user), isOtherPerson: true);
      if (_attempt?.cleared == _clearedCount) {
        return;
      }
    }
    try {
      await _removeAgain(keys);
    } on TimeoutException catch (e, st) {
      // The caller learns that its session has ended all the same.
      _logStoreFailure('Removing an ended session takes too long.', e, st);
    }
  }

  /// The key [_requireWritableStore] writes. No session uses it.
  static const _writeCheckKey = 'writeCheck';

  /// Throws, with a marked error, when the store takes no write.
  ///
  /// It writes a key of its own and removes it again, because another tab may
  /// have changed the stored session since it was read.
  Future<void> _requireWritableStore() async {
    await _markWriteErrors(
      () => store.setMany(
        OidcStoreNamespace.secureTokens,
        values: const {_writeCheckKey: '1'},
        managerId: id,
      ),
    );
    try {
      await store
          .removeMany(
            OidcStoreNamespace.secureTokens,
            keys: const {_writeCheckKey},
            managerId: id,
          )
          .timeout(_storedStateCleanupBound);
    } on Object catch (e, st) {
      // Harmless: the next check or sign-out removes it.
      _logStoreFailure('Failed to remove the write check.', e, st);
    }
  }

  /// The subscription to the session status monitor that
  /// [listenToUserSessionIfSupported] started, or null when it started none.
  ///
  /// The field keeps a cancelled subscription after the monitor stops itself
  /// (a changed session, or an error with `stopIfErrorReceived`), so a
  /// non-null value does not mean the monitor is still running.
  @protected
  StreamSubscription<OidcMonitorSessionResult>? sessionSub;

  /// Starts or stops monitoring the session status of [user].
  ///
  /// Any running monitor is cancelled first. A new one starts only when [user]
  /// is not null, session management is enabled in
  /// [OidcUserManagerSettings.sessionManagementSettings], and both the
  /// provider's `check_session_iframe` and the token's session state are
  /// available.
  @protected
  void listenToUserSessionIfSupported(OidcUser? user) {
    unawaited(sessionSub?.cancel());
    sessionSub = null;
    if (user == null) {
      return;
    }
    // A new session supersedes any post-logout probe still waiting on the
    // OP: on web both would share one iframe id and `window.onMessage`.
    unawaited(_cancelEndSessionConfirmation());
    final checkSessionIframe = discoveryDocument.checkSessionIframe;
    final sessionState = user.token.sessionState;
    if (!settings.sessionManagementSettings.enabled) {
      return;
    }
    if (checkSessionIframe == null || sessionState == null) {
      logger.info(
        "can't "
        'monitor user session due to lack of sessionState '
        '(${sessionState == null ? 'absent' : 'present'}) or checkSessionIframe '
        '($checkSessionIframe)',
      );
      return;
    }
    logger.info('started monitoring user session');

    sessionSub ??=
        monitorSessionStatus(
          checkSessionIframe: checkSessionIframe,
          request: OidcMonitorSessionStatusRequest(
            clientId: clientCredentials.clientId,
            sessionState: sessionState,
            interval: settings.sessionManagementSettings.interval,
          ),
        ).listen((event) {
          switch (event) {
            case OidcValidMonitorSessionResult(:final changed):
              if (changed) {
                unawaited(sessionSub?.cancel());
                unawaited(
                  _reAuthorizeUser().then<void>(
                    (_) {},
                    onError: (Object e, StackTrace st) => logger.warning(
                      'Session re-authorization failed.',
                      OidcInternalUtilities.errorForLog(e),
                      st,
                    ),
                  ),
                );
              }
            case OidcErrorMonitorSessionResult():
              if (settings.sessionManagementSettings.stopIfErrorReceived) {
                unawaited(sessionSub?.cancel());
              }
            case OidcUnknownMonitorSessionResult():
          }
        });
  }

  /// Raises the expiring and expired events for the current token, using
  /// [OidcUserManagerSettings.refreshBefore] as the lead time.
  @protected
  late final tokenEvents = OidcTokenEventsManager(
    getExpiringNotificationTime: settings.refreshBefore,
  );

  /// Records a successful contact with the authorization server and optionally
  /// exits offline mode when connectivity is restored.
  @protected
  void recordSuccessfulServerContact({
    OidcToken? newToken,
    bool exitOffline = true,
  }) {
    lastSuccessfulServerContact = clock.now();
    if (exitOffline) {
      // A refresh went through, so a pending offline retry has nothing left to
      // do. A contact that keeps offline mode (`exitOffline: false`, such as a
      // UserInfo call) says nothing about the token endpoint. It leaves the
      // retry and the count of failures, on which the pauses depend.
      // [exitOfflineMode] resets that count.
      _cancelOfflineRetry();
      _retryAfter = null;
    }
    if (exitOffline && isInOfflineMode) {
      exitOfflineMode(
        networkRestored: true,
        newToken: newToken,
      );
    }
  }

  /// Whether offline mode absorbs a refresh that failed with [error]. It does
  /// when the new user couldn't be saved, whatever an app's [saveUser] threw.
  bool _mayContinueOffline(Object error) =>
      settings.supportOfflineAuth &&
      (_failedCallback(error) != null ||
          oidcIsMarked(_saveErrors, error) ||
          OidcOfflineAuthErrorHandler.shouldContinueInOfflineMode(
            error: error,
            supportOfflineAuth: settings.supportOfflineAuth,
          ));

  /// Centralized handler for transitioning into offline mode when recoverable
  /// network issues occur during token operations.
  @protected
  bool handleOfflineEligibleFailure({
    required Object error,
    required OidcToken? fallbackToken,
    bool scheduleRetry = false,
    void Function(Duration retryDelay)? onRetryScheduled,
    bool emitRepeatFailureWarning = false,
  }) {
    if (!_mayContinueOffline(error)) {
      return false;
    }

    consecutiveRefreshFailures++;

    // #120/#154: every caller of this method is a failed refresh path
    // (auto-expiry, manual, or startup-load), so offline mode is being entered
    // *because* a token refresh failed. Report that specific reason instead of
    // the generic network/server reason.
    enterOfflineMode(
      reason: OfflineModeReason.tokenRefreshFailed,
      currentToken: fallbackToken,
      error: error,
    );

    if (emitRepeatFailureWarning) {
      final threshold = settings.offlineRepeatFailureWarningThreshold;
      if (threshold > 0 && consecutiveRefreshFailures >= threshold) {
        emitOfflineAuthWarning(
          warningType: OfflineAuthWarningType.repeatRefreshFailure,
          message:
              'Token refresh has failed $consecutiveRefreshFailures consecutive times',
        );
      }
    }

    if (scheduleRetry && onRetryScheduled != null) {
      final ownDelay = calculateRetryDelay();
      final asked = _retryAfterLeft;
      final retryDelay = asked > ownDelay ? asked : ownDelay;
      logger.info(
        'Automatic token refresh failed (offline mode), will retry in $retryDelay',
      );
      onRetryScheduled(retryDelay);
    }

    return true;
  }

  /// Refreshes the token manually.
  ///
  /// If token can't be refreshed `null` will be returned.
  ///
  /// Token can be refreshed in the following cases:
  /// 1. grant_types_supported MUST include refresh_token
  /// 2. the [currentUser] MUST NOT be null
  /// 3. the `currentUser.token` MUST include refreshToken
  ///
  /// If any of these conditions are not met, null is returned.
  ///
  /// An [OidcException] will be thrown if the server returns an error. When that
  /// is `invalid_grant` for the refresh token of the session, the user is signed
  /// out as well, unless another tab of the app has saved a newer session. After
  /// any other error the user stays signed in.
  ///
  /// With [OidcUserManagerSettings.supportOfflineAuth], a temporary failure such
  /// as a timeout or a 503 is not thrown. The call returns the current user, whose
  /// access token may have expired. As a rule the manager then sends the refresh
  /// again by itself, without the arguments of this call, after
  /// [OidcUserManagerSettings.offlineRefreshRetryDelay].
  /// [OidcTokenRefreshFailedEvent.willRetry] says whether it does. After a call
  /// that throws, nothing is sent again.
  ///
  /// When the provider answers but the new ID token isn't accepted, or can't be
  /// checked because the keys can't be loaded, the refresh has failed: the call
  /// throws or returns `null`, and the user stays as it was. Only
  /// `currentUser.token.refreshToken` changes, to the new refresh token: many
  /// providers accept each one only once. That is not a refresh, so
  /// [userChanges] does not report it. It happens also when the new refresh
  /// token can't be saved to the store. After an [overrideRefreshToken] nothing
  /// is saved then, and the new refresh token isn't available to the app, while
  /// the one it passed may be used up.
  ///
  /// While a refresh of the current token is running, the automatic one or one
  /// that another call started, this joins it instead of sending the refresh
  /// token again, and returns its user or throws its error. A call with an
  /// [overrideRefreshToken], with [extraBodyFields] or with a
  /// [discoveryDocumentOverride] sends a request of its own. With
  /// [extraBodyFields], or a [discoveryDocumentOverride] of the same provider,
  /// that happens once the running refresh has ended, and with the refresh token
  /// the session has by then. An [overrideRefreshToken] is sent as it is given,
  /// and only waits when a refresh with the same token is running. It is sent
  /// even right after the provider has refused it, because the app asked for
  /// exactly that token.
  ///
  /// A call that waits belongs to the user it was made for. It returns `null`
  /// and sends nothing if nobody or somebody else is signed in by the time it
  /// goes on. If the provider refuses the refresh token with `invalid_grant` in
  /// the meantime, it throws the same error and doesn't send that token again.
  ///
  /// Set [OidcUserManagerSettings.httpTimeout] to end requests without an
  /// answer. Without it, a call that has joined a refresh waits as long as the
  /// provider takes. A call that sends its own request goes ahead after 30
  /// seconds. If that request is refused, it may wait for the earlier one for
  /// another 30 seconds.
  ///
  /// While the [OidcInitMode.cacheFirst] check of the stored session is running,
  /// the call waits for it, with an [overrideRefreshToken] too, and then
  /// refreshes what the check left: it returns null when nobody is signed in by
  /// then and no [overrideRefreshToken] is given, or when the user signed out
  /// meanwhile. The wait lasts as long as the check's requests, so set
  /// [OidcUserManagerSettings.httpTimeout] to bound it.
  ///
  /// The tabs of a web app take turns. If another tab has renewed the session,
  /// the call returns that one and sends nothing, unless [extraBodyFields] or a
  /// [discoveryDocumentOverride] are given. If somebody signed out there, or
  /// signed in as somebody else, it returns `null`, and [userChanges] reports
  /// who is signed in now. An [overrideRefreshToken] waits for no other tab.
  ///
  /// Called from a hook or callback that [init], the start-up check,
  /// [restoreSession] or a refresh runs, from [saveUser], or from a timer or
  /// unawaited call started there while that work is running, it returns `null`
  /// without sending a request. An [overrideRefreshToken] is still sent, unless
  /// it is the stored refresh token, or one that this work has sent or got.
  Future<OidcUser?> refreshToken({
    String? overrideRefreshToken,
    OidcProviderMetadata? discoveryDocumentOverride,
    Map<String, dynamic>? extraBodyFields,
  }) async {
    // The work under way has the stored refresh token. Asked before
    // [ensureInit], which throws while `init()` is still loading.
    if (_isInsideRun &&
        (overrideRefreshToken == null ||
            _isRefreshTokenOfRun(overrideRefreshToken) ||
            await _isStoredRefreshToken(overrideRefreshToken))) {
      return null;
    }
    ensureInit();
    final cleared = _clearedCount;
    final caller = currentUser;
    if (await _joinCacheFirstRevalidationIfInFlight() &&
        (cleared != _clearedCount ||
            (currentUser != null && _currentUserFor(caller) == null))) {
      return null;
    }
    if (currentUser == null && overrideRefreshToken != null) {
      await _requireSecureStore();
    }
    if (currentUser?.token case final token?
        when token.refreshToken != null &&
            overrideRefreshToken == null &&
            extraBodyFields == null &&
            discoveryDocumentOverride == null) {
      final outcome = await _shareRefresh(
        token,
        perform: _performManualRefresh,
      );
      final error = outcome.error;
      if (error == null || (_rejectedUsers[error] ?? false)) {
        return outcome.user;
      }
      Error.throwWithStackTrace(error, outcome.stackTrace!);
    }
    return _asRun(
      () => _asBackgroundPass(
        () => _refreshToken(
          overrideRefreshToken: overrideRefreshToken,
          discoveryDocumentOverride: discoveryDocumentOverride,
          extraBodyFields: extraBodyFields,
        ),
      ),
    );
  }

  /// Returns an access token that is guaranteed to stay valid for at least
  /// [minValidity], refreshing it first only when it would not.
  ///
  /// This is the "give me a usable access token right now" entry point, meant to
  /// be called on EVERY outgoing request to a protected resource instead of
  /// reading `currentUser?.token.accessToken` (which is freshness-unaware):
  ///
  /// ```dart
  /// final accessToken = await userManager.getAccessToken();
  /// ```
  ///
  /// ## Concurrency
  ///
  /// Concurrent callers share a SINGLE refresh-token exchange (the same
  /// in-flight latch the automatic on-expiry refresh uses), so N parallel API
  /// calls that all find a stale token do not each exchange the refresh token.
  /// This matters against an OP with refresh-token rotation, where N concurrent
  /// exchanges of the same refresh token look like token reuse and can revoke
  /// the entire grant family. [refreshToken] shares it too, unless it is called
  /// with an `overrideRefreshToken`, with `extraBodyFields` or with a
  /// `discoveryDocumentOverride`. While a refresh with `extraBodyFields` is
  /// running, this waits for it and returns the access token it brought, if that
  /// is valid for [minValidity].
  ///
  /// This call also joins (rather than races) an in-flight
  /// [OidcInitMode.cacheFirst] background revalidation — see
  /// [_cacheFirstRevalidationFuture] — so calling this immediately after
  /// `await manager.init()` returns (cacheFirst is the DEFAULT) never presents
  /// the same refresh token a second time while the background pass is still
  /// exchanging it.
  ///
  /// The tabs of a web app take turns to refresh, see [refreshToken]. This
  /// returns the access token of another tab if that is valid for
  /// [minValidity], also with [forceRefresh].
  ///
  /// ## Return value and errors
  ///
  /// * Returns `null` when there is no signed-in user — this is a state, not an
  ///   error, so it does not throw. Also when the user signed out meanwhile, or
  ///   somebody else signed in, here or in another tab.
  /// * Called from a hook or callback that [init], the start-up check,
  ///   [restoreSession] or a refresh runs, from [saveUser], or from a timer or
  ///   unawaited call started there while that work is running, returns `null`
  ///   without waiting or sending a request, even if a user is signed in. It
  ///   still returns a token that is fresh, unless [forceRefresh] is set.
  ///   During a refresh and in [saveUser] that is the token being replaced.
  ///   So don't show a login page because of a `null` in such code.
  /// * Throws [OidcException] (like every other flow) when `init()` has not
  ///   been called, is still running, or failed without a usable discovery
  ///   document (e.g. an issuer mismatch). A hook or callback that [init]
  ///   runs gets `null` instead while nobody is signed in.
  /// * Returns the current access token unchanged when the token carries no
  ///   `expires_in` (the library cannot know how much time is left; the same
  ///   assumption that disables the expiry timers) and [forceRefresh] is false.
  /// * Throws [OidcInteractionRequiredException] when the token is stale and
  ///   cannot be renewed silently — no refresh token, or a refresh that the
  ///   provider refused. Handle it by starting an interactive login. After
  ///   `invalid_grant` the user is signed out as well, with
  ///   [OidcUserManagerSettings.supportOfflineAuth] on too. After any other
  ///   refusal, such as `invalid_client`, the user stays signed in.
  /// * Throws an [OidcException] whose [OidcException.kind] is
  ///   [OidcTokenRefreshFailureKind.transient] when the refresh failed for a
  ///   recoverable reason (network / timeout / 5xx) **and offline mode did NOT
  ///   absorb it** — i.e. [OidcUserManagerSettings.supportOfflineAuth] is
  ///   `false`, or the specific error isn't offline-eligible. Retrying later
  ///   can succeed; the cached session is retained.
  /// * Returns the cached (now possibly stale) access token, WITHOUT throwing,
  ///   when a recoverable failure occurs and offline mode DOES absorb it
  ///   ([OidcUserManagerSettings.supportOfflineAuth] is `true` for an
  ///   offline-eligible error): this mirrors the legacy [refreshToken]'s
  ///   "keep the cached session" behavior, so a call made while offline gets a
  ///   usable (if stale) token instead of an exception — otherwise every
  ///   `getAccessToken`/[signInSilent] call while offline would throw, which
  ///   would defeat the point of enabling offline auth support.
  /// * While the provider asked to wait with `Retry-After`, sends no request: it
  ///   returns the cached access token as long as that hasn't expired. After
  ///   that it does what it does after any temporary failure: with offline auth
  ///   on it returns the cached token, otherwise it throws the same kind of
  ///   [OidcException], whose message says when a retry makes sense.
  ///   [forceRefresh], [refreshToken] and [signInSilent] ask the provider all
  ///   the same.
  /// * While offline mode is waiting to retry a failed refresh of this token
  ///   (see [OidcUserManagerSettings.offlineRefreshRetryDelay]), returns the
  ///   cached access token WITHOUT a request as long as it hasn't expired.
  ///   Once it has expired, the call tries the server again if the last
  ///   attempt is at least 30 seconds old, and otherwise returns the expired
  ///   cached token. Calling this before every API request therefore sends at
  ///   most one request every 30 seconds during an outage, and gets a fresh
  ///   token within about 30 seconds of the server coming back. Check
  ///   [isInOfflineMode] or the token's expiry when that matters, and use
  ///   [forceRefresh] (which skips the wait) after a 401.
  ///
  /// [minValidity] is the freshness margin: a token expiring sooner than this is
  /// refreshed first. [forceRefresh] refreshes unconditionally, ignoring
  /// [minValidity].
  Future<String?> getAccessToken({
    Duration minValidity = const Duration(seconds: 30),
    bool forceRefresh = false,
  }) async {
    // Before the discovery document is loaded nobody is signed in.
    if (_isInsideRun && currentUser == null) {
      return null;
    }
    ensureInit();
    // Join (rather than race) an in-flight cache-first background
    // revalidation — see [_cacheFirstRevalidationFuture] for why this call
    // would otherwise start a SECOND `/token` exchange presenting the same
    // refresh token the revalidation is already exchanging. After this
    // completes, [currentUser] already reflects whatever the revalidation
    // concluded (refreshed / retained / forgotten), so the freshness check
    // below sees the post-revalidation state.
    // Nor does it get the token of somebody else who signed in meanwhile.
    final caller = currentUser;
    await _joinCacheFirstRevalidationIfInFlight();
    final user = _currentUserFor(caller);
    if (user == null) {
      // No session at all — a state the caller handles (e.g. show a login
      // button), not a failure to throw about.
      return null;
    }
    final token = user.token;
    if (!forceRefresh) {
      // `isAccessTokenAboutToExpire` reports `true` when `expiresIn` is null
      // (unknown expiry). Treat unknown as "usable" instead, mirroring
      // [listenToTokenRefreshIfSupported], which likewise declines to arm the
      // expiry timers for such a token — otherwise EVERY call would refresh.
      final stillFresh =
          token.expiresIn == null ||
          !token.isAccessTokenAboutToExpire(tolerance: minValidity);
      if (stillFresh) {
        return token.accessToken;
      }
    }

    // The work under way has the refresh token. Nothing is thrown here: an
    // error from a hook or callback would end that work.
    if (_isInsideRun) {
      return null;
    }

    if (token.refreshToken == null) {
      throw OidcInteractionRequiredException(
        message: forceRefresh
            ? 'A refresh was forced but the current session has no '
                  'refresh_token; interactive re-authentication is required.'
            : 'The access token is expired (or expires within $minValidity) '
                  'and the current session has no refresh_token; interactive '
                  're-authentication is required.',
      );
    }

    if (!forceRefresh && _retryAfterLeft > Duration.zero) {
      if (!settings.supportOfflineAuth && token.isAccessTokenExpired()) {
        throw _waitingForProvider();
      }
      return token.accessToken;
    }

    // Offline backoff: the last refresh of this token failed in offline mode
    // and its retry is still waiting. Hand back the cached token, which is what
    // a refresh would return during the outage, instead of sending another
    // request that the backoff is meant to hold off. `forceRefresh` asks the
    // server anyway.
    //
    // Once the cached access token has expired, waiting for the retry (up to
    // the full retry delay) would keep returning a token the resource server
    // rejects after the network is back. So an expired token goes to the
    // server again when the last attempt is at least
    // [_expiredTokenRetryInterval] old. A success cancels the pending retry; a
    // failure reschedules the single retry timer.
    if (!forceRefresh &&
        settings.supportOfflineAuth &&
        _isOfflineRetryPendingFor(token)) {
      final lastAttempt = _lastRefreshAttemptAt;
      final sinceLastAttempt = lastAttempt == null
          ? null
          : clock.now().difference(lastAttempt);
      // The wall clock can jump backwards (a manual change, a time sync), which
      // makes the difference negative. Treat that as "long enough ago" so the
      // throttle can't stay shut; the attempt then records the new time, so
      // a jump costs at most one extra request.
      final mayRetryNow =
          token.isAccessTokenExpired() &&
          (sinceLastAttempt == null ||
              sinceLastAttempt.isNegative ||
              sinceLastAttempt >= _expiredTokenRetryInterval);
      if (!mayRetryNow) {
        return token.accessToken;
      }
    }

    final outcome = await _autoRefresh(
      token,
      source: OidcTokenRefreshSource.manual,
      freshFor: minValidity,
    );
    return _userFromRefreshOutcome(outcome)?.token.accessToken;
  }

  /// Maps a shared-latch refresh outcome onto the silent-acquisition contract
  /// shared by [getAccessToken] and [signInSilent]: return the renewed user,
  /// throw [OidcInteractionRequiredException] on a terminal failure, and throw a
  /// `kind`-stamped [OidcException] on a transient one.
  OidcUser? _userFromRefreshOutcome(_OidcRefreshOutcome outcome) {
    final refreshedUser = outcome.user;
    if (refreshedUser != null) {
      return refreshedUser;
    }
    final failureKind = outcome.failureKind;
    if (failureKind == null) {
      // The manager was disposed while the refresh was in flight; the refresh
      // deliberately became a complete no-op, so there is nothing to hand back.
      return null;
    }
    final error = outcome.error;
    if (failureKind == OidcTokenRefreshFailureKind.terminal) {
      throw OidcInteractionRequiredException.from(
        error ?? const OidcException('The refresh token grant was rejected.'),
        message:
            'The refresh token was rejected by the authorization server '
            '(revoked, expired, or already rotated); interactive '
            're-authentication is required.',
        stackTrace: outcome.stackTrace,
      );
    }
    if (error is OidcException && error.kind == failureKind) {
      // Already classified (for example OidcHttpTimeoutException): rethrow it
      // unchanged so callers keep its type and its fields.
      Error.throwWithStackTrace(
        error,
        outcome.stackTrace ?? StackTrace.current,
      );
    }
    if (error is OidcException) {
      // Preserve the original diagnostics but re-stamp the classification the
      // caller needs (the raw throw carried no `kind`).
      throw OidcException.raw(
        message: error.message,
        extra: error.extra,
        errorResponse: error.errorResponse,
        internalException: error.internalException ?? error,
        internalStackTrace: error.internalStackTrace ?? outcome.stackTrace,
        rawRequest: error.rawRequest,
        rawResponse: error.rawResponse,
        kind: failureKind,
      );
    }
    throw OidcException(
      'Refreshing the access token failed for a recoverable reason; '
      'retrying later may succeed.',
      internalException: error,
      internalStackTrace: outcome.stackTrace,
      kind: failureKind,
    );
  }

  /// Makes one refresh, from reading the store to saving the new session, or at
  /// least the new refresh token. Everything that two tabs must not do at the
  /// same time is in here. Nothing in here loads a stored session, because that
  /// may need a refresh of its own.
  ///
  /// With [freshFor], a session that another tab has renewed is left to the
  /// caller when its access token is valid for longer. Otherwise its refresh
  /// token is the one that is sent. A session of somebody else, or none, is
  /// always left to the caller.
  ///
  /// [build] makes the user of the answer and saves the session. What goes wrong
  /// is thrown, after the new refresh token was saved.
  Future<_RefreshResult> _sendRefresh(
    _Refresh refresh, {
    required Future<OidcUser?> Function(OidcTokenResponse answer) build,
    Map<String, dynamic>? extraBodyFields,
    Duration? freshFor,
  }) {
    final asked = clock.stopwatch()..start();
    Future<_RefreshResult> send(_Turn? turn) => _afterOthers(
      refresh,
      asked: asked,
      () => _sendInTurn(
        refresh,
        turn: turn,
        build: build,
        extraBodyFields: extraBodyFields,
        freshFor: freshFor,
      ),
    );
    return refresh.isOfSession ? _takeTurn(send) : send(null);
  }

  /// The refreshes that this manager is making, or that wait in [_afterOthers].
  final Map<_Refresh, Completer<void>> _ownRefreshes = {};

  /// Runs [send] for [refresh] once this manager's earlier refreshes of the
  /// session, or with the same refresh token, have ended. Many refresh tokens
  /// work once, and not every platform makes [_takeTurn] wait for them.
  ///
  /// One of them may never be answered. So this goes on without it when
  /// [_takeOverAfter] has passed since it was [asked] for, or at once when the
  /// session ends.
  Future<T> _afterOthers<T>(
    _Refresh refresh,
    Future<T> Function() send, {
    required Stopwatch asked,
  }) async {
    final others = [
      for (final MapEntry(key: other, value: ended) in _ownRefreshes.entries)
        if (other.metadata.issuer == refresh.metadata.issuer &&
            (other.sent == refresh.sent ||
                (other.isOfSession && refresh.isOfSession)))
          ended.future,
    ];
    _ownRefreshes[refresh] = Completer();
    try {
      final left = _takeOverAfter - asked.elapsed;
      if (others.isNotEmpty && left > Duration.zero) {
        await _pause(left, orUntil: Future.wait(others));
      }
      return await send();
    } finally {
      _ownRefreshes.remove(refresh)?.complete();
    }
  }

  /// The work of [_sendRefresh]. Without a [turn], for a refresh token that
  /// isn't the session's, the store isn't looked at.
  Future<_RefreshResult> _sendInTurn(
    _Refresh refresh, {
    required _Turn? turn,
    required Future<OidcUser?> Function(OidcTokenResponse answer) build,
    required Map<String, dynamic>? extraBodyFields,
    required Duration? freshFor,
  }) async {
    const elsewhere = (end: _RefreshEnd.changedElsewhere, user: null);
    const over = (end: _RefreshEnd.over, user: null);
    if (!refresh.atStart && !_overtaken) {
      // The refresh this one waited for may have renewed the user, or somebody
      // else is signed in since.
      final current = _currentUserFor(refresh.user);
      if (current == null && currentUser != null) {
        return over;
      }
      refresh.user = current ?? refresh.user;
    }
    final user = refresh.user;
    final held = refresh.held;
    final metadata = refresh.metadata;
    var wasSent = false;
    // A refresh token the provider issued in place of the one sent.
    String? rotated;
    String? newAccessToken;
    void take(OidcTokenResponse? answer) {
      rotated = _newRefreshToken(answer, sent: refresh.sent);
      newAccessToken = _newAccessToken(answer, held);
    }

    Future<void> saveRotated() async {
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (rotated case final rotated? when !_overtaken) {
        await _saveRotatedRefreshToken(
          rotated: rotated,
          line: refresh.line,
          user: user,
          held: held,
        );
        while (_otherSessionChange != null) {
          await _otherSessionChange;
        }
      }
    }

    // After [dispose] too: no user is saved or changed then, only the new
    // refresh token is.
    Future<_RefreshResult> settleOvertaken() async {
      _refusals.remove(refresh.sent);
      await _settleOvertakenRefresh(
        rotated: rotated,
        accessToken: newAccessToken,
        line: refresh.line,
        user: user,
        metadata: metadata,
      );
      if (_lost case final lost?) {
        refresh
          ..found = lost
          ..stored = _watch?.stored;
        return elsewhere;
      }
      return over;
    }

    var open = _openRefresh(refresh.sent);
    // Whether another tab changed the session while the request was prepared.
    var isOutdated = false;
    try {
      if (refresh.atStart && !_overtaken) {
        // The stored session is all there is at start-up, and many refresh
        // tokens work once. So the store has to take a write before the token
        // is spent.
        await _requireWritableStore();
      }
      final credentials = clientCredentials;
      OidcTokenResponse? answer;
      late OidcTokenResponse tokenResponse;
      do {
        isOutdated = false;
        if (turn?.isLost ?? false) {
          return (end: _RefreshEnd.turnLost, user: null);
        }
        if (turn != null) {
          final found = await _lookAtStore(refresh);
          if (!refresh.atStart &&
              found != _StoredSession.own &&
              _refusals.containsKey(refresh.sent) &&
              !_forgotten.contains(refresh.sent) &&
              refresh.refusals.containsKey(refresh.sent)) {
            // The decision about the user will find that session too, and the
            // refused calls end with it. Used here, they would fail instead.
            return (end: _RefreshEnd.refused, user: null);
          }
          if (found == _StoredSession.other ||
              found == _StoredSession.unknown) {
            return elsewhere;
          }
          if (!refresh.atStart &&
              refresh.user != null &&
              _currentUserFor(refresh.user) == null) {
            // The user is gone. After a refusal the call fails as that did.
            if (refresh.refusals.values.lastOrNull case final refusal?
                when currentUser == null) {
              Error.throwWithStackTrace(refusal.error, refusal.stackTrace);
            }
            return over;
          }
          if (found == _StoredSession.renewed) {
            final stored = refresh.stored!;
            if (refresh.atStart ||
                (freshFor != null &&
                    stored.accessToken != held?.accessToken &&
                    _staysValid(stored, freshFor))) {
              return elsewhere;
            }
            if (stored.refreshToken case final newer?
                when !refresh.line.contains(newer)) {
              _replaceRefreshToken(
                refresh.sent,
                newer,
                held: held,
                user: user,
              );
              refresh.line = _refreshTokenLine(newer);
            }
          } else if (found != _StoredSession.own) {
            return elsewhere;
          }
          turn.replaces = refresh.stored?.accessToken ?? held?.accessToken;
          if (open.sent != refresh.sent) {
            _closeRefresh(open);
            open = _openRefresh(refresh.sent);
          }
          if (refresh.refusals[refresh.sent] case final refusal?) {
            if (!refresh.atStart &&
                !refresh.decided.contains(refresh.sent) &&
                !_refusals.containsKey(refresh.sent)) {
              // The app gave that token itself, and this is the first refresh of
              // the session to find it refused. The refusal of another one says
              // itself whether it was alone: this turn may have come after one
              // that was taken over from a tab still at work.
              if (turn.isExclusive()) {
                _refusedAlone[refusal.error] = true;
              }
              _refusals[refresh.sent] = refusal;
            }
            return (end: _RefreshEnd.refused, user: null);
          }
        }
        _noteRefreshToken(refresh.sent);
        await _requireNotOvertaken(atStart: refresh.atStart);
        try {
          tokenResponse = await (settings.hooks?.token).execute(
            request: OidcTokenHookRequest(
              metadata: metadata,
              tokenEndpoint: resolveEndpoint(
                metadata,
                OidcConstants_ProviderMetadata.tokenEndpoint,
              )!,
              // clientSecret is intentionally NOT passed here: `credentials`
              // below is the single source of client authentication (RFC 6749
              // §2.3). Also setting it on the request would duplicate it into
              // the body even when `credentials` already authenticates via the
              // Basic header (see OidcEndpoints.token).
              request: OidcTokenRequest.refreshToken(
                refreshToken: refresh.sent,
                clientId: credentials.clientId,
                extra: {...?settings.extraTokenParameters, ...?extraBodyFields},
                scope: effectiveScope,
                resource: settings.resource,
              ),
              credentials: credentials,
              headers: settings.extraTokenHeaders,
              client: requestClient,
              options: settings.options,
            ),
            defaultExecution: (hookRequest) async {
              if (turn != null &&
                  !isOutdated &&
                  refresh.sinceRead!.elapsed > _storeStaysKnown) {
                // The app's hook took its time, or this tab was suspended. Then
                // another tab may have taken over, and this one hears of it now.
                await Future<void>.delayed(Duration.zero);
                final sent = refresh.sent;
                isOutdated =
                    turn.isLost ||
                    await _lookAtStore(refresh) != _StoredSession.own ||
                    refresh.sent != sent;
              }
              if (isOutdated) {
                // Said by the flag as well, because the hook may catch this.
                throw const OidcException(
                  'The refresh was not sent, because another tab changed the '
                  'session.',
                );
              }
              await _requireNotOvertaken(atStart: refresh.atStart);
              wasSent = true;
              answer = await OidcEndpoints.token(
                tokenEndpoint: hookRequest.tokenEndpoint,
                credentials: hookRequest.credentials,
                client: hookRequest.client,
                headers: hookRequest.headers,
                dpopManager: dpopManager,
                request: hookRequest.request,
              );
              _noteRefreshToken(answer?.refreshToken);
              return answer!;
            },
          );
        } on Object catch (e, st) {
          if (isOutdated) {
            continue;
          }
          if (answer != null) {
            // The provider had answered, so this is the hook's own error.
            take(answer);
            _throwCallbackError(_tokenHookName, e, st);
          }
          final error = oidcMarkable(e, st);
          _refreshRequestErrors[error] = true;
          if (_isInvalidGrant(error)) {
            final refusal = (error: error, stackTrace: st);
            _noteRefusal(refresh, refusal);
            if (turn != null && turn.isExclusive()) {
              _refusedAlone[error] = true;
            }
            if (turn != null && !refresh.atStart) {
              _refusals[refresh.sent] = refusal;
            }
          }
          Error.throwWithStackTrace(error, st);
        }
      } while (isOutdated);
      take(tokenResponse);
      if (turn != null) {
        // Before anything else is requested: the one that was sent may be used
        // up, and this tab may be closed at any moment.
        await saveRotated();
      }
      OidcUser? refreshed;
      if (!_overtaken) {
        refreshed = await build(tokenResponse);
        if (refreshed == null) {
          await saveRotated();
        }
      }
      if (_overtaken) {
        return await settleOvertaken();
      }
      return (end: _RefreshEnd.answered, user: refreshed);
    } on Object {
      await saveRotated();
      if (_overtaken) {
        final result = await settleOvertaken();
        return result;
      }
      if (!wasSent && !refresh.atStart && _signOutBegan) {
        // The user is being signed out, or still signed in after a logout that
        // failed. The refresh token is not used up either way.
        return over;
      }
      rethrow;
    } finally {
      _closeRefresh(open);
    }
  }

  /// How long after reading the store a refresh may be sent without reading it
  /// again.
  static const _storeStaysKnown = Duration(seconds: 1);

  /// Whether the access token of [token] is valid for at least [duration], and
  /// for so long that the timers don't refresh it at once: by default they do
  /// one minute before the end, or after half of a shorter lifetime.
  static bool _staysValid(OidcToken token, Duration duration) {
    final lifetime = token.expiresIn;
    if (lifetime == null) {
      return true;
    }
    final half = lifetime ~/ 2;
    const usual = Duration(minutes: 1);
    final atLeast = half < usual ? half : usual;
    return !token.isAccessTokenAboutToExpire(
      tolerance: duration > atLeast ? duration : atLeast,
    );
  }

  /// The work of [refreshToken] and of the refreshes at start-up.
  ///
  /// [isWanted] is asked about the user of an answer that passes every check,
  /// before that user is saved and signed in. If it returns false, this returns
  /// null.
  ///
  /// [isStoredUserUsable] says whether start-up signs in with the stored session
  /// when offline mode absorbs a failure.
  ///
  /// [shared] is given when others may join this refresh.
  Future<OidcUser?> _refreshToken({
    String? overrideRefreshToken,
    OidcProviderMetadata? discoveryDocumentOverride,
    Map<String, dynamic>? extraBodyFields,
    OidcUser? currentUserOverride,
    OidcTokenRefreshSource source = OidcTokenRefreshSource.manual,
    bool Function(OidcUser user, List<Exception> errors)? isWanted,
    bool isStoredUserUsable = true,
    _SharedRefresh? shared,
  }) async {
    ensureInit();
    final discoveryDocument =
        discoveryDocumentOverride ?? this.discoveryDocument;
    final existingUser = currentUserOverride ?? currentUser;
    // Availability of the refresh_token grant is determined by HAVING a
    // refresh_token, NOT by the OP advertising `refresh_token` in
    // `grant_types_supported`: that field is OPTIONAL discovery metadata
    // (RFC 8414 §2) which compliant IdPs (e.g. Facebook) omit, and RFC 6749 §6
    // ties refresh to possession of the token. Gating on the metadata silently
    // disabled refresh for those IdPs; if the OP genuinely rejects the grant,
    // the token-endpoint call below fails loudly instead.
    final held = existingUser?.token.refreshToken;
    if (overrideRefreshToken == null && held == null) {
      // Can't refresh the access token anyway.
      return null;
    }
    final atStart = source == OidcTokenRefreshSource.startupLoad;
    final isOwnProvider = _isOwnProvider(discoveryDocument);
    // A token of the app's own, or another provider, has nothing to do with the
    // session.
    final isOfSession = overrideRefreshToken == null && isOwnProvider;
    if (isOwnProvider) {
      _lastRefreshAttemptAt = clock.now();
    }
    final refresh = _Refresh(
      // Taken now: [dispose] drops what is remembered.
      line: overrideRefreshToken != null
          ? [overrideRefreshToken]
          : _refreshTokenLine(held!),
      user: existingUser,
      metadata: discoveryDocument,
      isOfSession: isOfSession,
      atStart: atStart,
    );
    Future<OidcUser?> build(OidcTokenResponse answer) {
      final token = OidcToken.fromResponse(
        answer,
        overrideExpiresIn: _askCallback(
          'getExpiresIn',
          () => settings.getExpiresIn?.call(answer),
        ),
        sessionState: refresh.user?.token.sessionState,
      );
      Future<OidcUser?> create() async {
        final context = OidcIdTokenValidationContext(
          source: OidcIdTokenSource.refresh,
          accessToken: token.accessToken,
        );
        final user = await createUserFromToken(
          token: token,
          nonce: null,
          userInfo: null,
          attributes: null,
          metadata: discoveryDocument,
          currentUserOverride: refresh.user,
          validateAndSave: isWanted == null,
          context: context,
        );
        if (isWanted == null || user == null) {
          return user;
        }
        final errors = validateUser(
          user: user,
          metadata: discoveryDocument,
          context: context,
        );
        if (_isUsable(errors) && !isWanted(user, errors)) {
          return null;
        }
        return validateAndSaveUser(
          user: user,
          metadata: discoveryDocument,
          context: context,
        );
      }

      // A refreshToken() call answers null for a rejected answer. Start-up
      // goes on with the stored session unless it is told the refresh failed.
      if (atStart) {
        return _failOnRejection(create);
      }
      return shared == null ? create() : _noteRejection(shared, create);
    }

    if (shared == null) {
      _unsharedRefreshes[refresh] = Completer();
    }
    try {
      final result = await _refreshSession(
        refresh,
        build: build,
        extraBodyFields: extraBodyFields,
        // An answer to the app's own fields, or from the endpoint it gave, can't
        // come from the store.
        freshFor: extraBodyFields != null || discoveryDocumentOverride != null
            ? null
            : Duration.zero,
      );
      if (result.isAnswer) {
        // Not as soon as the provider has answered: when its keys can't be
        // loaded the outage goes on, and so does the retry that is waiting.
        recordSuccessfulServerContact(newToken: result.user?.token);
      }
      return result.user;
    } on Object catch (e, st) {
      if (atStart && _lost != null) {
        // Nothing failed: the stored session is loaded once more.
        rethrow;
      }
      if (refresh.isRefusalOfAnother(e)) {
        _endSharing(shared, after: e);
        // Start-up decides about the stored session itself.
        final left = atStart ? null : _leftAfterRefusal(refresh);
        if (left == null) {
          rethrow;
        }
        return left.user;
      }
      _endSharing(shared, after: e);
      // Not the token that it began with: another refresh may have renewed that
      // while this one waited. Nobody is signed in yet at start-up.
      final token = refresh.user?.token;
      // A user whose id_token can't be checked any more isn't signed in offline
      // either.
      final hasLostKey = _hasLostKey(refresh.user);
      // Whoever gets the error decides what comes next. When offline mode
      // absorbs it nobody does, so the manager tries again. Another provider
      // says nothing about the one of the session.
      final willRetry =
          isOwnProvider &&
          !hasLostKey &&
          _mayRetry(e, token, isCurrent: atStart ? isStoredUserUsable : null);
      // #120: signal the failure to background observers of events() before any
      // offline handling or rethrow. [source] identifies which path it was
      // (manual by default, startupLoad when loadCachedTokens drives it). For
      // the manual path this is the intentional double-signal: observers get the
      // event while the awaiting caller still gets the throw below (MSAL
      // pattern).
      emitEvent(
        OidcTokenRefreshFailedEvent.fromError(
          error: e,
          stackTrace: st,
          source: source,
          willRetry: willRetry,
          failedCallback: _failedCallback(e),
        ),
      );

      if (isOwnProvider) {
        _noteRetryAfter(e);
      }

      // Only a retry ends offline mode, so it doesn't begin without one.
      final handledOffline = willRetry
          ? handleOfflineEligibleFailure(
              error: e,
              fallbackToken: token,
              scheduleRetry: true,
              onRetryScheduled: (retryDelay) => atStart
                  ? _retryAfterStart = (token: token!, delay: retryDelay)
                  : _scheduleOfflineRetry(token!, retryDelay),
              emitRepeatFailureWarning: true,
            )
          : !hasLostKey && _mayContinueOffline(e);

      if (handledOffline) {
        _refusals.remove(refresh.sent);
        // Return the same user - callers will continue with cached state. At
        // start-up nobody is published yet. A call made for nobody gets nobody.
        return atStart || refresh.user == null
            ? refresh.user
            : _currentUserFor(refresh.user);
      }

      // Start-up decides about the stored session itself.
      if (!atStart && isOfSession) {
        if (settings.supportOfflineAuth) {
          // A user with a lost key gets here after a network error too.
          _endOfflineMode(networkRestored: !_mayContinueOffline(e));
        }
        if (_isInvalidGrant(e)) {
          await _settleRefusedUser(refresh.sent, e);
          if (_leftAfterRefusal(refresh) case final left?) {
            return left.user;
          }
        }
      }

      // Non-network error or offline auth not supported - rethrow
      rethrow;
    } finally {
      _unsharedRefreshes.remove(refresh)?.complete();
    }
  }

  /// Loads the token of [user] into [tokenEventsManager], or unloads it when
  /// [user] is null.
  ///
  /// Does nothing for a user whose token has no expiry information.
  @protected
  Future<void> listenToTokenRefreshIfSupported(
    OidcTokenEventsManager tokenEventsManager,
    OidcUser? user,
  ) async {
    if (user == null) {
      tokenEventsManager.unload();
    } else {
      if (user.token.expiresIn == null) {
        // Can't know how much time is left, so arm nothing. The previous
        // token's timers must not outlive it though: left running, they would
        // refresh, emit expiry events or forget the user for a token that was
        // already replaced.
        tokenEventsManager.unload();
        return;
      }
      tokenEventsManager.load(user.token);
    }
  }

  /// Handles the expiring event of [event]: emits an [OidcTokenExpiringEvent],
  /// then refreshes the token when it has a refresh token.
  @protected
  Future<void> handleTokenExpiring(OidcToken event) async {
    emitEvent(
      OidcTokenExpiringEvent.now(currentToken: event),
    );
    // Automatic refresh-on-expiry is gated on POSSESSION of a refresh_token, not
    // on the OP advertising `refresh_token` in grant_types_supported (OPTIONAL
    // metadata, RFC 8414 §2; refresh is tied to the token per RFC 6749 §6).
    // Gating on the metadata silently disabled auto-refresh for OPs that omit it
    // (e.g. Facebook) — this mirrors the same ungating already applied to the
    // manual _refreshToken path. A genuinely unsupported grant fails loudly at
    // the token endpoint below.
    final refreshToken = event.refreshToken;
    if (refreshToken == null) {
      return;
    }
    if (_leaveToRunningWork(event)) {
      return;
    }
    await _refreshUnlessWaiting(event);
  }

  /// Refreshes [token], which has a refresh token, for an expiry event or a
  /// retry that is due.
  Future<void> _refreshUnlessWaiting(OidcToken token) async {
    // Offline backoff: a retry for this token is already scheduled and makes
    // the next attempt. Refreshing here too (the timers can be re-armed for the
    // same token while the retry waits) would bypass the backoff.
    if (_isOfflineRetryPendingFor(token) || _waitsForProvider(token)) {
      return;
    }
    // #154: [handleTokenExpiring] and [handleTokenExpired] share the refresh
    // through the in-flight latch so a resume that fires both timers exchanges
    // the refresh token exactly once. All success bookkeeping, failure
    // signalling, and offline handling happen inside [_performAutoRefresh].
    await _autoRefresh(token);
    if (isInOfflineMode &&
        identical(currentUser?.token, token) &&
        !_isOfflineRetryPendingFor(token)) {
      // Nothing was sent, because a sign-out has begun. It may still fail.
      _scheduleOfflineRetry(token, calculateRetryDelay());
    }
  }

  /// Makes the retry of [token] that is due. Like the refresh of an expiry
  /// event, it leaves that to work under way and joins a running refresh.
  void _makeDueRetry(OidcToken token) {
    if (identical(currentUser?.token, token) && !_leaveToRunningWork(token)) {
      unawaited(_refreshUnlessWaiting(token));
    }
  }

  /// Whether an expiry event of [token] is not acted on now, because of work
  /// that is still running:
  ///
  /// * The cache-first check. #201: during a cache-first cold start the
  ///   background revalidation owns the first refresh of the just-restored
  ///   expired token (source `startupLoad`), and decides whether its user stays.
  ///   Leaving both to it keeps that refresh a SINGLE `/token` exchange instead
  ///   of racing a second one (see [_cacheFirstRevalidationInFlight]).
  /// * A shared refresh of the session that replaces another token. It has
  ///   brought [token] then.
  /// * With offline auth, a refresh that isn't shared. It can't be joined. If it
  ///   brings no new token, a retry may follow. Without offline auth none does,
  ///   and waiting here too would use up the time before [token] expires: the
  ///   refresh already waits for its turn in [_afterOthers].
  ///
  /// The token that such work has published can expire before the work has ended,
  /// in an app's override for example, or have expired already. Nothing raises
  /// that event again, so it is acted on once the work has ended, if [token] is
  /// the current one then.
  bool _leaveToRunningWork(OidcToken token) {
    if (identical(_leftToRunningWork, token)) {
      return true;
    }
    final Future<Object?>? work;
    if (_cacheFirstRevalidationInFlight) {
      work = _cacheFirstRevalidationFuture;
    } else if (_refreshUnderWay(token) case final refresh?) {
      work = identical(refresh.replaces, token) ? null : refresh.work.future;
    } else if (settings.supportOfflineAuth &&
        _endOfUnsharedRefreshes(token) != null) {
      // [_actAfter] waits for it.
      work = Future.value();
    } else {
      work = null;
    }
    if (work == null) {
      return false;
    }
    _leftToRunningWork = token;
    unawaited(_actAfter(work, token));
    return true;
  }

  /// The token whose expiry events wait for the end of some work. The expiring
  /// and the expired one are acted on together, once.
  OidcToken? _leftToRunningWork;

  /// Acts on the expiry of [token] after the end of [work].
  Future<void> _actAfter(Future<Object?> work, OidcToken token) async {
    await work;
    // Calls that waited for [work] too go first, whatever the order in which it
    // tells them of its end. This joins their refresh then, or waits for one
    // that isn't shared, because many refresh tokens work once. After
    // [_takeOverAfter] it goes on without that: it may never be answered.
    await _pause(Duration.zero);
    if (_endOfUnsharedRefreshes(token) case final ended?
        when !identical(_sharedRefresh?.replaces, token)) {
      await _pause(_takeOverAfter, orUntil: ended);
    }
    if (identical(_leftToRunningWork, token)) {
      _leftToRunningWork = null;
    }
    if (!_isDisposed && identical(currentUser?.token, token)) {
      _refreshOrForget(token);
    }
  }

  /// The shared refresh under way that has sent, or will send, a refresh token
  /// of the session of [token]. It either replaces [token], or has brought it
  /// and hasn't ended yet.
  _SharedRefresh? _refreshUnderWay(OidcToken token) =>
      switch ((_sharedRefresh, token.refreshToken)) {
        (final refresh?, final held?)
            when _isOfThisSession(refresh.work) &&
                _refreshTokenLine(held).contains(refresh.sends) =>
          refresh,
        _ => null,
      };

  /// Joins the refresh under way that replaces [token], or starts one with
  /// [perform], which must not throw.
  ///
  /// A refresh that has brought [token] but hasn't ended yet, in an app's
  /// override for example, says nothing about the one that is needed now. So
  /// that one starts when the other has ended, if [token] is still the current
  /// one then.
  ///
  /// [isAutomatic] says that the caller leaves it to the refresh to report a
  /// failure, also when the answer was rejected.
  Future<_OidcRefreshOutcome> _shareRefresh(
    OidcToken token, {
    required Future<_OidcRefreshOutcome> Function(_SharedRefresh refresh)
    perform,
    bool isAutomatic = false,
  }) {
    var underWay = _refreshUnderWay(token);
    if (underWay != null && identical(underWay.replaces, token)) {
      if (isAutomatic || !underWay.isRefused) {
        underWay.isAutomatic |= isAutomatic;
        return underWay.work.future;
      }
      // The user is being signed out. This looks for a session that another tab
      // has saved meanwhile, and doesn't send the refused token again.
      underWay = null;
    }
    final before = underWay;
    final caller = currentUser;
    final refresh = _SharedRefresh(
      replaces: token,
      sends: _latestRefreshToken(token.refreshToken!),
      isAutomatic: isAutomatic,
    );
    final cleared = _clearedCount;
    final signedIn = _sessionInUse;
    // As a run: the app's code in it would otherwise join the refresh that is
    // waiting for that code.
    final outcome = _asRun(
      () => _asBackgroundPass(() async {
        if (before != null) {
          await before.work.future;
          if (_isDisposed || !identical(currentUser?.token, token)) {
            return _signedInAs(_isDisposed ? null : _currentUserFor(caller));
          }
        }
        return perform(refresh);
      }),
    ).whenComplete(() => _endSharing(refresh));
    refresh.work = _SessionWork(outcome, cleared: cleared, signedIn: signedIn);
    _sharedRefresh = refresh;
    return outcome;
  }

  static _OidcRefreshOutcome _signedInAs(OidcUser? user) =>
      (user: user, failureKind: null, error: null, stackTrace: null);

  /// From now on nobody joins [refresh]. Not only at its end, but as soon as it
  /// has failed: whoever comes [after] that would have missed what it does about
  /// the failure. After an `invalid_grant` it goes on to decide about the user,
  /// and [getAccessToken] and the automatic refreshes still wait for that.
  void _endSharing(_SharedRefresh? refresh, {Object? after}) {
    if (after != null && _isInvalidGrant(after)) {
      refresh?.isRefused = true;
      return;
    }
    // A later session may have started one of its own.
    if (identical(_sharedRefresh, refresh)) {
      _sharedRefresh = null;
    }
  }

  /// Whether [document] is of the provider of the session, as it is when null.
  bool _isOwnProvider(OidcProviderMetadata? document) =>
      document == null || document.issuer == discoveryDocument.issuer;

  /// The refresh of a [refreshToken] call, with the outcome for everybody who
  /// joins it.
  Future<_OidcRefreshOutcome> _performManualRefresh(
    _SharedRefresh refresh,
  ) async {
    try {
      final user = await _refreshToken(shared: refresh);
      return refresh.rejection ?? _signedInAs(user);
    } on Object catch (e, st) {
      return _failedWith(e, st);
    }
  }

  /// The outcome of a refresh that failed with [error].
  _OidcRefreshOutcome _failedWith(Object error, StackTrace stackTrace) => (
    user: null,
    // There is a new refresh token, but no user for it yet.
    failureKind: _isInvalidGrant(error) && currentUser != null
        ? OidcTokenRefreshFailureKind.transient
        : OidcTokenRefreshFailedEvent.fromError(
            error: error,
            source: OidcTokenRefreshSource.manual,
            willRetry: false,
            failedCallback: _failedCallback(error),
          ).kind,
    error: error,
    stackTrace: stackTrace,
  );

  /// Runs [create] for a [refreshToken] call. That answers a rejection with null
  /// and has not failed, unless an automatic refresh has joined it.
  Future<OidcUser?> _noteRejection(
    _SharedRefresh refresh,
    Future<OidcUser?> Function() create,
  ) async {
    try {
      return await _failOnRejection(create);
    } on Object catch (e, st) {
      if (refresh.isAutomatic || !(_rejectedUsers[e] ?? false)) {
        rethrow;
      }
      _endSharing(refresh);
      refresh.rejection = _failedWith(e, st);
      return null;
    }
  }

  /// Returns the in-flight refresh for [event], starting one if none is
  /// running. Concurrent callers ([handleTokenExpiring] and
  /// [handleTokenExpired] on resume, plus every [getAccessToken],
  /// [signInSilent] and plain [refreshToken] caller) share the SAME future, so
  /// the refresh token is exchanged only once. The latch clears itself on
  /// completion so a later expiry can refresh again, and nobody joins the
  /// refresh of a session that has ended.
  ///
  /// [source] labels the emitted [OidcTokenRefreshFailedEvent], and [freshFor]
  /// is how long the token should stay valid. Both only apply to the caller that
  /// actually STARTS the exchange — a caller that joins an already-running
  /// refresh inherits that refresh's source, because there is only one exchange
  /// (and therefore only one failure event) to label.
  Future<_OidcRefreshOutcome> _autoRefresh(
    OidcToken event, {
    OidcTokenRefreshSource source = OidcTokenRefreshSource.autoExpiry,
    Duration freshFor = Duration.zero,
  }) => _shareRefresh(
    event,
    isAutomatic: true,
    perform: (refresh) => _performAutoRefresh(
      event,
      shared: refresh,
      source: source,
      freshFor: freshFor,
    ),
  );

  /// Performs one refresh of [event]'s refresh token and classifies the
  /// outcome. A newer session that another tab has saved is used without one,
  /// if its access token is valid for [freshFor].
  ///
  /// On success the replaced user is saved (which re-arms the token timers via
  /// [userChanges]) and returned with a `null` `failureKind`.
  ///
  /// On failure the single `OidcTokenRefreshFailedEvent` (labelled with
  /// [source]) is emitted, then offline handling runs:
  /// * When [handleOfflineEligibleFailure] ABSORBS the failure (a recoverable
  ///   / offline-eligible error with [OidcUserManagerSettings.supportOfflineAuth]
  ///   enabled), this returns the RETAINED [currentUser] with a `null`
  ///   `failureKind` — the same "keep the cached session, don't throw"
  ///   contract [_refreshToken] already gives `refreshToken()`. Without this,
  ///   [getAccessToken] / [signInSilent] would throw a `kind: transient`
  ///   [OidcException] the moment offline mode kicks in, defeating the entire
  ///   point of `supportOfflineAuth` for those two entry points (a `getAccessToken`
  ///   call while offline should hand back the cached token, not throw).
  /// * After `invalid_grant` the user is signed out, or a newer session from
  ///   the store is used and returned, see [_settleRefusedUser].
  /// * Otherwise the failure `OidcTokenRefreshFailureKind` is returned with a
  ///   `null` user so [getAccessToken] / [signInSilent] can decide what to
  ///   throw.
  ///
  /// This method never throws the refresh failure — it is shared with the
  /// automatic (timer-driven) paths, which must not surface an unhandled async
  /// error. Callers that need a throw re-raise from the returned `error`.
  Future<_OidcRefreshOutcome> _performAutoRefresh(
    OidcToken event, {
    required _SharedRefresh shared,
    OidcTokenRefreshSource source = OidcTokenRefreshSource.autoExpiry,
    Duration freshFor = Duration.zero,
  }) async {
    _lastRefreshAttemptAt = clock.now();
    final refresh = _Refresh(
      // Taken now: [dispose] drops what is remembered.
      line: _refreshTokenLine(event.refreshToken!),
      user: currentUser,
      held: event,
      metadata: discoveryDocument,
    );
    Future<OidcUser?> build(OidcTokenResponse answer) => _failOnRejection(
      () => createUserFromToken(
        token: OidcToken.fromResponse(
          answer,
          overrideExpiresIn: _askCallback(
            'getExpiresIn',
            () => settings.getExpiresIn?.call(answer),
          ),
          sessionState: (refresh.user?.token ?? event).sessionState,
        ),
        nonce: null,
        attributes: null,
        userInfo: null,
        metadata: discoveryDocument,
        context: const OidcIdTokenValidationContext(
          source: OidcIdTokenSource.refresh,
        ),
      ),
    );
    try {
      final result = await _refreshSession(
        refresh,
        build: build,
        freshFor: freshFor,
      );
      if (!result.isAnswer) {
        // After [dispose] too, which raises no event and changes no user.
        return _signedInAs(_isDisposed ? null : result.user);
      }
      final newUser = result.user;

      // Successful refresh - update last server contact and exit offline mode
      recordSuccessfulServerContact(newToken: newUser?.token);
      logger.fine('Refreshed a token and got a new user.');
      return _signedInAs(newUser);
    } on Object catch (e, st) {
      _endSharing(shared, after: e);
      if (refresh.isRefusalOfAnother(e)) {
        final left = _leftAfterRefusal(refresh);
        return left == null ? _failedWith(e, st) : _signedInAs(left.user);
      }
      // Another refresh may have renewed it while this one waited.
      final token = refresh.user?.token ?? event;
      // #120: a transient failure that offline handling will absorb schedules a
      // retry; a terminal failure (e.g. invalid_grant) or a disabled offline
      // path does not. Compute this up front so the failure event carries an
      // accurate `willRetry`, and emit it BEFORE entering offline mode or
      // tearing down the timers (#154 ordering).
      final willRetry = _mayRetry(e, token);
      final failedEvent = OidcTokenRefreshFailedEvent.fromError(
        error: e,
        stackTrace: st,
        source: source,
        willRetry: willRetry,
        failedCallback: _failedCallback(e),
      );
      emitEvent(failedEvent);

      _noteRetryAfter(e);
      final handledOffline = willRetry
          ? handleOfflineEligibleFailure(
              error: e,
              fallbackToken: token,
              scheduleRetry: true,
              onRetryScheduled: (retryDelay) =>
                  _scheduleOfflineRetry(token, retryDelay),
              emitRepeatFailureWarning: true,
            )
          : _mayContinueOffline(e);

      if (!handledOffline) {
        // The provider answered, or offline auth is off. Only `invalid_grant`
        // ends the session. After anything else the user stays, and nothing
        // is tried again until the app asks.
        logger.warning(
          'Token refresh failed, unloading token events manager',
          _failedCallback(e) ?? OidcInternalUtilities.errorForLog(e),
        );
        _endOfflineMode();
        if (_isInvalidGrant(e)) {
          await _settleRefusedUser(refresh.sent, e);
          if (_leftAfterRefusal(refresh) case final left?) {
            return _signedInAs(left.user);
          }
        } else if (currentUser?.token.accessToken == token.accessToken) {
          // Not the timers of a session that is newer than this refresh.
          tokenEvents.unload();
        }
        return _failedWith(e, st);
      }
      _refusals.remove(refresh.sent);
      // Offline mode absorbed the failure: report a SUCCESS-shaped outcome
      // (the retained user, `failureKind: null`) rather than the raw failure.
      // It is what makes [getAccessToken] / [signInSilent] hand back the cached
      // access token instead of throwing while offline (see the dartdoc above).
      return _signedInAs(_currentUserFor(refresh.user));
    }
  }

  /// Whether offline mode tries again after a refresh of [token] failed with
  /// [error]. A user with another token by now needs no retry of this one, and a
  /// session without a refresh token can't have one.
  ///
  /// [isCurrent] says whether the user with [token] is signed in, if that isn't
  /// to be seen yet.
  bool _mayRetry(Object error, OidcToken? token, {bool? isCurrent}) =>
      _mayContinueOffline(error) &&
      token?.refreshToken != null &&
      (isCurrent ?? identical(currentUser?.token, token));

  /// Who is signed in once [_settleRefusedUser] has decided about the user of
  /// [refresh], who is null when that is somebody else. Returns null when the
  /// refresh has failed.
  ({OidcUser? user})? _leftAfterRefusal(_Refresh refresh) {
    final left = currentUser;
    return left != null &&
            (isInOfflineMode || !identical(left.token, refresh.user?.token))
        ? (user: _currentUserFor(refresh.user))
        : null;
  }

  /// Ends offline mode after a refresh that isn't tried again. The provider can
  /// be reached if it refused that.
  void _endOfflineMode({bool networkRestored = true}) {
    _cancelOfflineRetry();
    exitOfflineMode(networkRestored: networkRestored, newToken: null);
  }

  /// Brings offline mode in line with the user of [token], who has just been
  /// signed in. It goes on only if a retry is scheduled for [token], because
  /// nothing else would end it.
  ///
  /// [source] says where [token] is from. A new one shows that the provider can
  /// be reached. A stored session says nothing about that, unless it replaces the
  /// one whose refresh failed: another tab has reached the provider then.
  ///
  /// [userInfoFailure] is why the UserInfo request failed. The retry for it is a
  /// refresh, which asks that endpoint again. When [source] is a refresh, that
  /// one has just worked, and only a warning comes. Start-up checks a session
  /// that it has refreshed once more as a stored one, so that one gets a retry.
  void _settleOfflineMode(
    OidcToken token, {
    required OidcIdTokenSource source,
    ({OfflineModeReason reason, Object error})? userInfoFailure,
  }) {
    // An app may also save the current user again.
    final isNew =
        source != OidcIdTokenSource.storedSession &&
        !_isOfflineRetryPendingFor(token);
    if (isNew) {
      exitOfflineMode(networkRestored: true, newToken: token);
    }
    if (userInfoFailure case (:final reason, :final error)?) {
      if (source != OidcIdTokenSource.refresh && token.refreshToken != null) {
        enterOfflineMode(reason: reason, currentToken: token, error: error);
        _retryAfterStart ??= (token: token, delay: calculateRetryDelay());
      }
      emitOfflineAuthWarning(
        warningType: OfflineAuthWarningType.staleUserInfo,
        message:
            'Using cached user information due to a network or server error',
      );
    }
    if (_retryAfterStart case final retry?) {
      _scheduleOfflineRetry(retry.token, retry.delay);
    }
    if (!_isOfflineRetryPendingFor(token)) {
      exitOfflineMode(networkRestored: true, newToken: token);
    }
  }

  /// Calculates retry delay using the configured callback, or the default one
  /// if that throws.
  ///
  /// The result is never shorter than [_minOfflineRefreshRetryDelay].
  @protected
  Duration calculateRetryDelay() {
    // It is 0 when offline mode began with a UserInfo request that failed.
    final failures = max(1, consecutiveRefreshFailures);
    Duration delay;
    try {
      delay = settings.offlineRefreshRetryDelay(failures);
    } on Object catch (e, st) {
      logger.warning(
        'offlineRefreshRetryDelay threw. The default delay is used.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      delay = defaultOfflineRefreshRetryDelay(failures);
    }
    return delay < _minOfflineRefreshRetryDelay
        ? _minOfflineRefreshRetryDelay
        : delay;
  }

  /// Whether the provider asked for more time before the next refresh. The
  /// refresh of [token] is then scheduled for the end of it. With offline auth
  /// off, nothing else has done that.
  bool _waitsForProvider(OidcToken token) {
    final left = _retryAfterLeft;
    if (left <= Duration.zero) {
      return false;
    }
    _scheduleOfflineRetry(token, left);
    return true;
  }

  /// Arms the manager's single offline retry for [token], replacing any retry
  /// already pending. When it fires, and [token] is still the current user's
  /// token, [_makeDueRetry] sends the refresh again, however long [token] is
  /// still valid.
  void _scheduleOfflineRetry(OidcToken token, Duration delay) {
    _cancelOfflineRetry();
    // A refresh that started for an earlier session can fail after a new one
    // was published. Its retry would have nothing to do, so don't arm it.
    if (_isDisposed || !identical(currentUser?.token, token)) {
      return;
    }
    final generation = _offlineRetryGeneration;
    _offlineRetryToken = token;
    final step = delay > _maxTimerDelay ? _maxTimerDelay : delay;
    _offlineRetryTimer = Timer(step, () {
      if (generation != _offlineRetryGeneration || _isDisposed) {
        return;
      }
      if (step < delay) {
        return _scheduleOfflineRetry(token, delay - step);
      }
      _offlineRetryTimer = null;
      _offlineRetryToken = null;
      if (identical(currentUser?.token, token)) {
        // An expired token raises its events with every retry. The refresh for
        // them and this one are the same.
        tokenEvents.load(token);
        _dueRetries.add(token);
      }
    });
  }

  /// Drops a pending offline retry once its token no longer belongs to the
  /// current user (a new sign-in, a refresh, or a sign-out that did not go
  /// through [forgetUser]). Reads [currentUser] rather than the delivered
  /// value, so a late delivery of an older user cannot cancel a retry that
  /// belongs to the current one.
  void _cancelOfflineRetryIfUserChanged(OidcUser? _) {
    final retryToken = _offlineRetryToken;
    if (retryToken != null && !identical(currentUser?.token, retryToken)) {
      _cancelOfflineRetry();
    }
    _endOfflineModeOfNobody();
  }

  /// Runs [action] while no other running copy of the app runs one with the same
  /// [name], such as the app in another browser tab. If one copy keeps its turn
  /// for [takeOverAfter], another one takes over. The manager refreshes the
  /// session in here, so that the copies don't send the same refresh token.
  ///
  /// It also saves and deletes the stored session in here, so that no copy
  /// overwrites what another one has just done. That is another [name], and a
  /// refresh asks for it during its own turn, so the two must not wait for each
  /// other. It goes on without that turn when it gets none within 6 seconds.
  ///
  /// `isExclusive` tells [action] whether it is really alone at that moment. A
  /// refused refresh waits for the session of another copy only if it wasn't.
  ///
  /// This implementation takes this copy for the only one and runs [action] at
  /// once. An override has to run [action] exactly once and return its result.
  @protected
  @experimental
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) => action(() => true);

  /// Drops the pending offline retry, if any.
  void _cancelOfflineRetry() {
    _offlineRetryGeneration++;
    _offlineRetryTimer?.cancel();
    _offlineRetryTimer = null;
    _offlineRetryToken = null;
    _retryAfterStart = null;
  }

  /// Whether an offline retry is waiting to refresh [token]. While it is, the
  /// automatic refresh and [getAccessToken] leave the token endpoint alone
  /// and the retry makes the next attempt.
  bool _isOfflineRetryPendingFor(OidcToken token) =>
      (_offlineRetryTimer?.isActive ?? false) &&
      identical(_offlineRetryToken, token);

  /// Enters offline mode and emits appropriate events
  @protected
  void enterOfflineMode({
    required OfflineModeReason reason,
    OidcToken? currentToken,
    Object? error,
  }) {
    if (offlineModeStartedAt == null) {
      offlineModeStartedAt = clock.now();
      emitEvent(
        OidcOfflineModeEnteredEvent.now(
          reason: reason,
          currentToken: currentToken,
          lastSuccessfulServerContact: lastSuccessfulServerContact,
          error: error,
        ),
      );
      logger.info('Entered offline mode: $reason');
    }
  }

  /// Exits offline mode and emits appropriate events
  @protected
  void exitOfflineMode({
    required bool networkRestored,
    required OidcToken? newToken,
  }) {
    if (offlineModeStartedAt != null) {
      _cancelOfflineRetry();
      offlineModeStartedAt = null;
      consecutiveRefreshFailures = 0;
      emitEvent(
        OidcOfflineModeExitedEvent.now(
          networkRestored: networkRestored,
          newToken: newToken,
          lastSuccessfulServerContact: lastSuccessfulServerContact,
        ),
      );
      logger.info('Exited offline mode');
    }
  }

  /// Emits a warning event for offline auth security concerns
  @protected
  void emitOfflineAuthWarning({
    required OfflineAuthWarningType warningType,
    required String message,
    Duration? tokenExpiredSince,
  }) {
    emitEvent(
      OidcOfflineAuthWarningEvent.now(
        warningType: warningType,
        message: message,
        tokenExpiredSince: tokenExpiredSince,
      ),
    );
  }

  /// Checks if the offline duration exceeds safe limits
  @protected
  bool isOfflineDurationExcessive() {
    if (offlineModeStartedAt == null) return false;

    final offlineDuration = clock.now().difference(offlineModeStartedAt!);
    // Default to 7 days as maximum offline duration
    const maxOfflineDuration = Duration(days: 7);

    return offlineDuration > maxOfflineDuration;
  }

  /// Handles the expired event of [event]: emits an [OidcTokenExpiredEvent],
  /// then decides whether to keep or forget the user, depending on
  /// [OidcUserManagerSettings.supportOfflineAuth] and whether the token can
  /// still be refreshed.
  @protected
  void handleTokenExpired(OidcToken event) {
    emitEvent(
      OidcTokenExpiredEvent.now(currentToken: event),
    );

    if (settings.supportOfflineAuth) {
      // Only emit warning if we're actually in offline mode
      // (not just because offline auth is enabled)
      if (offlineModeStartedAt != null) {
        final user = currentUser;
        Duration? tokenExpiredSince;
        if (user != null) {
          final expiry = user.parsedIdToken.claims.expiry;
          if (expiry != null) {
            tokenExpiredSince = clock.now().difference(expiry);
          }
        }

        emitOfflineAuthWarning(
          warningType: OfflineAuthWarningType.usingExpiredToken,
          message: 'Using expired ID token in offline mode',
          tokenExpiredSince: tokenExpiredSince,
        );
      }
    }

    if (!_leaveToRunningWork(event)) {
      _refreshOrForget(event);
    }
  }

  /// Refreshes the expired [token], or signs its user out if that can't be done.
  void _refreshOrForget(OidcToken token) {
    if (token.refreshToken != null) {
      // #154: do NOT forget a still-refreshable session on expiry. On resume
      // both the `expiring` and `expired` timers can be overdue; the old code
      // called `forgetUser()` here unconditionally, which raced — and usually
      // beat — the async refresh kicked off by [handleTokenExpiring], clearing a
      // user whose refresh token was still valid (the real #154 bug, present at
      // the DEFAULT supportOfflineAuth=false). Instead, when the expired token
      // still carries a refresh token, defer the forget decision to the refresh
      // outcome — latching onto the in-flight refresh, or starting one here when
      // the expired timer fired first. [_performAutoRefresh] signs the user out
      // after `invalid_grant` and keeps them after any other failure: a dead
      // network must not nuke a possibly-valid session.
      //
      // This is the first refresh when [OidcUserManagerSettings.refreshBefore]
      // gives null. Otherwise it joins the one of [handleTokenExpiring], or the
      // retry that is waiting makes the next attempt.
      unawaited(_refreshUnlessWaiting(token));
    } else if (!settings.supportOfflineAuth &&
        !identical(token, _tokenOfStartUp)) {
      // A token with NO refresh token is unrecoverable, so forget immediately as
      // before, unless it had expired when start-up signed its user in.
      unawaited(
        _asBackgroundPass(_forgetUserAndLog),
      );
    }
  }

  @protected
  /// Performs an RFC 8693 Token Exchange at the token endpoint and returns the
  /// raw [OidcTokenResponse].
  ///
  /// This does NOT change the currently logged-in user; it is intended for
  /// obtaining a (possibly delegated/impersonated or downscoped) token for a
  /// downstream resource. When [subjectToken] is omitted it defaults to the
  /// current user's access token. [resource] defaults to
  /// [OidcUserManagerSettings.resource].
  Future<OidcTokenResponse> exchangeToken({
    String? subjectToken,
    String subjectTokenType = OidcConstants_TokenExchange_TokenType.accessToken,
    String? actorToken,
    String? actorTokenType,
    String? requestedTokenType,
    String? audience,
    List<Uri>? resource,
    List<String>? scope,
    Map<String, String>? headers,
    Map<String, dynamic>? extra,
  }) async {
    final tokenEndpoint = resolveEndpoint(
      discoveryDocument,
      OidcConstants_ProviderMetadata.tokenEndpoint,
    );
    if (tokenEndpoint == null) {
      logAndThrow("This provider doesn't provide a token endpoint.");
    }
    final actualSubjectToken = subjectToken ?? currentUser?.token.accessToken;
    if (actualSubjectToken == null) {
      throw const OidcException(
        'Token exchange requires a subject_token; none was provided and there '
        'is no current access token.',
      );
    }
    final credentials = _requestCredentials;
    return (settings.hooks?.token).execute(
      request: OidcTokenHookRequest(
        metadata: discoveryDocument,
        tokenEndpoint: tokenEndpoint,
        credentials: credentials,
        headers: {...?settings.extraTokenHeaders, ...?headers},
        client: requestClient,
        options: settings.options,
        // clientSecret is intentionally NOT passed here: `credentials`
        // above is the single source of client authentication (RFC 6749
        // §2.3). Also setting it on the request would duplicate it into
        // the body even when `credentials` already authenticates via the
        // Basic header (see OidcEndpoints.token).
        request: OidcTokenRequest.tokenExchange(
          subjectToken: actualSubjectToken,
          subjectTokenType: subjectTokenType,
          actorToken: actorToken,
          actorTokenType: actorTokenType,
          requestedTokenType: requestedTokenType,
          audience: audience,
          resource: resource ?? settings.resource,
          scope: scope,
          clientId: credentials.clientId,
          extra: extra,
        ),
      ),
      defaultExecution: (hookRequest) => OidcEndpoints.token(
        tokenEndpoint: hookRequest.tokenEndpoint,
        credentials: hookRequest.credentials,
        headers: hookRequest.headers,
        dpopManager: dpopManager,
        request: hookRequest.request,
        client: hookRequest.client,
      ),
    );
  }

  /// Introspects a token (RFC 7662) using the provider's introspection
  /// endpoint, returning its metadata (notably whether it is `active`).
  ///
  /// Defaults to introspecting the current user's access token when [token] is
  /// omitted. The request is authenticated with the manager's client
  /// credentials.
  Future<OidcIntrospectionResponse> introspectToken({
    String? token,
    String? tokenTypeHint,
    Map<String, String>? headers,
    Map<String, dynamic>? extra,
  }) async {
    final introspectionEndpoint = resolveEndpoint(
      discoveryDocument,
      OidcConstants_ProviderMetadata.introspectionEndpoint,
    );
    if (introspectionEndpoint == null) {
      logAndThrow("This provider doesn't provide an introspection endpoint.");
    }
    final actualToken = token ?? currentUser?.token.accessToken;
    if (actualToken == null) {
      throw const OidcException(
        'Introspection requires a token; none was provided and there is no '
        'current access token.',
      );
    }
    final credentials = _requestCredentials;
    return OidcEndpoints.introspect(
      introspectionEndpoint: introspectionEndpoint,
      credentials: credentials,
      client: requestClient,
      headers: {...?settings.extraTokenHeaders, ...?headers},
      // clientSecret is intentionally NOT passed here: `credentials`
      // above is the single source of client authentication (RFC 6749
      // §2.3). Also setting it on the request would duplicate it into
      // the body even when `credentials` already authenticates via the
      // Basic header (see OidcEndpoints.token).
      request: OidcIntrospectionRequest(
        token: actualToken,
        tokenTypeHint: tokenTypeHint,
        clientId: credentials.clientId,
        extra: extra,
      ),
    );
  }

  /// Validates the front-channel id_token returned by the authorization
  /// endpoint in the OpenID Connect Hybrid flow (OpenID Connect Core §3.3.2):
  /// signature, `nonce`, `c_hash` (REQUIRED, binding [code]) and `at_hash`
  /// (REQUIRED when [accessToken] is non-null, binding it). Throws on any
  /// failure.
  ///
  /// This is an additional security gate run BEFORE the code is exchanged; the
  /// logged-in user is still built from the token-endpoint response.
  ///
  /// Per OpenID Connect Core §3.1.2.1 / §3.1.3.7 step 12, when [maxAge] was
  /// requested the front-channel id_token MUST carry `auth_time` and is
  /// rejected when `(now - auth_time) > maxAge + expiryTolerance`.
  @protected
  Future<void> validateFrontChannelIdToken({
    required String idToken,
    required String? accessToken,
    required String code,
    required String nonce,
    required OidcProviderMetadata metadata,
    Duration? maxAge,
  }) async {
    final frontChannelUser = await OidcUser.fromIdToken(
      token: OidcToken(
        creationTime: clock.now(),
        idToken: idToken,
        accessToken: accessToken,
        tokenType: accessToken == null ? null : 'Bearer',
      ),
      // The hybrid/implicit front-channel id_token gate, where the signature is
      // the sole protection — honour an explicit `allowedIdTokenAlgorithms` pin.
      allowedAlgorithms: resolveAllowedIdTokenAlgorithms(metadata),
      keystore: keyStore,
      cacheStore: store,
      jwksCacheMaxAge: settings.jwksCacheMaxAge,
      httpClient: requestClient,
    );
    final idTokenNonce =
        frontChannelUser.parsedIdToken.claims[OidcConstants_AuthParameters
                .nonce]
            as String?;
    if (idTokenNonce != nonce) {
      logAndThrow(
        'Hybrid front-channel id_token returned a wrong nonce, possible '
        'replay attack.',
      );
    }
    // §3.3.2.11: an id_token issued from the authorization endpoint with a
    // code MUST carry `c_hash`, and one issued with an access_token MUST carry
    // `at_hash`. The authorizationEndpoint source makes validateUser enforce
    // both, with the same rule the implicit flow uses.
    final errors = validateUser(
      user: frontChannelUser,
      metadata: metadata,
      context: OidcIdTokenValidationContext(
        source: OidcIdTokenSource.authorizationEndpoint,
        authorizationCode: code,
        accessToken: accessToken,
        maxAge: maxAge,
      ),
    );
    if (errors.isNotEmpty) {
      for (final error in errors) {
        logger.warning(
          'Hybrid front-channel id_token validation problem: ${OidcInternalUtilities.errorForLog(error)}',
          OidcInternalUtilities.errorForLog(error),
        );
      }
      logAndThrow(
        'Hybrid front-channel id_token failed validation: ${errors.first}',
      );
    }
  }

  /// Resolves the issuer an id_token's `iss` claim is validated against
  /// (OpenID Connect Core §3.1.3.7 step 2: the `iss` claim MUST exactly match
  /// the OP's Issuer Identifier).
  ///
  /// When [OidcUserManagerSettings.expectedIssuer] is set it is authoritative
  /// and **overrides** the discovery document's [OidcProviderMetadata.issuer];
  /// when null (the default) the advertised `metadata.issuer` is used unchanged,
  /// so the out-of-the-box behavior is identical.
  ///
  /// This lets Microsoft Entra ID multi-tenant (`common`/`organizations`) RPs —
  /// whose discovery `issuer` is a non-substituted template
  /// (`https://login.microsoftonline.com/{tenantid}/v2.0`) that can never equal
  /// the concrete per-tenant `iss` a real id_token carries — pin the concrete
  /// tenant issuer instead of failing the exact-match check.
  @protected
  Uri? resolveExpectedIssuer(OidcProviderMetadata metadata) =>
      settings.expectedIssuer ?? metadata.issuer;

  /// Validates [user]'s id_token claims (OpenID Connect Core §3.1.3.7 and
  /// related sections) and returns every problem found. An empty list means
  /// the id_token is valid. This does not verify the signature, which
  /// [OidcUser.fromIdToken] / [OidcUser.replaceToken] already did.
  ///
  /// [context] describes where the id_token came from. It decides the
  /// `at_hash` / `c_hash` rules (see [OidcIdTokenSource]) and carries the
  /// authorization code and the requested `max_age` to check against:
  ///
  /// * Present hashes must match: `at_hash` against
  ///   [OidcIdTokenValidationContext.accessToken] (for sources other than
  ///   [OidcIdTokenSource.authorizationEndpoint], the user's access_token when
  ///   that is `null`), `c_hash` against
  ///   [OidcIdTokenValidationContext.authorizationCode].
  /// * For [OidcIdTokenSource.authorizationEndpoint], a hash whose token was
  ///   returned with the id_token must also be present.
  /// * When [OidcToken.idTokenRetainedFromPriorResponse] is set, the id_token
  ///   came from an earlier response. For [OidcIdTokenSource.refresh] and
  ///   [OidcIdTokenSource.storedSession] neither hash is checked; for the
  ///   other sources neither is required, but a present one must match.
  List<Exception> validateUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
  }) {
    final claims = user.parsedIdToken.claims;
    // `exp` is REQUIRED (OIDC Core §2). jose's `validate()` force-unwraps the
    // expiry, so guard before calling it: a missing `exp` is a hard validation
    // failure (otherwise a malformed token throws an uncaught TypeError instead
    // of a collected exception, breaking the validation contract).
    final errors = <Exception>[];
    if (claims.expiry == null) {
      errors.add(
        JoseException('id token is missing the required `exp` claim.'),
      );
    } else {
      errors.addAll(
        claims.validate(
          clientId: clientCredentials.clientId,
          issuer: resolveExpectedIssuer(metadata),
          expiryTolerance: settings.expiryTolerance,
        ),
      );
    }
    if (user.token.allowExpiredIdToken) {
      errors.removeWhere(_isJwtExpiredError);
    }
    if (claims.subject == null) {
      errors.add(
        JoseException('id token is missing a `sub` claim.'),
      );
    }
    if (claims.issuedAt == null) {
      errors.add(
        JoseException('id token is missing an `iat` claim.'),
      );
    }

    // Additional OpenID Connect Core §3.1.3.7 id_token checks not covered by
    // the generic JWT validation above.

    // `azp` (authorized party): when present it MUST be the client_id, and when
    // the id_token carries more than one audience, `azp` is REQUIRED.
    final azp = claims['azp'];
    final audiences = claims.audience ?? const <String>[];
    if (azp != null) {
      if (azp is! String || azp.isEmpty) {
        // A malformed `azp` cannot identify any party, so it can never satisfy
        // the match below; reject it on its own terms rather than reporting a
        // confusing "does not match the client_id" for a non-identifier value.
        errors.add(
          JoseException(
            'id token `azp` must be a non-empty string when present.',
          ),
        );
      } else if (azp != clientCredentials.clientId) {
        errors.add(
          JoseException(
            'id token `azp` does not match the client_id '
            '(`${clientCredentials.clientId}`).',
          ),
        );
      }
    }
    if (audiences.length > 1 && azp == null) {
      errors.add(
        JoseException(
          'id token has multiple audiences but is missing the required '
          '`azp` (authorized party) claim.',
        ),
      );
    }

    // `nbf` (not-before): reject a token that is not yet valid, applying the
    // same clock-skew tolerance used for expiry.
    final notBefore = claims.notBefore;
    if (notBefore != null &&
        clock.now().isBefore(notBefore.subtract(settings.expiryTolerance))) {
      errors.add(
        JoseException(
          'id token is not yet valid; `nbf` ($notBefore) is more than the '
          'allowed tolerance (${settings.expiryTolerance}) after now.',
        ),
      );
    }

    // `aud` (§3.1.3.7): the token MUST be intended for this RP, so `aud` MUST
    // contain this client_id. Additional audiences do NOT invalidate it: a
    // token may legitimately be minted for several parties at once. What keeps
    // token substitution closed is the `azp` rule above — a multi-audience
    // token is rejected unless `azp` is present AND identifies this client, so
    // a token minted for someone else can never be replayed here.
    //
    // This repeats the check jose_plus already performs in `validate()`
    // (jose_plus-1.0.0 lib/src/jwt.dart:89) on purpose: `validate()` is skipped
    // entirely on the missing-`exp` early-return path above, and dropping the
    // audience check there would leave a malformed token unvalidated for `aud`.
    if (!audiences.contains(clientCredentials.clientId)) {
      errors.add(
        JoseException(
          'id token `aud` does not contain this client_id '
          '(`${clientCredentials.clientId}`).',
        ),
      );
    }

    // `allowedAudiences` is an OPT-IN stricter deployment policy: when it is
    // non-null, every audience must be one this RP was told about. It stays
    // opt-in because demanding an RP enumerate every other audience of an
    // otherwise-valid token couples independent applications together.
    final allowedAudiences = settings.allowedAudiences;
    if (allowedAudiences != null) {
      final trustedAudiences = <String>{
        clientCredentials.clientId,
        ...allowedAudiences,
      };
      final unexpectedAudiences = audiences
          .where((audience) => !trustedAudiences.contains(audience))
          .toList();
      if (unexpectedAudiences.isNotEmpty) {
        errors.add(
          JoseException(
            'id token contains audience(s) outside the configured strict '
            'allowlist.',
          ),
        );
      }
    }

    errors.addAll(_validateIdTokenHashes(user, context));

    // `auth_time` vs `max_age` (§3.1.2.1): when `max_age` was requested, the
    // id_token MUST contain `auth_time`, and the end-user's last authentication
    // MUST NOT be older than `max_age` (within the configured tolerance).
    final maxAge = context.maxAge;
    if (maxAge != null) {
      final authTimeRaw = claims['auth_time'];
      final authTime = authTimeRaw is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (authTimeRaw * 1000).round(),
              isUtc: true,
            )
          : null;
      if (authTime == null) {
        errors.add(
          JoseException(
            '`max_age` was requested but the id token is missing the required '
            '`auth_time` claim.',
          ),
        );
      } else if (clock.now().isAfter(
        authTime.add(maxAge).add(settings.expiryTolerance),
      )) {
        errors.add(
          JoseException(
            'id token `auth_time` ($authTime) is older than the requested '
            'max_age ($maxAge).',
          ),
        );
      }
    }

    return errors;
  }

  /// The `at_hash` and `c_hash` rules shared by every id_token source. See
  /// [validateUser] and [OidcIdTokenSource].
  List<Exception> _validateIdTokenHashes(
    OidcUser user,
    OidcIdTokenValidationContext context,
  ) {
    // §3.2.2.9 / §3.3.2.11: a hash binds the id_token to a token issued in
    // the SAME response. An id_token kept across a refresh that returned none
    // (§12.2) was issued with earlier tokens, so comparing its hashes with the
    // current ones would report a mismatch for a valid session. The stored
    // session such a refresh produced carries the same marker.
    final kept = user.token.idTokenRetainedFromPriorResponse;
    final source = context.source;
    if (kept &&
        (source == OidcIdTokenSource.refresh ||
            source == OidcIdTokenSource.storedSession)) {
      return const [];
    }
    final errors = <Exception>[];
    final claims = user.parsedIdToken.claims;
    // Only the authorization endpoint makes the hashes REQUIRED: at_hash with
    // an access_token (§3.2.2.10 implicit, §3.3.2.11 hybrid), c_hash with a
    // code (§3.3.2.11). From the token endpoint they are OPTIONAL (§3.1.3.8,
    // §3.3.3.6) and only checked when present. A response that carried no
    // id_token (the signed-in user's previous one was kept) did not issue
    // the id_token with its tokens, so nothing is required of it; a hash it
    // carries is still compared, as before this rule existed.
    final hashesRequired =
        source == OidcIdTokenSource.authorizationEndpoint && !kept;
    // The access_token returned WITH the id_token. From the authorization
    // endpoint, only the response's own (null when it returned none): a
    // signed-in user's merged token can still hold the previous session's.
    final accessToken = source == OidcIdTokenSource.authorizationEndpoint
        ? context.accessToken
        : context.accessToken ?? user.token.accessToken;

    void check({
      required String claim,
      required String? value,
      required String valueName,
    }) {
      if (value == null) {
        return;
      }
      final hash = claims[claim];
      if (hash is! String) {
        if (hashesRequired) {
          errors.add(
            JoseException(
              'id token issued with an $valueName is missing the required '
              '`$claim` claim.',
            ),
          );
        }
        return;
      }
      // The base64url left half of the hash of [value], using the hash of the
      // id_token's signing alg.
      final alg = oidcReadJwtAlg(user.idToken);
      final expected = alg == null ? null : oidcComputeTokenHash(alg, value);
      // Compare padding-insensitively: the spec mandates unpadded base64url,
      // but tolerate a non-conformant OP that pads rather than false-rejecting.
      if (expected != null && expected != hash.replaceAll('=', '')) {
        errors.add(
          JoseException('id token `$claim` does not match the $valueName.'),
        );
      }
    }

    check(
      claim: 'at_hash',
      value: accessToken,
      valueName: 'access_token',
    );
    check(
      claim: 'c_hash',
      value: context.authorizationCode,
      valueName: 'authorization code',
    );
    return errors;
  }

  bool _isJwtExpiredError(Exception error) =>
      error is JoseException && error.message.startsWith('JWT expired');

  /// Whether a user may be signed in with [errors], what [validateUser] found:
  /// only with none, or, with offline auth on, an ID token that has expired.
  bool _isUsable(List<Exception> errors) =>
      errors.isEmpty ||
      (settings.supportOfflineAuth && errors.every(_isJwtExpiredError));

  /// Validates [user] with [validateUser] (using [context]) and, when
  /// [OidcUserInfoSettings.sendUserInfoRequest] is set, with the UserInfo
  /// endpoint. On success the user is saved to the store, published as
  /// [currentUser] and returned.
  ///
  /// On failure this returns `null` and clears the pending nonce, and
  /// nothing else: the stored session and [currentUser] stay as they were.
  /// A rejected login or refresh response therefore leaves an
  /// already-established session in place (#468). Removing a stored session
  /// that itself fails revalidation is up to the caller that read it from the
  /// store ([loadCachedTokens]), which applies
  /// [OidcUserManagerSettings.shouldRemoveInvalidToken].
  ///
  /// When [reactToUserInfoUnauthorized] is `true`, a UserInfo `401` (RFC 6750
  /// §3) triggers the #302 recovery reaction: one refresh-token grant + a single
  /// UserInfo retry when a refresh token is available, and otherwise an
  /// [OidcUserInfoFailedEvent] on [events]. It is enabled only when validating
  /// an already-established session (e.g. resuming a cached user), never during
  /// initial login or immediately after a refresh (where the access token is
  /// freshly issued and a re-refresh would be pointless / could loop).
  ///
  /// A refresh that fails during that reaction is rethrown, without an
  /// [OidcUserInfoFailedEvent], so that the caller can decide between keeping
  /// and removing the stored session. With
  /// [OidcUserManagerSettings.supportOfflineAuth] on, a failure that offline
  /// auth goes on after isn't rethrown: [user] is saved and published, and its
  /// access token counts as expired.
  ///
  /// An app may call this itself with a user that is or was signed in here, as
  /// [saveUser]. The result is null when somebody has signed in or out before
  /// [user] is saved, and they aren't published then.
  @protected
  Future<OidcUser?> validateAndSaveUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
    bool reactToUserInfoUnauthorized = false,
  }) => _asSaveOfApp<OidcUser?>(
    user,
    () => _validateAndSaveUser(
      user: user,
      metadata: metadata,
      context: context,
      reactToUserInfoUnauthorized: reactToUserInfoUnauthorized,
    ),
  );

  Future<OidcUser?> _validateAndSaveUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    required OidcIdTokenValidationContext context,
    required bool reactToUserInfoUnauthorized,
  }) async {
    var actualUser = user;
    final errors = validateUser(
      user: actualUser,
      metadata: metadata,
      context: context,
    );
    OidcUserInfoResponse? userInfoResp;
    ({OfflineModeReason reason, Object error})? userInfoFailure;

    if (errors.isEmpty) {
      final userInfoEP = resolveEndpoint(
        metadata,
        OidcConstants_ProviderMetadata.userinfoEndpoint,
      );

      if (settings.userInfoSettings.sendUserInfoRequest && userInfoEP != null) {
        try {
          userInfoResp = await OidcEndpoints.userInfo(
            userInfoEndpoint: userInfoEP,
            accessToken: actualUser.token.accessToken!,
            requestMethod: settings.userInfoSettings.requestMethod,
            tokenLocation: settings.userInfoSettings.accessTokenLocation,
            client: requestClient,
            allowedAlgorithms: metadata.userinfoSigningAlgValuesSupported,
            followDistributedClaims:
                settings.userInfoSettings.followDistributedClaims,
            getAccessTokenForDistributedSource:
                settings.userInfoSettings.getAccessTokenForDistributedSource,
            keyStore: keyStore,
            // OIDC Core 5.3.2/5.3.4: validate iss/aud/exp on a signed
            // (verified) UserInfo JWT. The UserInfo `iss` MUST match the
            // id_token `iss`, which for a multi-tenant OP is the concrete
            // per-tenant issuer — so resolve it through the same
            // `resolveExpectedIssuer` pin used for the id_token `iss` check
            // (§3.1.3.7), NOT the advertised (possibly template) metadata
            // issuer.
            expectedIssuer: resolveExpectedIssuer(metadata),
            clientId: clientCredentials.clientId,
            validateSignedResponseClaims:
                settings.userInfoSettings.validateSignedResponseClaims,
            requireSignedResponseIssAud:
                settings.userInfoSettings.requireSignedResponseIssAud,
            claimsExpiryTolerance: settings.expiryTolerance,
            // Present a DPoP-bound access token with the DPoP scheme + an
            // `ath`-bound proof (RFC 9449 §7.1).
            dpopManager: actualUser.token.tokenType?.toUpperCase() == 'DPOP'
                ? dpopManager
                : null,
          );

          // Claim names only: the values are personal data, and
          // `_claim_sources` (OIDC Core §5.6.2) can hold the access tokens of
          // distributed claim providers.
          logger.info(
            'UserInfo response received with claims: '
            '${userInfoResp.src.keys.join(', ')}',
          );
          // OIDC Core §5.3.2: `sub` is REQUIRED in the UserInfo response; a
          // response omitting it MUST be rejected, not silently accepted.
          if (userInfoResp.sub != actualUser.claims.subject) {
            errors.add(
              const OidcException("UserInfo didn't return the same subject."),
            );
          }

          // Successfully contacted server - update last contact time
          recordSuccessfulServerContact(
            newToken: actualUser.token,
            exitOffline: false,
          );
        } on Object catch (e, st) {
          // #432: classify the error BEFORE logging so a plain offline hiccup
          // (device offline, DNS failure, request timeout, or a transient
          // 5xx) — all recoverable and expected once offline auth support
          // exists — doesn't get logged as SEVERE. Reserve SEVERE for errors
          // that indicate an actual auth/client/TLS problem or something this
          // handler can't classify. This is the same classification the
          // offline-mode block below reacts to, computed once and reused
          // there instead of calling `categorizeError` twice.
          final errorType = OidcOfflineAuthErrorHandler.categorizeError(e);
          switch (errorType) {
            case OfflineAuthErrorType.networkUnavailable:
            case OfflineAuthErrorType.networkTimeout:
            case OfflineAuthErrorType.serverError:
              logger.warning(
                'UserInfo endpoint threw an exception!',
                OidcInternalUtilities.errorForLog(e),
                st,
              );
            case OfflineAuthErrorType.sslError:
            case OfflineAuthErrorType.authenticationError:
            case OfflineAuthErrorType.clientError:
            case OfflineAuthErrorType.unknown:
              logger.severe(
                'UserInfo endpoint threw an exception!',
                OidcInternalUtilities.errorForLog(e),
                st,
              );
          }

          // A network or server error starts offline mode, once the user is
          // signed in.
          if (settings.supportOfflineAuth) {
            userInfoFailure = switch (errorType) {
              OfflineAuthErrorType.networkUnavailable ||
              OfflineAuthErrorType.networkTimeout => (
                reason: OfflineModeReason.userInfoUnavailable,
                error: e,
              ),
              OfflineAuthErrorType.serverError => (
                reason: OfflineModeReason.serverUnavailable,
                error: e,
              ),
              _ => null,
            };
          }

          // #302: a UserInfo `401` while re-validating an established session
          // means the resource server rejected the access token (revoked or
          // expired) per RFC 6750 §3. The OAuth error rides the
          // `WWW-Authenticate` header, not a JSON body, so it slips past the
          // offline categorization above (which classifies it `unknown`). React
          // only when the caller opted in — a session resume, not an initial
          // login or a just-refreshed token.
          final isUnauthorized =
              e is OidcException && e.rawResponse?.statusCode == 401;
          if (reactToUserInfoUnauthorized && isUnauthorized && !_overtaken) {
            // A revoked access token paired with a still-valid refresh token is
            // recoverable without re-authentication: attempt exactly ONE
            // refresh (reusing the #120 machinery, which also emits
            // OidcTokenRefreshFailedEvent on failure). That refresh's own
            // validate-and-save performs the single UserInfo retry with the
            // fresh access token (this method is re-entered with
            // reactToUserInfoUnauthorized defaulting to false, so it cannot
            // loop).
            //
            // From here on this is the refresh of an expired access token at
            // start-up: a failure goes to the caller, which decides what
            // happens to the stored session, unless offline auth goes on with
            // it. Then [actualUser] comes back.
            //
            // When its refresh has just failed, a retry follows already.
            final recovered = actualUser.token.refreshToken == null
                ? null
                : identical(_retryAfterStart?.token, actualUser.token)
                ? actualUser
                : await _refreshToken(
                    currentUserOverride: actualUser,
                    source: OidcTokenRefreshSource.startupLoad,
                  );
            if (_overtaken) {
              return null;
            }
            if (recovered == null) {
              // No refresh token, or an override that turned the refreshed user
              // away: surface the rejection (with any RFC 9470 step-up hints
              // from the `WWW-Authenticate` header) so the app can decide to
              // sign out or step up. Consistent with the #120
              // terminal-retention default, the cached user is NOT forgotten
              // here.
              emitEvent(
                OidcUserInfoFailedEvent.fromError(error: e, stackTrace: st),
              );
            } else if (identical(recovered, actualUser)) {
              // The refused access token counts as expired from now on. So the
              // offline retry replaces it, [getAccessToken] doesn't take it for
              // valid, and the next start refreshes first.
              actualUser.token.expiresIn = Duration.zero;
            } else {
              // The refresh succeeded and its validate-and-save already
              // retried UserInfo, persisted and published the refreshed user.
              // Nothing failed to surface, so emit no failure event.
              return recovered;
            }
          }
        }
      }
    }

    // Check if we're using expired tokens in offline mode
    final hasExpiredTokenError = errors.any(_isJwtExpiredError);

    if (_isUsable(errors)) {
      // Check if offline duration is excessive
      if (settings.supportOfflineAuth && isOfflineDurationExcessive()) {
        emitOfflineAuthWarning(
          warningType: OfflineAuthWarningType.extendedOfflineDuration,
          message: 'User has been in offline mode for an extended period',
        );
      }

      // Emit warning if token validation was skipped
      if (hasExpiredTokenError &&
          settings.supportOfflineAuth &&
          isInOfflineMode) {
        emitOfflineAuthWarning(
          warningType: OfflineAuthWarningType.tokenValidationSkipped,
          message: 'Token validation skipped in offline mode',
        );
      }

      // apply userinfo if present
      if (userInfoResp != null) {
        actualUser = actualUser.withUserInfo(userInfoResp.src);
      }
      final isSignIn = _attempt?.isSignIn ?? false;
      final savedUser = actualUser;
      Future<bool> save() async {
        if (_isReplaced) {
          return false;
        }
        if ((_attempt?.isSilent ?? false) &&
            (_isAnotherPerson(currentUser, savedUser) ||
                await _isAnotherPersonStored(savedUser))) {
          // Somebody may have signed in since the answer was checked. And nobody
          // has to be signed in: the stored session may have been kept, or be of
          // another tab.
          _rejectAnswer(_silentSwitch);
        }
        if (!isSignIn) {
          // The manager's [saveUser] waits as well. But one of the app may keep
          // the user somewhere itself, and whoever signs in comes last there too.
          while (_otherSessionChange != null) {
            await _otherSessionChange;
          }
        }
        if (_sessionEnded) {
          return false;
        }
        final isLeftOver = _isLeftOver(savedUser);
        if (_endedByProvider(savedUser)) {
          return false;
        }
        try {
          await _markSaveErrors(() => saveUser(savedUser));
        } on Object {
          // The app's own [saveUser] may fail after the session is saved.
          await _changeStored(_undoSave);
          rethrow;
        }
        if (_endedByProvider(savedUser)) {
          await _changeStored(_undoSave);
          return false;
        }
        // Also when it is overtaken: the app's [saveUser] may have kept it.
        _wasSignedIn[savedUser.token] = true;
        final isNotSaved = identical(_attempt?.notSaved, savedUser.token);
        if (_overtaken || isLeftOver || isNotSaved) {
          if (isSignIn) {
            // A sign-out ended it. A [logout] may still fail or never end, and
            // the earlier user goes on then.
            await _changeStored(_undoSave);
          }
          return false;
        }
        _ReplacedSession? replaced;
        if (isSignIn) {
          // The app may delete the earlier user's data when it hears of this. So
          // not before the new session is saved: that user stays if it isn't.
          replaced = _replacedBy(savedUser, _attempt!.replaced);
          if (replaced != null) {
            _announceEnd(replaced.user, stored: replaced.stored);
          }
          // So that the app still finds the earlier user when it hears of it.
          await Future<void>.value();
          if (_overtaken || _endedByProvider(savedUser)) {
            // The app has signed out there, or the provider has just now.
            await _changeStored(_undoSave);
            if (_attempt?.cleared == _clearedCount) {
              // The earlier user stays, but for a [logout] that has begun.
              _openLogout?.announced = _announced;
              _announced = null;
            }
            return false;
          }
          final attempt = _attempt!..undoSave = null;
          _newestSignIn = attempt.number;
          final signOuts = {?_openLogout, ..._openRevocations};
          if (signOuts.isEmpty) {
            // The provider may give the same ones out again.
            _revokedTokens.clear();
          }
          if (currentUser?.token case final token?) {
            // They don't get to see this session any more.
            _noteEnded(token, signOuts);
          }
          if (!attempt.isSilent) {
            _openRevocations.removeWhere((it) => it.number < attempt.number);
            _openLogout = null;
          }
          for (final signOut in _openRevocations) {
            signOut.user = savedUser;
          }
          _failedRedirectSignIn = null;
          unawaited(_dropLogoutRequest());
          // Another one may have worked while the app's [saveUser] ran.
          if (!attempt.isSilent && !_isReplaced) {
            _olderSignInsEndedBy = attempt;
            _dropWaitingSignIns(before: attempt.began);
            // Not awaited: whoever has signed in doesn't wait for it.
            unawaited(_endSignInsBefore(attempt.began, signIn: attempt));
          }
          if (_sessionBeforeSignIn == _signedInCount) {
            // The app's own [saveUser] has stored the session somewhere else.
            _signedInCount++;
          }
          _sessionBeforeSignIn = null;
        }
        _setUser(savedUser);
        if (replaced != null) {
          _revokeReplaced(savedUser, replaced, metadata: metadata);
        }
        _settleOfflineMode(
          savedUser.token,
          source: context.source,
          userInfoFailure: userInfoFailure,
        );
        return true;
      }

      Future<bool> signIn() async {
        // Set when the app's own [saveUser] signs somebody in.
        final outer = _sessionBeforeSignIn;
        _sessionBeforeSignIn = _signedInCount;
        var isSaved = false;
        try {
          return isSaved = await save();
        } finally {
          _sessionBeforeSignIn = isSaved && outer != null
              ? _signedInCount
              : outer;
        }
      }

      if (!await (isSignIn ? _changeSession(signIn) : save())) {
        if (isSignIn) {
          _settleEndedSignIn(actualUser.token, metadata: metadata);
        }
        return null;
      }
      return actualUser;
    } else {
      for (final element in errors) {
        logger.warning(
          'Found the following problem when validation JWT: ${OidcInternalUtilities.errorForLog(element)}',
          OidcInternalUtilities.errorForLog(element),
          StackTrace.current,
        );
      }
      try {
        await store
            .setCurrentNonce(null, managerId: id)
            .timeout(_storedStateCleanupBound);
      } on Object catch (e, st) {
        _logStoreFailure('Failed to remove the sign-in nonce.', e, st);
      }
      // #468: reject [user] without touching the stored session or
      // [currentUser]. [user] is usually a NEW candidate (a login or refresh
      // response) and the session already in place is still valid, so it must
      // not be removed because the candidate failed. When [user] IS the stored
      // session (revalidation in [loadCachedTokens]), that caller decides
      // whether to remove it, honoring `shouldRemoveInvalidToken`.
      (Zone.current[_rejectionKey] as _Rejection?)?.error = errors.first;
    }
    return null;
  }

  /// Removes every key of each namespace in [toDelete], except keys whose name
  /// starts with one of [preserveKeyPrefixes].
  ///
  /// The opt-out exists because some entries in a namespace are NOT
  /// user-scoped: the RFC 7591 client registration lives in
  /// [OidcStoreNamespace.secureTokens] (it holds bearer-grade secrets) but
  /// identifies the *app instance*, not the signed-in user, so [forgetUser]
  /// must not destroy it.
  @protected
  Future<void> cleanUpStore({
    required Set<OidcStoreNamespace> toDelete,
    Set<String> preserveKeyPrefixes = const {},
  }) async {
    for (final element in toDelete) {
      final keys = {
        ...await store.getAllKeys(
          element,
          managerId: id,
        ),
        // A store can lose its index of keys (it reads a damaged one as empty),
        // and the session must be removed even then.
        if (element == OidcStoreNamespace.secureTokens) ...const {
          OidcConstants_Store.currentToken,
          OidcConstants_Store.currentUserInfo,
          OidcConstants_Store.currentUserAttributes,
          OidcConstants_AuthParameters.nonce,
        },
      };
      // `getAllKeys` may return an unmodifiable set, so filter into a copy.
      final toRemove = preserveKeyPrefixes.isEmpty
          ? keys
          : keys.where((k) => !preserveKeyPrefixes.any(k.startsWith)).toSet();
      Future<void> remove() async {
        if (toRemove.isNotEmpty) {
          await store.removeMany(element, keys: toRemove, managerId: id);
        }
      }

      await (element == OidcStoreNamespace.secureTokens
          ? _lockStore(() async {
              if (!await _isReplacedInStore()) {
                await remove();
              }
            })
          : remove());
    }
  }

  static const _codeVerifierKeyPrefix =
      '${OidcConstants_AuthParameters.codeVerifier}.';

  /// The zone key of the function that tells [cleanUpStore] whether a stored
  /// token as JSON is of another session than the one to delete.
  final Object _isReplacedKey = Object();

  /// Whether the store holds another session than the one [cleanUpStore] is to
  /// delete. Not when it can't be read: it may still be possible to delete it.
  Future<bool> _isReplacedInStore() async {
    final isReplaced =
        Zone.current[_isReplacedKey] as bool Function(String? stored)?;
    if (isReplaced == null) {
      return false;
    }
    try {
      final stored = await _readBeforeWrite({OidcConstants_Store.currentToken});
      return isReplaced(stored[OidcConstants_Store.currentToken]);
    } on Object catch (e, st) {
      _logStoreFailure('Reading the store before a removal failed.', e, st);
      return false;
    }
  }

  /// The discovery document containing openid configuration.
  OidcProviderMetadata get discoveryDocument {
    ensureInit();
    return currentDiscoveryDocument!;
  }

  set discoveryDocument(OidcProviderMetadata value) {
    currentDiscoveryDocument = value;
  }

  /// The loaded discovery document, or null when none is loaded.
  ///
  /// The default constructor sets it at construction. A lazy manager
  /// has none until [init] loads it. If [init] rejects the document (for
  /// example on an issuer mismatch), it is cleared and this is null. A
  /// rejected background refresh keeps the previously validated document.
  ///
  /// Prefer [discoveryDocument], which throws a descriptive error when this is
  /// null.
  @protected
  OidcProviderMetadata? currentDiscoveryDocument;

  /// The discovery document Uri containing openid configuration.
  final Uri? discoveryDocumentUri;

  /// Sidecar key suffix that holds the epoch-millis fetched-at timestamp next
  /// to a persisted discovery document. Mirrors [OidcJwksStoreLoader]'s
  /// `::oidc_jwks_fetched_at` pattern; cannot collide with a real discovery URL
  /// key.
  static const discoveryFetchedAtSuffix = '::oidc_discovery_fetched_at';

  /// Key prefix under which the issued client registration is persisted in
  /// [OidcStoreNamespace.secureTokens], following the `prefix.<id>` scheme of
  /// the PKCE `code_verifier.<state>` entry.
  static const clientRegistrationKeyPrefix = 'client_registration.';

  /// The member of the persisted record holding the RFC 7591 §3.2.1
  /// registration response: composed from the registration in hand (never
  /// the store) when rotated via [updateClientRegistration] /
  /// [readClientRegistration] — returned members win; only `client_id`,
  /// `registration_access_token`, `registration_client_uri` and, unless the
  /// client became public, `client_secret` (with its
  /// `client_secret_expires_at`) are carried over when omitted; any other
  /// omitted member is dropped.
  static const _recordResponseMember = 'registration';

  /// The member of the persisted record holding the staleness fingerprint of
  /// the request the registration was ISSUED FOR.
  ///
  /// Deliberately stored INSIDE the same value rather than in a sidecar key:
  /// [OidcStore] offers no atomicity across keys (`setMany` is not a
  /// transaction), so two keys can disagree after a torn write and the record
  /// would then claim to have been issued for metadata it was not. One key, one
  /// immutable record — a torn write can only lose the whole thing, which
  /// degrades to a cache miss.
  static const _recordFingerprintMember = 'registered_for';

  /// A loopback host per RFC 8252 §7.3 ("Loopback Interface Redirection").
  static bool _isLoopbackHost(String host) =>
      host == '127.0.0.1' || host == '::1' || host == 'localhost';

  /// Canonicalizes a redirect uri for COMPARISON, erasing the loopback port.
  ///
  /// RFC 8252 §7.3: a native app's loopback redirect gets an ephemeral port at
  /// runtime, and "the authorization server MUST allow any port to be specified
  /// at the time of the request for loopback IP redirect URIs". So
  /// `http://127.0.0.1:52341/cb` and `http://127.0.0.1:8912/cb` are the SAME
  /// registered redirect; comparing them verbatim would mark the persisted
  /// record stale on every desktop launch and mint one OP-side client per run,
  /// forever.
  ///
  /// Only loopback `http` is normalized. Everything else — including a custom
  /// scheme with an authority, and any `https` uri — compares byte-for-byte
  /// (RFC 3986 §6.2.1 Simple String Comparison, which RFC 8252 §7.3 carves out
  /// only for the port).
  static String _canonicalRedirectUriForComparison(Uri uri) {
    if (uri.scheme != 'http' || !_isLoopbackHost(uri.host)) {
      return uri.toString();
    }
    return uri.replace(port: 0).toString();
  }

  /// The OpenID Connect Dynamic Client Registration 1.0 §2 `application_type`
  /// implied by [redirectUris], or null when there are none to judge by.
  ///
  /// §2 states the rule as a client-side constraint, not a server-side one:
  /// "Native Clients MUST only register `redirect_uris` using custom URI
  /// schemes or loopback URLs using the `http` scheme", while Web Clients "MUST
  /// only register URLs using the `https` scheme ... they MUST NOT use
  /// `localhost` as the hostname". So the value is DERIVED from the uris rather
  /// than from the host platform: an Android app whose redirect is an App Link
  /// (`https://app.example.com/callback`) is a `web` application_type by this
  /// rule, and declaring it `native` because it runs on a phone authors a
  /// request a conformant OP must reject.
  ///
  /// §2 also makes `web` the default when the member is omitted, so the only
  /// case that actually needs stating is `native`. It is still emitted
  /// explicitly for both, because it is part of what the client is registered
  /// for and therefore part of the staleness fingerprint.
  static String? _applicationTypeFor(List<Uri> redirectUris) {
    if (redirectUris.isEmpty) {
      return null;
    }
    final allNative = redirectUris.every(
      (uri) =>
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          (uri.scheme == 'http' && _isLoopbackHost(uri.host)),
    );
    return allNative
        ? OidcConstants_ApplicationType.native
        : OidcConstants_ApplicationType.web;
  }

  /// Applies the manager-owned defaults to a registration request, in place.
  ///
  /// RFC 7591 §2: `redirect_uris` is REQUIRED for the flows this library
  /// drives, a registration whose `scope` differs from what the manager asks
  /// for fails at the authorization endpoint, and omitting `grant_types` /
  /// `response_types` registers the client for `authorization_code` / `code`
  /// ONLY — which would leave the manager's own auto-refresh presenting a
  /// grant the client was never registered for. OpenID Connect RP-Initiated
  /// Logout 1.0 §3 requires the same pre-registration for
  /// `post_logout_redirect_uris`.
  ///
  /// Each default only fires when
  /// [OidcDynamicClientRegistrationSettings.buildRequest] left the member null,
  /// which is exactly why the staleness fingerprint below is computed from the
  /// result of this rather than from [OidcUserManagerSettings]: for an app that
  /// sets these itself, the settings never move.
  static OidcClientRegistrationRequest _applyClientRegistrationDefaults(
    OidcClientRegistrationRequest request,
    OidcUserManagerSettings settings,
    OidcDynamicClientRegistrationSettings dcr,
  ) {
    request
      ..redirectUris ??= [settings.redirectUri]
      ..scope ??= settings.scope
      ..grantTypes ??= dcr.grantTypes
      ..responseTypes ??= dcr.responseTypes;
    final postLogoutRedirectUri = settings.postLogoutRedirectUri;
    if (postLogoutRedirectUri != null) {
      request.postLogoutRedirectUris ??= [postLogoutRedirectUri];
    }
    // DERIVED, not platform-keyed: see [_applicationTypeFor]. Runs after
    // `redirect_uris` is filled so it judges the uris that will actually be
    // registered.
    request.applicationType ??= _applicationTypeFor(request.redirectUris ?? []);
    return request;
  }

  /// The staleness fingerprint of an EFFECTIVE registration request (one the
  /// manager's defaults have already been applied to).
  ///
  /// Persisted INSIDE the issued registration's record so a later launch can
  /// tell whether the OP-side client still matches what this app build would
  /// ask for. When it no longer does, re-registering beats authenticating as a
  /// client whose OP-side metadata the OP will now reject.
  ///
  /// Members are restricted to the ones whose change makes the ISSUED client
  /// wrong, and every list is sorted so a pure reordering is not mistaken for a
  /// change:
  ///
  /// - `redirect_uris` — RFC 7591 §2: the OP binds the client to these, so a
  ///   build that changes them turns every authorization request into
  ///   `invalid_redirect_uri`. Compared through
  ///   [_canonicalRedirectUriForComparison], so an RFC 8252 §7.3 loopback port
  ///   that moves every launch is not mistaken for a metadata change.
  /// - `application_type` — OpenID Connect Dynamic Client Registration 1.0 §2:
  ///   it constrains which `redirect_uris` are legal, so a build that flips it
  ///   is registering for something else. Normally it just follows the uris
  ///   (see [_applicationTypeFor]); it is listed because
  ///   [OidcDynamicClientRegistrationSettings.buildRequest] may set it
  ///   explicitly.
  /// - `post_logout_redirect_uris` — OpenID Connect RP-Initiated Logout 1.0 §3
  ///   requires the value sent to the `end_session_endpoint` to have been
  ///   registered.
  /// - `scope` — RFC 7591 §2: an authorization request asking beyond the
  ///   registered scope is refused.
  /// - `grant_types` — RFC 7591 §2: a grant the client is not registered for is
  ///   refused at the token endpoint; this is how a build that starts using the
  ///   refresh or device-code grant reaches the OP.
  /// - `response_types` — RFC 7591 §2 / OpenID Connect Dynamic Client
  ///   Registration 1.0 §2: must stay consistent with `grant_types`.
  ///
  /// Deliberately EXCLUDED, because a change there must NOT orphan the OP-side
  /// client and mint a replacement:
  ///
  /// - `software_statement` (RFC 7591 §2.3) and `jwks` — re-signed / rotated on
  ///   their own schedule, frequently once per call; folding them in would
  ///   re-register on every launch.
  /// - `client_name`, `logo_uri`, `contacts`, `policy_uri`, `tos_uri` and every
  ///   other purely descriptive member — RFC 7592 §2.2 update is the remedy for
  ///   those, not re-registration.
  /// - `token_endpoint_auth_method` — the OP's echoed value is what drives the
  ///   credentials, and a response the manager cannot run as is already caught
  ///   by the conversion check on the read path.
  static String _clientRegistrationFingerprintOf(
    OidcClientRegistrationRequest effectiveRequest,
  ) {
    final json = effectiveRequest.toMap();
    List<String>? sorted(Iterable<Object?>? values) => values == null
        ? null
        : (values.map((e) => e.toString()).toList()..sort());
    List<String>? sortedUris(Iterable<Object?>? values) => values == null
        ? null
        : (values
              .map(
                (e) => _canonicalRedirectUriForComparison(
                  e is Uri ? e : Uri.parse(e.toString()),
                ),
              )
              .toList()
            ..sort());
    return jsonEncode({
      'redirect_uris': sortedUris(json['redirect_uris'] as List?),
      'post_logout_redirect_uris': sortedUris(
        json['post_logout_redirect_uris'] as List?,
      ),
      'scope': sorted(
        (json[OidcConstants_AuthParameters.scope] as String?)?.split(' '),
      ),
      'grant_types': sorted(json['grant_types'] as List?),
      'response_types': sorted(json['response_types'] as List?),
      'application_type': json['application_type'] as String?,
    });
  }

  /// The staleness fingerprint of the registration request this manager would
  /// send to [metadata]'s provider right now.
  ///
  /// Invokes [OidcDynamicClientRegistrationSettings.buildRequest] exactly once;
  /// the value it is compared against is not recomputed but read back from the
  /// store, where it was written at registration time.
  @visibleForTesting
  static String buildClientRegistrationFingerprint(
    OidcUserManagerSettings settings,
    OidcProviderMetadata metadata,
  ) {
    final dcr = settings.dynamicClientRegistration;
    if (dcr == null) {
      throw const OidcException(
        'Cannot fingerprint a client registration: '
        '`OidcUserManagerSettings.dynamicClientRegistration` is null.',
      );
    }
    return _clientRegistrationFingerprintOf(
      _applyClientRegistrationDefaults(
        dcr.buildRequest(metadata),
        settings,
        dcr,
      ),
    );
  }

  OidcClientRegistrationResponse? _clientRegistration;

  /// The `registered_for` fingerprint of [_clientRegistration]'s record: the
  /// digest of the request the client was ISSUED for. Null when DCR is off, or
  /// when the record in use was written without one.
  String? _clientRegistrationFingerprint;

  /// The registration that the [store] should have. A write that may make the
  /// store start over writes it again.
  ///
  /// It differs from [_clientRegistration] after [forgetClientRegistration], and
  /// while an update is being stored.
  ({OidcClientRegistrationResponse response, String fingerprint})?
  _storedClientRegistration;

  /// The RFC 7591 §3.2.1 registration this manager is running as — restored
  /// from the store or issued during [init]. Null when
  /// [OidcUserManagerSettings.dynamicClientRegistration] is disabled.
  ///
  /// Carries `registration_client_uri` / `registration_access_token` for RFC
  /// 7592 client management. Prefer [updateClientRegistration] /
  /// [readClientRegistration] over driving [OidcEndpoints] with these directly:
  /// those adopt AND persist a `client_secret` or `registration_access_token`
  /// the OP rotates in its response, which a direct [OidcEndpoints] call
  /// leaves the manager and the store unaware of.
  ///
  /// It is resolved once by [init] and only ever moves afterwards through
  /// [updateClientRegistration] / [readClientRegistration], which keep the same
  /// `client_id` and swap in the OP's rotated credentials.
  OidcClientRegistrationResponse? get clientRegistration => _clientRegistration;

  /// The store key under which the client registration of [issuer] is kept.
  @protected
  String clientRegistrationStoreKey(Uri issuer) =>
      '$clientRegistrationKeyPrefix$issuer';

  /// The issuer the registration is keyed by. Throws when it cannot be
  /// resolved, rather than risk cross-issuer credential reuse.
  Uri _requireClientRegistrationIssuer() =>
      currentDiscoveryDocument?.issuer ??
      _clientRegistrationIssuerFromDiscoveryUri() ??
      logAndThrow(
        'Dynamic client registration is enabled but neither the discovery '
        "document's `issuer` nor an issuer derivable from discoveryDocumentUri "
        'is available to key the persisted registration by.',
      );

  /// RFC 7592 §3 members that are bearer credentials for the client
  /// configuration endpoint, not protocol values.
  static const _managementCredentialMembers = {
    'registration_access_token',
    'registration_client_uri',
  };

  /// The issuer implied by [discoveryDocumentUri], or null.
  ///
  /// The fallback must yield the ISSUER, never the discovery URL itself. The
  /// write path always runs with [currentDiscoveryDocument] loaded, so it keys
  /// on the issuer; a caller that runs before init -- [forgetClientRegistration]
  /// is the one that matters -- would otherwise key on
  /// `https://op/.well-known/openid-configuration` and address a record that
  /// was never written there, removing nothing and reporting success.
  ///
  /// Returns null rather than guessing when the URL is not the §4.1 shape:
  /// deleting under a key the write path would never produce is worse than
  /// saying the issuer is unknown.
  Uri? _clientRegistrationIssuerFromDiscoveryUri() {
    final uri = discoveryDocumentUri;
    if (uri == null) {
      return null;
    }
    return OidcUtils.getIssuerFromOpenIdConfigWellKnownUri(uri);
  }

  /// Swaps in the registered identity: sets [clientRegistration] and
  /// [clientCredentials].
  ///
  /// Only ever called with credentials that were already derived by
  /// [clientCredentialsForRegistration] — the conversion is a validation step
  /// that must happen (and be able to fail) BEFORE anything is stored or
  /// swapped, so it is not repeated here.
  void _applyClientRegistration(
    OidcClientRegistrationResponse response, {
    required OidcClientAuthentication credentials,
    required String? fingerprint,
  }) {
    clientCredentials = credentials;
    _clientRegistration = response;
    _clientMissing = false;
    _clientRegistrationFingerprint = fingerprint;
  }

  /// Converts a registration [response] into the credentials this manager would
  /// run as, rejecting one this platform must not accept.
  ///
  /// On web the client MUST be public. A `client_secret` — and the long-lived
  /// RFC 7592 `registration_access_token` beside it — would land in
  /// `localStorage`. `OidcDefaultStore` encrypts it there by default, but any
  /// injected script can have the browser decrypt it
  /// (OAuth 2.0 for Browser-Based Apps §6.1: browser-based apps "are considered
  /// public clients" and cannot keep a secret). Refusing loudly beats storing
  /// it: the app can then register a public client, or move the confidential
  /// client behind a backend.
  @protected
  OidcClientAuthentication clientCredentialsForRegistration(
    OidcClientRegistrationResponse response,
  ) {
    if (isWeb && response.clientSecret != null) {
      logAndThrow(
        'The provider issued a client_secret to a web client. A browser app '
        'cannot keep one: it would be persisted in localStorage, readable by '
        'any injected script (OAuth 2.0 for Browser-Based Apps §6.1). Register '
        'a public client instead (the manager already asks for '
        'token_endpoint_auth_method "none" on web), or keep the confidential '
        'client on a backend.',
      );
    }
    final credentials = OidcClientAuthentication.fromRegistrationResponse(
      response,
      preferredMethod:
          settings.dynamicClientRegistration?.preferredTokenEndpointAuthMethod,
    );
    // A registration the OP answered with an mTLS method is just as unusable
    // in a browser as a configured one (see the check at the top of [init]).
    ensureClientAuthenticationSupported(credentials);
    return credentials;
  }

  /// Whether [response]'s issued `client_secret` is past its expiry.
  ///
  /// RFC 7591 §3.2.1: `client_secret_expires_at` of 0 means the secret NEVER
  /// expires. [OidcClientRegistrationResponse.clientSecretExpiresAt] maps that
  /// same 0 to the Unix epoch, which is always in the past — so the
  /// never-expires case MUST be excluded before the comparison, or every such
  /// client would look expired on every launch.
  bool _clientSecretHasExpired(OidcClientRegistrationResponse response) {
    if (response.clientSecretNeverExpires) {
      return false;
    }
    final expiresAt = response.clientSecretExpiresAt;
    return expiresAt != null && expiresAt.isBefore(clock.now().toUtc());
  }

  /// The scope this client is actually REGISTERED for, falling back to
  /// [OidcUserManagerSettings.scope] when dynamic registration is off or the OP
  /// echoed nothing back.
  ///
  /// RFC 7591 §3.2.1 lets the authorization server replace any requested
  /// metadata with values it considers suitable and tells clients to check the
  /// response, so a `scope` the OP narrowed at registration time is what later
  /// requests must ask for — keep asking for the original set and the very
  /// first authorization request fails.
  @protected
  List<String> get effectiveScope {
    final registered = _clientRegistration?.scope;
    if (registered == null) {
      return settings.scope;
    }
    final values = registered.split(' ').where((e) => e.isNotEmpty).toList();
    return values.isEmpty ? settings.scope : values;
  }

  /// The redirect uri this client is actually REGISTERED for (same RFC 7591
  /// §3.2.1 substitution rule as [effectiveScope]).
  ///
  /// [OidcUserManagerSettings.redirectUri] wins whenever the OP registered it,
  /// so apps that register several uris keep the one they configured; only a
  /// server that substituted something else redirects this to its value.
  ///
  /// The match is RFC 8252 §7.3 loopback-port-insensitive: a desktop app whose
  /// loopback listener binds an ephemeral port would otherwise never match the
  /// port it registered with, and this would send the authorization request to
  /// a port nothing is listening on. The uri returned is still the CONFIGURED
  /// one, so the live port is what the OP redirects to — which §7.3 requires
  /// the OP to allow.
  @protected
  Uri get effectiveRedirectUri {
    final registered = _clientRegistration?.redirectUris;
    if (registered == null || registered.isEmpty) {
      return settings.redirectUri;
    }
    return _registersUri(registered, settings.redirectUri)
        ? settings.redirectUri
        : registered.first;
  }

  /// Whether [registered] contains [candidate], comparing loopback `http` uris
  /// without their port (RFC 8252 §7.3) and everything else verbatim (RFC 3986
  /// §6.2.1 Simple String Comparison).
  static bool _registersUri(List<Uri> registered, Uri candidate) {
    final wanted = _canonicalRedirectUriForComparison(candidate);
    return registered.any(
      (e) => _canonicalRedirectUriForComparison(e) == wanted,
    );
  }

  /// The post-logout redirect uri this client is actually REGISTERED for (same
  /// RFC 7591 §3.2.1 substitution rule as [effectiveRedirectUri]).
  ///
  /// OpenID Connect RP-Initiated Logout 1.0 §3 requires the
  /// `post_logout_redirect_uri` sent to the `end_session_endpoint` to have been
  /// registered, so an OP that normalised what it registered rejects every
  /// end-session request built from the raw setting.
  ///
  /// Null stays null: RP-Initiated Logout 1.0 §2 makes the parameter OPTIONAL,
  /// and an app that configured none is asking for no return trip — inventing
  /// one from the registration would turn its logout into a state-carrying
  /// flow that waits for a redirect back.
  @protected
  Uri? get effectivePostLogoutRedirectUri {
    final configured = settings.postLogoutRedirectUri;
    if (configured == null) {
      return null;
    }
    final registered = _clientRegistration?.postLogoutRedirectUris;
    if (registered == null || registered.isEmpty) {
      return configured;
    }
    return _registersUri(registered, configured)
        ? configured
        : registered.first;
  }

  /// Reads + validates the persisted record for [issuer], returning it together
  /// with why (if at all) it is stale, or null when there is nothing usable.
  ///
  /// This method NEVER mutates the store. Every failure — an unreadable store,
  /// an unparseable value, a record with no `client_id`, one that cannot become
  /// [OidcClientAuthentication] — degrades to the same thing: a CACHE MISS that
  /// leaves the key exactly as it was. Three consequences, all deliberate:
  ///
  /// - An unreadable store is not an empty store. An Android
  ///   `KeyPermanentlyInvalidatedException` after a biometric re-enrolment, or
  ///   an iOS keychain still locked at a background launch, must not be
  ///   answered by deleting the only copy of the `client_id` and of the RFC
  ///   7592 §3 `registration_access_token`. That would permanently orphan the
  ///   OP-side client to fix a condition that clears on its own.
  /// - Deleting before a replacement exists turns one failed POST (an offline
  ///   launch) into a permanently lost registration. The replacement overwrites
  ///   the same key when — and only when — it arrives.
  /// - It is what makes the ONE-remove-call-site invariant true: the only
  ///   deletion in the whole DCR path is [forgetClientRegistration], which an
  ///   app calls explicitly.
  Future<_OidcCachedClientRegistration?> _readCachedClientRegistration(
    Uri issuer,
    OidcProviderMetadata metadata,
  ) async {
    final key = clientRegistrationStoreKey(issuer);
    final String? raw;
    try {
      raw = await _readSecure(
        () => store.get(
          OidcStoreNamespace.secureTokens,
          key: key,
          managerId: id,
        ),
      );
    } on Object catch (e, st) {
      _logStoreFailure(
        'The client registration at key: $key could not be READ (a locked '
        'keychain, an invalidated key). Leaving the key untouched — an '
        'unreadable store is not an empty one.',
        e,
        st,
      );
      return null;
    }
    if (raw == null) {
      return null;
    }
    final OidcClientRegistrationResponse response;
    final String? issuedFor;
    try {
      final record = jsonDecode(raw) as Map<String, dynamic>;
      response = OidcClientRegistrationResponse.fromJson(
        record[_recordResponseMember] as Map<String, dynamic>,
      );
      issuedFor = record[_recordFingerprintMember] as String?;
    } on Object catch (e, st) {
      logger.warning(
        'Found a client registration record at key: $key, but '
        "couldn't parse it. Registering anew; the bad value is left in place "
        'and will be overwritten by the replacement.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      return null;
    }
    if (response.clientId == null) {
      logger.warning(
        'The client registration record at key: $key has no client_id; '
        'registering anew.',
      );
      return null;
    }
    final OidcClientAuthentication credentials;
    try {
      credentials = clientCredentialsForRegistration(response);
    } on Object catch (e, st) {
      logger.warning(
        'The client registration record at key: $key cannot be converted into '
        'client credentials; registering anew.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      return null;
    }
    _storedClientRegistration = (
      response: response,
      fingerprint: issuedFor ?? '',
    );
    if (_clientSecretHasExpired(response)) {
      logger.info(
        'The client registration record at key: $key has an expired '
        'client_secret; registering anew.',
      );
      return (
        response: response,
        credentials: credentials,
        fingerprint: issuedFor,
        staleness: _OidcClientRegistrationStaleness.secretExpired,
      );
    }
    // The OP registered this client for the `redirect_uris` / `scope` (and the
    // grant/response types, and the application_type) that were current when it
    // was issued. An app update that changes any of them leaves this client
    // authenticating against OP-side values it will now be rejected for — a
    // permanent `invalid_redirect_uri` with no path back. Re-registering costs
    // one POST; silently running as a stale client costs the whole login.
    final expectedFingerprint = buildClientRegistrationFingerprint(
      settings,
      metadata,
    );
    if (issuedFor != expectedFingerprint) {
      logger.info(
        'The client registration record at key: $key was issued for different '
        'metadata (redirect uris / post logout redirect uris / scope / grant '
        'types / response types / application type); registering anew.',
      );
      return (
        response: response,
        credentials: credentials,
        fingerprint: issuedFor,
        staleness: _OidcClientRegistrationStaleness.superseded,
      );
    }
    return (
      response: response,
      credentials: credentials,
      fingerprint: issuedFor,
      staleness: _OidcClientRegistrationStaleness.current,
    );
  }

  /// Ensures [clientCredentials] are the dynamically-registered ones, reusing
  /// the persisted record when one is still usable and registering at the
  /// discovery document's `registration_endpoint` otherwise. No-op when DCR is
  /// disabled. Requires [currentDiscoveryDocument] to be loaded.
  ///
  /// Runs at most ONCE per manager: [init] is memoized and this returns
  /// immediately once a registration is applied. The identity resolved here is
  /// served to every later request. However, after a rotation via
  /// [updateClientRegistration] / [readClientRegistration], later requests use
  /// credentials composed from the registration in hand (never the store):
  /// returned members win; only `client_id`, `registration_access_token`,
  /// `registration_client_uri` and, unless the client became public,
  /// `client_secret` (with its `client_secret_expires_at`) are carried over
  /// when omitted; any other omitted member is dropped.
  ///
  /// ## Non-goals
  ///
  /// Each of these is a capability the manager deliberately does not AUTOMATE.
  /// None of them is unavailable to apps: [updateClientRegistration] and
  /// [readClientRegistration] drive RFC 7592 §2.2 / §2.1 on the manager's own
  /// registration (adopting and persisting rotated credentials), the rest of
  /// the RFC 7592 surface ships as explicit calls on [OidcEndpoints], and
  /// [clientRegistration] hands over the `registration_client_uri` and
  /// `registration_access_token` they need.
  ///
  /// - **No automatic mid-session `client_secret` rotation.** RFC 7592 App.
  ///   A.1: "the authorization server decides the frequency of the credential
  ///   rotation and not the client" — the §2.1 read is an OP-driven
  ///   affordance, not a client obligation, and an OP that conformantly
  ///   returns the registration verbatim leaves a client-driven rotation loop
  ///   with nothing to make progress on. Against an OP that DOES rotate on a
  ///   schedule the session breaks at expiry with a typed failure; the app's
  ///   handler is [readClientRegistration] (which persists what it reads), or
  ///   [forgetClientRegistration] followed by a fresh `init()`.
  /// - **No automatic re-registration when the OP disowns the client.** RFC
  ///   6749 §5.2 makes `invalid_client` three-way ambiguous ("unknown client,
  ///   no client authentication included, or unsupported authentication
  ///   method") and OpenID Connect Registration §4.4 forbids the 404 that would
  ///   disambiguate it, so there is no reliable trigger to automate on. The
  ///   app's handler is `catch` → [forgetClientRegistration] → retry, or
  ///   [OidcEndpoints.registerClient] driven directly.
  /// - **No automatic RFC 7592 `PUT`/`DELETE`, and no orphan tracking or
  ///   reaping.** RFC 7591 §5 assigns cleanup of registered-but-unused clients
  ///   to the authorization server. An app that wants to edit its own OP-side
  ///   client calls [updateClientRegistration] (RFC 7592 §2.2 — NOT
  ///   [OidcEndpoints.updateClientConfiguration] directly, whose rotated
  ///   credentials the manager would never learn of); one that wants to retire
  ///   it calls [OidcEndpoints.deleteClientConfiguration] (§2.3) before
  ///   [forgetClientRegistration].
  ///
  /// Every one of those would need DURABLE control state — a retry budget, an
  /// attempt counter, a rejection verdict, a generation number, a ledger of
  /// minted clients — and every such measure can be destroyed or reset by the
  /// very action it gates. There is none here: the store holds exactly one
  /// immutable record per issuer and nothing else, which is what
  /// `test/dcr_invariants_test.dart` counts.
  ///
  /// If a budget or guard is ever added, the SCOPE it is keyed on MUST be a
  /// digest of the material the gated action would change, so that a
  /// no-progress action yields the SAME scope and the guard stays armed. A
  /// guard keyed on something the gated action rewrites is a live-lock.
  ///
  /// When the store can't be read, nothing is registered, because that would
  /// replace a registration that may still be there. The manager then has no
  /// client until the store can be read again or the user signs in.
  @protected
  Future<void> ensureClientRegistration() =>
      _resolveClientRegistration(registerWhenUnreadable: false);

  /// Whether start-up went on without a client registration, because the
  /// stored one could not be read. Until there is one, no request may be sent:
  /// [clientCredentials] still holds the ones the manager was built with.
  bool _clientMissing = false;

  /// [clientCredentials], for a request that no sign-in prepared.
  OidcClientAuthentication get _requestCredentials => _clientMissing
      ? logAndThrow(
          'There is no client registration to send this request with, because '
          'the secure store could not be read. Call restoreSession() later, or '
          'let the user sign in.',
        )
      : clientCredentials;

  /// Settles when the last call of [_resolveClientRegistration] has.
  Future<void> _registrationTail = Future<void>.value();

  /// [ensureClientRegistration], one call at a time: two sign-ins at once must
  /// not register two clients.
  Future<void> _resolveClientRegistration({
    required bool registerWhenUnreadable,
  }) async {
    final previous = _registrationTail;
    final done = Completer<void>();
    _registrationTail = done.future;
    await previous;
    try {
      await _loadOrRegisterClient(
        registerWhenUnreadable: registerWhenUnreadable,
      );
    } finally {
      done.complete();
    }
  }

  Future<void> _loadOrRegisterClient({
    required bool registerWhenUnreadable,
  }) async {
    final dcr = settings.dynamicClientRegistration;
    if (dcr == null) {
      return;
    }
    if (_clientRegistration != null) {
      return;
    }
    final issuer = _requireClientRegistrationIssuer();
    final metadata = _requireDiscoveryDocumentForRegistration();
    final cached = await _readCachedClientRegistration(issuer, metadata);
    if (cached != null &&
        cached.staleness == _OidcClientRegistrationStaleness.current) {
      _applyClientRegistration(
        cached.response,
        credentials: cached.credentials,
        fingerprint: cached.fingerprint,
      );
      return;
    }
    if (_secureStoreUnreadable && !registerWhenUnreadable) {
      _clientMissing = true;
      return;
    }
    await _registerClient(
      dcr: dcr,
      issuer: issuer,
      metadata: metadata,
      // A superseded registration is still a WORKING credential, so it is what
      // this launch keeps running as if the replacement cannot be obtained. An
      // expired secret is not (the OP retired it), so it is never a fallback.
      fallback: cached?.staleness == _OidcClientRegistrationStaleness.superseded
          ? cached
          : null,
    );
  }

  /// Registers a NEW client at the provider's `registration_endpoint` and makes
  /// it this manager's identity, ignoring whatever is persisted.
  ///
  /// The three steps are deliberately distinct and ordered:
  ///
  /// 1. CONVERT — a response the manager cannot run as (no `client_id`,
  ///    `private_key_jwt`, an unknown method, a `client_secret` on web) throws
  ///    here, before anything is stored or swapped, so it can never become a
  ///    poisoned cache entry that the next [init] replays.
  /// 2. PERSIST — overwriting the previous entry at the same key, so there is
  ///    no window in which neither the old nor the new registration exists.
  /// 3. APPLY — only once the write landed. RFC 7591 registration is NOT
  ///    idempotent: running as a client whose identity could not be written
  ///    down means every later launch mints another one at the OP, unbounded
  ///    and invisible. Failing loudly is the only honest outcome.
  ///
  /// [fallback] is the still-working registration this launch keeps using when
  /// the POST itself cannot be completed (an offline launch, a 5xx). It covers
  /// ONLY that transport failure: a response that arrives but cannot be
  /// converted, or that cannot be persisted, is a real error and is thrown.
  Future<void> _registerClient({
    required OidcDynamicClientRegistrationSettings dcr,
    required Uri issuer,
    required OidcProviderMetadata metadata,
    required _OidcCachedClientRegistration? fallback,
  }) async {
    // Routed through the mTLS alias choke point like every other direct
    // request: the client certificate lives in [httpClient], which this POST
    // also uses, so an OP that aliases `registration_endpoint` (e.g. FAPI /
    // open-banking DCR, which requires mTLS there) gets it on the alias host.
    final endpoint = resolveEndpoint(
      metadata,
      OidcConstants_ProviderMetadata.registrationEndpoint,
    );
    if (endpoint == null) {
      logAndThrow(
        'Dynamic client registration is enabled but the provider at '
        '"$issuer" advertises no `registration_endpoint` in its discovery '
        'document. Either disable '
        '`OidcUserManagerSettings.dynamicClientRegistration`, or supply the '
        'endpoint via `OidcUserManagerSettings.metadataSeed`.',
        extra: {
          OidcConstants_Exception.discoveryDocumentUri: discoveryDocumentUri
              ?.toString(),
        },
      );
    }
    final request = _applyClientRegistrationDefaults(
      dcr.buildRequest(metadata),
      settings,
      dcr,
    );
    if (isWeb) {
      // RFC 7591 §2: an omitted `token_endpoint_auth_method` means
      // `client_secret_basic`, i.e. a CONFIDENTIAL client. A browser app is a
      // public client (OAuth 2.0 for Browser-Based Apps §6.1) and has nowhere
      // to keep a secret, so ask for `none` unless the app said otherwise.
      request.tokenEndpointAuthMethod ??=
          OidcConstants_ClientAuthenticationMethods.none;
    }
    // The fingerprint is taken from the request that is about to be SENT, not
    // recomputed later: it must describe what the OP actually registered this
    // client for.
    final fingerprint = _clientRegistrationFingerprintOf(request);
    final OidcClientRegistrationResponse response;
    try {
      response = await OidcEndpoints.registerClient(
        registrationEndpoint: endpoint,
        request: request,
        initialAccessToken: dcr.initialAccessToken,
        client: requestClient,
        headers: dcr.extraHeaders,
      );
    } on Object catch (e, st) {
      if (fallback == null) {
        rethrow;
      }
      logger.warning(
        'Registering a replacement client at "$endpoint" failed; keeping the '
        'previously-issued registration (client_id '
        '"${fallback.response.clientId}") for this session and retrying on a '
        'later launch.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      _applyClientRegistration(
        fallback.response,
        credentials: fallback.credentials,
        fingerprint: fallback.fingerprint,
      );
      return;
    }
    final credentials = clientCredentialsForRegistration(response);
    await _persistClientRegistration(
      issuer,
      response,
      fingerprint: fingerprint,
    );
    _applyClientRegistration(
      response,
      credentials: credentials,
      fingerprint: fingerprint,
    );
  }

  /// The resolved discovery document, which dynamic client registration always
  /// needs (to build the request against, and to key the registration by).
  OidcProviderMetadata _requireDiscoveryDocumentForRegistration() =>
      currentDiscoveryDocument ??
      logAndThrow(
        'Dynamic client registration is enabled but the discovery document '
        'has not been resolved yet; `ensureDiscoveryDocument()` must run '
        'first.',
      );

  /// Serializes the ONE immutable record persisted per issuer: the RFC 7591
  /// §3.2.1 response (composed from the registration in hand — never the
  /// store — when rotated via [updateClientRegistration] /
  /// [readClientRegistration]: returned members win; only `client_id`,
  /// `registration_access_token`, `registration_client_uri` and, unless the
  /// client became public, `client_secret` (with its
  /// `client_secret_expires_at`) are carried over when omitted; any other
  /// omitted member is dropped), plus the staleness fingerprint of the
  /// request it was ISSUED FOR.
  ///
  /// Both members are written together, in one value, under one key, from
  /// values already in hand — never merged onto, incremented from, or otherwise
  /// derived from what the store currently holds. That is invariant 2 (no
  /// read-modify-write), and it is why [OidcStore] having no compare-and-set
  /// primitive is not a hazard here: a racing writer can only replace the whole
  /// record with another whole record, and a torn write can only produce
  /// garbage that the read path treats as a cache miss.
  ///
  /// Nothing else may join it. A counter, a latch, a rejection verdict, a
  /// generation number or a ledger of minted clients would be durable control
  /// state that the action it gates can reset — the defect this design exists
  /// to make unstateable.
  @visibleForTesting
  static String encodeClientRegistrationRecord(
    OidcClientRegistrationResponse response, {
    required String fingerprint,
    bool redactManagementCredentials = false,
  }) => jsonEncode({
    _recordResponseMember: redactManagementCredentials
        ? (Map<String, dynamic>.of(response.src)
            ..removeWhere((k, _) => _managementCredentialMembers.contains(k)))
        : response.src,
    _recordFingerprintMember: fingerprint,
  });

  /// What is stored for the client that [issuer] registered, by its key.
  Map<String, String> _clientRegistrationRecord(
    Uri issuer,
    OidcClientRegistrationResponse response, {
    required String fingerprint,
  }) => {
    clientRegistrationStoreKey(issuer): encodeClientRegistrationRecord(
      response,
      fingerprint: fingerprint,
      // The web guard refuses an issued client_secret, but the RFC 7592
      // members are bearer credentials for the same client. On web
      // `secureTokens` is localStorage. The default store encrypts it, but an
      // injected script can have the browser decrypt it, read them and take
      // over the registration.
      // Refusing them costs RFC 7592 management on web, which the manager
      // does not automate anyway -- the app calls OidcEndpoints directly
      // and can hold the token itself if it accepts that risk.
      redactManagementCredentials: isWeb,
    ),
  };

  /// Persists the record for [issuer]. The only write of the registration key,
  /// but for [_writeSession], which stores the same record again.
  ///
  /// A store that cannot take the write (a locked keychain, a full disk) throws
  /// a typed [OidcException] rather than passing the raw platform error up: the
  /// caller must not apply a registration it could not record. RFC 7591
  /// registration is not idempotent, so running as an identity that was never
  /// written down mints another OP-side client on every launch.
  Future<void> _persistClientRegistration(
    Uri issuer,
    OidcClientRegistrationResponse response, {
    required String fingerprint,
  }) async {
    final key = clientRegistrationStoreKey(issuer);
    _storedClientRegistration = (response: response, fingerprint: fingerprint);
    try {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: _clientRegistrationRecord(
          issuer,
          response,
          fingerprint: fingerprint,
        ),
        managerId: id,
      );
      _secureStoreUnreadable = false;
    } on Object catch (e, st) {
      logAndThrow(
        'The client registration issued by "$issuer" (client_id '
        '"${response.clientId}") could not be persisted at key: $key. It is '
        'NOT applied: RFC 7591 registration is not idempotent, so continuing '
        'with an identity that was never written down would mint another '
        'OP-side client on every launch.',
        error: e,
        stackTrace: st,
      );
    }
  }

  /// Deletes the persisted client registration for the current issuer. THE ONLY
  /// REMOVAL of the registration key.
  ///
  /// This is the app's escape hatch out of every non-goal listed on
  /// [ensureClientRegistration]: an OP that rotated the `client_secret` on its
  /// own schedule, one that deleted or disabled the client, one that re-issued
  /// it under a new `client_id`. All of them surface as a typed failure from a
  /// back-channel call; the handler is
  ///
  /// ```dart
  /// // ... catch the OidcException, then:
  /// await manager.forgetClientRegistration();
  /// // build a new manager (init() is memoized) and init() it: the next
  /// // init registers a fresh client.
  /// ```
  ///
  /// Call [OidcEndpoints.deleteClientConfiguration] (RFC 7592 §2.3) with
  /// [clientRegistration]'s `registration_client_uri` /
  /// `registration_access_token` FIRST if the OP-side client should be retired
  /// too — this only forgets it locally, and RFC 7591 §5 leaves cleanup of a
  /// registered-but-unused client to the authorization server.
  ///
  /// Deliberately NOT called by [forgetUser]: the registration is app-instance
  /// identity, not user identity.
  ///
  /// It touches the STORE only. The identity this manager is already running as
  /// is left exactly as it is, because a manager whose `clientCredentials` were
  /// swapped out mid-session would have no valid identity to fall back to —
  /// [init] is memoized and the constructor seed is long gone. Forgetting is
  /// therefore a decision about the NEXT launch, and that is the only state it
  /// changes.
  Future<void> forgetClientRegistration() async {
    final key = clientRegistrationStoreKey(_requireClientRegistrationIssuer());
    _storedClientRegistration = null;
    await store.remove(
      OidcStoreNamespace.secureTokens,
      key: key,
      managerId: id,
    );
  }

  /// Tail of the serialized RFC 7592 management calls. See
  /// [_serializeClientManagement].
  Future<void> _clientManagementTail = Future<void>.value();

  /// Runs [action] after every previously-queued RFC 7592 management call has
  /// settled.
  ///
  /// RFC 7592 §2.2 lets each response rotate the `registration_access_token`,
  /// after which "the client MUST immediately discard" the old one. Two calls
  /// racing on the same token would leave the loser presenting a token the
  /// winner just retired, so the second call must start from the registration
  /// the first one adopted.
  Future<T> _serializeClientManagement<T>(Future<T> Function() action) {
    final result = _clientManagementTail.then((_) => action());
    _clientManagementTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Updates this manager's OWN dynamically-registered client in place (RFC
  /// 7592 §2.2) and adopts whatever credentials the OP rotates in the
  /// response — in memory AND in the persisted record.
  ///
  /// The request starts from [OidcClientRegistrationResponse.toUpdateRequest]
  /// of [clientRegistration] — §2.2 requires the PUT to carry every member "as
  /// returned to the client from a previous registration, read, or update
  /// operation", since values replace rather than augment — and [edit] may
  /// change it before it is sent (mutate and return the same instance, or
  /// return a new one). The `client_id` must survive the edit: §2.2 requires
  /// it, and it must match the client being updated.
  ///
  /// ## Rotation
  ///
  /// §2.2: "If the authorization server includes a new client secret and/or
  /// registration access token in its response, the client MUST immediately
  /// discard its previous client secret and/or registration access token." So
  /// the response is adopted as the new registration, with the members it
  /// omits (`registration_access_token`, `registration_client_uri`, and the
  /// `client_secret` unless the client became public) carried over from the
  /// registration in hand. RFC 7592 §3 makes the first two REQUIRED in the
  /// response, but an OP that leaves them out is far likelier to have not
  /// rotated them than to have revoked them, and dropping them would orphan
  /// the OP-side client.
  ///
  /// The adopted registration is persisted through the same single write as a
  /// fresh registration, keeping the `registered_for` fingerprint the record
  /// was ISSUED for: an update edits the same client, it does not change what
  /// this app build asks to be registered for. So a later launch restores the
  /// rotated credentials and does not re-register. (An update that changes a
  /// fingerprinted member — `redirect_uris`, `scope`, … — therefore does NOT
  /// change what the next launch compares against; change the settings, not
  /// the OP-side client, to move what the app is registered for.)
  ///
  /// If the store cannot take the write, the manager STILL switches to the
  /// adopted credentials — the old ones are dead per §2.2, so keeping them
  /// would break every later request — and a typed [OidcException] is thrown
  /// so the app knows the next launch will restore the pre-update record.
  ///
  /// Throws a typed [OidcException], with nothing sent, when dynamic client
  /// registration is disabled, before [init], or when [clientRegistration]
  /// carries no `registration_client_uri` / `registration_access_token` (an OP
  /// that does not support RFC 7592, or a record restored on web, where those
  /// members are never persisted). A response naming a different `client_id`,
  /// or one this platform cannot run as (see
  /// [clientCredentialsForRegistration]), is refused before anything is stored
  /// or swapped.
  ///
  /// Calls are serialized with [readClientRegistration], so each one presents
  /// the token the previous one adopted.
  Future<OidcClientRegistrationResponse> updateClientRegistration({
    OidcClientRegistrationRequest Function(
      OidcClientRegistrationRequest request,
    )?
    edit,
    Map<String, String>? headers,
  }) => _serializeClientManagement(() async {
    ensureInit();
    await _requireSecureStore();
    final current = _requireManagedClientRegistration();
    final registrationClientUri = _requireRegistrationClientUri(current);
    final registrationAccessToken = _requireRegistrationAccessToken(current);
    final base = current.toUpdateRequest();
    final request = edit == null ? base : edit(base);
    final sentClientId = request.toMap()['client_id'];
    if (sentClientId != current.clientId) {
      logAndThrow(
        'An RFC 7592 §2.2 update must carry the client_id of the client being '
        'updated ("${current.clientId}"), but the edited request carries '
        '"$sentClientId". Nothing was sent.',
      );
    }
    final response = await OidcEndpoints.updateClientConfiguration(
      registrationClientUri: registrationClientUri,
      registrationAccessToken: registrationAccessToken,
      request: request,
      client: requestClient,
      headers: headers,
    );
    return _adoptManagedClientRegistration(current, response);
  });

  /// Reads this manager's OWN dynamically-registered client (RFC 7592 §2.1)
  /// and adopts the result exactly as [updateClientRegistration] does —
  /// including a `client_secret` or `registration_access_token` the OP rotated
  /// on its own schedule (RFC 7592 App. A.1), which is persisted so the next
  /// launch restores the live credentials instead of the retired ones.
  ///
  /// This is the explicit, app-invoked handler for an OP that rotates
  /// credentials: the manager still never calls it on its own (see the
  /// non-goals on [ensureClientRegistration]). Same preconditions, failure
  /// modes and serialization as [updateClientRegistration].
  Future<OidcClientRegistrationResponse> readClientRegistration({
    Map<String, String>? headers,
  }) => _serializeClientManagement(() async {
    ensureInit();
    await _requireSecureStore();
    final current = _requireManagedClientRegistration();
    final response = await OidcEndpoints.readClientConfiguration(
      registrationClientUri: _requireRegistrationClientUri(current),
      registrationAccessToken: _requireRegistrationAccessToken(current),
      client: requestClient,
      headers: headers,
    );
    return _adoptManagedClientRegistration(current, response);
  });

  OidcClientRegistrationResponse _requireManagedClientRegistration() {
    ensureInit();
    if (settings.dynamicClientRegistration == null) {
      logAndThrow(
        'RFC 7592 client management through the manager needs '
        '`OidcUserManagerSettings.dynamicClientRegistration`: without it there '
        'is no registration for the manager to manage. Call OidcEndpoints '
        'directly for a client registered out of band.',
      );
    }
    return _clientRegistration ??
        logAndThrow(
          'No client registration has been resolved for this manager.',
        );
  }

  Uri _requireRegistrationClientUri(OidcClientRegistrationResponse current) =>
      current.registrationClientUri ??
      logAndThrow(
        'The client registration (client_id "${current.clientId}") carries no '
        'RFC 7592 `registration_client_uri`: the provider does not support '
        'client management, or the record was restored on web, where the '
        'management members are never persisted.',
      );

  String _requireRegistrationAccessToken(
    OidcClientRegistrationResponse current,
  ) =>
      current.registrationAccessToken ??
      logAndThrow(
        'The client registration (client_id "${current.clientId}") carries no '
        'RFC 7592 `registration_access_token`: the provider does not support '
        'client management, or the record was restored on web, where the '
        'management members are never persisted.',
      );

  /// Adopts an RFC 7592 §2.1 / §2.2 [response] for the registration [current]
  /// as this manager's identity: CONVERT, then PERSIST, then APPLY — with the
  /// one difference from [_registerClient] that APPLY also happens when
  /// PERSIST fails (the old credentials are already dead; see
  /// [updateClientRegistration]).
  ///
  /// The record is composed from values already in hand ([current] and
  /// [response]) — never from the store — so this is not a read-modify-write
  /// of the persisted registration.
  Future<OidcClientRegistrationResponse> _adoptManagedClientRegistration(
    OidcClientRegistrationResponse current,
    OidcClientRegistrationResponse response,
  ) async {
    final returnedClientId = response.clientId;
    if (returnedClientId != null && returnedClientId != current.clientId) {
      logAndThrow(
        'The RFC 7592 client configuration endpoint answered for client_id '
        '"$returnedClientId", but the client being managed is '
        '"${current.clientId}". The response was not adopted.',
      );
    }
    final returned = response.src;
    final becamePublic =
        response.tokenEndpointAuthMethod ==
        OidcConstants_ClientAuthenticationMethods.none;
    final carryOverSecret =
        !returned.containsKey('client_secret') && !becamePublic;
    final merged = OidcClientRegistrationResponse.fromJson({
      for (final member in const [
        'client_id',
        'registration_access_token',
        'registration_client_uri',
      ])
        if (!returned.containsKey(member) && current.src.containsKey(member))
          member: current.src[member],
      if (carryOverSecret) ...{
        if (current.src.containsKey('client_secret'))
          'client_secret': current.src['client_secret'],
        if (!returned.containsKey('client_secret_expires_at') &&
            current.src.containsKey('client_secret_expires_at'))
          'client_secret_expires_at': current.src['client_secret_expires_at'],
      },
      ...returned,
    });
    final credentials = clientCredentialsForRegistration(merged);
    final fingerprint = _clientRegistrationFingerprint;
    try {
      await _persistClientRegistration(
        _requireClientRegistrationIssuer(),
        merged,
        fingerprint: fingerprint ?? '',
      );
    } on Object catch (e, st) {
      _applyClientRegistration(
        merged,
        credentials: credentials,
        fingerprint: fingerprint,
      );
      logAndThrow(
        'The client registration (client_id "${current.clientId}") was updated '
        'by the provider, but the result could not be persisted. The manager '
        'runs as the provider-issued credentials for this session (RFC 7592 '
        '§2.2 retires the previous ones); the next launch will restore the '
        'pre-update record.',
        error: e,
        stackTrace: st,
      );
    }
    _applyClientRegistration(
      merged,
      credentials: credentials,
      fingerprint: fingerprint,
    );
    return merged;
  }

  /// Cache-only counterpart used by the [OidcInitMode.cacheFirst] path (no
  /// network). Returns true when DCR is disabled or a usable persisted
  /// registration was applied; false when the caller must fall back to the
  /// blocking path.
  ///
  /// A stale entry answers false — replacing it needs the network, which this
  /// path does not have — but it is left on disk, so the blocking path can
  /// still fall back to it when the replacement cannot be issued.
  Future<bool> _loadClientRegistrationFromCacheOnly() async {
    if (settings.dynamicClientRegistration == null) {
      return true;
    }
    if (_clientRegistration != null) {
      return true;
    }
    final issuer = _requireClientRegistrationIssuer();
    final cached = await _readCachedClientRegistration(
      issuer,
      _requireDiscoveryDocumentForRegistration(),
    );
    if (cached == null ||
        cached.staleness != _OidcClientRegistrationStaleness.current) {
      return false;
    }
    _applyClientRegistration(
      cached.response,
      credentials: cached.credentials,
      fingerprint: cached.fingerprint,
    );
    return true;
  }

  /// Merges [OidcUserManagerSettings.metadataSeed] UNDER [doc] (doc members
  /// override the seed),
  /// matching oidc-client-ts `metadataSeed` semantics. No-op when no seed is set
  /// or when using an eagerly-supplied document (that path is a full override).
  OidcProviderMetadata _applyMetadataSeed(OidcProviderMetadata doc) {
    final seed = settings.metadataSeed;
    // The eager (non-`.lazy`) constructor path is a full override; the seed only
    // augments a fetched/cached document (discoveryDocumentUri != null).
    if (seed == null || discoveryDocumentUri == null) {
      return doc;
    }
    return OidcProviderMetadata.fromJson({...seed.src, ...doc.src});
  }

  /// Parses a persisted discovery document [OidcProviderMetadata] from [raw],
  /// removing the stored key on a parse failure. Returns `null` when [raw] is
  /// null or unparseable.
  Future<OidcProviderMetadata?> _parseCachedDiscovery(
    String key,
    String? raw,
  ) async {
    if (raw == null) {
      return null;
    }
    try {
      return OidcProviderMetadata.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on Object catch (e, st) {
      logger.warning(
        "Found a cached discovery document at key: $key, but couldn't parse it.\n"
        'Removing the bad key now.\n'
        'cached document: $raw',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      await store
          .remove(
            OidcStoreNamespace.discoveryDocument,
            key: key,
            managerId: id,
          )
          .onError((error, stackTrace) => null);
      return null;
    }
  }

  /// Loads the discovery document from the [OidcStore] only (no network),
  /// applying [OidcUserManagerSettings.metadataSeed] and issuer validation.
  /// Returns `true` when a usable document is available (either eagerly-supplied
  /// or cached), `false` otherwise. Used by the [OidcInitMode.cacheFirst] path.
  Future<bool> _loadDiscoveryFromCacheOnly() async {
    if (currentDiscoveryDocument != null) {
      // Eagerly-supplied document.
      _validateCurrentDiscoveryOrForget();
      return true;
    }
    final uri = discoveryDocumentUri;
    if (uri == null) {
      return false;
    }
    final key = uri.toString();
    final cached = await _parseCachedDiscovery(
      key,
      await store.get(
        OidcStoreNamespace.discoveryDocument,
        key: key,
        managerId: id,
      ),
    );
    if (cached == null) {
      return false;
    }
    final seeded = _applyMetadataSeed(cached);
    if (!_cachedDiscoveryIssuerIsAcceptable(seeded)) {
      // Fall back to the blocking path, which fetches (and validates) afresh.
      await _discardCachedDiscovery(key);
      return false;
    }
    currentDiscoveryDocument = seeded;
    return true;
  }

  /// How old the persisted discovery document is, from its fetched-at sidecar.
  ///
  /// Null when the age is unknown: no sidecar, not a number, outside the
  /// [DateTime] range, or in the future. A future time would otherwise keep
  /// the document fresh until the clock got there.
  static Duration? _discoveryAge(String? sidecar) {
    final ms = sidecar == null ? null : int.tryParse(sidecar);
    // DateTime.fromMillisecondsSinceEpoch throws beyond this.
    const limit = 8640000000000000;
    if (ms == null || ms < -limit || ms > limit) {
      return null;
    }
    final age = clock.now().toUtc().difference(
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    );
    return age.isNegative ? null : age;
  }

  /// Returns `true` when the persisted discovery document is older than
  /// [OidcUserManagerSettings.discoveryDocumentMaxAge] (or its age is unknown).
  /// Eagerly-supplied documents (no [discoveryDocumentUri]) are never stale.
  Future<bool> _isDiscoveryStale() async {
    final uri = discoveryDocumentUri;
    if (uri == null) {
      return false;
    }
    final maxAge = settings.discoveryDocumentMaxAge;
    if (maxAge <= Duration.zero) {
      return true;
    }
    final sidecar = await store.get(
      OidcStoreNamespace.discoveryDocument,
      key: '$uri$discoveryFetchedAtSuffix',
      managerId: id,
    );
    final age = _discoveryAge(sidecar);
    return age == null || age > maxAge;
  }

  /// Background (cache-first) discovery refresh: re-fetches from the network
  /// only when the persisted document is stale, keeping the cached document as
  /// an offline fallback on failure.
  Future<void> _refreshDiscoveryInBackgroundIfStale() async {
    final uri = discoveryDocumentUri;
    if (uri == null) {
      return;
    }
    if (!await _isDiscoveryStale()) {
      return;
    }
    try {
      await _fetchAndApplyDiscovery(uri, fallback: currentDiscoveryDocument);
    } on OidcException catch (e, st) {
      // A rejected refresh (issuer mismatch, failed signed metadata) is
      // treated like an unreachable network: the previously validated
      // [currentDiscoveryDocument] and the key store built from it stay in
      // place, and the caller still re-verifies the restored session against
      // them. Propagating would skip that re-verification and leave the
      // locally-restored, unverified user signed in.
      logger.warning(
        'cache-first init: the refreshed discovery document was rejected; '
        'keeping the previously validated one.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      return;
    }
    // A refreshed document may advertise a new jwks_uri.
    setupKeyStore();
  }

  /// Fetches the discovery document from the network for [uri], verifies signed
  /// metadata (when enabled), validates the issuer, persists the document with a
  /// fresh fetched-at timestamp, and applies
  /// [OidcUserManagerSettings.metadataSeed] in memory.
  ///
  /// The fetched document is checked in a local and only becomes
  /// [currentDiscoveryDocument] once it has passed every check, so a rejected
  /// document is never readable by anything else (key store, endpoints,
  /// refresh). On rejection this throws and leaves [currentDiscoveryDocument]
  /// as it was.
  ///
  /// On a network failure [fallback] (a cached document) is used instead when
  /// present, after the same issuer check; only when there is no fallback does
  /// this throw.
  Future<void> _fetchAndApplyDiscovery(
    Uri uri, {
    OidcProviderMetadata? fallback,
  }) async {
    final key = uri.toString();
    OidcProviderMetadata fetchedDoc;
    try {
      fetchedDoc = await OidcEndpoints.getProviderMetadata(
        uri,
        client: requestClient,
      );
    } on Object catch (e, st) {
      //maybe there is no internet.
      if (fallback == null) {
        logAndThrow(
          "Couldn't fetch the discoveryDocument",
          error: e,
          stackTrace: st,
          extra: {
            OidcConstants_Exception.discoveryDocumentUri: uri,
          },
        );
      }
      // Keep the cached document as an offline fallback (do NOT re-persist or
      // refresh its timestamp — it stays as stale as it really is). Still
      // issuer-validate it: a poisoned cache must never be trusted, even
      // offline.
      try {
        _validateDiscoveryIssuer(fallback);
      } on Object {
        if (identical(currentDiscoveryDocument, fallback)) {
          currentDiscoveryDocument = null;
        }
        rethrow;
      }
      currentDiscoveryDocument = _applyMetadataSeed(fallback);
      return;
    }

    // RFC 8414 §2.1/§3.2: when enabled, verify the document's `signed_metadata`
    // JWT (if present) and merge its verified claims OVER the plain JSON BEFORE
    // issuer-validation and persistence, so a signed-metadata issuer change is
    // still issuer-validated and only a verified+validated document is cached.
    if (settings.verifySignedMetadata &&
        fetchedDoc.src.containsKey(
          OidcConstants_ProviderMetadata.signedMetadata,
        )) {
      try {
        fetchedDoc = await OidcEndpoints.verifyAndMergeSignedMetadata(
          metadata: fetchedDoc,
          expectedIssuer:
              settings.expectedIssuer ??
              OidcUtils.getIssuerFromOpenIdConfigWellKnownUri(uri),
          allowedAlgorithms:
              settings.allowedSignedMetadataAlgorithms ??
              fetchedDoc.idTokenSigningAlgValuesSupported,
          cacheStore: store,
          client: requestClient,
          jwksCacheMaxAge: settings.jwksCacheMaxAge,
        );
      } on OidcException catch (e, st) {
        // Always fail-closed: refuse to use the document. There is no
        // unverified-fallback opt-out (mirrors id_token handling).
        logAndThrow(
          'Failed to verify the discovery `signed_metadata` JWT '
          '(RFC 8414 §2.1); refusing to use the document.',
          error: e,
          stackTrace: st,
          extra: {
            OidcConstants_Exception.discoveryDocumentUri: uri,
          },
        );
      }
    }

    // Validate the final document BEFORE persisting or publishing it, so a
    // mismatched/poisoned document is never written to the store nor used.
    _validateDiscoveryIssuer(fetchedDoc);

    // Persist the raw fetched document + a fresh fetched-at timestamp together
    // (mirrors OidcJwksStoreLoader). Only reached on a successful fetch, so the
    // TTL timestamp never advances while serving a stale offline copy.
    try {
      await store.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: {
          key: jsonEncode(fetchedDoc.src),
          '$key$discoveryFetchedAtSuffix': clock
              .now()
              .toUtc()
              .millisecondsSinceEpoch
              .toString(),
        },
        managerId: id,
      );
    } on Object catch (e, st) {
      _logStoreFailure(
        'Storing the discovery document failed; it is used anyway.',
        e,
        st,
      );
    }

    // Apply the seed in memory AFTER persistence so the seed is never baked
    // into the cache (fetched/cached values still override it).
    currentDiscoveryDocument = _applyMetadataSeed(fetchedDoc);
  }

  /// First gets the cached discoveryDocument if any
  /// (based on discoveryDocumentUri).
  ///
  /// Then tries to get it from the network, unless a cached document exists and
  /// is still within [OidcUserManagerSettings.discoveryDocumentMaxAge] (in which
  /// case the network fetch is skipped).
  @protected
  Future<void> ensureDiscoveryDocument() async {
    final uri = discoveryDocumentUri;

    if (currentDiscoveryDocument != null) {
      // An eagerly-supplied discoveryDocument (eager constructor, where
      // discoveryDocumentUri is null) is still validated against
      // `settings.expectedIssuer`.
      _validateCurrentDiscoveryOrForget();
      return;
    }

    if (uri == null) {
      logAndThrow(
        'Impossible case of no discoveryDocument and no discoveryDocumentUri',
      );
    }
    final key = uri.toString();
    final cachedValues = await store.getMany(
      OidcStoreNamespace.discoveryDocument,
      keys: {key, '$key$discoveryFetchedAtSuffix'},
      managerId: id,
    );
    final cachedMetadata = await _parseCachedDiscovery(
      key,
      cachedValues[key],
    );
    // The cached document is only the offline fallback for the network fetch;
    // it is not published as [currentDiscoveryDocument] until it is validated.
    var fallback = cachedMetadata;

    // TTL cache: within `discoveryDocumentMaxAge`, skip the network fetch and
    // use the cached document (matching the JWKS loader's timestamp scheme).
    if (cachedMetadata != null &&
        settings.discoveryDocumentMaxAge > Duration.zero) {
      final age = _discoveryAge(
        cachedValues['$key$discoveryFetchedAtSuffix'],
      );
      if (age != null && age <= settings.discoveryDocumentMaxAge) {
        final seeded = _applyMetadataSeed(cachedMetadata);
        if (_cachedDiscoveryIssuerIsAcceptable(seeded)) {
          currentDiscoveryDocument = seeded;
          return;
        }
        await _discardCachedDiscovery(key);
        fallback = null;
      }
    }

    await _fetchAndApplyDiscovery(uri, fallback: fallback);
  }

  /// OIDC Discovery 1.0 §4.3 / RFC 8414 §3.3: the discovery document's `issuer`
  /// MUST be identical to the issuer used to fetch it, and "if these values
  /// are not identical, the data contained in the response MUST NOT be used".
  ///
  /// Checks [document] (not yet published as [currentDiscoveryDocument]).
  /// Controlled by [OidcUserManagerSettings.strictIssuerValidation]: when
  /// `true` (the default), a mismatch (or a missing `issuer`) throws; callers
  /// run this before the document is persisted or assigned, so a rejected
  /// document is never used. When `false`, it is only logged as a warning and
  /// the document is still used.
  void _validateDiscoveryIssuer(OidcProviderMetadata document) {
    final problem = _discoveryIssuerProblem(document);
    if (problem == null) {
      return;
    }
    if (settings.strictIssuerValidation) {
      logAndThrow(
        '$problem. The document was not used. If this provider legitimately '
        'advertises a different issuer (e.g. Azure AD B2C), set '
        '`OidcUserManagerSettings.expectedIssuer` to it; '
        '`strictIssuerValidation: false` disables the check.',
        extra: {
          OidcConstants_Exception.discoveryDocumentUri: discoveryDocumentUri,
        },
      );
    }
    logger.warning(
      '$problem; strictIssuerValidation is disabled so the document is being '
      'used anyway.',
    );
  }

  /// [_validateDiscoveryIssuer] for the already-assigned (eagerly-supplied)
  /// [currentDiscoveryDocument]: on rejection it is forgotten before the
  /// exception propagates, so nothing can be built from it afterwards.
  void _validateCurrentDiscoveryOrForget() {
    try {
      _validateDiscoveryIssuer(currentDiscoveryDocument!);
    } on Object {
      currentDiscoveryDocument = null;
      rethrow;
    }
  }

  /// The [_validateDiscoveryIssuer] check for a document read back from the
  /// [store]. Instead of throwing, returns `false` when the cached document
  /// fails a strict check, so the caller can discard it and fetch a fresh one:
  /// a document cached before the check applied (or by an older release with a
  /// laxer default) must not lock the manager out of a provider that has since
  /// been fixed. The fresh document is validated in turn.
  bool _cachedDiscoveryIssuerIsAcceptable(OidcProviderMetadata document) {
    final problem = _discoveryIssuerProblem(document);
    if (problem == null) {
      return true;
    }
    if (!settings.strictIssuerValidation) {
      logger.warning(
        '$problem; strictIssuerValidation is disabled so the cached document '
        'is being used anyway.',
      );
      return true;
    }
    logger.warning(
      '$problem. Discarding the cached discovery document and fetching it '
      'again.',
    );
    return false;
  }

  /// Removes the cached discovery document (and its fetched-at timestamp) for
  /// [key] and forgets the in-memory copy.
  Future<void> _discardCachedDiscovery(String key) async {
    currentDiscoveryDocument = null;
    await store
        .removeMany(
          OidcStoreNamespace.discoveryDocument,
          keys: {key, '$key$discoveryFetchedAtSuffix'},
          managerId: id,
        )
        .onError((error, stackTrace) => null);
  }

  /// Returns why [document]'s `issuer` is unacceptable, or
  /// `null` when it is acceptable (or there is nothing to compare it with).
  ///
  /// The expected issuer is [OidcUserManagerSettings.expectedIssuer] when set;
  /// otherwise it is derived from [discoveryDocumentUri] (either well-known
  /// layout, see [OidcUtils.getIssuerFromWellKnownUri]). The comparison is
  /// [OidcUtils.discoveryIssuerMatches], which only relaxes "identical" where
  /// the derived issuer has lost information (a trailing `/`) or the provider
  /// serves Entra's documented `{tenantid}` template.
  String? _discoveryIssuerProblem(OidcProviderMetadata document) {
    final uri = discoveryDocumentUri;
    final pinned = settings.expectedIssuer;
    final expected =
        pinned ??
        (uri == null ? null : OidcUtils.getIssuerFromWellKnownUri(uri));

    if (expected == null) {
      if (uri == null) {
        // A caller-supplied document: there is no fetch to check it against,
        // so it is trusted as supplied unless `expectedIssuer` pins one.
        logger.fine(
          'Eagerly-supplied discovery document and no `expectedIssuer`; '
          'skipping the §4.3 issuer check.',
        );
      } else if (settings.strictIssuerValidation) {
        logger.warning(
          'strictIssuerValidation is enabled but no expected issuer could be '
          'determined (no `expectedIssuer` was set and the custom discovery '
          'URL ${OidcInternalUtilities.redactUriForLog(uri)} could not be '
          'inverted); skipping the §4.3 issuer check. '
          'Set `expectedIssuer` to enable it.',
        );
      }
      return null;
    }

    final actual = document.issuer;
    if (actual == null) {
      return 'Discovery document is missing the required `issuer` member '
          '(OIDC Discovery §3 / RFC 8414 §2)';
    }
    if (OidcUtils.discoveryIssuerMatches(
      expected,
      actual,
      expectedWasDerived: pinned == null,
    )) {
      return null;
    }
    return 'Issuer mismatch (OIDC Discovery §4.3 / RFC 8414 §3.3): discovery '
        'issuer ($actual) != expected issuer ($expected)';
  }

  /// Loads and verifies the tokens.
  ///
  /// When [forceRebuild] is `true`, the user is rebuilt from scratch (verifying
  /// the id_token signature) rather than replacing the token on the current
  /// user — used by cache-first background revalidation, whose surfaced user was
  /// restored locally without verification, and for a session that another tab
  /// saved, which may be somebody else's.
  @protected
  Future<void> loadCachedTokens({bool forceRebuild = false}) =>
      _loadStoredSession(forceRebuild: forceRebuild);

  /// The work of [loadCachedTokens]. It starts over when another tab changes the
  /// stored session meanwhile, and signs in whoever's session is stored then.
  ///
  /// [onUnused] gets a session that is kept without being used, instead of the
  /// app. With [userMayStay], the user of before may stay then.
  Future<void> _loadStoredSession({
    required bool forceRebuild,
    void Function(_UnusedSession session)? onUnused,
    bool userMayStay = false,
  }) async {
    try {
      await _loadUntilUnchanged(
        forceRebuild: forceRebuild,
        onUnused: onUnused,
        userMayStay: userMayStay,
      );
    } finally {
      // A refresh may have begun it before its user turned out unusable.
      _endOfflineModeOfNobody();
      if (_retryAfterStart case final retry?) {
        // The user of before stays then, and gets the retry instead.
        final token = currentUser?.token;
        if (token != null && token.refreshToken != null) {
          _scheduleOfflineRetry(token, retry.delay);
        } else {
          exitOfflineMode(networkRestored: false, newToken: null);
        }
      }
    }
  }

  Future<void> _loadUntilUnchanged({
    required bool forceRebuild,
    required void Function(_UnusedSession session)? onUnused,
    required bool userMayStay,
  }) async {
    // Nobody is signed in when the app hears that the session is kept. So the
    // user that the cache-first start restored is signed out here, and not once
    // the check has ended: an app's override may take its time after this.
    void report(_UnusedSession session) {
      _retractUnverifiedUser();
      _reportKept(session);
    }

    final pass = _attempt;
    final isFirst = pass != null && _loadsUnderWay.add(pass);
    var rebuild = forceRebuild;
    try {
      while (true) {
        final watch = _StoreWatch();
        try {
          await runZoned(
            () => _loadStoredSessionOnce(
              forceRebuild: rebuild,
              onUnused: onUnused ?? report,
              userMayStay: userMayStay,
            ),
            zoneValues: {_watchKey: watch},
          );
        } finally {
          watch.active = false;
        }
        if (watch.lost == null) {
          return;
        }
        // It may be somebody else's.
        rebuild = true;
      }
    } finally {
      if (isFirst) {
        _loadsUnderWay.remove(pass);
      }
    }
  }

  Future<void> _loadStoredSessionOnce({
    required bool forceRebuild,
    required void Function(_UnusedSession session) onUnused,
    required bool userMayStay,
  }) async {
    final usedKeys = <String>{
      OidcConstants_Store.currentToken,
      OidcConstants_Store.currentUserAttributes,
      OidcConstants_Store.currentUserInfo,
    };

    // The user whose session this is: none, or the one cache-first restored.
    final userAtStart = currentUser;

    final Map<String, String> tokens;
    try {
      tokens = await _readSecure(
        () => store.getMany(
          OidcStoreNamespace.secureTokens,
          keys: usedKeys,
          managerId: id,
        ),
      );
      if (_clientMissing && tokens[OidcConstants_Store.currentToken] != null) {
        // Checked as another client, the session would be deleted.
        await ensureClientRegistration();
        if (_clientMissing) {
          throw const OidcException('There is no client registration.');
        }
      }
    } on Object catch (e, st) {
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (_overtaken || !identical(currentUser, userAtStart)) {
        return;
      }
      _logStoreFailure(
        'Reading the stored session failed. It is kept and nobody is signed '
        'in with it.',
        e,
        st,
      );
      onUnused((
        kept: OidcStoredSessionKeptEvent.now(
          reason: _secureStoreUnreadable
              ? OidcStoredSessionKeptReason.storeUnavailable
              : OidcStoredSessionKeptReason.checkFailed,
        ),
        error: e,
        rawToken: null,
      ));
      return;
    }
    // Nothing brings a session back that is still being deleted.
    final rawToken = _isSessionEnded
        ? null
        : tokens[OidcConstants_Store.currentToken];
    final rawUserInfo = tokens[OidcConstants_Store.currentUserInfo];
    final rawAttributes = tokens[OidcConstants_Store.currentUserAttributes];
    // Otherwise [keptSession] stands until this pass has an outcome.
    if (rawToken == null) {
      _keptSession = null;
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (_overtaken) {
        return;
      }
      if (_emptyStoreIsSignOut && currentUser != null) {
        _signOutAsInStore();
      }
      _retractUnverifiedUser();
      return;
    }
    _sessionIsStored = true;
    _loadedToken = rawToken;
    if (_attempt case final pass?
        when _savedMeanwhile?.signedIn == pass.signedIn) {
      // Another tab may have saved it instead of the one that this tab saved.
      _savedMeanwhile = (
        values: tokens,
        cleared: pass.cleared,
        signedIn: pass.signedIn,
      );
    }

    // Captured (when available) so the discard branch can consult
    // [OidcUserManagerSettings.shouldRemoveInvalidToken] with the same user +
    // validation errors that were evaluated.
    OidcUser? policyUser;
    var policyErrors = const <Exception>[];
    // The same user, or the one whose ID token can't be checked any more.
    OidcUser? sessionUser;
    OidcToken? storedToken;
    // The user a refresh below published as [currentUser], if any. Retracted
    // again if this load ends up not using the stored session.
    OidcUser? publishedByRefresh;
    // What the app says about the user of this session, once it was asked.
    bool? acceptable;
    var wasAsked = false;
    bool? askApp(OidcUser user, List<Exception> errors) => _askCallback(
      'isLoadedTokenAcceptable',
      () => settings.isLoadedTokenAcceptable?.call(user, errors),
    );
    void retractPublished({OidcUser? inFavorOf}) {
      if (publishedByRefresh != null &&
          identical(currentUser, publishedByRefresh)) {
        inFavorOf == null ? _publishNobody() : _setUser(inFavorOf);
      }
    }

    try {
      final decodedAttributes = rawAttributes == null
          ? null
          : jsonDecode(rawAttributes) as Map<String, dynamic>;
      final decodedUserInfo = rawUserInfo == null
          ? null
          : jsonDecode(rawUserInfo) as Map<String, dynamic>;
      final decodedToken = jsonDecode(rawToken) as Map<String, dynamic>;
      final token = storedToken = OidcToken.fromJson(decodedToken);
      _tokenOfStartUp = token;
      final metadata = discoveryDocument;
      OidcUser? loadedUser;
      try {
        loadedUser = await createUserFromToken(
          token: token,
          // nonce is only checked for new tokens.
          nonce: null,
          attributes: decodedAttributes,
          userInfo: decodedUserInfo,
          metadata: metadata,
          validateAndSave: false,
          ignoreCurrentUser: forceRebuild,
        );
      } on Object catch (error, stackTrace) {
        final unchecked = await _userWithLostKey(
          error,
          stackTrace,
          token: token,
          attributes: decodedAttributes,
          userInfo: decodedUserInfo,
        );
        if (unchecked == null) {
          rethrow;
        }
        // Providers replace their keys, so this says nothing about the session.
        // The refresh token does, and brings an id_token that can be checked.
        sessionUser = unchecked;
        ({Object error, StackTrace stackTrace})? failed;
        loadedUser = publishedByRefresh = await _refreshToken(
          currentUserOverride: unchecked,
          source: OidcTokenRefreshSource.startupLoad,
          // Nobody could ask the app about the stored user, so it is asked about
          // the new one, before that one is signed in.
          isWanted: settings.isLoadedTokenAcceptable == null
              ? null
              : (user, errors) {
                  policyUser = user;
                  policyErrors = errors;
                  try {
                    acceptable = askApp(user, errors);
                    wasAsked = true;
                    return acceptable != false;
                  } on Object catch (e, st) {
                    // The refresh itself hasn't failed.
                    failed = (error: e, stackTrace: st);
                    return false;
                  }
                },
        );
        if (_overtaken) {
          return;
        }
        if (failed case (:final error, :final stackTrace)?) {
          Error.throwWithStackTrace(error, stackTrace);
        }
      }
      if (loadedUser != null) {
        final validationErrors = validateUser(
          user: loadedUser,
          metadata: metadata,
          context: _storedSessionContext,
        );
        policyUser = sessionUser = loadedUser;
        policyErrors = validationErrors;

        // Developer control (#205): let callers override whether the loaded
        // token is acceptable, evaluated with the validation error list BEFORE
        // the default refresh / discard policy. `null` keeps current behavior.
        if (!wasAsked) {
          acceptable = askApp(loadedUser, validationErrors);
        }
        if (acceptable == true) {
          // Explicitly accepted: surface the loaded user as-is, skipping the
          // refresh / userinfo round-trips. It waits as [_validateAndSaveUser]
          // does.
          while (_otherSessionChange != null) {
            await _otherSessionChange;
          }
          if (_sessionEnded) {
            return;
          }
          await saveUser(loadedUser);
          if (!_overtaken) {
            _publishUser(loadedUser);
          }
          return;
        }
        if (acceptable == false) {
          // Explicitly rejected: fall through to the discard branch.
          loadedUser = null;
        } else {
          final idTokenNeedsRefresh = validationErrors
              .whereType<JoseException>()
              .any((element) => element.message.startsWith('JWT expired'));

          if (publishedByRefresh == null &&
              token.refreshToken != null &&
              (idTokenNeedsRefresh || token.isAccessTokenExpired())) {
            // #120: _refreshToken owns the failure signalling and offline
            // handling for this path now. Passing source: startupLoad makes the
            // single OidcTokenRefreshFailedEvent it emits carry the correct
            // source, and its internal handleOfflineEligibleFailure is the
            // single offline-handling pass. A failure that offline mode absorbs
            // returns the cached [loadedUser] (so we continue with cached
            // state); a terminal / offline-disabled failure rethrows to the
            // outer catch below, which then consults shouldRemoveInvalidToken
            // (#205). This removes the previous double-signal (two events + two
            // offline-handling passes) per startup refresh failure.
            final refreshedUser = await _refreshToken(
              currentUserOverride: loadedUser,
              source: OidcTokenRefreshSource.startupLoad,
              isStoredUserUsable: _isUsable(validationErrors),
            );
            if (_overtaken) {
              return;
            }
            if (refreshedUser != null) {
              loadedUser = refreshedUser;
              publishedByRefresh = refreshedUser;
            }
          }
          // [loadedUser] is provably non-null here (this branch is only entered
          // with a non-null user and only ever reassigns it to a non-null
          // refreshed user), so it is passed directly to validation.
          loadedUser = await validateAndSaveUser(
            user: loadedUser,
            metadata: metadata,
            // The (possibly just refreshed) stored session. A refresh that kept
            // the id_token recorded that in the token, so its at_hash is not
            // compared with the new access_token here either.
            context: _storedSessionContext,
            // #302: this validates a resumed (already-established) session, so a
            // UserInfo 401 from a revoked access token should trigger the
            // recover-via-refresh + typed-event reaction.
            reactToUserInfoUnauthorized: true,
          );
        }
      }

      if (loadedUser == null) {
        if (_overtaken) {
          return;
        }
        logAndThrow(
          'Found a cached token, but the user could not be created or validated',
        );
      }
    } on Object catch (error, st) {
      var keep = _reasonToKeep(error);
      if (sessionUser?.token.refreshToken case final held?
          when _isInvalidGrant(error)) {
        await _waitForOpenRefreshes(held);
        final latest = _latestRefreshToken(held);
        if (latest != held && _currentUserHolds(latest)) {
          // Another refresh of this manager used the refresh token first, and
          // has renewed the session.
          return;
        }
      }
      final newer =
          keep == null &&
          await _storesNewerSession(
            error,
            held: [
              sessionUser?.token.refreshToken,
              publishedByRefresh?.token.refreshToken,
            ],
            accessToken: sessionUser?.token.accessToken,
          );
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (_overtaken) {
        return;
      }
      if (newer) {
        await _loadStoredSession(
          forceRebuild: true,
          onUnused: (session) {
            retractPublished();
            onUnused(session);
          },
          userMayStay: userMayStay,
        );
        return retractPublished();
      }
      // Developer control (#205): let callers override the keep/discard
      // decision. `null` keeps the default. A session whose keys could not be
      // checked or that could not be saved is not put to the callback.
      final writeFailed = oidcIsMarked(_sessionWriteErrors, error);
      if (writeFailed) {
        _logStoreFailure(
          'Saving the stored session failed. It is kept and nobody is signed '
          'in with it.',
          error,
          st,
        );
      }
      final undecided =
          writeFailed ||
          _failedCallback(error) != null ||
          error is OidcKeySetUnavailableException ||
          oidcIsMarked(oidcKeysNotCurrent, error);
      bool? answer;
      if (policyUser case final user? when !undecided) {
        try {
          answer = _askCallback(
            'shouldRemoveInvalidToken',
            () => settings.shouldRemoveInvalidToken?.call(user, policyErrors),
          );
        } on Object catch (e) {
          keep = _reasonToKeep(e);
        }
      }
      // Only a definite answer removes the session. With offline auth on, that
      // is the provider's `invalid_grant` and no failed check of the session.
      final removeByDefault =
          keep == null &&
          (!settings.supportOfflineAuth || _isInvalidGrant(error));
      // A user some other flow signed in meanwhile is not this session.
      final ownsUser =
          currentUser == null ||
          identical(currentUser, userAtStart) ||
          identical(currentUser, publishedByRefresh);
      // #468: the stored session failed revalidation, so no user may stay
      // signed in with it, removed or kept. This path owns that decision
      // (validateAndSaveUser never touches the session), so it retracts the
      // user a refresh above published. Only that exact object.
      if (answer ?? removeByDefault) {
        final own =
            publishedByRefresh?.token ??
            sessionUser?.token ??
            _readToken(rawToken);
        await _changeSession(() async {
          if (!_overtaken) {
            // Now, because the removal forgets which ones were replaced.
            final line = _refreshTokensOf(own);
            await _removeStoredSession(
              keys: usedKeys,
              user: ownsUser ? currentUser : null,
              rawToken: rawToken,
              isReplaced: () async {
                // This may still go on when the pass has ended.
                var isOther = false;
                try {
                  final stored = (await _readBeforeWrite(
                    usedKeys,
                  ))[OidcConstants_Store.currentToken];
                  isOther =
                      _compareStored(
                        stored,
                        line: line,
                        user: sessionUser,
                        held: own,
                      ) !=
                      _StoredSession.own;
                  _noteStored(stored, line: line, user: sessionUser, held: own);
                } on Object catch (e, st) {
                  _logStoreFailure(
                    'Reading the store before a removal failed.',
                    e,
                    st,
                  );
                }
                return isOther || _overtaken;
              },
            );
          }
        });
        if (!_overtaken) {
          _retractUnverifiedUser();
        }
        retractPublished();
      } else if (ownsUser) {
        final unused = (
          kept: keep ?? _keptAlthoughRejected(error),
          error: error,
          rawToken: rawToken,
        );
        retractPublished(
          inFavorOf: switch (userAtStart) {
            final user? when userMayStay && _mayKeepUser(user, unused) => user,
            _ => null,
          },
        );
        onUnused(unused);
      }
    } finally {
      if (identical(_tokenOfStartUp, storedToken) &&
          !(storedToken?.isAccessTokenExpired() ?? false)) {
        _tokenOfStartUp = null;
      }
    }
  }

  /// The stored token while [loadCachedTokens] checks its session, and after
  /// that if its access token had expired by then. Its id_token decides whether
  /// the user is signed in, so the expiry of its access token signs nobody out.
  OidcToken? _tokenOfStartUp;

  static const _storedSessionContext = OidcIdTokenValidationContext(
    source: OidcIdTokenSource.storedSession,
  );

  /// Loads the current state, and checks if it has a result.
  ///
  /// if this returns `true`, a result has been found, and there is no need to
  /// load cached tokens.
  ///
  /// A sign-in that failed is no such result. It is reported (see
  /// [failedRedirectSignIn]) and not thrown.
  @protected
  Future<bool> loadStateResult() async => _finishRedirects(
    await _storedResults(),
    _finishStoredSignIn,
    // The sign-ins began before this start, so a sign-out made since the start
    // came later.
    now: _attempt?.number ?? ++_lastNumber,
  );

  /// Finishes the sign-ins and sign-outs in [newestFirst], which came back by
  /// redirect, until one of them has decided who is signed in. Returns whether
  /// one has. [signIn] finishes a sign-in.
  ///
  /// The older ones are removed then, so that a later start doesn't bring them
  /// back.
  Future<bool> _finishRedirects(
    List<_RedirectResult> newestFirst,
    Future<OidcUser?> Function(OidcAuthorizeState state, Uri response) signIn, {
    required int now,
  }) async {
    var waits = false;
    for (final (index, (:state, :response)) in newestFirst.indexed) {
      if (_isDisposed) {
        // The rest is left to the next manager.
        break;
      }
      final _RedirectOutcome outcome;
      switch (state) {
        case OidcAuthorizeState() when waits:
          // It must not come before a newer one.
          _waitingSignIns[state.id] = state;
          continue;
        case OidcAuthorizeState():
          outcome = await _finishRedirectSignIn(
            state,
            () => signIn(state, response),
            number: _numberFor(state, now),
          );
        case OidcEndSessionState():
          outcome = await _finishStoredSignOut(state);
        default:
          continue;
      }
      switch (outcome) {
        case _RedirectOutcome.failed:
          continue;
        case _RedirectOutcome.waits:
          waits = true;
        case _RedirectOutcome.taken:
          // Whoever has it goes on with the older ones, or removes them.
          return false;
        case _RedirectOutcome.done:
          for (final it in newestFirst.skip(index + 1)) {
            _dropSignIn(it.state.id);
          }
          return true;
      }
    }
    return false;
  }

  /// The [results], newest request first. Of two that began at the same moment,
  /// the one that came last is first.
  static List<_RedirectResult> _newestFirst(List<_RedirectResult> results) {
    final sorted = results.indexed.toList()
      ..sort((a, b) {
        final byTime = b.$2.state.createdAt.compareTo(a.$2.state.createdAt);
        return byTime != 0 ? byTime : b.$1.compareTo(a.$1);
      });
    return [for (final (_, result) in sorted) result];
  }

  /// The stored answers for this manager, newest request first. Those whose
  /// state is unreadable or stale are removed. With [only], it looks at no
  /// others.
  Future<List<_RedirectResult>> _storedResults({Set<String>? only}) async {
    final results = <_RedirectResult>[];
    final statesWithResponses = await store.getStatesWithResponses();
    for (final entry in statesWithResponses.entries) {
      if (only != null && !only.contains(entry.key)) {
        continue;
      }
      final (stateData: stateDataRaw, stateResponse: stateResponseRaw) =
          entry.value;

      final stateResponseUrl = Uri.tryParse(stateResponseRaw);
      if (stateResponseUrl == null) {
        continue;
      }

      final OidcState stateData;
      try {
        stateData = OidcState.fromStorageString(stateDataRaw);
      } on Object catch (e, st) {
        // An unreadable state can never complete a flow, and one bad entry
        // must not stop init() or hide the valid results behind it. The raw
        // value is not logged: it may hold secrets.
        logger.warning(
          'Dropping an unreadable stored state.',
          e.runtimeType,
          st,
        );
        // Detached: init() never waits on housekeeping.
        unawaited(_removeStoredState(entry.key, reason: 'unreadable'));
        continue;
      }
      if (stateData.managerId != id) {
        continue; // this state is not for this manager.
      }
      if (stateData.id != entry.key) {
        // Everything of a flow is stored under its id, so this one is damaged.
        unawaited(_removeStoredState(entry.key, reason: 'unreadable'));
        continue;
      }
      if (stateData.createdAt.isBefore(
        clock.now().toUtc().subtract(_staleStateAge),
      )) {
        // Abandoned flow: the background stale sweep would remove it, but it
        // may not have finished (or may have lost the race) by the time init()
        // reads here, and an old error redirect is no news any more. Remove it
        // here with the sweep's own cutoff and ordering, detached so a slow or
        // hanging store cannot stall init(). The state key is unique to that
        // old flow, so this cannot touch a flow started later, and a second
        // removal by the sweep is an idempotent no-op.
        unawaited(_removeStoredState(entry.key, reason: 'stale'));
        continue;
      }
      results.add((state: stateData, response: stateResponseUrl));
    }
    return _newestFirst(results);
  }

  /// Signs in with [response], the stored answer to the sign-in [state].
  Future<OidcUser?> _finishStoredSignIn(
    OidcAuthorizeState state,
    Uri response,
  ) async {
    final parsed = await _parseEarlierResponse(
      response,
      state: state.id,
      responseMode: state.responseMode,
      mayBeAnsweredAgain: true,
    );
    if (_overtaken || _isReplaced) {
      // Signed out, or in by another call. The code stays unused.
      await _dropOwnState(state.id);
      return null;
    }
    await _readAhead(state.id);
    return _useEarlierResponse(parsed);
  }

  /// Finishes the sign-out [state], whose answer is stored.
  Future<_RedirectOutcome> _finishStoredSignOut(
    OidcEndSessionState state,
  ) async {
    if (await store.getStateData(state.id) == null) {
      return _RedirectOutcome.taken;
    }
    // The redirect page stores a response only under a state this app stored,
    // so the key already says which sign-out came back. The URL is not read:
    // nothing in it may stop the sign-out from completing.
    final resp = OidcEndSessionResponse.fromJson({
      OidcConstants_AuthParameters.state: state.id,
    });
    final clearedBefore = _clearedCount;
    // The logout() was called on the page before this one. Whoever has signed in
    // on this one did so later.
    final logout = _OpenLogout(
      began: state.createdAt,
      number: _initSettled ? _newestSignIn : 0,
      cameBack: true,
    );
    try {
      await _endLogout(
        logout,
        () => handleEndSessionResponse(result: resp),
      );
    } on Object catch (e, st) {
      // Counted before the store is touched: unchanged means the sign-out never
      // happened, so this is some other error.
      if (_clearedCount == clearedBefore) {
        if (await store.getStateData(state.id) == null) {
          // Another tab has finished it since the check above.
          return _RedirectOutcome.taken;
        }
        rethrow;
      }
      _logStoreFailure(
        'Signed out, but the store failed to remove the session; a token may '
        'still be on disk.',
        e,
        st,
      );
    } finally {
      // The earlier page may have refreshed or have been closed before it could
      // revoke them. Not awaited: init() has to go on.
      unawaited(_revokeEnded(logout, discoveryDocument));
    }
    return _RedirectOutcome.done;
  }

  /// The sign-ins that came back by redirect but can't be finished yet, by their
  /// `state`: the store can't be read, or there is no client registration. Their
  /// answers stay where they are, so the next start finds them too.
  final Map<String, OidcAuthorizeState> _waitingSignIns = {};

  /// Tries the [_waitingSignIns] again, if the store can be read now. Returns
  /// whether one of them has signed a user in. One that has waited for longer
  /// than states are kept has failed.
  Future<bool> _finishWaitingSignIns() async {
    final limit = clock.now().subtract(_staleStateAge);
    for (final state in _waitingSignIns.values.toList()) {
      if (state.createdAt.isBefore(limit)) {
        _dropSignIn(state.id);
        _reportFailedSignIn(
          const OidcException(
            'The store could not be read for so long that the sign-in expired.',
          ),
          StackTrace.current,
          isTemporary: true,
        );
      }
    }
    if (_waitingSignIns.isEmpty || !await _secureStoreReadable()) {
      return false;
    }
    if (_clientMissing) {
      try {
        await ensureClientRegistration();
      } on Object catch (e) {
        logger.warning(
          'A sign-in goes on waiting for the client registration '
          '(${e.runtimeType}).',
        );
        return false;
      }
    }
    // Only these. The answer of a sign-in that is open in a popup is stored for
    // a moment too, and the call that waits for it uses it.
    final waiting = _waitingSignIns.keys.toSet();
    if (await _finishInterruptedSignIns()) {
      return true;
    }
    final now = _attempt?.number ?? ++_lastNumber;
    final List<_RedirectResult> results;
    try {
      results = await _storedResults(only: waiting);
    } on Object catch (e, st) {
      _logStoreFailure('Reading the answers to sign-ins failed.', e, st);
      return false;
    }
    return _finishRedirects(results, _finishStoredSignIn, now: now);
  }

  /// Removes the [_waitingSignIns] that began [before] a sign-out or a newer
  /// sign-in. A later start must not undo that. Never throws, and nobody waits
  /// for the store.
  void _dropWaitingSignIns({required DateTime before}) => [
    for (final state in _waitingSignIns.values)
      if (_beganBefore(before, state)) state.id,
  ].forEach(_dropSignIn);

  /// Removes everything of the sign-in or sign-out [state], which came back by
  /// redirect and isn't to be finished any more. Never throws, and nobody waits
  /// for the store.
  void _dropSignIn(String state) => unawaited(_removeSignIn(state));

  /// [_dropSignIn], for a caller that waits for the store.
  Future<void> _removeSignIn(String state) async {
    _waitingSignIns.remove(state);
    await Future.wait([
      _forgetAtPlatform({state}),
      _removeStoredState(state, reason: 'replaced'),
    ]);
  }

  /// What [_readAhead] has read, by `state`.
  final Map<String, ({String state, String? codeVerifier})> _hasReadAhead = {};

  /// Reads what is stored for the sign-in [state] before anything of it is used
  /// up, for [handleSuccessfulAuthResponse]. It isn't read a second time, because
  /// that could fail when it is too late.
  ///
  /// Throws [_SignInWaits] when the store fails, and [_RedirectTaken] when the
  /// state is gone.
  Future<void> _readAhead(String state) async {
    final String? codeVerifier;
    final String? stateData;
    try {
      codeVerifier = await _readSecure(() => store.getStateCodeVerifier(state));
      // Last, so that a tab that was faster is noticed.
      stateData = await store.getStateData(state);
    } on Object catch (e, st) {
      _logStoreFailure(
        'A sign-in came back, but its state cannot be read. It waits.',
        e,
        st,
      );
      throw const _SignInWaits();
    }
    if (stateData == null) {
      throw const _RedirectTaken();
    }
    _hasReadAhead[state] = (state: stateData, codeVerifier: codeVerifier);
  }

  /// Runs [signIn], which finishes the sign-in [state] that came back by
  /// redirect, as the attempt [number].
  ///
  /// Never throws: no call of the app is waiting for it, so a failure is
  /// reported as an [OidcRedirectSignInFailedEvent]. When it can't be finished
  /// yet, it goes to the [_waitingSignIns].
  Future<_RedirectOutcome> _finishRedirectSignIn(
    OidcAuthorizeState state,
    Future<OidcUser?> Function() signIn, {
    required int number,
  }) async {
    if (_providerLogouts.any(_namesNoSession)) {
      // There will be nothing to compare, so its code stays unused.
      await _endByProvider(state.id);
      return _RedirectOutcome.failed;
    }
    _waitingSignIns.remove(state.id);
    final began = _storedAt(state);
    final rejection = _Rejection();
    // Whether a sign-out or a newer sign-in has ended it. Then it doesn't wait
    // any more, and there is no failure to report.
    bool isEnded() =>
        number <= _newestSignOut ||
        (_olderSignInsEndedBy?.began.isAfter(began) ?? false);
    try {
      if (_clientMissing) {
        // Nothing to finish it with.
        throw const _SignInWaits();
      }
      final user = await runZoned(
        () => _runAttempt(
          () {
            _attempt!
              ..state = state.id
              ..hasAnswer = true
              ..logouts.addAll(_providerLogouts);
            return signIn();
          },
          isSignIn: true,
          number: number,
          began: began,
          cameBack: true,
        ),
        zoneValues: {_rejectionKey: rejection},
      );
      if (user != null) {
        return _RedirectOutcome.done;
      }
      throw OidcException(
        'The sign-in that came back signed nobody in.',
        internalException: rejection.error,
      );
    } on _SignInWaits {
      if (isEnded()) {
        _dropSignIn(state.id);
      } else if (_providerLogouts.isEmpty) {
        _waitingSignIns[state.id] = state;
        return _RedirectOutcome.waits;
      } else {
        // It would need the logout for as long as it waits.
        await _endByProvider(state.id);
      }
    } on _RedirectTaken {
      logger.fine('The answer to a sign-in is taken already.');
      return _RedirectOutcome.taken;
    } on Object catch (e, st) {
      if (_newestSignIn == number) {
        // The app failed after its user was published, so they are signed in.
        logger.severe('The app failed after a sign-in (${e.runtimeType}).');
        return _RedirectOutcome.done;
      }
      if (!isEnded()) {
        _reportFailedSignIn(e, st, isTemporary: _isTemporary(e));
      }
    } finally {
      _hasReadAhead.remove(state.id);
    }
    return _RedirectOutcome.failed;
  }

  /// Ends the sign-in [state], which came back by redirect, because of a logout
  /// by the provider that can't be compared with it.
  Future<void> _endByProvider(String state) async {
    await _removeSignIn(state).timeout(
      _storedStateCleanupBound,
      onTimeout: () =>
          logger.warning('Removing an ended sign-in is taking too long.'),
    );
    _reportFailedSignIn(
      const OidcException(
        'The provider may have ended the session of the sign-in that came back.',
      ),
      StackTrace.current,
      isTemporary: false,
    );
  }

  void _reportFailedSignIn(
    Object error,
    StackTrace stackTrace, {
    required bool isTemporary,
  }) {
    logger.warning('A sign-in that came back failed (${error.runtimeType}).');
    final isSafeToPrint = identical(
      OidcInternalUtilities.errorForLog(error),
      error,
    );
    final failure = OidcRedirectSignInFailedEvent.now(
      // Apps print it, and some errors quote the token or URL they are about.
      error: isSafeToPrint
          ? error
          : OidcException(
              'The sign-in that came back failed.',
              internalException: error,
              internalStackTrace: stackTrace,
            ),
      stackTrace: stackTrace,
      isTemporary: isTemporary,
    );
    _failedRedirectSignIn = failure;
    emitEvent(failure);
  }

  /// Whether what failed a sign-in with [error] may pass by itself.
  bool _isTemporary(Object error) =>
      // First: it is also one of the errors below, but the provider has to
      // change the URL.
      error is! OidcKeySetUrlRefusedException &&
      (error is OidcKeySetUnavailableException ||
          oidcIsMarked(oidcKeysNotCurrent, error) ||
          oidcIsMarked(_sessionWriteErrors, error) ||
          switch (OidcOfflineAuthErrorHandler.categorizeError(error)) {
            OfflineAuthErrorType.networkUnavailable ||
            OfflineAuthErrorType.networkTimeout ||
            OfflineAuthErrorType.serverError => true,
            _ => switch (error) {
              // Such as the keys for a signed answer that couldn't be loaded.
              OidcException(:final internalException?) => _isTemporary(
                internalException,
              ),
              _ => false,
            },
          });

  /// Reads [responseUri], the answer to the sign-in [state] of an earlier page
  /// or an earlier run of the app, which asked for [responseMode].
  ///
  /// Throws when it is an error response or can't be used. The stored state is
  /// removed then.
  ///
  /// With [mayBeAnsweredAgain] an error from the provider removes only the
  /// answer. After a Cancel the browser can go back to the sign-in page, and the
  /// person can still finish there. That second answer is checked like a first
  /// one: it needs this state, the code verifier and the nonce.
  Future<OidcAuthorizeResponse> _parseEarlierResponse(
    Uri responseUri, {
    required String state,
    required String? responseMode,
    bool mayBeAnsweredAgain = false,
  }) async {
    try {
      return await OidcEndpoints.parseAuthorizeResponse(
        responseUri: responseUri,
        // Enables JARM: a signed `response` JWT is verified against the
        // provider keys (never `alg:none`) and its `iss`/`aud`/`exp` are
        // enforced before its inner parameters are used.
        keyStore: keyStore,
        allowedAlgorithms: jarmSigningAlgorithms(discoveryDocument),
        expectedAudience: clientCredentials.clientId,
        jarmExpiryTolerance: settings.expiryTolerance,
        // A request that asked for JARM is held to it here too: the
        // parameters at the location its mode pins must be a JARM
        // response, or the redirect is refused.
        requestedResponseMode: responseMode,
        // RFC 9207: validate `iss` (incl. on error redirects) before the
        // server-error throw; require it when the AS advertises support.
        expectedIssuer: discoveryDocument.issuer,
        requireIss: discoveryDocument
            .authorizationResponseIssParameterSupportedOrDefault,
        // JARM's JWKS fetch goes through the manager's client too.
        client: requestClient,
        // The redirect page or the platform found the sign-in by the state of
        // the response, which for a JARM response is in the unverified JWT.
        // The verified `state` must agree, also for an error response.
        expectedState: state,
      );
    } on Object catch (e) {
      // #507: an error (or otherwise unusable) redirect is consumed by
      // this one read. It is reported once and removed with its state, so it
      // cannot make every later init() throw until clearUnusedStates() ages
      // it out. The success path gets the same cleanup from
      // handleSuccessfulAuthResponse.
      //
      // A storage failure here must not replace the original error, and
      // the state key (the one the stale sweep enumerates) goes last so
      // a failed delete leaves something to retry from.
      //
      // The wait is bounded: after [_storedStateCleanupBound] the
      // original error is rethrown anyway and the unfinished cleanup
      // carries on detached, in the same order.
      await _removeStoredState(
        state,
        reason: 'consumed error response',
        onlyResponse:
            mayBeAnsweredAgain && e is OidcException && e.errorResponse != null,
      ).timeout(
        _storedStateCleanupBound,
        onTimeout: () => logger.warning(
          'Cleaning up the consumed error response is taking too long; '
          'continuing in the background.',
        ),
      );
      rethrow;
    }
  }

  /// Signs in with [response], which [_parseEarlierResponse] has read.
  Future<OidcUser?> _useEarlierResponse(OidcAuthorizeResponse response) =>
      handleSuccessfulAuthResponse(
        response: response,
        grantType: response.code == null
            ? OidcConstants_GrantType.implicit
            : OidcConstants_GrantType.authorizationCode,
        metadata: discoveryDocument,
      );

  /// The sign-ins of this manager that the platform keeps a redirect for, newest
  /// first.
  ///
  /// Only looks: the platform goes on keeping them, so that a start that fails
  /// or ends before it can finish one leaves it to the next. What nobody can
  /// ever finish is forgotten at once. A `state` that this manager doesn't know
  /// is left alone, because it may belong to another manager.
  ///
  /// Never throws: a platform that fails, or doesn't answer in time, counts as
  /// having nothing. The next of the [interruptedRedirectArrivals] looks again.
  Future<List<_RedirectResult>> _interruptedSignIns() async {
    final found = <_RedirectResult>[];
    try {
      final redirects = await interruptedRedirects().timeout(
        _storedStateCleanupBound,
      );
      for (final MapEntry(key: state, value: redirect) in redirects.entries) {
        final raw = await store.getStateData(state);
        final stateData = raw == null ? null : _tryReadState(raw);
        if (stateData == null || stateData.managerId != id) {
          continue;
        }
        if (stateData is OidcAuthorizeState &&
            _isSameEndpoint(stateData.redirectUri, redirect) &&
            !stateData.createdAt.isBefore(
              clock.now().subtract(_staleStateAge),
            )) {
          found.add((state: stateData, response: redirect));
          continue;
        }
        await _forgetAtPlatform({state});
      }
    } on Object catch (e) {
      // Only the type is logged: the redirect holds the authorization code, and
      // an error may quote it.
      logger.warning(
        'Could not look for interrupted sign-ins (${e.runtimeType}).',
      );
    }
    return _newestFirst(found);
  }

  /// The state in [raw], a stored one, or null when it can't be read. The
  /// stale-state sweep removes such a state.
  OidcState? _tryReadState(String raw) {
    try {
      return OidcState.fromStorageString(raw);
    } on Object {
      return null;
    }
  }

  /// [forgetInterruptedSignIns] for [states]. Never throws, and doesn't wait
  /// for ever for a platform that doesn't answer: the result is null then.
  Future<Set<String>?> _forgetAtPlatform(Set<String> states) async {
    try {
      return await forgetInterruptedSignIns(
        states,
      ).timeout(_storedStateCleanupBound);
    } on Object catch (e) {
      logger.warning(
        'The platform could not forget a sign-in (${e.runtimeType}).',
      );
      return null;
    }
  }

  /// Whether [a] and [b] have the same scheme, host, port and path. The query
  /// and fragment are where the response parameters are.
  ///
  /// One slash at the end of the path makes no difference, because a server
  /// that rebuilds the address may add or drop it. `RedirectLink.kt` in
  /// oidc_android has the same rule.
  static bool _isSameEndpoint(Uri a, Uri b) {
    String path(Uri uri) => uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    return a.scheme == b.scheme &&
        a.host == b.host &&
        a.port == b.port &&
        path(a) == path(b);
  }

  /// Subscribes to [interruptedRedirectArrivals]. Called before the first look,
  /// so a redirect that arrives while [init] runs is not missed.
  void _listenForInterruptedRedirects() {
    try {
      toDispose.add(
        interruptedRedirectArrivals().listen(
          (_) => _resumeInterruptedSignIns(),
          onError: (Object e) => logger.warning(
            'Listening for interrupted sign-ins failed (${e.runtimeType}).',
          ),
        ),
      );
    } on Object catch (e) {
      logger.warning(
        'Could not listen for interrupted sign-ins (${e.runtimeType}).',
      );
    }
  }

  /// The last [_resumeInterruptedSignIns] pass; the next one waits for it, so
  /// two arrivals never redeem the same authorization code twice.
  Future<void> _interruptedSignInPass = Future.value();

  /// Finishes a sign-in whose redirect arrived after [init] looked for one.
  void _resumeInterruptedSignIns() {
    _interruptedSignInPass = _interruptedSignInPass.then((_) async {
      try {
        await initFuture;
      } on Object {
        // Without a discovery document nothing can be finished. The platform
        // still has the redirect for the next manager.
        return;
      }
      await _finishInterruptedSignIns();
    });
  }

  /// Finishes the [_interruptedSignIns]. Returns whether one of them has signed
  /// a user in.
  ///
  /// Each of them is a sign-in like any other: it wins over the check of the
  /// stored session, and a sign-out after it began ends it.
  ///
  /// Never throws, see [_finishRedirectSignIn].
  Future<bool> _finishInterruptedSignIns() async {
    // Before the list, so that a sign-out from now on ends them all.
    final now = ++_lastNumber;
    return _finishRedirects(
      await _interruptedSignIns(),
      _finishInterruptedSignIn,
      now: now,
    );
  }

  /// The number of an interrupted sign-in, which an earlier run of the app has
  /// stored as [state], when it is finished [now].
  ///
  /// If a sign-out here began after it, it is the number of that sign-out, which
  /// ends it then: at once, or when a revocation under way succeeds.
  int _numberFor(OidcState state, int now) {
    var number = now;
    for (final (began, signOut) in [
      (_newestSignOutBegan, _newestSignOut),
      for (final it in _openRevocations) (it.began, it.number),
    ]) {
      if (began != null && signOut < number && _beganBefore(began, state)) {
        number = signOut;
      }
    }
    return number;
  }

  /// Signs in with [redirect], which answers the interrupted sign-in [state].
  ///
  /// First it reads the store: while that fails, the platform keeps the redirect.
  /// Then it takes the redirect from the platform, which gives it to one caller
  /// only and forgets it then. So the code is sent at most once, also when the
  /// app is killed meanwhile or another manager has listed it too. It is never
  /// written to the [store].
  ///
  /// Throws [_RedirectTaken] when the platform doesn't have it any more. When
  /// the platform fails, nobody can tell, and the sign-in is finished.
  Future<OidcUser?> _finishInterruptedSignIn(
    OidcAuthorizeState state,
    Uri redirect,
  ) async {
    await _readAhead(state.id);
    final taken = await _forgetAtPlatform({state.id});
    if (taken != null && !taken.contains(state.id)) {
      throw const _RedirectTaken();
    }
    final response = await _parseEarlierResponse(
      redirect,
      state: state.id,
      responseMode: state.responseMode,
    );
    if (_overtaken || _isReplaced) {
      return null;
    }
    return _useEarlierResponse(response);
  }

  /// Removes a stored state and everything keyed by it, dependents (response
  /// data, code verifier) first and the state key (the one the stale sweep
  /// enumerates) last, so a failed delete leaves something to retry from.
  ///
  /// Never throws: a storage failure is logged and must not replace the error
  /// (or result) the caller is about to report. When a dependent delete fails
  /// the state key is kept for the stale-state sweep. Without [keepForRetry]
  /// everything is removed at the same time instead. With [onlyResponse] the
  /// state and the code verifier stay. [reason] says why the state is removed and
  /// is used in the warning.
  Future<void> _removeStoredState(
    String stateKey, {
    required String reason,
    bool keepForRetry = true,
    bool onlyResponse = false,
  }) async {
    var dependentsRemoved = true;
    Future<void> cleanUp(Future<void> Function() step) async {
      try {
        await step();
      } on Object catch (cleanupError, cleanupStack) {
        dependentsRemoved = false;
        logger.warning(
          keepForRetry
              ? 'Failed to remove the $reason stored state; it is left for the '
                    'stale-state sweep.'
              : 'Failed to remove a part of the $reason stored state.',
          // A store error can quote the key, so only its type is logged.
          cleanupError.runtimeType,
          cleanupStack,
        );
      }
    }

    Future<void> removeResponse() => cleanUp(
      () => store.setStateResponseData(state: stateKey, stateData: null),
    );
    Future<void> removeVerifier() => cleanUp(
      () => store.setStateCodeVerifier(state: stateKey, codeVerifier: null),
    );
    Future<void> removeState() => cleanUp(
      () => store.setStateData(state: stateKey, stateData: null),
    );
    if (!keepForRetry) {
      // Together, because one of them may never end. The result can't be used
      // again once either the response or the state is gone.
      await Future.wait([removeState(), removeResponse(), removeVerifier()]);
      return;
    }
    await removeResponse();
    if (onlyResponse) {
      return;
    }
    await removeVerifier();
    if (dependentsRemoved) {
      await removeState();
    }
  }

  /// Carries out a front-channel logout that the provider asked for while the
  /// app was closed. It follows the rule of [handleFrontChannelLogoutRequest]
  /// and needs no network, so [init] and [restoreSession] do it first.
  ///
  /// Returns whether the logout still has to wait, because the store failed. The
  /// stored session must not be used then.
  ///
  /// A request for another address than
  /// [OidcUserManagerSettings.frontChannelLogoutUri] is left alone.
  @protected
  Future<bool> loadLogoutRequests() async {
    final stored = await _readLogoutRequest();
    if (stored == null) {
      return false;
    }
    _providerLogouts.add(stored.request);
    if (await _applyLogoutRequest(stored.request, atStart: true) ==
        _LogoutOutcome.waits) {
      return true;
    }
    _usedLogoutRequest = stored.raw;
    await _settleLogoutRequest();
    return false;
  }

  /// The stored logout request that was carried out, as long as it may be about
  /// a sign-in too whose answer is stored. The next start needs it when this one
  /// can't finish that.
  String? _usedLogoutRequest;

  /// Removes the [_usedLogoutRequest] once the answers to sign-ins are used or
  /// gone. It says nothing about a later sign-in. Never throws.
  Future<void> _settleLogoutRequest() async {
    if (_usedLogoutRequest == null || await _hasStoredSignIns()) {
      return;
    }
    if (_usedLogoutRequest case final raw?) {
      _usedLogoutRequest = null;
      await _removeLogoutRequest(raw);
    }
  }

  /// Whether the answer to a sign-in is still stored for this manager. True when
  /// that can't be told. Never throws.
  Future<bool> _hasStoredSignIns() async {
    try {
      return (await _storedResults()).any(
        (it) => it.state is OidcAuthorizeState,
      );
    } on Object catch (e, st) {
      _logStoreFailure('Reading the answers to sign-ins failed.', e, st);
      return true;
    }
  }

  /// Ends the sign-ins that came back before the provider's logout [request]
  /// and aren't finished: what they have stored is removed. One that is being
  /// finished compares [request] with its ID token, see [_endedByProvider].
  ///
  /// The others have no ID token yet and may wait for long, so they end whatever
  /// [request] names. Never throws.
  ///
  /// Nobody has asked for a silent sign-in, so it compares [request] also when
  /// its answer comes later.
  Future<void> _endAnsweredSignIns(
    OidcFrontChannelLogoutIncomingRequest request,
  ) async {
    _providerLogouts.add(request);
    for (final signIn in _signInsUnderWay) {
      if (signIn.hasAnswer || signIn.isSilent) {
        signIn.logouts.add(request);
      }
    }
    final ended = _waitingSignIns.keys.toSet();
    _waitingSignIns.clear();
    try {
      for (final (:state, response: _) in await _storedResults()) {
        if (state is! OidcAuthorizeState) {
          continue;
        }
        final waiting = _signInsUnderWay.where((it) => it.state == state.id);
        if (waiting.isEmpty) {
          ended.add(state.id);
        }
        for (final signIn in waiting) {
          // Its answer is on its way to it.
          if (!signIn.logouts.contains(request)) {
            signIn.logouts.add(request);
          }
        }
      }
    } on Object catch (e, st) {
      _logStoreFailure('Reading the answers to sign-ins failed.', e, st);
    }
    await Future.wait([
      for (final state in ended)
        _removeStoredState(state, reason: 'signed-out'),
    ]);
  }

  /// Whether the provider has asked for a logout from the session of [user]
  /// since the answer to the sign-in under way was there.
  bool _endedByProvider(OidcUser user) {
    final claims = user.parsedIdToken.claims;
    return _attempt?.logouts.any(
          (it) => !_isAboutOther(it, claims.issuer, claims.sid),
        ) ??
        false;
  }

  static bool _namesNoSession(OidcFrontChannelLogoutIncomingRequest request) =>
      request.iss == null && request.sid == null;

  /// Whether [request] names another session than the one of [issuer] and [sid].
  static bool _isAboutOther(
    OidcFrontChannelLogoutIncomingRequest request,
    Uri? issuer,
    String? sid,
  ) =>
      (request.iss != null && request.iss != issuer) ||
      (request.sid != null && request.sid != sid);

  /// The stored front-channel logout request, or null when there is none for
  /// this manager.
  ///
  /// One that no manager can handle is removed. Never throws.
  Future<({String raw, OidcFrontChannelLogoutIncomingRequest request})?>
  _readLogoutRequest() async {
    final String? stored;
    try {
      stored = await store.getCurrentFrontChannelLogoutRequest();
    } on Object catch (e, st) {
      _logStoreFailure('Reading the stored logout request failed.', e, st);
      return null;
    }
    if (stored == null) {
      return null;
    }
    Object? error;
    try {
      final uri = Uri.parse(stored);
      final parameters = uri.queryParameters;
      if (parameters[OidcConstants_Store.requestType] ==
          OidcConstants_Store.frontChannelLogout) {
        final request = OidcFrontChannelLogoutIncomingRequest.fromJson(
          parameters,
        );
        return _isLogoutAddress(uri) && _isForThisManager(request)
            ? (raw: stored, request: request)
            : null;
      }
    } on Object catch (e) {
      error = e;
    }
    logger.warning(
      'Removing an unusable stored front-channel logout request.',
      // Only the type: the message may quote the request.
      error?.runtimeType,
    );
    await _removeLogoutRequest(stored);
    return null;
  }

  /// Removes the stored logout request if it is still [raw]: a newer one is yet
  /// to be carried out. Never throws, and doesn't wait for long.
  Future<void> _removeLogoutRequest(String raw) async {
    Future<void> remove() async {
      if (await store.getCurrentFrontChannelLogoutRequest() == raw) {
        await store.setCurrentFrontChannelLogoutRequest(null);
      }
    }

    try {
      await remove().timeout(_storedStateCleanupBound);
    } on Object catch (e, st) {
      _logStoreFailure('Failed to remove the logout request.', e, st);
    }
  }

  /// Removes a stored logout request for this manager, because somebody has
  /// signed in since. Never throws.
  Future<void> _dropLogoutRequest() async {
    if (await _readLogoutRequest() case final stored?) {
      await _removeLogoutRequest(stored.raw);
    }
  }

  /// Whether [uri], which the provider has loaded, is this manager's
  /// [OidcUserManagerSettings.frontChannelLogoutUri]. The platform compares the
  /// ones that arrive while the app runs in the same way: the path, and the
  /// parameters that the setting has.
  bool _isLogoutAddress(Uri uri) {
    final own = settings.frontChannelLogoutUri;
    return own != null &&
        (own.pathSegments.isEmpty ||
            jsonEncode(own.pathSegments) == jsonEncode(uri.pathSegments)) &&
        own.queryParameters.entries.every(
          (it) => uri.queryParameters[it.key] == it.value,
        );
  }

  /// Whether [request] names this manager. One that names none is for a manager
  /// whose own [OidcUserManagerSettings.frontChannelLogoutUri] names none.
  bool _isForThisManager(OidcFrontChannelLogoutIncomingRequest request) =>
      request.managerId == id ||
      (request.managerId == null &&
          switch (settings.frontChannelLogoutUri) {
            final uri? => !uri.queryParameters.containsKey(
              OidcConstants_Store.managerId,
            ),
            null => false,
          });

  /// Ends the session that [request] is about: the current user's or, with
  /// nobody signed in, the stored one. [atStart] it does so as a part of the
  /// background pass that calls it.
  Future<_LogoutOutcome> _applyLogoutRequest(
    OidcFrontChannelLogoutIncomingRequest request, {
    required bool atStart,
  }) async {
    // Without an ID token there is nothing to compare.
    bool isOther(String? stored) {
      if (stored == null || _readToken(stored)?.idToken == null) {
        return false;
      }
      final session = oidcUnverifiedIdentity(stored);
      return _isAboutOther(request, session.issuer, session.sid);
    }

    final newest = _newestSignIn;
    String? stored;
    if (currentUser == null) {
      try {
        stored = await _readStoredToken();
        if (stored == null) {
          return _LogoutOutcome.done;
        }
      } on Object catch (e, st) {
        // One that names neither is about any session, so it needs no look.
        if (!_namesNoSession(request)) {
          _logStoreFailure(
            'The provider asks for a logout, but the store cannot be read. The '
            'next start tries again.',
            e,
            st,
          );
          if (atStart) {
            _reportKept((
              kept: OidcStoredSessionKeptEvent.now(
                reason: OidcStoredSessionKeptReason.storeUnavailable,
              ),
              error: e,
              rawToken: null,
            ));
          }
          return _LogoutOutcome.waits;
        }
      }
    }
    while (_otherSessionChange != null) {
      await _otherSessionChange;
    }
    if (newest != _newestSignIn) {
      // Somebody has signed in since. If their answer was there before the
      // request, it was compared with that one, see [_endedByProvider].
      return _LogoutOutcome.done;
    }
    final claims = currentUser?.parsedIdToken.claims;
    if (claims == null
        ? isOther(stored)
        : _isAboutOther(request, claims.issuer, claims.sid)) {
      logger.severe(
        'Received a front channel logout request, but the issuer '
        'or the session ids were different.',
      );
      return _LogoutOutcome.ignored;
    }
    final bool isDone;
    try {
      isDone = await _cleanUpUser(isLogout: !atStart, isOther: isOther);
    } on Object catch (e, st) {
      _logStoreFailure(
        'The provider asked for a logout, but the store failed to remove the '
        'session. The next start tries again.',
        e,
        st,
      );
      return _LogoutOutcome.waits;
    }
    // [dispose] may have come first, or a logout that is still going on.
    return isDone && !_isDisposed ? _LogoutOutcome.done : _LogoutOutcome.waits;
  }

  /// true if [init] has been called with no exceptions.
  bool get didInit => initMemoizer.hasRun;

  /// A future that completes when [init] completes.
  Future<void> get initFuture => initMemoizer.future;

  /// Makes sure the body of [init] runs only once, however often it is called.
  @protected
  AsyncMemoizer<void> initMemoizer = AsyncMemoizer();

  /// Whether [init] has finished (successfully or not). [didInit] turns true
  /// as soon as [init] is called; [ensureInit] uses this to tell "still
  /// running" from "failed".
  bool _initSettled = false;

  /// Subscriptions that [dispose] cancels.
  @protected
  final toDispose = <StreamSubscription<dynamic>>[];

  /// Sweeps stale authorization state from the store. Housekeeping only: it
  /// never throws, and [init] starts it without waiting, so a slow or hanging
  /// storage delete cannot block app startup.
  ///
  /// While a sweep is running, further calls share it instead of starting a
  /// second one (cache-first init reaches this twice when it falls back to the
  /// blocking path). A finished sweep is forgotten, so a later call sweeps
  /// again. The sweep never throws, so sharing it cannot hide an error.
  @protected
  Future<void> clearUnusedStates() {
    final running = _runningStaleStateSweep;
    if (running != null) {
      return running;
    }
    final sweep = _sweepStaleStates();
    staleStateSweep = sweep;
    _runningStaleStateSweep = sweep;
    unawaited(
      sweep.whenComplete(() {
        if (identical(_runningStaleStateSweep, sweep)) {
          _runningStaleStateSweep = null;
        }
      }),
    );
    return sweep;
  }

  /// The sweep started by [clearUnusedStates] that has not finished yet.
  Future<void>? _runningStaleStateSweep;

  /// The most recently started stale-state sweep, so tests can await it.
  @visibleForTesting
  Future<void>? staleStateSweep;

  /// How old a stored state must be before it counts as abandoned. The sweep
  /// and [loadStateResult] share it.
  static const _staleStateAge = Duration(days: 1);

  /// How long init() waits for the removal of a consumed error redirect before
  /// reporting the error anyway. Longer than a slow keychain or disk takes,
  /// shorter than a user waits on a splash screen; the removal itself is not
  /// cancelled.
  static const _storedStateCleanupBound = Duration(seconds: 5);

  Future<void> _sweepStaleStates() async {
    try {
      await OidcState.clearStaleState(
        store: store,
        age: _staleStateAge,
      );
    } on Object catch (e, st) {
      logger.warning(
        'Failed to clear stale authorization state.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
    }
  }

  /// Throws an [UnsupportedError] when [credentials] uses an RFC 8705 mutual
  /// TLS method (`tls_client_auth` / `self_signed_tls_client_auth`) on web.
  ///
  /// A browser exposes no API for `fetch`/XHR to present a client certificate
  /// (certificates are OS/browser-managed), so such a client could never
  /// authenticate. Failing at [init], before any request, beats an opaque
  /// `invalid_client` at the first token request.
  @protected
  void ensureClientAuthenticationSupported(
    OidcClientAuthentication credentials,
  ) {
    if (!isWeb) {
      return;
    }
    final method = credentials.location;
    if (method == OidcConstants_ClientAuthenticationMethods.tlsClientAuth ||
        method ==
            OidcConstants_ClientAuthenticationMethods.selfSignedTlsClientAuth) {
      throw UnsupportedError(
        'The "$method" client authentication method (mutual TLS, RFC 8705) is '
        'not supported on web: browsers expose no API for fetch/XHR to '
        'present a client certificate. Use a different '
        'OidcClientAuthentication on web, or perform the mTLS-authenticated '
        'requests from a backend.',
      );
    }
  }

  /// Throws an [UnsupportedError] when
  /// [OidcUserManagerSettings.useMtlsEndpointAliases] is enabled on web.
  ///
  /// This is independent of [ensureClientAuthenticationSupported] / the
  /// chosen client authentication method: RFC 8705 §5 `mtls_endpoint_aliases`
  /// exist for authorization servers that expect a client certificate on
  /// those alias hosts, so a browser following them -- even while
  /// authenticating with e.g. `client_secret_basic` or `none` -- would send
  /// every back-channel request to a host it can never complete the expected
  /// TLS handshake with. Without this guard that misconfiguration would only
  /// surface as an opaque connection/handshake failure at the first
  /// back-channel request instead of loudly at [init].
  @protected
  void ensureMtlsEndpointAliasesSupportedOnWeb() {
    if (isWeb && settings.useMtlsEndpointAliases) {
      throw UnsupportedError(
        '`useMtlsEndpointAliases: true` (RFC 8705 §5) is not supported on '
        'web: browsers expose no API for fetch/XHR to present a client '
        'certificate, so the mTLS alias hosts it would route back-channel '
        'requests to can never complete the TLS handshake the server expects '
        'there. Disable `useMtlsEndpointAliases` on web, or perform the '
        'mTLS-authenticated requests from a backend.',
      );
    }
  }

  /// The single choke point every back-channel endpoint read in this manager
  /// goes through: returns the endpoint stored under [endpointName] (an
  /// `OidcConstants_ProviderMetadata` endpoint key) in [metadata], applying the
  /// RFC 8705 §5 `mtls_endpoint_aliases` alias-or-fallback rule when
  /// [OidcUserManagerSettings.useMtlsEndpointAliases] is on.
  ///
  /// Front-channel endpoints are never aliased (see
  /// [OidcProviderMetadata.frontChannelEndpoints]). `jwks_uri` is not routed
  /// here either: it is an unauthenticated public read that the id_token and
  /// UserInfo verifiers each resolve from [OidcProviderMetadata.jwksUri], and
  /// splitting it would key the JWKS cache under two URLs.
  @protected
  Uri? resolveEndpoint(OidcProviderMetadata metadata, String endpointName) =>
      metadata.resolveEndpoint(
        endpointName,
        useMtlsAliases: settings.useMtlsEndpointAliases,
      );

  /// Makes [keyStore] read keys from the current [discoveryDocument]'s
  /// `jwks_uri`, in place of any earlier one. The URL is not added to the key
  /// store the app passed to the constructor.
  ///
  /// The symmetric HS* key (RFC 7518 §3.2, the `client_secret` octets) is
  /// deliberately NOT added here: [keyStore] derives it from the CURRENT
  /// [clientCredentials] on every lookup instead. Adding it eagerly would leave
  /// the pre-registration seed's secret able to verify id_tokens for the
  /// manager's whole life, since [JsonWebKeyStore] cannot remove a key.
  @protected
  void setupKeyStore() {
    _discoveryJwksUri = currentDiscoveryDocument?.jwksUri;
  }

  /// Listens to the logout requests that the provider sends while the app runs,
  /// if it has a [OidcUserManagerSettings.frontChannelLogoutUri].
  void _listenForLogoutRequests() {
    if (settings.frontChannelLogoutUri case final uri?) {
      // A request isn't part of the [init] that listens, so nothing that has
      // overtaken that one keeps it from being carried out.
      runZoned(
        () => toDispose.add(
          listenToFrontChannelLogoutRequests(
            uri,
            settings.frontChannelRequestListeningOptions,
          ).listen(handleFrontChannelLogoutRequest),
        ),
        zoneValues: {this: null},
      );
    }
  }

  /// Attaches the manager's lifecycle stream subscriptions (token-refresh
  /// scheduling, session monitoring, token-expiry, and native browser events).
  /// Shared by both `init()` code paths.
  @protected
  void attachLifecycleListeners() {
    //start listening to token events, if the user enabled them.

    toDispose
      ..add(
        userSubject.listen(
          (value) => listenToTokenRefreshIfSupported(tokenEvents, value),
        ),
      )
      ..add(userSubject.listen(listenToUserSessionIfSupported))
      ..add(userSubject.listen(_cancelOfflineRetryIfUserChanged))
      ..add(tokenEvents.expiring.listen(handleTokenExpiring))
      ..add(tokenEvents.expired.listen(handleTokenExpired))
      ..add(_dueRetries.stream.listen(_makeDueRetry))
      // Surface native browser-layer observability through events().
      ..add(listenToNativeBrowserEvents().listen(emitEvent));
  }

  /// Initializes the user manager, this also gets the [discoveryDocument] if it
  /// wasn't provided.
  ///
  /// The restore behavior depends on [OidcUserManagerSettings.initMode]:
  /// - [OidcInitMode.cacheFirst] (the **default**): a cached user is restored
  ///   by a pure local deserialize (no network) and `init()` completes
  ///   immediately, then the user is revalidated in the background. When there
  ///   is no cached user / cached discovery document, this transparently falls
  ///   back to the blocking network path below. Note this surfaces the user
  ///   through [userChanges] TWICE on a cold start (restored-then-revalidated) —
  ///   see [OidcInitMode.cacheFirst] for why the second emission is intentional.
  /// - [OidcInitMode.blockingValidate]: the previous semantics — block until
  ///   the discovery document is fetched and the cached token fully re-verified.
  ///   Not a byte-for-byte replica of the pre-1.0 network behavior unless
  ///   combined with `discoveryDocumentMaxAge: Duration.zero` (the discovery
  ///   document is otherwise served from its TTL cache).
  ///
  /// It also finishes a sign-in that came back by redirect. When that fails,
  /// it restores the earlier session and doesn't throw: see
  /// [failedRedirectSignIn]. It throws for a wrong configuration, when the
  /// discovery document can't be loaded, when the client has to be registered
  /// first and that fails, and when the store can't be opened or can't read
  /// something other than the session or a sign-in, for example its list of the
  /// answers that came back.
  Future<void> init() {
    return initMemoizer.runOnce(() async {
      // Settle [userChangesAfterInit] listeners from in here rather than by
      // listening to [initFuture] (see [_userChangesAfterInitWaiters]): the
      // outcome is observed where it happens, and a failure is rethrown
      // unchanged so callers (and the zone, if nobody awaits) see it as
      // before.
      try {
        await _asRun(_runInit);
      } on Object catch (e, st) {
        _initSettled = true;
        _settleUserChangesAfterInitWaiters(e, st);
        rethrow;
      }
      _initSettled = true;
      _settleUserChangesAfterInitWaiters(null, null);
    });
  }

  /// The body of [init], run once by [initMemoizer].
  Future<void> _runInit() async {
    ensureClientAuthenticationSupported(clientCredentials);
    ensureMtlsEndpointAliasesSupportedOnWeb();
    // One pass from the start, so that dispose() stops it and a sign-out or a
    // sign-in made at any moment while it runs stays in effect.
    await _asBackgroundPass(_startFromStore);
    attachLifecycleListeners();
  }

  /// Opens the store and signs in with what it holds.
  Future<void> _startFromStore() async {
    await store.init();
    _storeReady = true;
    // Before the first look, so that none is missed.
    _listenForInterruptedRedirects();
    _listenForLogoutRequests();
    final logoutWaits = await loadLogoutRequests();
    // An interrupted sign-in needs the network path, like any other sign-in.
    if (settings.initMode == OidcInitMode.cacheFirst &&
        !logoutWaits &&
        (await _interruptedSignIns()).isEmpty &&
        await _tryCacheFirstInit()) {
      return;
    }
    // Blocking / network path (the [OidcInitMode.blockingValidate] semantics,
    // also the fallback when cache-first has nothing to restore).
    await ensureDiscoveryDocument();
    // Must precede `loadStateResult()` and `loadCachedTokens()`, which
    // validate `aud` against `clientCredentials.clientId`. (The HS* `oct`
    // verification key needs no ordering: [keyStore] derives it from the
    // current credentials at lookup time.)
    await ensureClientRegistration();
    setupKeyStore();
    unawaited(clearUnusedStates());
    // A sign-in that failed is reported, and doesn't keep the stored session
    // from being loaded.
    if (!await _finishInterruptedSignIns() &&
        !await loadStateResult() &&
        // Again at once, because the store may have failed for a moment only.
        !await _finishWaitingSignIns() &&
        !logoutWaits) {
      await loadCachedTokens();
    }
    await _settleLogoutRequest();
  }

  /// Attempts the [OidcInitMode.cacheFirst] restore: deserialize the cached user
  /// purely from the [OidcStore] (no network) and schedule background
  /// revalidation. Returns `false` (leaving state untouched for the blocking
  /// path) when there is nothing to restore locally, a redirect result is
  /// pending, or the local restore fails.
  Future<bool> _tryCacheFirstInit() async {
    // No cached token → nothing to restore; use the network path.
    final String? rawToken;
    try {
      rawToken = await _readSecure(
        () => store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: id,
        ),
      );
    } on Object {
      // The blocking path reads it again, and reports it if that fails too.
      return false;
    }
    if (rawToken == null) {
      return false;
    }
    // A pending redirect result is the interactive path (it needs the network);
    // defer to the blocking path. Those of other managers are left to them.
    if ((await _storedResults()).isNotEmpty) {
      return false;
    }
    // Need a locally-available discovery document (no network) to build the
    // user; otherwise fall back to the network path.
    if (!await _loadDiscoveryFromCacheOnly()) {
      return false;
    }
    if (!await _loadClientRegistrationFromCacheOnly()) {
      // Reset the cache-only document so the blocking path re-runs the full
      // TTL/network discovery logic (`ensureDiscoveryDocument()` returns early
      // when `currentDiscoveryDocument` is already set). Mirrors the
      // `restored == null` handling below.
      if (discoveryDocumentUri != null) {
        currentDiscoveryDocument = null;
      }
      return false;
    }
    setupKeyStore();
    unawaited(clearUnusedStates());
    final restored = await _restoreCachedUserLocally();
    if (_overtaken) {
      // Somebody signed in or out meanwhile, so there is nothing to check, and
      // `init()` needs nothing more.
      return true;
    }
    if (restored == null) {
      // Couldn't restore locally; reset the (cache-only) discovery document so
      // the network path re-fetches it. Keep an eagerly-supplied document.
      if (discoveryDocumentUri != null) {
        currentDiscoveryDocument = null;
      }
      return false;
    }
    // #201: arm the gate BEFORE returning (so it is set before `init()` attaches
    // the lifecycle listeners and the restored-user replay arms the expiry
    // timers). The background pass owns the first refresh; the expiry-driven
    // auto-refresh stays suppressed until [_scheduleBackgroundRevalidation]
    // clears the gate.
    //
    // The future is captured into [_cacheFirstRevalidationFuture] in the SAME
    // synchronous step (calling an async function runs it up to its first
    // `await` and returns its Future immediately), so a concurrent
    // [getAccessToken] / [signInSilent] never misses it.
    //
    // It is a pass of its own, because it goes on after the one of [init] has
    // ended.
    final revalidationFuture = _asRun(
      () => _asBackgroundPass(_scheduleBackgroundRevalidation),
    );
    _cacheFirstRevalidation = _SessionWork(
      revalidationFuture,
      cleared: _clearedCount,
      signedIn: _sessionInUse,
    );
    unawaited(revalidationFuture);
    return true;
  }

  /// Deserializes and surfaces the cached user WITHOUT any network access
  /// (no signature verification, no refresh, no userinfo). Returns the restored
  /// user, or `null` when there is no usable cached token.
  Future<OidcUser?> _restoreCachedUserLocally() async {
    try {
      final tokens = await _readSecure(
        () => store.getMany(
          OidcStoreNamespace.secureTokens,
          keys: {
            OidcConstants_Store.currentToken,
            OidcConstants_Store.currentUserAttributes,
            OidcConstants_Store.currentUserInfo,
          },
          managerId: id,
        ),
      );
      final rawToken = tokens[OidcConstants_Store.currentToken];
      if (rawToken == null) {
        return null;
      }
      _sessionIsStored = true;
      final rawUserInfo = tokens[OidcConstants_Store.currentUserInfo];
      final rawAttributes = tokens[OidcConstants_Store.currentUserAttributes];
      final decodedAttributes = rawAttributes == null
          ? null
          : jsonDecode(rawAttributes) as Map<String, dynamic>;
      final decodedUserInfo = rawUserInfo == null
          ? null
          : jsonDecode(rawUserInfo) as Map<String, dynamic>;
      final token = OidcToken.fromJson(
        jsonDecode(rawToken) as Map<String, dynamic>,
      );
      // Pure-local restore: pass `keystore: null` so `OidcUser.fromIdToken`
      // parses the id_token unverified (`JsonWebToken.unverified`) instead of
      // fetching the JWKS. The token was already verified when it was saved;
      // the scheduled background revalidation re-verifies it against the network.
      final user = await OidcUser.fromIdToken(
        token: token,
        attributes: decodedAttributes,
        userInfo: decodedUserInfo,
      );
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (_overtaken) {
        return null;
      }
      _restoredUser = user;
      _publishUser(user);
      return user;
    } on Object catch (e, st) {
      _logStoreFailure(
        'cache-first init: failed to restore the cached user locally; '
        'falling back to the network path.',
        e,
        st,
      );
      return null;
    }
  }

  /// Signs out, in memory only, a user without keys: the one the cache-first
  /// check restored, or a copy of it. Returns whether there was one.
  ///
  /// It does so whatever ended the check, because nobody checks that user any
  /// more. After a sign-in that was saved, its user takes the place at once.
  bool _retractUnverifiedUser() {
    final unverified = currentUser;
    final signedIn = _attempt?.signedIn ?? _signedInCount;
    if (_isDisposed ||
        signedIn != _signedInCount ||
        unverified == null ||
        unverified.keystore != null) {
      return false;
    }
    // No pre-logout here: loadCachedTokens raised it if it removed the
    // session, and a kept session must not raise it.
    // Surface null WITHOUT clearing the store: `forgetUser()` would delete
    // the secureTokens namespace and defeat a reject-but-keep policy. The
    // null userChange also unloads the token-events timers (via the
    // userSubject listener), retiring the stale expired token's timers.
    _publishNobody();
    return true;
  }

  /// Runs the cache-first background revalidation after `init()` has completed.
  ///
  /// Refreshes the discovery document if it is stale, then re-runs the full
  /// [loadCachedTokens] validation (re-verify, refresh-if-expired, userinfo,
  /// save) so the outcome is surfaced through [userChanges]/[events]. If the
  /// token is discarded as invalid (and offline auth is not keeping it), the
  /// stale restored user is forgotten.
  Future<void> _scheduleBackgroundRevalidation() async {
    // A failed init() has reported its error itself, and leaves the restored
    // user in place.
    var initialized = false;
    try {
      // Wait until init() has fully returned (didInit == true) before
      // touching init-guarded getters. Deliberately INSIDE this try: if
      // `init()` itself fails (e.g. `attachLifecycleListeners()`, called
      // AFTER this revalidation is armed — see `_tryCacheFirstInit` — throws
      // synchronously), `initFuture` rethrows that same error here, and it
      // must still hit the catch-all below so the `finally` always runs. An
      // earlier revision awaited `initFuture` OUTSIDE this try: a failed
      // `init()` then permanently skipped the `finally`, leaving
      // `_cacheFirstRevalidationFuture` pointing at a forever-errored future
      // that every later [_joinCacheFirstRevalidationIfInFlight] call
      // (`getAccessToken`/`signInSilent`) re-awaited and rethrew, AND leaving
      // `_cacheFirstRevalidationInFlight` stuck `true` forever, permanently
      // suppressing the on-expiry auto-refresh gated on it in
      // [handleTokenExpiring]/[handleTokenExpired].
      await initFuture;
      initialized = true;
      await _refreshDiscoveryInBackgroundIfStale();
      await loadCachedTokens(forceRebuild: true);
      // Reconcile the optimistically-surfaced restore with the authoritative
      // [loadCachedTokens] outcome so cache-first converges on exactly what
      // blockingValidate would have surfaced.
      //
      // [loadCachedTokens] REPLACES the surfaced user (a freshly-rebuilt object,
      // `ignoreCurrentUser: true`) on every path where it accepts a token —
      // refresh success, an explicit `isLoadedTokenAcceptable == true`, or a
      // clean validation. So if `currentUser` is STILL the exact restored object
      // afterwards, the pass rejected/discarded that token (policy or
      // validation) and surfaced no replacement — blockingValidate would show no
      // user here.
      //
      // #201/#205: retract it IN-MEMORY regardless of whether the on-disk copy
      // was removed. The on-disk retention is a SEPARATE decision owned by
      // `shouldRemoveInvalidToken` / `supportOfflineAuth`; a policy that KEEPS a
      // rejected token on disk (reject-but-keep) must not leave that rejected
      // user logged in — matching blockingValidate, which keeps the disk tokens
      // yet surfaces no user under identical settings.
      _retractUnverifiedUser();
    } on Object catch (e, st) {
      // Only the type: a store's error can quote what is stored.
      logger.warning(
        'cache-first init: background revalidation failed.',
        e.runtimeType,
        st,
      );
      while (_otherSessionChange != null) {
        await _otherSessionChange;
      }
      if (initialized && _retractUnverifiedUser() && !_overtaken) {
        final kept = OidcStoredSessionKeptEvent.now(
          reason: OidcStoredSessionKeptReason.checkFailed,
        );
        _keptSession = kept;
        emitEvent(kept);
      }
    } finally {
      // Re-arm normal on-expiry auto-refresh now that the background pass has
      // settled. On success the winning token already re-armed the timers, and
      // [_leaveToRunningWork] acts on what they raised before now; on rejection
      // the retraction above unloaded them. Either way subsequent real expiries
      // must go through [handleTokenExpiring] / [handleTokenExpired] again.
      //
      // A caller that captured the future via
      // [_joinCacheFirstRevalidationIfInFlight] already holds its own
      // reference (it read the field into a local before this `finally` runs),
      // so nulling the field here only stops a LATER caller from joining a
      // revalidation that has already settled — it does not affect anyone
      // already awaiting it.
      _cacheFirstRevalidation = null;
    }
  }

  /// Disposes the resources used by this class.
  ///
  /// This is not a sign-out: the stored session stays for the next manager. No
  /// event is raised and no refresh is sent once this was called. A refresh
  /// that was already sent still saves its new refresh token in the stored
  /// session, unless that was replaced or removed meanwhile.
  Future<void> dispose() async {
    // Flip the disposed flag BEFORE tearing anything down so an in-flight
    // auto-refresh whose response lands mid-dispose observes it and no-ops
    // (see [isDisposed] / [_performAutoRefresh]).
    _isDisposed = true;
    _rotatedRefreshTokens.clear();
    _cancelOfflineRetry();
    _endPauses();
    // End any wait between discovery or JWKS attempts, so a disposed manager
    // sends no further request. The app's own client is left open.
    final client = requestClient;
    if (client is OidcRetryHttpClient) {
      client.close();
    }
    // Close this manager's browser flow and drop the ones it has waiting, so a
    // disposed manager neither holds the shared native browser nor makes other
    // managers wait behind it. Best effort: a platform failure must not stop
    // the teardown below.
    try {
      await cancelPlatformInteraction(interactionOwnerId);
    } on Object catch (e, st) {
      logger.warning(
        'Cancelling the interactive flow on dispose failed.',
        OidcInternalUtilities.errorForLog(e),
        st,
      );
    }
    // Release every [userChangesAfterInit] listener still waiting on
    // [initFuture] (dispose-before-init / dispose-mid-init). Listeners that
    // already settled or cancelled are no longer in the set. Draining it here
    // also leaves the single pending [initFuture] attachment (if any) with
    // nothing to deliver, so a late init failure can never reach a controller
    // this just closed.
    for (final waiter in _userChangesAfterInitWaiters.toList()) {
      if (_userChangesAfterInitWaiters.remove(waiter)) {
        waiter.onDisposed();
      }
    }
    // The shared in-flight auto-refresh already swallows its own outcome once
    // disposed, but latch onto it here too so its settling can never surface an
    // unhandled error into the zone after teardown. Mirrors how the other
    // in-flight subscriptions below are cancelled rather than left dangling.
    final inFlightRefresh = _sharedRefresh?.work.future;
    if (inFlightRefresh != null) {
      unawaited(
        inFlightRefresh.then(
          (_) {},
          onError: (Object e, StackTrace st) {
            logger.finest(
              'In-flight auto-refresh settled after dispose; swallowed.',
              OidcInternalUtilities.errorForLog(e),
              st,
            );
          },
        ),
      );
    }
    await sessionSub?.cancel();
    await _cancelEndSessionConfirmation();
    await tokenEvents.dispose();
    // It never ends without a listener, which start-up may not have reached.
    unawaited(_dueRetries.close());
    await userSubject.close();
    await eventsController.close();
    await Future.wait(toDispose.map((e) => e.cancel()));
  }

  /// Handles a front-channel logout [request] that the provider sends while the
  /// app runs. One that arrived while it was closed follows the same rule, see
  /// [loadLogoutRequests].
  ///
  /// It is about the session of the current user or, with nobody signed in, the
  /// stored one. A request that names another `iss` or `sid` is ignored. Any
  /// other ends the session, also one that names neither, because the provider
  /// may leave them out (OpenID Connect Front-Channel Logout 1.0, section 2).
  ///
  /// [forgetUser] deletes the tokens then. They aren't revoked, because the
  /// provider has ended the session itself.
  ///
  /// A sign-in that waits for the browser or for its tokens goes on. One that
  /// had its answer before the request and isn't finished yet is over, unless its
  /// ID token shows that the request is about another session. A [signInSilent]
  /// under way is over when the request ends a session, or is about the one that
  /// it would bring.
  ///
  /// A request for another manager is left to that one, see
  /// [OidcFrontChannelLogoutIncomingRequest.managerId].
  @protected
  Future<void> handleFrontChannelLogoutRequest(
    OidcFrontChannelLogoutIncomingRequest request,
  ) async {
    if (!_isForThisManager(request)) {
      return;
    }
    // The stored one is this one now.
    _usedLogoutRequest = null;
    final signInsEnded = _endAnsweredSignIns(request);
    // The redirect page has stored it too. An ignored one stays for the next
    // start, because it may be about a session that another tab has saved.
    if (await _applyLogoutRequest(request, atStart: false) !=
        _LogoutOutcome.done) {
      return;
    }
    // Not before the answers are gone, or the next start would use them.
    await signInsEnded;
    if (await _readLogoutRequest() case (:final raw, request: final stored)
        when stored.iss == request.iss &&
            stored.sid == request.sid &&
            stored.managerId == request.managerId) {
      _usedLogoutRequest = raw;
      await _settleLogoutRequest();
    }
  }

  /// The OpenID Connect Core 1.0 §3.1.2.6 authorization-error codes that mean
  /// "the OP cannot satisfy this without showing the user something", i.e.
  /// exactly the `prompt=none` outcomes that require an interactive login.
  static const _interactionRequiredErrorCodes = {
    'login_required',
    'interaction_required',
    'consent_required',
    'account_selection_required',
  };

  /// Renews the session WITHOUT any user interaction.
  ///
  /// Two mechanisms, in order:
  ///
  /// 1. the refresh-token grant, when the current session has a refresh token.
  ///    This shares the same in-flight latch as [getAccessToken] and the
  ///    automatic on-expiry refresh, so it never races a second exchange; it
  ///    also joins an in-flight [OidcInitMode.cacheFirst] background
  ///    revalidation the same way [getAccessToken] does, reusing its outcome
  ///    instead of presenting the refresh token a second time.
  /// 2. otherwise, on the web, `prompt=none` against the authorization
  ///    endpoint in a hidden iframe, which renews off the OP's own session
  ///    cookie. This is the classic web-SPA renewal path for a public client
  ///    whose OP issues no refresh token.
  ///
  /// ## Platform matrix — read before relying on step 2
  ///
  /// Only the web can send `prompt=none` without showing anything. On Android,
  /// iOS, macOS and desktop the same request opens a Custom Tab, an
  /// authentication sheet or a browser window, so there this method is
  /// "refresh-token renewal" only: with no refresh token it opens nothing and
  /// throws [OidcSilentSignInUnavailableException] (an
  /// [OidcInteractionRequiredException]). Set
  /// [OidcUserManagerSettings.allowVisiblePromptNoneOnNative] to send the
  /// visible `prompt=none` request instead. While another interactive flow
  /// holds the native browser, that request does not wait: it fails with
  /// [OidcInteractionInProgressException].
  ///
  /// Even on web the iframe variant is not universally reliable: it depends on
  /// the OP session cookie being readable in a third-party context, which
  /// Safari's ITP blocks outright and Chrome restricts. Prefer a refresh token
  /// when your OP can issue one.
  ///
  /// ## Return value and errors
  ///
  /// Returns the renewed [OidcUser], or `null` when the platform completes the
  /// flow out-of-band (a full-page redirect hands the result to
  /// `init()` instead) or when the manager was disposed mid-flight. Also when
  /// the user signed out meanwhile, or somebody else signed in, here or in
  /// another tab: [userChanges] reports who is signed in then.
  ///
  /// Called from a hook or callback that [init], the start-up check,
  /// [restoreSession] or a refresh runs, from [saveUser], or from a timer or
  /// unawaited call started there while that work is running, it returns `null`
  /// without sending a request.
  ///
  /// Throws [OidcSilentSignInUnavailableException] on a non-web platform with
  /// no refresh token (see above).
  ///
  /// Throws an [OidcException] when somebody else is signed in at the provider
  /// than here, or than the owner of the stored session when nobody is signed in
  /// here. That session stays. Only a sign-in the user has asked for, such as
  /// [loginAuthorizationCodeFlow], replaces it.
  ///
  /// Throws [OidcInteractionRequiredException] when the OP requires interaction
  /// — a refresh that the provider refused, or a `prompt=none` response of
  /// `login_required` / `interaction_required` / `consent_required` /
  /// `account_selection_required`. When the refresh is refused with
  /// `invalid_grant`, the user is signed out as well. Throws a `kind`-stamped [OidcException] for a
  /// transient refresh failure that offline mode did NOT absorb — same caveat
  /// as [getAccessToken]: with [OidcUserManagerSettings.supportOfflineAuth]
  /// enabled and an offline-eligible error, this returns the retained
  /// [currentUser] instead of throwing.
  ///
  /// [timeout] overrides `hiddenIframeTimeout` for this call only.
  /// [scopeOverride] and [extraParameters] are forwarded to
  /// [loginAuthorizationCodeFlow] on the `prompt=none` path (they do not apply
  /// to the refresh-token path, which always uses the configured scope).
  Future<OidcUser?> signInSilent({
    Duration? timeout,
    List<String>? scopeOverride,
    Map<String, dynamic>? extraParameters,
  }) async {
    // Either way of signing in would race the work under way.
    if (_isInsideRun) {
      return null;
    }
    ensureInit();
    // Join (rather than race) an in-flight cache-first background
    // revalidation — see [_cacheFirstRevalidationFuture]. Re-read
    // [currentUser] AFTER the join (not a pre-join local) so the
    // refresh-token check below reflects whatever the revalidation concluded.
    final caller = currentUser;
    final cleared = _clearedCount;
    // A sign-out during the wait is newer than this call.
    final number = ++_lastNumber;
    final joinedRevalidation = await _joinCacheFirstRevalidationIfInFlight();
    if (cleared != _clearedCount ||
        (currentUser != null && _currentUserFor(caller) == null)) {
      // The user signed out, or somebody else signed in in another tab.
      return null;
    }
    final token = currentUser?.token;
    if (token != null && token.refreshToken != null) {
      // #421/#422/#423: when we just joined an in-flight revalidation AND its
      // outcome left this token no longer close to expiring, mechanism #1's
      // goal ("renew via the refresh-token grant") is ALREADY satisfied by
      // that revalidation — reuse it instead of presenting the refresh token
      // a second time (the very race this join exists to prevent).
      //
      // When the token is STILL stale — no revalidation ran (joinedRevalidation
      // is false: the normal, non-racing case, entirely unchanged below), or
      // one ran but failed to refresh it (a transient failure that offline
      // mode absorbed, retaining the old token) — fall through to the
      // existing unconditional renewal attempt, so a real failure is still
      // thrown here with the correct [OidcTokenRefreshFailureKind], exactly as
      // this method has always promised. (A terminal failure during the
      // revalidation instead forgets the user entirely, so `token` above is
      // `null` and this whole branch is skipped in favor of the prompt=none
      // fallback below — unchanged.)
      final tokenIsFreshEnough =
          token.expiresIn == null || !token.isAccessTokenAboutToExpire();
      if (joinedRevalidation && tokenIsFreshEnough) {
        return currentUser;
      }
      final outcome = await _autoRefresh(
        token,
        source: OidcTokenRefreshSource.manual,
      );
      return _userFromRefreshOutcome(outcome);
    }

    if (number <= _newestSignOut) {
      return null;
    }

    // Mechanism 2 is invisible only on the web. Elsewhere it would open a
    // browser the user never asked for, so it runs only when the app opted in.
    if (!isWeb && !settings.allowVisiblePromptNoneOnNative) {
      throw const OidcSilentSignInUnavailableException();
    }
    final baseOptions = getPlatformOptions();
    final call = _SilentCall(number: number, cleared: cleared);
    try {
      return await runZoned(
        () => loginAuthorizationCodeFlow(
          promptOverride: const ['none'],
          scopeOverride: scopeOverride,
          extraParameters: extraParameters,
          options: OidcPlatformSpecificOptions(
            // Every non-web section is carried over untouched: forcing the
            // hidden iframe must not silently reset the caller's Custom Tabs /
            // native options.
            android: baseOptions.android,
            ios: baseOptions.ios,
            macos: baseOptions.macos,
            linux: baseOptions.linux,
            windows: baseOptions.windows,
            web: OidcPlatformSpecificOptions_Web(
              navigationMode:
                  OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
              popupWidth: baseOptions.web.popupWidth,
              popupHeight: baseOptions.web.popupHeight,
              broadcastChannel: baseOptions.web.broadcastChannel,
              hiddenIframeTimeout:
                  timeout ?? baseOptions.web.hiddenIframeTimeout,
            ),
          ),
        ),
        // Not a parameter: apps override that method.
        zoneValues: {_silentCallKey: call},
      );
    } on OidcException catch (e, st) {
      final errorCode = e.errorResponse?.error;
      if (errorCode != null &&
          _interactionRequiredErrorCodes.contains(errorCode)) {
        throw OidcInteractionRequiredException.from(
          e,
          message:
              'The authorization server answered a prompt=none request with '
              '`$errorCode`; interactive re-authentication is required.',
          stackTrace: st,
        );
      }
      rethrow;
    } finally {
      call.active = false;
    }
  }

  /// Attempts a `prompt=none` re-authorization after the session monitor
  /// reports a change, forgetting the user when the OP answers with an error
  /// response.
  ///
  /// Apps call [signInSilent] instead, which also tries the refresh-token grant
  /// first, lets the caller override the iframe timeout, and reports an
  /// interaction requirement as a typed [OidcInteractionRequiredException]
  /// instead of a bare `null`. The session-monitor reaction keeps this private
  /// variant because it wants the forget-on-error behaviour rather than a
  /// throw.
  Future<OidcUser?> _reAuthorizeUser() async {
    // The user this check was started for. The prompt=none round trip can take
    // a while, and a different session may be signed in by the time it fails.
    final startedFor = currentUser;
    bool sameSession(OidcUser? u) =>
        u != null &&
        startedFor != null &&
        u.uid == startedFor.uid &&
        u.parsedIdToken.claims['sid'] == startedFor.parsedIdToken.claims['sid'];
    final call = _SilentCall(number: ++_lastNumber, cleared: _clearedCount);
    try {
      return await runZoned(
        () => loginAuthorizationCodeFlow(
          promptOverride: ['none'],
          options: const OidcPlatformSpecificOptions(
            web: OidcPlatformSpecificOptions_Web(
              navigationMode:
                  OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
            ),
          ),
        ),
        // Not a parameter: apps override that method.
        zoneValues: {_silentCallKey: call},
      );
    } on OidcException catch (e) {
      if (e.errorResponse != null) {
        // Only an error the authorization endpoint itself returned (it arrives
        // on the redirect, so no HTTP request/response is attached) says the OP
        // session is gone. A token-endpoint error such as `invalid_grant` for
        // the code exchange does not, and must not sign the user out.
        final fromAuthorizationEndpoint =
            e.rawRequest == null && e.rawResponse == null;
        if (fromAuthorizationEndpoint &&
            !settings.supportOfflineAuth &&
            sameSession(currentUser)) {
          // As after a front-channel logout, a sign-in under way goes on.
          await _forgetUserAndLog(isLogout: true);
        }
        return null;
      }
      rethrow;
    } finally {
      call.active = false;
    }
  }
}

/// Why a user was rejected, when one was.
class _Rejection {
  Object? error;
}

/// The answer to a sign-in isn't there any more: another manager or another tab
/// uses it, or a sign-out has ended the sign-in.
class _RedirectTaken implements Exception {
  const _RedirectTaken();
}

/// A sign-in can't be finished yet. Nothing of it was used up.
class _SignInWaits implements Exception {
  const _SignInWaits();
}

/// Work marked on everything it starts, for as long as it runs.
class _Run {
  _Run({this.outer, this.attempt, this.watch});

  /// The work of the same kind this was started in, if any.
  final _Run? outer;

  /// The attempt that started this, if it matters.
  final _SessionAttempt? attempt;

  /// The watch this was started under, if it matters.
  final _StoreWatch? watch;

  bool active = true;

  /// The refresh tokens this has sent or got.
  final Set<String> refreshTokens = {};

  /// This, or the closest work around it that is still running.
  _Run? get running => active ? this : outer?.running;
}

/// The manager's own [OidcUserManagerBase.forgetUser] for a session that can't
/// go on, as it was when that began. An app's override may take its time.
class _CleanUp {
  _CleanUp({
    required this.user,
    required this.refreshTokens,
    required this.loaded,
    required this.signedIn,
    required this.isLogout,
    required this.isOther,
  });

  final OidcUser? user;

  /// The ones the session has had.
  final Set<String> refreshTokens;

  /// See [OidcUserManagerBase._loadedToken].
  final String? loaded;

  /// See [OidcUserManagerBase._sessionInUse].
  final int signedIn;

  /// See [OidcUserManagerBase._cleanUpUser].
  final bool isLogout;
  final bool Function(String? stored)? isOther;

  /// Whether nothing was done, because something had overtaken the caller.
  bool isSkipped = false;

  bool active = true;
}

/// What became of a logout that the provider asked for.
enum _LogoutOutcome {
  /// There is no such session any more.
  done,

  /// It was about another session.
  ignored,

  /// It has to be done again, because the store failed.
  waits,
}

/// Work for a session that others may join, and the counts of that session.
class _SessionWork<T> {
  _SessionWork(this.future, {required this.cleared, required this.signedIn});

  final Future<T> future;
  final int cleared;
  final int signedIn;
}

/// A refresh of the session that everybody who needs one joins.
class _SharedRefresh {
  _SharedRefresh({
    required this.replaces,
    required this.sends,
    required this.isAutomatic,
  });

  /// The token it replaces. The current user has another one as soon as it has
  /// worked, which may be a while before it ends.
  final OidcToken replaces;

  /// The refresh token it sends. While it takes over a newer session from the
  /// store, the newer token may need a refresh of its own.
  final String sends;

  /// Whether an automatic refresh, [OidcUserManagerBase.getAccessToken] or
  /// [OidcUserManagerBase.signInSilent] takes part. For these, a rejected answer
  /// is a failure.
  bool isAutomatic;

  /// Whether the provider refused [sends]. What is left is to decide about the
  /// user.
  bool isRefused = false;

  late final _SessionWork<_OidcRefreshOutcome> work;

  /// Set when the answer was rejected and that isn't treated as a failure.
  _OidcRefreshOutcome? rejection;
}

/// What the store holds, compared with the session somebody works on.
enum _StoredSession {
  /// That session, or nothing to conclude from.
  own,

  /// A newer session of the same person.
  renewed,

  /// The session of somebody else.
  other,

  /// Another session, and nothing tells whose.
  unknown,

  /// Nothing: somebody signed out.
  none,
}

/// Notes what another tab does to the stored session during some work on it.
class _StoreWatch {
  /// Whether the work is still running.
  bool active = true;

  /// Set once the store holds something else than the session of the work, which
  /// saves and publishes nothing any more then.
  _StoredSession? lost;

  /// The token the store held when [lost] was set.
  OidcToken? stored;

  /// The stored access token that the work replaces. It is no news, not even
  /// when the clock was set back and the new one looks older.
  String? replaces;
}

/// The turn of this tab to refresh the session.
class _Turn extends _StoreWatch {
  _Turn(this.isExclusive) : _wasExclusive = isExclusive();

  final bool _wasExclusive;

  /// Whether another tab has taken over since. Without locks nobody can.
  bool get isLost => _wasExclusive && !isExclusive();

  /// Whether no other tab can be refreshing it now.
  final bool Function() isExclusive;
}

/// A refresh that sent [sent] and isn't finished.
class _OpenRefresh {
  _OpenRefresh(this.sent);

  final String sent;
  final Completer<void> done = Completer<void>();
}

/// One refresh: the tokens it is about and where it goes.
class _Refresh {
  _Refresh({
    required this.line,
    required this.user,
    required this.metadata,
    OidcToken? held,
    this.isOfSession = true,
    this.atStart = false,
  }) : held = held ?? user?.token;

  /// The refresh tokens of the session, the one to send last.
  List<String> line;

  /// Whose session it is, null for a token of the app when nobody is signed in.
  /// Another refresh may renew the user while this one waits for its turn.
  OidcUser? user;

  /// The token to replace. When [user] has another one by now, that is the
  /// result of another refresh.
  final OidcToken? held;

  final OidcProviderMetadata metadata;

  /// Whether it sends the session's own refresh token to its own provider.
  final bool isOfSession;

  /// Whether it is part of loading the stored session.
  final bool atStart;

  /// What the store held when this last looked, and when that was.
  _StoredSession found = _StoredSession.own;
  OidcToken? stored;
  Stopwatch? sinceRead;

  /// The refresh tokens of the session that the provider has refused since this
  /// one was asked for, or just before. It sends none of them.
  final Map<String, _Refusal> refusals = {};

  /// Those of [refusals] for which it is decided what happens to the user. This
  /// one ends like the refused one if it would still send such a token.
  final Set<String> decided = {};

  String get sent => line.last;

  /// Whether [error] is a refusal that another refresh got. That one has
  /// reported it and has decided about the user.
  bool isRefusalOfAnother(Object error) =>
      refusals.values.any((refusal) => identical(refusal.error, error));
}

/// The `invalid_grant` for a refresh token.
typedef _Refusal = ({Object error, StackTrace stackTrace});

/// How a [_Refresh] ended that didn't fail.
enum _RefreshEnd {
  /// The provider's answer was used, or an app's override turned it away.
  answered,

  /// The session ended meanwhile, or a sign-out has begun.
  over,

  /// Another refresh was refused the refresh token that this one would have
  /// sent. Nothing was sent.
  refused,

  /// Another tab renewed the session, signed out or signed in, see
  /// [_Refresh.found]. Nothing was sent, or the answer wasn't saved.
  changedElsewhere,

  /// Another tab took over before the refresh was sent. It needs a new turn.
  turnLost,
}

typedef _RefreshResult = ({_RefreshEnd end, OidcUser? user});

/// A stored session that is kept although nobody was signed in with it, because
/// of `error`. `rawToken` is its stored token as JSON, if it could be read.
typedef _UnusedSession = ({
  OidcStoredSessionKeptEvent kept,
  Object error,
  String? rawToken,
});

/// The session that the sign-in of somebody else ends: the user, if signed in,
/// and what was stored, as JSON and, if it can be read, as its token.
typedef _ReplacedSession = ({OidcUser? user, String? stored, OidcToken? token});

/// A sign-in or a background pass, with the counts it started with.
class _SessionAttempt {
  _SessionAttempt({
    required this.cleared,
    required this.number,
    required this.signedIn,
    required this.isSignIn,
    required this.began,
    required this.isSilent,
    required this.cameBack,
    required this.isOfApp,
  });

  /// Whether the app itself saves a user in it, which [OidcUserManagerBase.dispose]
  /// doesn't end.
  final bool isOfApp;

  /// When it began. For a sign-in that came back by redirect, that is when its
  /// state was stored.
  final DateTime began;

  /// Whether nobody has asked for this sign-in, see [_SilentCall].
  final bool isSilent;

  /// Whether it finishes a sign-in of an earlier page or run of the app. Its
  /// [number] is then from when it came back.
  final bool cameBack;

  /// Whether this sign-in began before [other]. The clock may be set back in
  /// between, so the number tells where it can.
  bool beganBefore(_SessionAttempt other) => cameBack || other.cameBack
      ? began.isBefore(other.began)
      : number < other.number;

  /// See [OidcUserManagerBase._clearedCount]. Lower than every other one when its
  /// session had ended before, or has ended since without a sign-out.
  int cleared;

  /// See [OidcUserManagerBase._lastNumber]. Lower than every other one when a
  /// sign-out overtook it from the start.
  final int number;
  final int signedIn;
  final bool isSignIn;

  /// What the state of this sign-in in the browser is stored under.
  String? state;

  /// Whether this sign-in has got its answer from the browser or, without one,
  /// its tokens.
  bool hasAnswer = false;

  /// The front-channel logouts that may have come after that answer. Those of a
  /// silent sign-in have come since it began.
  final List<OidcFrontChannelLogoutIncomingRequest> logouts = [];

  /// While a sign-in has saved its session and not published its user: puts the
  /// earlier session back.
  Future<void> Function()? undoSave;

  /// The token that was stored before a sign-in saved its own, as JSON and, if
  /// it can be read, with the latest refresh token of that session.
  ({String json, OidcToken? token})? replaced;

  /// The token of a user whom the app saves itself and who was not saved,
  /// because somebody else has signed in in another tab.
  OidcToken? notSaved;

  /// Whether its work is over, so that it says nothing about the code that
  /// still runs in its zone.
  bool ended = false;
}

/// A sign-in that nobody has asked for: a [OidcUserManagerBase.signInSilent],
/// which may have waited before it, or the check of the session at the provider.
/// Something that an app's override of that sign-in leaves running, such as a
/// listener, may sign in later, and that is a new one.
class _SilentCall {
  _SilentCall({required this.number, required this.cleared});

  /// See [OidcUserManagerBase._lastNumber].
  final int number;

  /// See [OidcUserManagerBase._clearedCount].
  final int cleared;

  bool active = true;
}

/// A session that was saved, and the counts when that is still the last thing
/// that happened.
typedef _SavedMeanwhile = ({
  Map<String, String> values,
  int cleared,
  int signedIn,
});

/// A removal of the stored session, see [OidcUserManagerBase._asRemoval].
class _Removal {
  _Removal(this.session);

  /// The [OidcUserManagerBase._sessionInUse] when it began.
  final int session;

  /// Runs when it has taken too long. It goes on after that.
  void Function()? atLimit;
}

/// A [OidcUserManagerBase.logout] that has begun, or a revocation that ends in
/// a sign-out.
class _OpenLogout {
  _OpenLogout({
    required this.began,
    required this.number,
    this.user,
    this.cameBack = false,
  });

  final DateTime began;

  /// See [OidcUserManagerBase._lastNumber]. A sign-in with a higher one is
  /// newer, and its user stays.
  final int number;

  /// Whether it was finished in the browser after its page had gone, so that no
  /// call of [OidcUserManagerBase.logout] waits for its end.
  final bool cameBack;

  /// Whom a revocation signs out: the user of its call, or of a sign-in that
  /// has worked since, if that began before it or nobody has asked for it. Null
  /// for a logout, which signs out whoever is there.
  OidcUser? user;

  /// The tokens of the sessions that have ended since it began.
  final List<({String? refreshToken, String? accessToken})> ended = [];

  /// See [OidcUserManagerBase._announced], from a sign-in that this has ended.
  OidcToken? announced;

  /// Runs once the stored session is deleted, before nobody is published.
  Future<void> Function()? onDeleted;

  bool active = true;
}

/// A [OidcUserManagerBase.userChangesAfterInit] listener waiting on
/// [OidcUserManagerBase.initFuture], as held by the manager until init
/// settles, the manager is disposed, or the listener cancels.
final class _UserChangesAfterInitWaiter {
  _UserChangesAfterInitWaiter({
    required this.onInitDone,
    required this.onInitFailed,
    required this.onDisposed,
  });

  final void Function() onInitDone;
  final void Function(Object error, StackTrace stackTrace) onInitFailed;
  final void Function() onDisposed;
}
