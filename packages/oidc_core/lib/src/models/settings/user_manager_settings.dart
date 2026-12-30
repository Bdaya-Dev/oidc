import 'package:oidc_core/oidc_core.dart';

/// The callback used to determine the `expiring` duration.
typedef OidcRefreshBeforeCallback = Duration? Function(OidcToken token);

/// The default refreshBefore function, which refreshes 1 minute before the token expires.
Duration? defaultRefreshBefore(OidcToken token) {
  return const Duration(minutes: 1);
}

/// The callback used by [OidcUserManagerSettings.isLoadedTokenAcceptable] to
/// decide, when tokens are loaded from the [OidcStore], whether the loaded token
/// should be treated as acceptable despite (or in the absence of) validation
/// errors.
///
/// It is asked during `init()` and `restoreSession()`, and also while the app
/// runs, before the manager uses a session that another tab of a web app has
/// saved.
///
/// When the provider no longer publishes the key that signed the stored
/// id_token, that one can't be checked. The manager then refreshes first and
/// asks about the user of the answer, before that user is signed in.
///
/// [validationErrors] is the exact list produced by the manager's internal
/// `validateUser` for the loaded id_token (empty when the token validated
/// cleanly).
///
/// Return:
/// - `true`  → accept the loaded token as-is and surface the user immediately,
///   skipping the refresh / userinfo round-trips.
/// - `false` → reject the loaded token (proceed to the discard branch, see
///   [OidcShouldRemoveInvalidTokenCallback]). The user of a running app is
///   signed out. All tabs share the stored session, so removing it removes it
///   for the other tabs too.
/// - `null`  → apply the default policy (the current, unchanged behavior:
///   refresh when expired, then re-validate).
///
/// When it throws, nobody is signed in and the session is kept, with the reason
/// [OidcStoredSessionKeptReason.checkFailed].
typedef OidcIsLoadedTokenAcceptableCallback =
    bool? Function(OidcUser user, List<Exception> validationErrors);

/// The callback used by [OidcUserManagerSettings.shouldRemoveInvalidToken] to
/// decide whether a loaded-but-invalid token is removed from the [OidcStore].
///
/// Invoked in the discard branch of cached-token loading with the loaded
/// [user] and its [validationErrors].
///
/// Return:
/// - `true`  → remove the cached tokens from the store.
/// - `false` → keep the cached tokens without signing anybody in. The session
///   is reported as kept, with the reason of the failure:
///   [OidcStoredSessionKeptReason.sessionRejected] when it was refused for good.
/// - `null`  → apply the default policy. It removes the tokens after
///   `invalid_grant`, and when the stored session fails a check for good, unless
///   [OidcUserManagerSettings.supportOfflineAuth] is enabled. It keeps them after
///   a failure that may pass, for example an unreachable provider, and when the
///   provider's new ID token isn't accepted.
///
/// It is not invoked when the provider's keys could not be checked, when the
/// session could not be saved to the store, when no user could be built from the
/// stored session, or when another tab of the app has saved a newer session
/// that is used instead of a refused one.
///
/// When it throws, nobody is signed in and the session is kept, with the reason
/// [OidcStoredSessionKeptReason.checkFailed].
typedef OidcShouldRemoveInvalidTokenCallback =
    bool? Function(OidcUser user, List<Exception> validationErrors);

/// Controls how [OidcUserManagerBase.init] restores a previously-cached user.
///
/// **This changes the DEFAULT `init()` semantics** (see [OidcInitMode.cacheFirst]
/// vs [OidcInitMode.blockingValidate]).
///
/// {@category Configuration}
enum OidcInitMode {
  /// **The new default.** `init()` restores the cached user by a PURE local
  /// deserialize (no network) and completes immediately, then revalidates in
  /// the background — refreshing the discovery document if it is stale
  /// (see [OidcUserManagerSettings.discoveryDocumentMaxAge]), refreshing the
  /// token if it is expired, and calling the userinfo endpoint when enabled.
  ///
  /// Background outcomes are surfaced through the existing channels:
  /// [OidcUserManagerBase.userChanges] emits when the user object changes and
  /// [OidcUserManagerBase.events] emits on failures. When there is no cached
  /// user (or no locally-cached discovery document), `init()` transparently
  /// falls back to the [blockingValidate] network path.
  ///
  /// This makes cold-start `init()` fast and offline-friendly at the cost of a
  /// brief window where the surfaced user has not yet been re-verified against
  /// the network.
  ///
  /// **Note — [OidcUserManagerBase.userChanges] emits TWICE on a cold start:**
  /// once for the locally-restored (unverified) user, then again for the
  /// background-rebuilt user once revalidation completes. The second object is
  /// distinct even when its claims are unchanged — its id_token is now VERIFIED
  /// (`parsedIdToken.isVerified == true`) and/or its token was refreshed — so
  /// this second emission is intentional and must not be deduplicated: it is how
  /// the verified/refreshed state is surfaced. Listeners that need a single
  /// settled value should key off `parsedIdToken.isVerified` (or use
  /// [blockingValidate]).
  cacheFirst,

  /// The pre-existing semantics (opt-in escape hatch): `init()` blocks until
  /// the discovery document is fetched/validated and the cached token is fully
  /// re-verified (and refreshed/userinfo-fetched) before completing. Choose
  /// this when callers must not observe an unverified user after `init()`.
  ///
  /// **Not a byte-for-byte replica of the pre-1.0 `init()` network behavior.**
  /// The discovery document is now served from the shared TTL cache
  /// (see [OidcUserManagerSettings.discoveryDocumentMaxAge], default 1 day), so
  /// a cached `.well-known` document within that window is NOT re-fetched — the
  /// old code fetched it on every `init()`. To reproduce the exact previous
  /// network behavior (a discovery fetch on every `init()`), also set
  /// `discoveryDocumentMaxAge: Duration.zero`.
  blockingValidate,
}

