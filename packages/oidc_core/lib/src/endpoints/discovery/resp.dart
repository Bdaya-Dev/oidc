import 'package:copy_with_extension/copy_with_extension.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';

import 'package:oidc_core/src/models/json_based_object.dart';

part 'resp.g.dart';

/// The "OpenID Provider Metadata" as standardized by the spec https://openid.net/specs/openid-connect-discovery-1_0.html#ProviderMetadata
/// This also includes some metadata that are defined by other extensions
///
/// see https://www.iana.org/assignments/oauth-parameters/oauth-parameters.xhtml
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createToJson: false,
  converters: OidcInternalUtilities.commonConverters,
  constructor: '_',
)
@CopyWith(constructor: '_')
class OidcProviderMetadata extends JsonBasedResponse {
  const OidcProviderMetadata._({
    required super.src,
    this.issuer,
    this.authorizationEndpoint,
    this.jwksUri,
    this.responseTypesSupported,
    this.subjectTypesSupported,
    this.idTokenSigningAlgValuesSupported,
    this.tokenEndpoint,
    this.userinfoEndpoint,
    this.registrationEndpoint,
    this.scopesSupported,
    this.responseModesSupported,
    this.grantTypesSupported,
    this.acrValuesSupported,
    this.idTokenEncryptionAlgValuesSupported,
    this.requestObjectSigningAlgValuesSupported,
    this.requestObjectEncryptionAlgValuesSupported,
    this.requestObjectEncryptionEncValuesSupported,
    this.tokenEndpointAuthSigningAlgValuesSupported,
    this.tokenEndpointAuthMethodsSupported,
    this.displayValuesSupported,
    this.claimTypesSupported,
    this.claimsSupported,
    this.serviceDocumentation,
    this.claimsLocalesSupported,
    this.uiLocalesSupported,
    this.pushedAuthorizationRequestEndpoint,
    this.claimsParameterSupported,
    this.authorizationResponseIssParameterSupported,
    this.requestParameterSupported,
    this.requireRequestUriRegistration,
    this.requestUriParameterSupported,
    this.requirePushedAuthorizationRequests,
    this.opPolicyUri,
    this.opTosUri,
    this.checkSessionIframe,
    this.endSessionEndpoint,
    this.frontchannelLogoutSupported,
    this.frontchannelLogoutSessionSupported,
    this.backchannelLogoutSupported,
    this.backchannelLogoutSessionSupported,
    this.revocationEndpoint,
    this.revocationEndpointAuthMethodsSupported,
    this.revocationEndpointAuthSigningAlgValuesSupported,
    this.introspectionEndpoint,
    this.introspectionEndpointAuthMethodsSupported,
    this.introspectionEndpointAuthSigningAlgValuesSupported,
    this.codeChallengeMethodsSupported,
    this.idTokenEncryptionEncValuesSupported,
    this.userinfoSigningAlgValuesSupported,
    this.userinfoEncryptionAlgValuesSupported,
    this.userinfoEncryptionEncValuesSupported,
  });

  ///
  factory OidcProviderMetadata.fromJson(Map<String, dynamic> json) =>
      _$OidcProviderMetadataFromJson(json);

  /// URL that the OP asserts as its OpenIdProviderMetadata Identifier.
  @JsonKey(name: OidcConstants_ProviderMetadata.issuer)
  final Uri? issuer;

  /// URL of the OP's OAuth 2.0 Authorization Endpoint.
  @JsonKey(name: OidcConstants_ProviderMetadata.authorizationEndpoint)
  final Uri? authorizationEndpoint;

  /// URL of the OP's OAuth 2.0 Token Endpoint.
  @JsonKey(name: OidcConstants_ProviderMetadata.tokenEndpoint)
  final Uri? tokenEndpoint;

  /// URL of the OP's UserInfo Endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.userinfoEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? userinfoEndpoint;

  /// URL of the OP's JSON Web Key Set document.
  ///
  /// This contains the signing key(s) the RP uses to validate signatures
  /// from the OP.
  @JsonKey(name: OidcConstants_ProviderMetadata.jwksUri)
  final Uri? jwksUri;

  /// URL of the OP's Dynamic Client Registration Endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.registrationEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? registrationEndpoint;

  /// A list of the OAuth 2.0 scope values that this server supports.
  @JsonKey(name: OidcConstants_ProviderMetadata.scopesSupported)
  final List<String>? scopesSupported;

