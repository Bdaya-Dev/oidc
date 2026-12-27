import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';
part 'req.g.dart';

/// See https://developer.okta.com/docs/reference/api/oidc/
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: false,
  includeIfNull: false,
  explicitToJson: true,
  converters: OidcInternalUtilities.commonConverters,
)
class OidcTokenRequest extends JsonBasedRequest {
  /// Creates a token request for any [grantType].
  ///
  /// Only [grantType] is required. Prefer the named constructors, which set the
  /// fields their grant needs and leave the rest null.
  OidcTokenRequest({
    required this.grantType,
    this.clientId,
    this.clientSecret,
    this.code,
    this.codeVerifier,
    this.username,
    this.password,
    this.assertion,
    this.audience,
    this.subjectTokenType,
    this.subjectToken,
    this.actorTokenType,
    this.actorToken,
    this.redirectUri,
    this.refreshToken,
    this.scope,
    this.deviceCode,
    this.resource,
    this.requestedTokenType,
    super.extra,
  });

  /// Token Exchange (RFC 8693): exchanges a [subjectToken] (and optionally an
  /// [actorToken] for delegation) for a new token, optionally narrowed to an
  /// [audience] and/or [resource]s.
  OidcTokenRequest.tokenExchange({
    required String this.subjectToken,
    required String this.subjectTokenType,
    this.actorToken,
    this.actorTokenType,
    this.audience,
    this.resource,
    this.requestedTokenType,
    this.scope,
    this.clientId,
    this.clientSecret,
    super.extra,
  }) : grantType = OidcConstants_GrantType.tokenExchange,
       code = null,
       codeVerifier = null,
       redirectUri = null,
       assertion = null,
       deviceCode = null,
       refreshToken = null,
       username = null,
       password = null;

  /// Creates an authorization code grant request (RFC 6749, section 4.1.3).
  ///
  /// [code] is the code from the authorization response. Pass [codeVerifier] when
  /// the authorization request used PKCE (RFC 7636), and [redirectUri] when the
  /// authorization request included one.
  OidcTokenRequest.authorizationCode({
    required String this.code,
    this.redirectUri,
    this.clientId,
    this.clientSecret,
    this.codeVerifier,
    this.resource,
    super.extra,
  }) : grantType = OidcConstants_GrantType.authorizationCode,
       username = null,
       password = null,
       assertion = null,
       deviceCode = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null,
       refreshToken = null,
       scope = null;

  /// Creates a refresh token grant request (RFC 6749, section 6).
  ///
  /// [scope], when given, asks for a narrower scope than the original grant.
  OidcTokenRequest.refreshToken({
    required String this.refreshToken,
    this.clientId,
    this.clientSecret,
    this.scope,
    this.resource,
    super.extra,
  }) : grantType = OidcConstants_GrantType.refreshToken,
       codeVerifier = null,
       redirectUri = null,
       username = null,
       deviceCode = null,
       password = null,
       assertion = null,
       code = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null;

  /// Creates a resource owner password credentials grant request (RFC 6749,
  /// section 4.3.2).
  OidcTokenRequest.password({
    required String this.username,
    required String this.password,
    required List<String> this.scope,
    this.clientId,
    this.clientSecret,
    super.extra,
  }) : grantType = OidcConstants_GrantType.password,
       code = null,
       codeVerifier = null,
       redirectUri = null,
       assertion = null,
       deviceCode = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null,
       refreshToken = null;

  /// Creates a client credentials grant request (RFC 6749, section 4.4.2).
  OidcTokenRequest.clientCredentials({
    this.scope,
    this.clientId,
    this.clientSecret,
    super.extra,
  }) : grantType = OidcConstants_GrantType.clientCredentials,
       code = null,
       codeVerifier = null,
       redirectUri = null,
       assertion = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null,
       refreshToken = null,
       username = null,
       deviceCode = null,
       password = null;

  /// Creates a SAML 2.0 bearer assertion grant request (RFC 7522).
  ///
  /// [assertion] is the SAML assertion sent in the `assertion` parameter.
  OidcTokenRequest.saml2({
    required String this.assertion,
    this.scope,
    this.clientId,
    this.clientSecret,
    super.extra,
  }) : grantType = OidcConstants_GrantType.saml2Bearer,
       code = null,
       codeVerifier = null,
       redirectUri = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null,
       refreshToken = null,
       username = null,
       password = null,
       deviceCode = null;

  /// Creates a device access token request (RFC 8628, section 3.4).
  ///
  /// [deviceCode] is the value from the device authorization response.
  OidcTokenRequest.deviceCode({
    required String this.deviceCode,
    this.clientId,
    this.clientSecret,
    this.scope,
    super.extra,
  }) : grantType = OidcConstants_GrantType.deviceCode,
       code = null,
       assertion = null,
       codeVerifier = null,
       redirectUri = null,
       audience = null,
       subjectTokenType = null,
       subjectToken = null,
       actorTokenType = null,
       actorToken = null,
       refreshToken = null,
       username = null,
       password = null;