/// The callback used to determine the retry delay for offline mode refresh attempts.
typedef OidcOfflineRefreshRetryDelayCallback =
    Duration Function(
      int consecutiveFailures,
    );

/// Default threshold for emitting repeat refresh failure warnings.

/// The default retry delay function with exponential backoff.
/// Returns delays of: 30s, 1m, 2m, 4m, 5m (capped at 5 minutes), and stays at
/// 5 minutes for any number of further failures.
Duration defaultOfflineRefreshRetryDelay(int consecutiveFailures) {
  const baseDelay = Duration(seconds: 30);
  const maxDelay = Duration(minutes: 5);
  // Double the base delay once per failure after the first, stopping as soon
  // as the cap is reached. Computing `baseDelay * (1 << (n - 1))` first and
  // capping afterwards overflows: the product turns negative at 40 failures
  // and zero at 58, and a delay that small retries at once.
  var delay = baseDelay;
  for (var i = 1; i < consecutiveFailures && delay < maxDelay; i++) {
    delay *= 2;
  }
  return delay > maxDelay ? maxDelay : delay;
}

/// Controls whether the authorization-code login flow uses RFC 9126 Pushed
/// Authorization Requests (PAR).
///
/// Note: under PAR the authorization parameters are frozen when the PAR request
/// is posted (the front channel then carries only `client_id` + `request_uri`),
/// so parameters added by the `authorization` hook do NOT reach the server.
/// Supply such parameters via `extraAuthenticationParameters` instead — those
/// are part of the pushed request body.
///
/// {@category Configuration}
enum OidcPushedAuthorizationRequestsMode {
  /// Use PAR only when the authorization server requires it via discovery
  /// metadata (`require_pushed_authorization_requests` == true). Servers that
  /// don't require PAR behave exactly as without this setting (the default).
  auto,

  /// Always use PAR when the server advertises a
  /// `pushed_authorization_request_endpoint`.
  always,

  /// Never use PAR, even if the server requires it (the server will then reject
  /// the direct authorization request).
  never,
}

/// The configuration of an `OidcUserManager`.
///
/// Only [redirectUri] is required. The other options have defaults that suit
/// most apps.
///
/// ```dart
/// final settings = OidcUserManagerSettings(
///   // Must match a redirect URI registered with the provider.
///   redirectUri: Uri.parse('com.my.app://oauth2redirect'),
///   // Where the provider sends the user after logout.
///   postLogoutRedirectUri: Uri.parse('com.my.app://logout'),
///   scope: const ['openid', 'profile', 'email', 'offline_access'],
///   // Refresh the token 2 minutes before it expires.
///   refreshBefore: (token) => const Duration(minutes: 2),
///   // Keep the user signed in while the provider is unreachable.
///   supportOfflineAuth: true,
///   httpTimeout: const Duration(seconds: 30),
/// );
/// ```
///
/// {@category Get started}
/// {@category Configuration}
class OidcUserManagerSettings {
  /// Creates the settings. See the fields of this class for what each option
  /// does.
  const OidcUserManagerSettings({
    required this.redirectUri,
    this.uiLocales,
    this.extraTokenHeaders,
    this.scope = defaultScopes,
    this.prompt = const [],
    this.display,
    this.acrValues,
    this.maxAge,
    this.extraAuthenticationParameters,
    this.expiryTolerance = const Duration(minutes: 1),
    this.jwksCacheMaxAge = const Duration(days: 1),
    this.discoveryDocumentMaxAge = const Duration(days: 1),
    this.initMode = OidcInitMode.cacheFirst,
    this.metadataSeed,
    this.isLoadedTokenAcceptable,
    this.shouldRemoveInvalidToken,
    this.extraTokenParameters,
    this.postLogoutRedirectUri,
    this.options,
    this.frontChannelLogoutUri,
    this.userInfoSettings = const OidcUserInfoSettings(),
    this.frontChannelRequestListeningOptions =
        const OidcFrontChannelRequestListeningOptions(),
    this.refreshBefore = defaultRefreshBefore,
    this.allowedIdTokenAlgorithms,
    this.strictIssuerValidation = true,
    this.verifySignedMetadata = false,
    this.allowedSignedMetadataAlgorithms,
    this.expectedIssuer,
    this.pushedAuthorizationRequestsMode =
        OidcPushedAuthorizationRequestsMode.auto,
    this.dpop,
    this.allowedAudiences,
    this.resource,
    this.requestObject,
    this.revokeTokensOnLogout = true,
    this.getExpiresIn,
    this.sessionManagementSettings = const OidcSessionManagementSettings(),
    this.getIdToken,
    this.supportOfflineAuth = false,
    this.offlineRefreshRetryDelay = defaultOfflineRefreshRetryDelay,
    this.offlineRepeatFailureWarningThreshold = 3,
    this.hooks,
    this.extraRevocationParameters,
    this.extraRevocationHeaders,
    this.useMtlsEndpointAliases = false,
    this.dynamicClientRegistration,
    this.interactiveFlowMode = OidcInteractiveFlowMode.queue,
    this.interactiveFlowMaxWait,
    this.allowVisiblePromptNoneOnNative = false,
    this.httpTimeout,
    this.httpRetry,
  });