  /// A list of the OAuth 2.0 `responseType` values that this OP supports.
  @JsonKey(name: OidcConstants_ProviderMetadata.responseTypesSupported)
  final List<String>? responseTypesSupported;

  /// A list of the OAuth 2.0 `responseMode` values that this OP supports.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.responseModesSupported,
  )
  final List<String>? responseModesSupported;

  /// A list of the OAuth 2.0 Grant Type values that this OP supports.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.grantTypesSupported,
  )
  final List<String>? grantTypesSupported;

  /// [grantTypesSupported], or the default when the OP omitted it.
  ///
  /// The default is `authorization_code` and `implicit`, as OpenID Connect
  /// Discovery 1.0 defines.
  List<String> get grantTypesSupportedOrDefault =>
      grantTypesSupported ??
      [
        OidcConstants_GrantType.authorizationCode,
        OidcConstants_GrantType.implicit,
      ];

  /// A list of the Authentication Context Class References that this
  /// OP supports.
  @JsonKey(name: OidcConstants_ProviderMetadata.acrValuesSupported)
  final List<String>? acrValuesSupported;

  /// A list of the Subject Identifier types that this OP supports.
  ///
  /// Valid types include `pairwise` and `public`.
  @JsonKey(name: OidcConstants_ProviderMetadata.subjectTypesSupported)
  final List<String>? subjectTypesSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the OP
  /// for the ID Token to encode the Claims in a JWT.
  ///
  /// The algorithm `RS256` MUST be included. The value `none` MAY be supported,
  /// but MUST NOT be used unless the Response Type used returns no ID Token
  /// from the Authorization Endpoint (such as when using the Authorization Code
  /// Flow).
  @JsonKey(
    name: OidcConstants_ProviderMetadata.idTokenSigningAlgValuesSupported,
  )
  final List<String>? idTokenSigningAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`alg` values) supported by the OP
  /// for the ID Token to encode the Claims in a JWT.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.idTokenEncryptionAlgValuesSupported,
  )
  final List<String>? idTokenEncryptionAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`enc` values) supported by the OP
  /// for the ID Token to encode the Claims in a JWT.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.idTokenEncryptionEncValuesSupported,
  )
  final List<String>? idTokenEncryptionEncValuesSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the

  /// UserInfo Endpoint to encode the Claims in a JWT.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.userinfoSigningAlgValuesSupported,
  )
  final List<String>? userinfoSigningAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`alg` values) supported by the
  /// UserInfo Endpoint to encode the Claims in a JWT.

  @JsonKey(
    name: OidcConstants_ProviderMetadata.userinfoEncryptionAlgValuesSupported,
  )
  final List<String>? userinfoEncryptionAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`enc` values) supported by the
  /// UserInfo Endpoint to encode the Claims in a JWT.

  @JsonKey(
    name: OidcConstants_ProviderMetadata.userinfoEncryptionEncValuesSupported,
  )
  final List<String>? userinfoEncryptionEncValuesSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the OP
  /// for Request Objects.
  ///
  /// These algorithms are used both when the Request Object is passed by value
  /// (using the request parameter) and when it is passed by reference (using
  /// the requestUri parameter).
  @JsonKey(
    name: OidcConstants_ProviderMetadata.requestObjectSigningAlgValuesSupported,
  )
  final List<String>? requestObjectSigningAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`alg` values) supported by the OP
  /// for Request Objects.
  ///
  /// These algorithms are used both when the Request Object is passed by value
  /// and when it is passed by reference.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .requestObjectEncryptionAlgValuesSupported,
  )
  final List<String>? requestObjectEncryptionAlgValuesSupported;

  /// A list of the JWE encryption algorithms (`enc` values) supported by the OP
  /// for Request Objects.
  ///
  /// These algorithms are used both when the Request Object is passed by value
  /// and when it is passed by reference.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .requestObjectEncryptionEncValuesSupported,
  )
  final List<String>? requestObjectEncryptionEncValuesSupported;

  /// A list of Client Authentication methods supported by this Token Endpoint.
  ///
  /// The options are `clientSecretPost`, `clientSecretBasic`,
  /// `clientSecretJwt`, and `privateKeyJwt`. Other authentication methods
  /// MAY be defined by extensions.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.tokenEndpointAuthMethodsSupported,
  )
  final List<String>? tokenEndpointAuthMethodsSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the Token
  /// Endpoint for the signature on the JWT used to authenticate the Client at
  /// the Token Endpoint for the `privateKeyJwt` and `clientSecretJwt`
  /// authentication methods.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .tokenEndpointAuthSigningAlgValuesSupported,
  )
  final List<String>? tokenEndpointAuthSigningAlgValuesSupported;

  /// A list of the display parameter values that the OpenID Provider supports.
  @JsonKey(name: OidcConstants_ProviderMetadata.displayValuesSupported)
  final List<String>? displayValuesSupported;

  /// A list of the Claim Types that the OpenID Provider supports.
  ///
  /// Values defined by the specification are `normal`, `aggregated`, and
  /// `distributed`. If omitted, the implementation supports only `normal`
  /// Claims.
  @JsonKey(name: OidcConstants_ProviderMetadata.claimTypesSupported)
  final List<String>? claimTypesSupported;

  /// A list of the Claim Names of the Claims that the OpenID Provider MAY be
  /// able to supply values for.
  ///
  /// Note that for privacy or other reasons, this might not be an exhaustive
  /// list.
  @JsonKey(name: OidcConstants_ProviderMetadata.claimsSupported)
  final List<String>? claimsSupported;

  /// URL of a page containing human-readable information that developers might
  /// want or need to know when using the OpenID Provider.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.serviceDocumentation,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? serviceDocumentation;

  /// Languages and scripts supported for values in Claims being returned.
  ///
  /// Not all languages and scripts are necessarily supported for all Claim
  /// values.
  @JsonKey(name: OidcConstants_ProviderMetadata.claimsLocalesSupported)
  final List<String>? claimsLocalesSupported;

  /// Languages and scripts supported for the user interface.
  @JsonKey(name: OidcConstants_ProviderMetadata.uiLocalesSupported)
  final List<String>? uiLocalesSupported;

  /// `true` when the OP supports use of the `claims` parameter.
  @JsonKey(name: OidcConstants_ProviderMetadata.claimsParameterSupported)
  final bool? claimsParameterSupported;

  /// [claimsParameterSupported], or `false` when the OP omitted it.
  bool get claimsParameterSupportedOrDefault =>
      claimsParameterSupported ?? false;

  /// RFC 9207 §3: whether the AS supports the authorization-response `iss`
  /// parameter. When `true`, the client MUST reject a response missing `iss`
  /// (RFC 9207 §2.4). Absent ⇒ treated as `false` (lenient).
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .authorizationResponseIssParameterSupported,
  )
  final bool? authorizationResponseIssParameterSupported;

  /// [authorizationResponseIssParameterSupported], or `false` when the OP omitted it.
  bool get authorizationResponseIssParameterSupportedOrDefault =>
      authorizationResponseIssParameterSupported ?? false;

  /// `true` when the OP supports use of the `request` parameter.
  @JsonKey(name: OidcConstants_ProviderMetadata.requestParameterSupported)
  final bool? requestParameterSupported;

  /// `true` when the OP supports use of the `requestUri` parameter.
  @JsonKey(name: OidcConstants_ProviderMetadata.requestUriParameterSupported)
  final bool? requestUriParameterSupported;

  /// [requestUriParameterSupported], or `true` when the OP omitted it.
  bool get requestUriParameterSupportedOrDefault =>
      requestUriParameterSupported ?? true;

  /// `true` when the OP requires any `requestUri` values used to be
  /// pre-registered using the requestUris registration parameter.
  @JsonKey(name: OidcConstants_ProviderMetadata.requireRequestUriRegistration)
  final bool? requireRequestUriRegistration;

  /// URL that the OpenID Provider provides to the person registering the Client
  /// to read about the OP's requirements on how the Relying Party can use the
  /// data provided by the OP.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.opPolicyUri,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? opPolicyUri;

  /// URL that the OpenID Provider provides to the person registering the Client
  /// to read about OpenID Provider's terms of service.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.opTosUri,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? opTosUri;

  /// URL of an OP iframe that supports cross-origin communications for session
  /// state information with the RP Client, using the HTML5 postMessage API.
  ///
  /// The page is loaded from an invisible iframe embedded in an RP page so that
  /// it can run in the OP's security context. It accepts postMessage requests
  /// from the relevant RP iframe and uses postMessage to post back the login
  /// status of the End-User at the OP.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.checkSessionIframe,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? checkSessionIframe;

  /// URL at the OP to which an RP can perform a redirect to request that the
  /// End-User be logged out at the OP.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.endSessionEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? endSessionEndpoint;

  /// `true` when the OP supports HTTP-based (front-channel) logout, as
  /// specified by OpenID Connect Front-Channel Logout 1.0. Absent ⇒ `false`.
  @JsonKey(name: OidcConstants_ProviderMetadata.frontchannelLogoutSupported)
  final bool? frontchannelLogoutSupported;

  /// [frontchannelLogoutSupported], or `false` when the OP omitted it.
  bool get frontchannelLogoutSupportedOrDefault =>
      frontchannelLogoutSupported ?? false;

  /// `true` when the OP can pass a `sid` (session ID) query parameter to
  /// identify the RP session at the OP when front-channel logout is
  /// supported. Absent ⇒ `false`.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.frontchannelLogoutSessionSupported,
  )
  final bool? frontchannelLogoutSessionSupported;

  /// [frontchannelLogoutSessionSupported], or `false` when the OP omitted it.
  bool get frontchannelLogoutSessionSupportedOrDefault =>
      frontchannelLogoutSessionSupported ?? false;

  /// `true` when the OP supports back-channel logout, as specified by
  /// OpenID Connect Back-Channel Logout 1.0. Absent ⇒ `false`.
  @JsonKey(name: OidcConstants_ProviderMetadata.backchannelLogoutSupported)
  final bool? backchannelLogoutSupported;

  /// [backchannelLogoutSupported], or `false` when the OP omitted it.
  bool get backchannelLogoutSupportedOrDefault =>
      backchannelLogoutSupported ?? false;

  /// `true` when the OP can pass a `sid` (session ID) Claim in the Logout
  /// Token to identify the RP session at the OP when back-channel logout is
  /// supported. Absent ⇒ `false`.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.backchannelLogoutSessionSupported,
  )
  final bool? backchannelLogoutSessionSupported;

  /// [backchannelLogoutSessionSupported], or `false` when the OP omitted it.
  bool get backchannelLogoutSessionSupportedOrDefault =>
      backchannelLogoutSessionSupported ?? false;

  /// URL of the authorization server's OAuth 2.0 revocation endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.revocationEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? revocationEndpoint;

  /// A list of client authentication methods supported by this revocation
  /// endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.revocationEndpointAuthMethodsSupported,
  )
  final List<String>? revocationEndpointAuthMethodsSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the
  /// revocation endpoint for the signature on the JWT used to authenticate the
  /// client at the revocation endpoint for the `privateKeyJwt` and
  /// `clientSecretJwt` authentication methods.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .revocationEndpointAuthSigningAlgValuesSupported,
  )
  final List<String>? revocationEndpointAuthSigningAlgValuesSupported;

  /// URL of the authorization server's OAuth 2.0 introspection endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.introspectionEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? introspectionEndpoint;

  /// A list of client authentication methods supported by this introspection
  /// endpoint.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .introspectionEndpointAuthMethodsSupported,
  )
  final List<String>? introspectionEndpointAuthMethodsSupported;

  /// A list of the JWS signing algorithms (`alg` values) supported by the
  /// introspection endpoint for the signature on the JWT used to authenticate
  /// the client at the introspection endpoint for the `privateKeyJwt` and
  /// `clientSecretJwt` authentication methods.
  @JsonKey(
    name: OidcConstants_ProviderMetadata
        .introspectionEndpointAuthSigningAlgValuesSupported,
  )
  final List<String>? introspectionEndpointAuthSigningAlgValuesSupported;

  /// A list of PKCE code challenge methods supported by this authorization
  /// server.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.codeChallengeMethodsSupported,
  )
  final List<String>? codeChallengeMethodsSupported;

  /// The URL of the pushed authorization request endpoint at which a client can
  /// post an authorization request to exchange for a requestUri value usable
  /// at the authorization server.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.pushedAuthorizationRequestEndpoint,
    fromJson: OidcInternalUtilities.tryParseUri,
  )
  final Uri? pushedAuthorizationRequestEndpoint;

  /// Boolean parameter indicating whether the authorization server accepts
  /// authorization request data only via PAR.
  ///
  /// If omitted, the default value is false.
  @JsonKey(
    name: OidcConstants_ProviderMetadata.requirePushedAuthorizationRequests,
  )
  final bool? requirePushedAuthorizationRequests;

  /// [requirePushedAuthorizationRequests], or `false` when the OP omitted it.
  bool get requirePushedAuthorizationRequestsOrDefault =>
      requirePushedAuthorizationRequests ?? false;

  /// RFC 8705 §5 `mtls_endpoint_aliases`: the alternative endpoints a client
  /// doing mutual TLS uses in preference to the conventional (top-level)
  /// endpoints, or `null` when the server advertises none.
  ///
  /// Read lazily from [src] so it never affects the generated (de)serializer;
  /// use [resolveEndpoint] to apply the RFC 8705 §5 alias-or-fallback rule.
  OidcMtlsEndpointAliases? get mtlsEndpointAliases {
    final raw = src[OidcConstants_ProviderMetadata.mtlsEndpointAliases];
    if (raw is Map) {
      return OidcMtlsEndpointAliases.fromJson(
        Map<String, dynamic>.from(raw),
      );
    }
    return null;
  }

  /// RFC 8705 §3.3: whether the authorization server supports mutual-TLS
  /// client certificate-bound access tokens. `null` when unspecified.
  ///
  /// Read lazily from [src] so it never affects the generated (de)serializer.
  bool? get tlsClientCertificateBoundAccessTokens {
    final v =
        src[OidcConstants_ProviderMetadata
            .tlsClientCertificateBoundAccessTokens];
    return v is bool ? v : null;
  }

  /// [tlsClientCertificateBoundAccessTokens] defaulting to `false` when absent,
  /// per RFC 8705 §3.3 ("If omitted, the default value is false").
  bool get tlsClientCertificateBoundAccessTokensOrDefault =>
      tlsClientCertificateBoundAccessTokens ?? false;

  /// The endpoint metadata keys the user-agent navigates to (front channel),
  /// as opposed to endpoints the client requests directly. RFC 8705 §5 aliases
  /// apply only to direct requests, so [resolveEndpoint] never aliases these.
  static const Set<String> frontChannelEndpoints = {
    OidcConstants_ProviderMetadata.authorizationEndpoint,
    OidcConstants_ProviderMetadata.endSessionEndpoint,
    OidcConstants_ProviderMetadata.checkSessionIframe,
  };

  /// Resolves the endpoint stored under [endpointName] (one of the
  /// `OidcConstants_ProviderMetadata` endpoint keys), applying the RFC 8705 §5
  /// mTLS alias rule.
  ///
  /// When [useMtlsAliases] is `true` and [mtlsEndpointAliases] contains an
  /// alias for [endpointName], the alias is returned; otherwise the
  /// conventional (top-level) endpoint is returned. Returns `null` when neither
  /// is present or parseable. This is the single choke point through which mTLS
  /// alias routing is applied.
  ///
  /// An alias for a front-channel endpoint ([frontChannelEndpoints]: the
  /// authorization, end-session and check-session endpoints, which the
  /// user-agent visits rather than the client calling directly) is always
  /// ignored: RFC 8705 §5 says such members "have no meaning and SHOULD be
  /// ignored".
  Uri? resolveEndpoint(
    String endpointName, {
    bool useMtlsAliases = false,
  }) {
    if (useMtlsAliases && !frontChannelEndpoints.contains(endpointName)) {
      final alias = mtlsEndpointAliases?.getEndpoint(endpointName);
      if (alias != null) {
        return alias;
      }
    }
    return _conventionalEndpoint(endpointName);
  }

  /// The top-level endpoint for [endpointName]: the typed field when this class
  /// has one (so a `copyWith`-overridden endpoint is honoured even though
  /// `copyWith` keeps the original [src]), else the raw [src] value.
  Uri? _conventionalEndpoint(String endpointName) => switch (endpointName) {
    OidcConstants_ProviderMetadata.authorizationEndpoint =>
      authorizationEndpoint,
    OidcConstants_ProviderMetadata.tokenEndpoint => tokenEndpoint,
    OidcConstants_ProviderMetadata.userinfoEndpoint => userinfoEndpoint,
    OidcConstants_ProviderMetadata.jwksUri => jwksUri,
    OidcConstants_ProviderMetadata.registrationEndpoint => registrationEndpoint,
    OidcConstants_ProviderMetadata.checkSessionIframe => checkSessionIframe,
    OidcConstants_ProviderMetadata.endSessionEndpoint => endSessionEndpoint,
    OidcConstants_ProviderMetadata.revocationEndpoint => revocationEndpoint,
    OidcConstants_ProviderMetadata.introspectionEndpoint =>
      introspectionEndpoint,
    OidcConstants_ProviderMetadata.pushedAuthorizationRequestEndpoint =>
      pushedAuthorizationRequestEndpoint,
    _ => OidcInternalUtilities.tryParseUri(src[endpointName]),
  };
}