  /// The `grant_type` parameter.
  ///
  /// Identifies the grant being presented, for example one of the values in
  /// [OidcConstants_GrantType].
  @JsonKey(name: OidcConstants_AuthParameters.grantType)
  String grantType;

  /// REQUIRED, if using the Authorization Code Flow.
  ///
  /// This is the code you received from the /authorize response
  @JsonKey(name: OidcConstants_AuthParameters.code)
  String? code;

  /// REQUIRED if client secret (or any other Client Authentication mechanism)
  /// is not available.
  @JsonKey(name: OidcConstants_AuthParameters.clientId)
  String? clientId;

  /// REQUIRED if client secret (or any other Client Authentication mechanism)
  /// is not available.
  @JsonKey(name: OidcConstants_AuthParameters.clientSecret)
  String? clientSecret;

  /// REQUIRED, if using PKCE.
  ///
  /// Code verifier.
  @JsonKey(name: OidcConstants_AuthParameters.codeVerifier)
  String? codeVerifier;

  /// The `username` parameter of the password grant (RFC 6749, section 4.3.2).
  @JsonKey(name: OidcConstants_AuthParameters.username)
  String? username;

  /// The `password` parameter of the password grant (RFC 6749, section 4.3.2).
  @JsonKey(name: OidcConstants_AuthParameters.password)
  String? password;

  /// The `assertion` parameter, carrying the SAML assertion for the SAML 2.0
  /// bearer grant (RFC 7522) or the JWT for the JWT bearer grant (RFC 7523).
  @JsonKey(name: OidcConstants_AuthParameters.assertion)
  String? assertion;

  /// The `audience` parameter of a token exchange request (RFC 8693, section 2.1).
  ///
  /// The logical name of the target service where the requested token will be
  /// used.
  @JsonKey(name: OidcConstants_AuthParameters.audience)
  String? audience;

  /// The `subject_token_type` parameter of a token exchange request (RFC 8693,
  /// section 2.1).
  ///
  /// An identifier for the type of [subjectToken].
  @JsonKey(name: OidcConstants_AuthParameters.subjectTokenType)
  String? subjectTokenType;

  /// The `subject_token` parameter of a token exchange request (RFC 8693,
  /// section 2.1).
  ///
  /// The token that represents the party on whose behalf the request is made.
  @JsonKey(name: OidcConstants_AuthParameters.subjectToken)
  String? subjectToken;

  /// The `actor_token_type` parameter of a token exchange request (RFC 8693,
  /// section 2.1).
  ///
  /// An identifier for the type of [actorToken].
  @JsonKey(name: OidcConstants_AuthParameters.actorTokenType)
  String? actorTokenType;

  /// The `actor_token` parameter of a token exchange request (RFC 8693,
  /// section 2.1).
  ///
  /// A token that represents the acting party, used for delegation.
  @JsonKey(name: OidcConstants_AuthParameters.actorToken)
  String? actorToken;

  /// The `device_code` parameter of the device authorization grant (RFC 8628,
  /// section 3.4).
  @JsonKey(name: OidcConstants_AuthParameters.deviceCode)
  String? deviceCode;

  /// The `redirect_uri` parameter (RFC 6749, section 4.1.3).
  ///
  /// Must match the value sent in the authorization request, if one was sent.
  @JsonKey(name: OidcConstants_AuthParameters.redirectUri)
  Uri? redirectUri;

  /// The `refresh_token` parameter of the refresh token grant (RFC 6749,
  /// section 6).
  @JsonKey(name: OidcConstants_AuthParameters.refreshToken)
  String? refreshToken;

  /// The `scope` parameter (RFC 6749, section 3.3).
  ///
  /// Serialized as a space-delimited string. For a refresh request it asks for a
  /// narrower scope than the original grant.
  @JsonKey(
    name: OidcConstants_AuthParameters.scope,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String>? scope;

  /// RFC 8707 Resource Indicators: the target resource(s)/service(s) at which
  /// the requested token will be used. Serialized as one repeated `resource`
  /// parameter per value.
  @JsonKey(name: OidcConstants_AuthParameters.resource)
  List<Uri>? resource;

  /// RFC 8693 Token Exchange: an identifier for the type of the requested
  /// security token (e.g. [OidcConstants_TokenExchange_TokenType.accessToken]).
  @JsonKey(name: OidcConstants_AuthParameters.requestedTokenType)
  String? requestedTokenType;

  @override
  Map<String, dynamic> toMap() {
    return {
      ..._$OidcTokenRequestToJson(this),
      ...super.toMap(),
    };
  }
}