  /// The longest the manager waits for one HTTP request (headers and body)
  /// before giving up on it.
  ///
  /// Applies to every request the manager sends: discovery, JWKS, token,
  /// UserInfo, revocation, pushed authorization requests, dynamic client
  /// registration and the other back-channel calls. A request that takes
  /// longer fails with [OidcHttpTimeoutException], which names the method and
  /// the URL; callers that wrap it (for example `init()` failing to fetch the
  /// discovery document) keep it as the cause.
  ///
  /// Without an `httpClient`, each request uses its own client, which is
  /// closed when the timeout hits, so the request is cancelled. With your own
  /// `httpClient`, the timeout still applies: the request is sent as an
  /// aborting request and aborted when the timeout hits. package:http's
  /// `IOClient` and `BrowserClient` support that and cancel the request; a
  /// client that does not support aborting may keep the request running,
  /// although the manager has stopped waiting for it. The manager never closes
  /// your client.
  ///
  /// Keep it generous (tens of seconds, not a few). A timeout only stops the
  /// manager waiting; the server may still have processed the request. A
  /// refresh-token POST that times out after the server rotated the refresh
  /// token leaves the manager with the old one, and the next refresh then
  /// fails with `invalid_grant`, which requires the user to sign in again.
  ///
  /// Defaults to `null`: no timeout, so a request can wait as long as the
  /// platform's network stack allows. JWKS requests are the exception: without
  /// this setting each one is given 10 seconds.
  final Duration? httpTimeout;

  /// Retries the discovery and JWKS fetches when they fail before the whole
  /// response has arrived: a timeout or a failed connection.
  ///
  /// Only those two `GET` requests are retried. They are safe to send again
  /// (RFC 9110 §9.2.2). Every other request, the token request and the other
  /// `POST`s included, is sent once. A complete HTTP response is never retried,
  /// whatever its status. See [OidcHttpRetrySettings] for the errors that
  /// count, the backoff between attempts and the jitter.
  ///
  /// This helps when the first connection to the provider stalls or drops,
  /// for example on a mobile network that is just waking up. Without a retry,
  /// `init()` fails when the discovery fetch fails and no cached document is
  /// there to fall back to.
  ///
  /// Set [httpTimeout] as well. Each attempt gets its own [httpTimeout], so a
  /// stalled attempt ends and the next one starts. Without it, a stalled JWKS
  /// request still ends after 10 seconds, but a stalled discovery request is
  /// never retried, because nothing ends it.
  ///
  /// Retries also delay the fallbacks that only run after a fetch fails: a
  /// cached discovery document, and a stored JWKS within [jwksCacheMaxAge].
  ///
  /// With your own `httpClient`, every attempt goes through it. Without one,
  /// each attempt uses a new client, and so a new connection.
  ///
  /// [OidcUserManagerBase.dispose] ends a wait between attempts at once: no
  /// further attempt is sent, and the request fails with the error of the
  /// attempt before the wait.
  ///
  /// Defaults to `null`: no retry, so each request is sent once.
  final OidcHttpRetrySettings? httpRetry;

  /// The default scopes
  static const defaultScopes = ['openid'];

  /// Settings to control using the user_info endpoint.
  final OidcUserInfoSettings userInfoSettings;

  /// Optional explicit allowlist of JWS signing algorithms (canonical JWA
  /// names, e.g. `['RS256','ES256']`) that an id_token's `alg` header is
  /// permitted to use.
  ///
  /// When non-null, this list **replaces** the OP-advertised
  /// `id_token_signing_alg_values_supported` as the source of the verification
  /// allowlist (defense-in-depth: the RP stops trusting the OP's self-declared
  /// list). When null (the default), behavior is unchanged — the OP-advertised
  /// `id_token_signing_alg_values_supported` is used.
  ///
  /// `none` is always stripped regardless of this setting (existing behavior in
  /// [OidcUser]), so it can never be re-enabled via this list.
  ///
  /// Names must match `jose_plus`/JWA canonical casing (uppercase, e.g.
  /// `'RS256'`); a wrong-case or empty effective list will reject every
  /// id_token (fail-closed).
  ///
  /// Per OpenID Connect Core §3.1.3.7 (step 7) and RFC 8725 (JWT BCP) §3.1
  /// "Perform Algorithm Verification", which require the verifier to constrain
  /// accepted algorithms to an explicit caller-controlled set.
  final List<String>? allowedIdTokenAlgorithms;

