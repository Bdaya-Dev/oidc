import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';

import 'package:oidc_core/src/models/json_based_object.dart';

part 'req.g.dart';

/// A class that describes an /authorize request.
///
/// Note: this class does NO special logic.
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: false,
  includeIfNull: false,
  explicitToJson: true,
  converters: OidcInternalUtilities.commonConverters,
)
class OidcAuthorizeRequest extends JsonBasedRequest {
  /// Create an OidcAuthorizeRequest.
  OidcAuthorizeRequest({
    required this.responseType,
    required this.clientId,
    required this.redirectUri,
    required this.scope,
    this.codeChallenge,
    this.codeChallengeMethod,
    super.extra,
    this.prompt,
    this.state,
    this.responseMode,
    this.nonce,
    this.display,
    this.maxAge,
    this.uiLocales,
    this.idTokenHint,
    this.loginHint,
    this.acrValues,
    this.requestUri,
    this.resource,
    this.dpopJkt,
    this.request,
  });

  /// REQUIRED.
  ///
  /// OpenID Connect requests MUST contain the openid scope value.
  ///
  /// If the "openid" scope value is not present,
  /// the behavior is entirely unspecified.
  ///
  /// Other scope values MAY be present.
  ///
  /// Scope values used that are not understood by an implementation
  /// SHOULD be ignored.
  ///
  /// See Sections [5.4](https://openid.net/specs/openid-connect-core-1_0.html#ScopeClaims) and [11](https://openid.net/specs/openid-connect-core-1_0.html#OfflineAccess) for additional scope values defined
  /// by this specification.
  @JsonKey(
    name: OidcConstants_AuthParameters.scope,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String> scope;

  /// REQUIRED.
  ///
  /// OAuth 2.0 Response Type value that determines the authorization processing
  /// flow to be used, including what parameters are returned from the endpoints
  /// used.
  ///
  /// When using the Authorization Code Flow, this value is code.
  ///
  /// see [OidcConstants_AuthorizationEndpoint_ResponseType] for possible values
  @JsonKey(
    name: OidcConstants_AuthParameters.responseType,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String> responseType;

  /// REQUIRED.
  ///
  /// OAuth 2.0 Client Identifier valid at the Authorization Server.
  @JsonKey(name: OidcConstants_AuthParameters.clientId)
  String clientId;

  /// REQUIRED.
  ///
  /// Redirection URI to which the response will be sent.
  ///
  /// This URI MUST exactly match one of the Redirection URI values for the
  /// Client pre-registered at the OpenID Provider, with the matching performed
  /// as described in [Section 6.2.1 of RFC3986 (Simple String Comparison)](https://datatracker.ietf.org/doc/html/rfc3986#section-6.2.1).
  ///
  /// When using this flow, the Redirection URI SHOULD use the https scheme;
  /// however, it MAY use the http scheme, provided that the Client Type is
  /// confidential, as defined in Section 2.1 of OAuth 2.0, and provided the OP
  /// allows the use of http Redirection URIs in this case.
  ///
  /// The Redirection URI MAY use an alternate scheme, such as one that is
  /// intended to identify a callback into a native application.
  @JsonKey(name: OidcConstants_AuthParameters.redirectUri)
  Uri redirectUri;

  /// RECOMMENDED.
  ///
  /// Opaque value used to maintain state between the request and the callback.
  ///
  /// Typically, Cross-Site Request Forgery (CSRF, XSRF)
  /// mitigation is done by cryptographically binding
  /// the value of this parameter with a browser cookie.
  @JsonKey(name: OidcConstants_AuthParameters.state)
  String? state;

  ///OPTIONAL.
  ///
  ///Informs the Authorization Server of the mechanism to be used for returning
  ///parameters from the Authorization Endpoint.
  ///
  ///This use of this parameter is NOT RECOMMENDED when the Response Mode that
  ///would be requested is the default mode specified for the Response Type.
  ///
  ///the possible values are defined in
  ///[OidcConstants_AuthorizeRequest_ResponseMode].
  @JsonKey(name: OidcConstants_AuthParameters.responseMode)
  String? responseMode;

  /// OPTIONAL for the Authorization Code Flow; REQUIRED for the Implicit and
  /// Hybrid Flows (response_type containing `id_token` or `token`) per OpenID
  /// Connect Core §3.2.2.1 / §3.3.2.1 — [generateUri] enforces this.
  ///
  /// String value used to associate a Client session with an ID Token,
  /// and to mitigate replay attacks.
  ///
  /// The value is passed through unmodified from the Authentication Request
  /// to the ID Token.
  ///
  /// Sufficient entropy MUST be present in the nonce values used to prevent
  /// attackers from guessing values. For implementation notes,
  /// see [Section 15.5.2](https://openid.net/specs/openid-connect-core-1_0.html#NonceNotes).
  @JsonKey(name: OidcConstants_AuthParameters.nonce)
  String? nonce;

  /// OPTIONAL.
  ///
  /// ASCII string value that specifies how the Authorization Server displays
  /// the authentication and consent user interface pages to the End-User.
  ///
  /// The defined values are in [OidcConstants_AuthorizeRequest_Display].
  ///
  /// The Authorization Server MAY also attempt to detect the capabilities of
  /// the User Agent and present an appropriate display.
  @JsonKey(name: OidcConstants_AuthParameters.display)
  String? display;

  /// OPTIONAL.
  ///
  /// Space delimited, case sensitive list of ASCII string values that specifies
  ///  whether the Authorization Server prompts the End-User
  /// for re-authentication and consent.
  ///
  /// The defined values are in [OidcConstants_AuthorizeRequest_Prompt]
  ///
  /// The prompt parameter can be used by the Client to make sure that the
  /// End-User is still present for the current session or to bring attention
  /// to the request.
  ///
  /// If this parameter contains none with any other value,
  /// an error is returned.
  @JsonKey(
    name: OidcConstants_AuthParameters.prompt,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String>? prompt;

  /// OPTIONAL.
  ///
  /// Maximum Authentication Age.
  ///
  /// Specifies the allowable elapsed time in seconds since the last time the
  /// End-User was actively authenticated by the OP.
  ///
  /// If the elapsed time is greater than this value, the OP MUST attempt to
  /// actively re-authenticate the End-User.
  ///
  /// The max_age request parameter corresponds to the
  /// [OpenID 2.0 PAPE max_auth_age request parameter](https://openid.net/specs/openid-provider-authentication-policy-extension-1_0.html#anchor8).
  ///
  /// When max_age is used, the ID Token returned MUST include an auth_time
  /// Claim Value.
  @JsonKey(name: OidcConstants_AuthParameters.maxAge)
  Duration? maxAge;

  /// OPTIONAL.
  ///
  /// End-User's preferred languages and scripts for the user interface,
  /// represented as a space-separated list of [BCP 47 (RFC 5646)](https://datatracker.ietf.org/doc/html/rfc5646) language tag values, ordered by preference.
  ///
  /// For instance, the value "fr-CA fr en" represents a preference for French
  /// as spoken in Canada, then French (without a region designation),
  /// followed by English (without a region designation).
  ///
  /// An error SHOULD NOT result if some or all of the requested locales
  /// are not supported by the OpenID Provider.
  @JsonKey(
    name: OidcConstants_AuthParameters.uiLocales,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String>? uiLocales;

  /// OPTIONAL.
  ///
  /// ID Token previously issued by the Authorization Server being passed as a
  /// hint about the End-User's current or past authenticated session with
  /// the Client.
  ///
  /// If the End-User identified by the ID Token is logged in or
  /// is logged in by the request, then the Authorization Server returns
  /// a positive response; otherwise, it SHOULD return an error,
  /// such as login_required.
  ///
  /// When possible, an id_token_hint SHOULD be present when prompt=none is
  /// used and an invalid_request error MAY be returned if it is not;
  /// however, the server SHOULD respond successfully when possible,
  /// even if it is not present.
  ///
  /// The Authorization Server need not be listed as an audience of the
  /// ID Token when it is used as an id_token_hint value.
  ///
  /// If the ID Token received by the RP from the OP is encrypted, to use it
  /// as an id_token_hint, the Client MUST decrypt the signed ID Token contained
  /// within the encrypted ID Token.
  ///
  /// The Client MAY re-encrypt the signed ID token to the Authentication Server
  /// using a key that enables the server to decrypt the ID Token, and use the
  /// re-encrypted ID token as the id_token_hint value.
  @JsonKey(name: OidcConstants_AuthParameters.idTokenHint)
  String? idTokenHint;

  /// OPTIONAL.
  ///
  /// Hint to the Authorization Server about the login identifier the End-User
  ///  might use to log in (if necessary).
  ///
  /// This hint can be used by an RP if it first asks the End-User for their
  /// e-mail address (or other identifier) and then wants to pass that value
  /// as a hint to the discovered authorization service.
  ///
  /// It is RECOMMENDED that the hint value match the value used for discovery.
  ///
  /// This value MAY also be a phone number in the format specified for the
  /// phone_number Claim.
  ///
  /// The use of this parameter is left to the OP's discretion.
  @JsonKey(name: OidcConstants_AuthParameters.loginHint)
  String? loginHint;

  /// OPTIONAL.
  ///
  /// Requested Authentication Context Class Reference values.
  ///
  /// Space-separated string that specifies the acr values that the
  /// Authorization Server is being requested to use for processing this
  /// Authentication Request, with the values appearing in order of preference.
  ///
  /// The Authentication Context Class satisfied by the authentication
  /// performed is returned as the acr Claim Value, as specified in [Section 2.2](https://openid.net/specs/openid-connect-basic-1_0.html#IDToken)
  ///
  /// The acr Claim is requested as a Voluntary Claim by this parameter.
  @JsonKey(
    name: OidcConstants_AuthParameters.acrValues,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String>? acrValues;

  /// REQUIRED, when using PKCE Extension.
  ///
  /// Code challenge.
  @JsonKey(name: OidcConstants_AuthParameters.codeChallenge)
  String? codeChallenge;

  /// OPTIONAL, defaults to "plain" if not present in the request.
  ///
  /// Code verifier transformation method is "S256" or "plain".
  @JsonKey(name: OidcConstants_AuthParameters.codeChallengeMethod)
  String? codeChallengeMethod;

  /// The single-use `request_uri` obtained from a Pushed Authorization Request
  /// (RFC 9126 §4).
  ///
  /// Deliberately excluded from serialization: when set, [generateUri] emits
  /// ONLY `client_id` + `request_uri` on the front channel (the authorization
  /// server resolves the rest of the already-pushed parameters by reference),
  /// and it must never appear in the PAR request body itself (RFC 9126 §2.1).
  /// Leave null for a normal (non-PAR) authorization request.
  @JsonKey(includeToJson: false)
  Uri? requestUri;

  /// RFC 8707 Resource Indicators: the resource(s) the client intends to access
  /// with the issued tokens. Emitted as one repeated `resource` query parameter
  /// per value (and likewise in the PAR request body).
  @JsonKey(name: OidcConstants_AuthParameters.resource)
  List<Uri>? resource;

  /// RFC 9449 §10: the JWK SHA-256 Thumbprint (`jkt`, per RFC 7638) of the DPoP
  /// proof key, sent to bind the issued authorization code to that key when
  /// Pushed Authorization Requests are NOT used.
  ///
  /// On the PAR path the identical binding is carried on the (back-channel) PAR
  /// request body instead (RFC 9126), so this member is only populated for a
  /// direct authorization request. When set, it is emitted on the front-channel
  /// authorization URL (and, when a JWT-Secured Authorization Request is used,
  /// inside the signed [request] object). Leave null when DPoP is disabled.
  @JsonKey(name: OidcConstants_AuthParameters.dpopJkt)
  String? dpopJkt;

  /// A JWT-Secured Authorization Request object (RFC 9101) carrying the
  /// authorization parameters by value.
  ///
  /// When set, [generateUri] emits `client_id` + `response_type` + `scope` +
  /// `request`; the authorization server reads the remaining parameters from
  /// the signed request object. Excluded from serialization (it IS the
  /// serialized form). Ignored when [requestUri] is also set (a PAR
  /// `request_uri` takes precedence).
  @JsonKey(includeToJson: false)
  String? request;

  /// converts the request into a JSON Map.
  @override
  Map<String, dynamic> toMap() => {
    ..._$OidcAuthorizeRequestToJson(this),
    ...super.toMap(),
  };

  /// Returns [authorizationEndpoint] with this request's parameters added to its
  /// query.
  ///
  /// With a [requestUri] (pushed authorization request) only `client_id` and
  /// `request_uri` are added. With a [request] object, `client_id`,
  /// `response_type`, `scope` and `request` are added. Otherwise the full
  /// parameter set is serialized. Throws if the request needs a `nonce` and has
  /// none.
  Uri generateUri(Uri authorizationEndpoint) {
    final requestUri = this.requestUri;
    final request = this.request;
    final Map<String, dynamic> params;
    if (requestUri != null) {
      // After a Pushed Authorization Request (RFC 9126 §4), the front-channel
      // authorization request carries ONLY `client_id` + `request_uri`; the
      // authorization server retrieves the (already-pushed) parameters by
      // reference.
      params = {
        OidcConstants_AuthParameters.clientId: clientId,
        OidcConstants_AuthParameters.requestUri: requestUri.toString(),
      };
    } else if (request != null) {
      // JAR (RFC 9101 / OpenID Connect Core §6.1): the signed request object
      // carries the parameters by value. `client_id` + `response_type` MUST
      // still appear as plain OAuth parameters (and `scope` for OIDC), matching
      // those inside the request object.
      params = {
        OidcConstants_AuthParameters.clientId: clientId,
        OidcConstants_AuthParameters.responseType:
            OidcInternalUtilities.joinSpaceDelimitedList(responseType),
        OidcConstants_AuthParameters.scope:
            OidcInternalUtilities.joinSpaceDelimitedList(scope),
        OidcConstants_AuthParameters.request: request,
      };
    } else {
      // Otherwise, serialize the full parameter set as usual. A front-channel
      // implicit/hybrid request MUST carry a nonce (OIDC Core §3.2.2.1 /
      // §3.3.2.1); enforce it here, the single choke point every usable
      // authorization URL passes through.
      _assertNonceForImplicitHybrid();
      params = OidcInternalUtilities.serializeQueryParameters(toMap());
    }
    return authorizationEndpoint.replace(
      queryParameters: {
        ...authorizationEndpoint.queryParameters,
        ...params,
      },
    );
  }

  /// Enforces the OpenID Connect Core §3.2.2.1 (Implicit) / §3.3.2.1 (Hybrid)
  /// rule that `nonce` is REQUIRED whenever the front-channel `response_type`
  /// returns an `id_token` or `token` directly from the Authorization Endpoint.
  ///
  /// This is a real `throw` (not an `assert`): nonce is a replay-protection
  /// control that must hold in release/profile builds, where asserts are
  /// stripped. Only invoked on the normal full-serialization path — the
  /// PAR-by-reference (`request_uri`) and JAR-by-value (`request`) branches are
  /// exempt because there the nonce travels inside the pushed/signed object,
  /// not the front-channel URL.
  void _assertNonceForImplicitHybrid() {
    final responseTypes = responseType
        .expand((e) => e.split(RegExp(r'\s+')))
        .where((e) => e.isNotEmpty)
        .toSet();
    final returnsFrontChannelToken =
        responseTypes.contains(
          OidcConstants_AuthorizationEndpoint_ResponseType.idToken,
        ) ||
        responseTypes.contains(
          OidcConstants_AuthorizationEndpoint_ResponseType.token,
        );
    final nonce = this.nonce;
    if (returnsFrontChannelToken && (nonce == null || nonce.isEmpty)) {
      throw const OidcException(
        'nonce is REQUIRED for the implicit and hybrid flows (OpenID Connect '
        'Core 1.0 §3.2.2.1 / §3.3.2.1): response_type contains "id_token" or '
        '"token" but no nonce was supplied.',
      );
    }
  }
}
