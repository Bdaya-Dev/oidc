import 'package:http/http.dart';
import 'package:oidc_core/oidc_core.dart';

/// The input of the token hook: everything needed for one request to the
/// token endpoint.
///
/// The manager builds one for every token endpoint call: the authorization
/// code exchange, refresh (manual and automatic), the password and device code
/// grants, and token exchange. A hook may change any field before the request
/// is sent.
///
/// {@category Hooks}
class OidcTokenHookRequest {
  /// Creates a token hook request.
  OidcTokenHookRequest({
    required this.metadata,
    required this.tokenEndpoint,
    required this.request,
    required this.credentials,
    required this.headers,
    required this.options,
    required this.client,
  });

  /// The provider metadata (discovery document) the request is made against.
  OidcProviderMetadata metadata;

  /// The token endpoint the request is sent to.
  Uri tokenEndpoint;

  /// The grant request whose fields form the form-encoded body.
  OidcTokenRequest request;

  /// How the client authenticates to the token endpoint (RFC 6749, section
  /// 2.3), or null to add none. An `Authorization` header in [headers] and a
  /// client secret in [request] are still sent.
  OidcClientAuthentication? credentials;

  /// Extra HTTP headers sent with the request, or null for none.
  Map<String, String>? headers;

  /// The platform-specific options of the manager settings, or null when the
  /// settings have none.
  OidcPlatformSpecificOptions? options;

  /// The HTTP client used for the request, or null to use the default.
  Client? client;
}

/// The input of the authorization hook: one interactive authorization request.
///
/// The manager builds it when it needs the user to authorize in a browser or
/// web view.
///
/// {@category Hooks}
class OidcAuthorizationHookRequest {
  /// Creates an authorization hook request.
  OidcAuthorizationHookRequest({
    required this.metadata,
    required this.request,
    required this.options,
    required this.preparationResult,
  });

  /// The provider metadata (discovery document) the request is made against.
  OidcProviderMetadata metadata;

  /// The authorization request whose parameters form the authorization URL.
  OidcAuthorizeRequest request;

  /// The platform-specific options that control how the flow is presented.
  OidcPlatformSpecificOptions options;

  /// Values the platform prepared before the flow started, passed unchanged
  /// to the default execution.
  ///
  /// It carries the manager's [OidcInteractiveFlowContext] and, on web in
  /// popup mode, the popup window opened before the flow so the browser does
  /// not block it.
  Map<String, dynamic> preparationResult;
}

/// The input of the revocation hook: one token revocation request (RFC 7009).
///
/// The manager builds one when it revokes the current access token or refresh
/// token.
///
/// {@category Hooks}
class OidcRevocationHookRequest {
  /// Creates a revocation hook request.
  OidcRevocationHookRequest({
    required this.metadata,
    required this.request,
    required this.options,
    required this.revocationEndpoint,
    required this.client,
    required this.credentials,
    required this.headers,
  });

  /// The revocation endpoint the request is sent to.
  Uri revocationEndpoint;

  /// The provider metadata (discovery document) the request is made against.
  OidcProviderMetadata metadata;

  /// The revocation request, holding the token and its type hint.
  OidcRevocationRequest request;

  /// The platform-specific options of the call.
  OidcPlatformSpecificOptions options;

  /// The HTTP client used for the request, or null to use the default.
  Client? client;

  /// How the client authenticates to the revocation endpoint, or null to add
  /// none. An `Authorization` header in [headers] and client credentials among
  /// the parameters of [request] are still sent.
  OidcClientAuthentication? credentials;

  /// Extra HTTP headers sent with the request, or null for none.
  Map<String, String>? headers;
}

/// A collection of hooks for the OIDC User Manager.
///
/// Each hook can change the request, replace the default execution or change
/// the response of one kind of call. Unset hooks leave the default behavior
/// untouched. Pass this object as the `hooks` setting of the manager.
///
/// {@category Hooks}
class OidcUserManagerHooks {
  /// Creates a collection of hooks.
  ///
  /// [revocation] is not a constructor parameter; assign it to the field
  /// after construction.
  OidcUserManagerHooks({
    this.token,
    this.authorization,
  });

  /// The hook around every request to the token endpoint.
  ///
  /// It runs for the authorization code exchange, the password and device code
  /// grants, refresh (manual and automatic) and token exchange. The default
  /// execution sends the request through the token endpoint client, including
  /// client authentication and DPoP proofs.
  ///
  /// When it throws during a refresh after the provider has answered, the
  /// refresh fails for now and the session is kept. The old refresh token may
  /// be spent by then, so the one in the provider's answer is saved as it came,
  /// without what the hook would have changed. A hook that replaces the refresh
  /// token has to accept that one in the next request.
  OidcHookMixin<OidcTokenHookRequest, OidcTokenResponse>? token;

  /// The hook around the interactive authorization step.
  ///
  /// It runs once the authorization request is built and before any token
  /// exchange. The default execution opens the platform's browser flow and
  /// returns the authorization response. A null response means no response
  /// was received, for example because the user closed the browser; the
  /// manager then returns without a user.
  ///
  /// The sign-in is stored under the `state` of the request. A hook that changes
  /// it has to put the original one back into the response.
  OidcHookMixin<OidcAuthorizationHookRequest, OidcAuthorizeResponse?>?
  authorization;

  /// The hook around token revocation requests.
  ///
  /// It runs when the manager revokes the access token or the refresh token.
  /// The default execution sends the request to the revocation endpoint. When
  /// the final response is null, the manager treats the revocation as failed,
  /// and `revokeAccessToken` and `revokeRefreshToken` do not forget the user.
  /// A `logout` goes on regardless.
  OidcHookMixin<OidcRevocationHookRequest, OidcRevocationResponse?>? revocation;

  /// Runs a token endpoint call through the [token] hook.
  ///
  /// Returns the response of [defaultExecution] as changed by the hook, or the
  /// plain response of [defaultExecution] when [token] is null.
  Future<OidcTokenResponse> executeToken({
    required OidcTokenHookRequest request,
    required OidcHookExecution<OidcTokenHookRequest, OidcTokenResponse>
    defaultExecution,
  }) {
    return token.execute(
      request: request,
      defaultExecution: defaultExecution,
    );
  }

  /// Runs an authorization step through the [authorization] hook.
  ///
  /// Returns the response of [defaultExecution] as changed by the hook, or the
  /// plain response of [defaultExecution] when [authorization] is null.
  Future<OidcAuthorizeResponse?> executeAuthorization({
    required OidcAuthorizationHookRequest request,
    required OidcHookExecution<
      OidcAuthorizationHookRequest,
      OidcAuthorizeResponse?
    >
    defaultExecution,
  }) {
    return authorization.execute(
      request: request,
      defaultExecution: defaultExecution,
    );
  }

  /// Runs a revocation request through the [revocation] hook.
  ///
  /// Returns the response of [defaultExecution] as changed by the hook, or the
  /// plain response of [defaultExecution] when [revocation] is null.
  Future<OidcRevocationResponse?> executeRevocation({
    required OidcRevocationHookRequest request,
    required OidcHookExecution<
      OidcRevocationHookRequest,
      OidcRevocationResponse?
    >
    defaultExecution,
  }) {
    return revocation.execute(
      request: request,
      defaultExecution: defaultExecution,
    );
  }
}