  /// When `true` (the **default**), after the discovery document is loaded the
  /// manager asserts that its `issuer` matches the expected issuer per OIDC
  /// Discovery 1.0 §4.3 / RFC 8414 §3.3 ("If these values are not identical,
  /// the data contained in the response MUST NOT be used"), throwing an
  /// [OidcException] on mismatch. A rejected document is neither persisted
  /// nor kept in memory: after a failed `init()` the manager has no discovery
  /// document and every flow (including `getAccessToken()`, which used to
  /// return `null` there) throws instead of building a request. A rejected
  /// background (cache-first) refresh is treated like an unreachable network:
  /// the previously validated document stays in use and the restored session
  /// is still re-verified against it. A cached document that fails the check
  /// is discarded and fetched again.
  ///
  /// The expected issuer is [expectedIssuer] when set (compared exactly, see
  /// [OidcUtils.discoveryIssuerMatches]); otherwise it is derived from the
  /// well-known URL (OIDC §4.1 or RFC 8414 §3.1 layout). A derived issuer
  /// cannot tell `X` from `X/` (both layouts strip the terminating `/`), so
  /// for it a discovery `issuer` of `X/` is also accepted. An eagerly-supplied
  /// document with no [expectedIssuer], or a custom discovery URL that cannot be
  /// inverted, is not checked.
  ///
  /// Microsoft Entra ID multi-tenant (`common`/`organizations`, v2.0) keeps
  /// working: its templated issuer
  /// (`https://login.microsoftonline.com/{tenantid}/v2.0`) matches an
  /// [expectedIssuer] pinned to a concrete tenant. Other Entra authorities
  /// whose issuer differs from the URL they are served at:
  ///
  ///  - **Tenant addressed by domain name** (e.g.
  ///    `https://login.microsoftonline.com/contoso.onmicrosoft.com/v2.0`): the
  ///    issuer carries the tenant GUID. Use the GUID authority
  ///    (`https://login.microsoftonline.com/<tenant-GUID>/v2.0`) or set
  ///    [expectedIssuer] to that GUID issuer.
  ///  - **`consumers`** (`.../consumers/v2.0`): the issuer is the concrete
  ///    Microsoft-account tenant
  ///    (`https://login.microsoftonline.com/9188040d-6c67-4c5b-b112-36a304b66dad/v2.0`),
  ///    not a template. Set [expectedIssuer] to it.
  ///  - **v1 `common`** (`https://login.microsoftonline.com/common`): the issuer
  ///    is on another host (`https://sts.windows.net/{tenantid}/`). Set
  ///    [expectedIssuer] to `https://sts.windows.net/<tenant-GUID>/`.
  ///
  /// Providers whose discovery `issuer` genuinely differs from the URL it is
  /// served at (e.g. Azure AD B2C) need [expectedIssuer] set to that issuer.
  ///
  /// **Azure AD B2C** is the common case of a genuinely different issuer: with
  /// its default token-compatibility setting (the "Issuer (iss) claim"
  /// property, `AuthorityAndTenantGuid`), a discovery document fetched at
  /// `https://fabrikamb2c.b2clogin.com/fabrikamb2c.onmicrosoft.com/B2C_1_susi/v2.0/.well-known/openid-configuration`
  /// advertises
  /// `"issuer": "https://fabrikamb2c.b2clogin.com/775527ff-9a37-4307-8b3d-cc311f58d925/v2.0/"`
  /// — the tenant domain replaced by the tenant GUID, the policy segment
  /// dropped, with a trailing slash (see Microsoft's [token compatibility
  /// settings](https://learn.microsoft.com/azure/active-directory-b2c/tokens-overview#compatibility)
  /// and, for custom policies, [`IssuanceClaimPattern`](https://learn.microsoft.com/azure/active-directory-b2c/jwt-issuer-technical-profile)).
  /// Three ways to handle this, most to least preferred:
  ///
  ///  1. Switch the user flow/custom policy's "Issuer (iss) claim"
  ///     (`IssuanceClaimPattern` in custom policies) to `AuthorityWithTfp`,
  ///     and use the matching `/tfp/.../.well-known/openid-configuration`
  ///     discovery URL. This makes the issuer
  ///     `https://<host>/tfp/<tenant-GUID>/<policy>/v2.0/`, which is what that
  ///     discovery URL derives to by default (no [expectedIssuer] needed).
  ///     Microsoft documents this as the option for OpenID Connect
  ///     Discovery 1.0-compliant issuers. The path comparison is
  ///     case-sensitive, so the discovery URL's tenant and policy segments
  ///     must use the same casing B2C emits in the issuer (it may lower-case
  ///     the policy name); otherwise set [expectedIssuer].
  ///  2. Keep B2C's default issuer format and set [expectedIssuer] to the
  ///     actual issuer B2C returns, e.g. the GUID-form issuer shown above.
  ///  3. Last resort: set this to `false`, which only warns instead of
  ///     rejecting the document.
  ///
  /// When `false`, a mismatch is only logged as a warning and the document is
  /// still used. This was the default before; it lets a provider that is not
  /// the one the RP configured supply every endpoint, so only opt out when
  /// [expectedIssuer] cannot describe the provider.
  final bool strictIssuerValidation;

  /// Master gate for RFC 8414 §2.1 signed authorization-server metadata
  /// verification.
  ///
  /// When `true` AND the discovery document carries a `signed_metadata` member
  /// (RFC 8414 §2.1), the JWT is signature-verified against keys bootstrapped
  /// from the (TLS-fetched) plain `jwks_uri`, and its verified claims override
  /// the corresponding plain JSON values (RFC 8414 §3.2) before the document is
  /// issuer-validated and persisted.
  ///
  /// When `false` (the **default**), `signed_metadata` is ignored entirely and
  /// the plain JSON is used as-is — preserving out-of-the-box Microsoft Entra /
  /// Azure AD B2C compatibility (those IdPs do not emit `signed_metadata`).
  ///
  /// On a verification failure, the document is refused and NOT persisted
  /// (fail-closed — there is no fall back to the unverified plain document).
  /// Recommend `true` (with [allowedSignedMetadataAlgorithms] pinned) for
  /// FAPI / high-assurance deployments.
  final bool verifySignedMetadata;

  /// Optional explicit allowlist of JWS algorithms permitted for the
  /// `signed_metadata` JWT (canonical JWA names, e.g. `['RS256','ES256']`),
  /// mirroring [allowedIdTokenAlgorithms].
  ///
  /// `none` is ALWAYS stripped regardless of this list. When null (the
  /// default), any non-`none` algorithm the AS used is accepted; set this to
  /// pin a safe set (recommended). Names must use `jose_plus` canonical casing
  /// (uppercase, e.g. `'RS256'`).
  ///
  /// Only consulted when [verifySignedMetadata] is `true`.
  final List<String>? allowedSignedMetadataAlgorithms;

  /// Optional explicit issuer to compare the discovery document's `issuer`
  /// against (authoritative when set).
  ///
  /// When set it is ALSO the issuer an id_token's `iss` claim is validated
  /// against (OpenID Connect Core §3.1.3.7 step 2), overriding the advertised
  /// discovery `issuer`. This is the pin Microsoft Entra ID multi-tenant
  /// (`common`/`organizations`) RPs need: the OP advertises a non-substituted
  /// template issuer (`https://login.microsoftonline.com/{tenantid}/v2.0`) that
  /// never equals the concrete per-tenant `iss` a real id_token carries, so
  /// pinning the concrete tenant issuer here lets `validateUser` pass. When null
  /// (the default) the advertised `metadata.issuer` is used unchanged.
  ///
  /// When null (default) and a `discoveryDocumentUri` is present, the expected
  /// issuer is derived by stripping the trailing
  /// `.well-known/openid-configuration` segments from `discoveryDocumentUri`
  /// (the inverse of [OidcUtils.getOpenIdConfigWellKnownUri], which every
  /// in-repo call site uses to build the URL).
  ///
  /// Set this for issuers that contain a trailing slash, for custom/non-standard
  /// discovery URLs (e.g. Entra `?appid=` query, RFC 8414 insert-layout), or
  /// when constructing the manager with an eagerly-supplied `discoveryDocument`
  /// (no `discoveryDocumentUri` to derive from). It is also how Azure AD B2C
  /// users pin [strictIssuerValidation] to B2C's actual (GUID-form) issuer
  /// instead of relaxing that check — see [strictIssuerValidation] for the
  /// full set of options, including the spec-compliant `/tfp/` issuer format.
  ///
  /// Comparison against the discovery `issuer` is the spec-mandated
  /// simple-string match via [OidcUtils.discoveryIssuerMatches] (case-folds
  /// scheme+host only; path and trailing slash stay significant), plus
  /// Entra's `{tenantid}` template matching a concrete tenant segment.
  final Uri? expectedIssuer;

  /// Whether/when the authorization-code login flow uses RFC 9126 Pushed
  /// Authorization Requests (PAR). Defaults to
  /// [OidcPushedAuthorizationRequestsMode.auto] — follow the server's
  /// `require_pushed_authorization_requests` metadata, which is non-breaking
  /// for servers that don't require PAR.
  final OidcPushedAuthorizationRequestsMode pushedAuthorizationRequestsMode;

  /// Enables + configures DPoP (Demonstrating Proof of Possession, RFC 9449).
  ///
  /// When non-null, the manager generates a per-session DPoP proof key and
  /// attaches a DPoP proof to token requests, sender-constraining the issued
  /// tokens to that key. Null (the default) disables DPoP.
  final OidcDPoPSettings? dpop;

  /// Optional strict allowlist for additional ID-token audiences.
  ///
  /// The current client's `client_id` is always required to be present in the
  /// ID token's `aud` claim.
  ///
  /// When this value is `null` (the default), additional audiences are allowed.
  /// This follows OpenID Connect Core §3.1.3.7: an RP must verify that its own
  /// `client_id` is in `aud`; a token may contain multiple audiences.
  ///
  /// When non-null, this enables a stricter deployment policy: every audience
  /// in the ID token must be either this client's `client_id` or one of these
  /// configured values.
  ///
  /// For multi-audience ID tokens, the manager also requires `azp` to be
  /// present and equal to this client's `client_id`.
  final List<String>? allowedAudiences;

  /// RFC 8707 Resource Indicators: the protected resource(s) the issued tokens
  /// are intended for. When set, it is sent on the authorization request and on
  /// refresh/token requests (as one repeated `resource` parameter per value).
  final List<Uri>? resource;

  /// JWT-Secured Authorization Request (JAR, RFC 9101) settings. When set, the
  /// authorization request parameters are signed into a `request` object and
  /// the front-channel request collapses to `client_id` + `response_type` +
  /// `scope` + `request`.
  final OidcRequestObjectSettings? requestObject;

  /// Whether [OidcUserManagerBase.logout] also revokes the refresh and access
  /// tokens at the provider's `revocation_endpoint` (RFC 7009) before ending
  /// the session. Defaults to `true`.
  ///
  /// It also decides whether the new access token of a refresh is revoked when
  /// the user signed out before the refresh was over, with
  /// [OidcUserManagerBase.logout] or [OidcUserManagerBase.forgetUser].
  ///
  /// When somebody else signs in while a user is signed in, it decides whether
  /// the earlier user's tokens are revoked. That happens once the new session is
  /// saved, and nothing waits for it. Some providers end more than this session:
  /// with Google, the earlier user's access ends for all apps of your project,
  /// on every device. Nothing is revoked when the same user signs in again, or
  /// when the new user comes from another issuer.
  ///
  /// Revocation is best-effort: it is a no-op when the provider advertises no
  /// `revocation_endpoint`, and a revocation failure never blocks logout (it is
  /// logged and swallowed). A provider that doesn't answer holds a logout up for
  /// at most ten seconds. Set to `false` to keep logout purely front-channel.
  final bool revokeTokensOnLogout;

  /// Whether to support offline authentication or not.
  ///
  /// When this option is enabled, the user stays signed in with expired tokens
  /// while the server can't be contacted, and the refresh is retried. When the
  /// provider refuses the refresh token with `invalid_grant`, the user is signed
  /// out all the same.
  ///
  /// This parameter is disabled by default due to security concerns.
  final bool supportOfflineAuth;

  /// The retry delay calculation for offline mode refresh attempts.
  ///
  /// This callback receives the number of consecutive refresh failures and
  /// returns the duration to wait before the next retry attempt.
  ///
  /// The default implementation uses exponential backoff:
  /// - 1st failure: 30 seconds
  /// - 2nd failure: 1 minute
  /// - 3rd failure: 2 minutes
  /// - 4th failure: 4 minutes
  /// - 5th+ failure: 5 minutes (capped)
  ///
  /// This helps reduce battery usage and server load during extended outages.
  ///
  /// Every temporary failure of a refresh schedules a retry, also at start-up
  /// and in a call of the app. The retry sends a request even if the access
  /// token is still valid.
  ///
  /// The manager keeps a single retry scheduled at a time, and raises any
  /// delay shorter than 1 second to 1 second. While the retry waits,
  /// [OidcUserManagerBase.getAccessToken] returns the cached token without a
  /// request until it expires, and after that tries the server at most once
  /// every 30 seconds.
  ///
  /// When the provider asks for a longer wait with `Retry-After`, the retry and
  /// [OidcUserManagerBase.getAccessToken] wait that long, up to a year. A
  /// browser hides the header from the app unless the provider lists it in
  /// `Access-Control-Expose-Headers`.
  ///
  /// A custom callback may be called with large failure
  /// counts during a long outage, so it should return a capped delay. If it
  /// throws, the default delay is used.
  final OidcOfflineRefreshRetryDelayCallback offlineRefreshRetryDelay;

  /// The number of consecutive refresh failures before emitting a warning.
  ///
  /// Set to `0` or a negative value to disable repeat failure warnings.
  final int offlineRepeatFailureWarningThreshold;

  /// see [OidcAuthorizeRequest.redirectUri].
  final Uri redirectUri;

  /// see [OidcEndSessionRequest.postLogoutRedirectUri].
  final Uri? postLogoutRedirectUri;

  /// The address that the provider loads to sign the user out (front-channel
  /// logout), on the web only. Register it with the provider first.
  ///
  /// A request there deletes the stored session unless it names another `iss` or
  /// `sid`. That goes for one that arrives while the app is closed too, which
  /// `init()` carries out. Without this address, all of them are ignored.
  ///
  /// A request is for this manager when it has the path and the query parameters
  /// of this address. With several managers, add the id of this one as the
  /// `managerId` parameter.
  final Uri? frontChannelLogoutUri;

  /// The options to use when listening to platform channels.
  ///
  /// [frontChannelLogoutUri] must be set for this to work.
  final OidcFrontChannelRequestListeningOptions
  frontChannelRequestListeningOptions;

  /// see [OidcAuthorizeRequest.scope].
  final List<String> scope;

  /// see [OidcAuthorizeRequest.prompt].
  final List<String> prompt;

  /// see [OidcAuthorizeRequest.display].
  final String? display;

  /// see [OidcAuthorizeRequest.uiLocales].
  final List<String>? uiLocales;

  /// see [OidcAuthorizeRequest.acrValues].
  final List<String>? acrValues;

  /// see [OidcAuthorizeRequest.maxAge]
  final Duration? maxAge;

  /// see [OidcAuthorizeRequest.extra]
  final Map<String, dynamic>? extraAuthenticationParameters;

  /// see [OidcTokenRequest.extra]
  final Map<String, String>? extraTokenHeaders;

  /// see [OidcTokenRequest.extra]
  final Map<String, dynamic>? extraTokenParameters;

  /// see [OidcRevocationRequest.extra]
  final Map<String, dynamic>? extraRevocationParameters;

  /// Extra headers to send with the revocation request.
  final Map<String, String>? extraRevocationHeaders;

  /// see [OidcIdTokenVerificationOptions.expiryTolerance].
  final Duration expiryTolerance;

  /// How long a persisted (offline) JWKS may be served as a fallback when the
  /// OP's `jwks_uri` is unreachable, before it is treated as stale and
  /// id_token/logout_token verification fails-closed instead of trusting a
  /// possibly-rotated key.
  ///
  /// Threaded into [OidcJwksStoreLoader.staleCacheMaxAge] for every id_token
  /// and front-channel/logout-token verification. Lower it for
  /// high-assurance/FAPI deployments; raise it for longer offline tolerance.
  ///
  /// Defaults to `const Duration(days: 1)`. Per OpenID Connect Core 1.0 §10.1.1
  /// (Rotation of Asymmetric Signing Keys), an RP must obtain rotated keys and
  /// must not pin a stale/retired key set indefinitely.
  final Duration jwksCacheMaxAge;

  /// How long a persisted discovery document may be served from the
  /// [OidcStore] before it is treated as stale and re-fetched from the network.
  ///
  /// The document is persisted alongside a sidecar epoch-millis fetched-at
  /// timestamp (mirroring [OidcJwksStoreLoader]'s `::oidc_jwks_fetched_at`
  /// pattern, under the `::oidc_discovery_fetched_at` key). Within this window
  /// the manager skips the network `.well-known` fetch and uses the cached
  /// document; beyond it the document is refreshed (in the background under
  /// [OidcInitMode.cacheFirst], blocking under [OidcInitMode.blockingValidate]).
  /// If the refresh fails (e.g. offline), the stale cached document is still
  /// served (mirroring the JWKS loader's offline-fallback behavior).
  ///
  /// [Duration.zero]/negative disables the TTL cache — every `init()` re-fetches
  /// the document (the cached copy remains only as an offline fallback).
  ///
  /// Defaults to `const Duration(days: 1)`, matching [jwksCacheMaxAge] and the
  /// ~24h OP-metadata TTL used by MSAL. (oidc-client-ts caches OP metadata
  /// only in-memory for the session; this persists it across restarts.)
  final Duration discoveryDocumentMaxAge;

  /// Controls how [OidcUserManagerBase.init] restores a cached user.
  ///
  /// Defaults to [OidcInitMode.cacheFirst] — **this changes the default
  /// `init()` semantics** to restore the cached user locally (no network) and
  /// revalidate in the background. Set to [OidcInitMode.blockingValidate] to
  /// keep the previous behavior (block on the network until the cached token is
  /// fully re-verified before `init()` completes).
  ///
  /// [OidcInitMode.blockingValidate] is close to but NOT a byte-for-byte replica
  /// of the pre-1.0 `init()`: the discovery document is now served from the
  /// [discoveryDocumentMaxAge] TTL cache, so a `.well-known` fetch within that
  /// window is skipped. Combine it with `discoveryDocumentMaxAge: Duration.zero`
  /// to also restore the previous fetch-on-every-`init()` network behavior.
  final OidcInitMode initMode;

  /// An optional base discovery document whose members are merged UNDER the
  /// fetched (or cached) document — the fetched/cached values override the seed
  /// (matching oidc-client-ts `metadataSeed` semantics).
  ///
  /// Use this to supply endpoints an OP omits from its `.well-known` document,
  /// or to prime the manager before the first network fetch. The seed does not
  /// affect the eagerly-supplied [OidcUserManagerBase] (non-`.lazy`) constructor
  /// path, which is a full override and stays untouched. The seed is applied
  /// in-memory on every load and is never persisted.
  final OidcProviderMetadata? metadataSeed;

  /// Optional developer control over whether a token loaded from the store is
  /// accepted despite (or in the absence of) validation errors. See
  /// [OidcIsLoadedTokenAcceptableCallback].
  ///
  /// Defaults to `null` — the current behavior is preserved exactly.
  final OidcIsLoadedTokenAcceptableCallback? isLoadedTokenAcceptable;

  /// Optional developer control over whether a loaded-but-invalid token is
  /// removed from the store. See [OidcShouldRemoveInvalidTokenCallback].
  ///
  /// Defaults to `null`, which applies the default policy described there.
  final OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken;

  /// Settings related to the session management spec.
  final OidcSessionManagementSettings sessionManagementSettings;

  /// How early the token gets refreshed.
  ///
  /// for example:
  ///
  /// - if `Duration.zero` is returned, the token gets refreshed once it's expired.
  /// - (default) if `Duration(minutes: 1)` is returned, it will refresh the token 1 minute before it expires.
  /// - if `null` is returned, automatic refresh is disabled.
  final OidcRefreshBeforeCallback? refreshBefore;

  /// overrides a token's expires_in value.
  ///
  /// When it throws during a refresh, the refresh fails for now: the session is
  /// kept and the provider's new refresh token is saved.
  final Duration? Function(OidcTokenResponse tokenResponse)? getExpiresIn;

  /// pass this function to control how an `id_token` is fetched from a
  /// token response.
  ///
  /// This can be used to trick the user manager into using a JWT `access_token`
  /// as an `id_token` for example.
  ///
  /// When it throws while the stored session is checked at start-up, nobody is
  /// signed in and the session is kept, with the reason
  /// [OidcStoredSessionKeptReason.checkFailed].
  final Future<String?> Function(OidcToken token)? getIdToken;

  /// platform-specific options.
  final OidcPlatformSpecificOptions? options;

  /// What this manager's interactive browser flows do when another manager's
  /// flow holds the native browser. Defaults to
  /// [OidcInteractiveFlowMode.queue]: wait in line.
  ///
  /// Applies to the native browser flows of Android, iOS and macOS
  /// (`ASWebAuthenticationSession`). A second flow from the SAME manager
  /// always replaces the first one, whose call then returns `null`.
  final OidcInteractiveFlowMode interactiveFlowMode;

  /// How long an interactive browser flow waits for another manager's flow to
  /// end before it fails with [OidcInteractionInProgressException]. Only used
  /// in [OidcInteractiveFlowMode.queue] mode.
  ///
  /// `null` (the default) waits for as long as it takes: the other flow ends
  /// when its user finishes, closes the browser, or its `flowTimeoutSeconds`
  /// expires. Cancel a waiting flow with `cancelInteraction()`.
  ///
  /// The limit only covers the time spent in the queue. Once a flow is
  /// promoted it no longer applies, so on Android a promoted flow still waits
  /// for the app to return to the foreground.
  final Duration? interactiveFlowMaxWait;

  /// Whether [OidcUserManagerBase.signInSilent] may fall back to a VISIBLE
  /// `prompt=none` authorization request on a non-web platform when there is
  /// no refresh token. Defaults to `false`.
  ///
  /// On the web, `prompt=none` runs in a hidden iframe. Android, iOS, macOS
  /// and desktop have no hidden equivalent: the request opens a Custom Tab, an
  /// authentication sheet (with the iOS "wants to use ... to sign in" alert)
  /// or a browser window, and some providers reject `prompt=none` from native
  /// clients outright. With this `false`, `signInSilent()` opens nothing there
  /// and throws [OidcSilentSignInUnavailableException]. Set it to `true` only
  /// if you accept that the user sees a browser briefly, for example to
  /// detect an existing desktop browser session on first launch.
  ///
  /// The web is not affected.
  final bool allowVisiblePromptNoneOnNative;

  /// Customized hooks to modify the user manager behavior.
  final OidcUserManagerHooks? hooks;

  /// RFC 8705 §5: when `true`, every request the manager makes directly to the
  /// authorization server (token for every grant, UserInfo, revocation,
  /// introspection, PAR, device authorization and dynamic client registration)
  /// resolves its endpoint through the server's `mtls_endpoint_aliases`,
  /// falling back to the conventional endpoint when a given alias is absent,
  /// via [OidcUserManagerBase.resolveEndpoint] /
  /// [OidcProviderMetadata.resolveEndpoint]. Aliases of front-channel endpoints
  /// are ignored (RFC 8705 §5), and `jwks_uri` is never aliased.
  ///
  /// Defaults to `false`. This is NOT auto-inferred from the selected client
  /// authentication method: an mTLS-authenticating client only needs the alias
  /// endpoints when the server publishes them, and enabling it must be an
  /// explicit deployment decision (RFC 8705 §5).
  ///
  /// Note: this setting only governs endpoint selection. The client certificate
  /// is presented by the manager's `httpClient`; build one with
  /// [OidcMtls.createHttpClient].
  final bool useMtlsEndpointAliases;

  /// Enables + configures RFC 7591 Dynamic Client Registration.
  ///
  /// When non-null, `init()` registers the client at the discovery document's
  /// `registration_endpoint` (reusing a previously-persisted registration when
  /// one exists for this issuer) and swaps
  /// [OidcUserManagerBase.clientCredentials] to the issued credentials before
  /// any token/authorization request is built. Null (the default) disables DCR
  /// and preserves today's behaviour exactly.
  final OidcDynamicClientRegistrationSettings? dynamicClientRegistration;
}

///
///
/// {@category Configuration}
class OidcUserInfoSettings {
  ///
  const OidcUserInfoSettings({
    this.accessTokenLocation =
        OidcUserInfoAccessTokenLocations.authorizationHeader,
    this.requestMethod = OidcConstants_RequestMethod.get,
    this.sendUserInfoRequest = true,
    this.followDistributedClaims = true,
    this.getAccessTokenForDistributedSource,
    this.validateSignedResponseClaims = true,
    this.requireSignedResponseIssAud = false,
  });

  /// Where to put the access token.
  final OidcUserInfoAccessTokenLocations accessTokenLocation;

  /// Request method to use (POST/GET).
  final String requestMethod;

  /// Whether to send the user info request.
  ///
  /// true by default.
  final bool sendUserInfoRequest;

  /// Whether to try to follow and resolve Distributed Claims or not.
  final bool followDistributedClaims;

  /// this function gets called whenever there is an endpoint with no access token,
  /// to try and get the access token.
  final Future<String?> Function(String, Uri)?
  getAccessTokenForDistributedSource;

  /// When the UserInfo endpoint returns a signed JWT
  /// (`Content-Type: application/jwt`) that was verified against the keyStore,
  /// validate its `iss`/`aud`/`exp` claims per OIDC Core 5.3.2/5.3.4.
  ///
  /// `iss` (when present) MUST exactly match the OP issuer; `aud` (when present)
  /// MUST contain the RP `client_id`; `exp` (when present) MUST NOT be past
  /// (within `expiryTolerance`).
  ///
  /// Set `false` to opt out (e.g. a non-conformant OP). Has no effect on plain
  /// `application/json` responses.
  ///
  /// Defaults to `true`.
  final bool validateSignedResponseClaims;

  /// Upgrades the OIDC Core 5.3.2 SHOULD for `iss`/`aud` presence on a signed
  /// UserInfo JWT to a MUST.
  ///
  /// When `true`, a signed (verified) UserInfo JWT that omits `iss` OR `aud` is
  /// rejected. Default `false` stays lenient (validate only when the claim is
  /// present), matching common OP behaviour and the spec's SHOULD. Enable for
  /// FAPI/strict deployments.
  ///
  /// Ignored when [validateSignedResponseClaims] is `false`.
  final bool requireSignedResponseIssAud;
}

///
///
/// {@category Configuration}
class OidcSessionManagementSettings {
  ///
  const OidcSessionManagementSettings({
    this.enabled = false,
    this.interval = const Duration(seconds: 5),
    this.stopIfErrorReceived = true,
    this.endSessionConfirmationTimeout = const Duration(seconds: 10),
  });

  /// pass `true` if you want to enable the session checking.
  ///
  /// default is false.
  final bool enabled;

  /// how often do you want to ask the server for user status.
  ///
  /// default is 5 seconds.
  final Duration interval;

  /// if the OP sends us an "error" responses when checking for status, it's pointless to ask for status after it.
  ///
  /// by default this is true.
  final bool stopIfErrorReceived;

  /// How long the one-off `check_session_iframe` probe made after an
  /// RP-initiated logout waits for the OP's answer before reporting
  /// [OidcEndSessionConfirmationOutcome.timedOut] on
  /// [OidcUserManagerBase.events] (see [OidcEndSessionConfirmationEvent]).
  ///
  /// The probe never delays logout (it starts just before the user is
  /// forgotten, and its answer arrives after), so this only bounds how long its hidden iframe may linger and when the
  /// event is emitted. It covers loading the OP iframe document over the
  /// network plus a postMessage round trip; the probe re-sends its
  /// postMessage every [interval], so the default (twice the default
  /// [interval]) leaves room for one retry.
  ///
  /// default is 10 seconds.
  final Duration endSessionConfirmationTimeout;
}
