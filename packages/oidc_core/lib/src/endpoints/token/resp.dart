import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';

import 'package:oidc_core/src/models/json_based_object.dart';

part 'resp.g.dart';

/// A successful response from the token endpoint (RFC 6749, section 5.1).
///
/// Typed members read the standard parameters; [src] keeps the full response,
/// including members this class does not model.
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: true,
  createToJson: false,
)
class OidcTokenResponse extends JsonBasedResponse {
  /// Creates a response from [src] and the already-parsed parameters.
  OidcTokenResponse({
    required super.src,
    this.tokenType,
    this.accessToken,
    this.scope,
    this.idToken,
    this.refreshToken,
    this.expiresIn,
    this.sessionState,
  });

  /// Parses a token endpoint response from its JSON object [src].
  factory OidcTokenResponse.fromJson(Map<String, dynamic> src) =>
      _$OidcTokenResponseFromJson(src);

  /// The `scope` parameter (RFC 6749, section 5.1), split on spaces.
  ///
  /// Null when the server omitted it. Per the RFC, omission means the granted
  /// scope equals the requested scope.
  @JsonKey(
    name: OidcConstants_AuthParameters.scope,
    fromJson: OidcInternalUtilities.splitSpaceDelimitedStringNullable,
  )
  List<String>? scope;

  /// OPTIONAL.
  ///
  /// The access token issued by the authorization server.
  @JsonKey(name: OidcConstants_AuthParameters.accessToken)
  String? accessToken;

  /// REQUIRED.
  ///
  /// The type of the access token issued.
  ///
  /// Value is case insensitive.
  @JsonKey(name: OidcConstants_AuthParameters.tokenType)
  String? tokenType;

  /// REQUIRED, in the OIDC spec.
  ///
  /// ID Token value associated with the authenticated session.
  @JsonKey(name: OidcConstants_AuthParameters.idToken)
  String? idToken;

  /// Whether the response carries a non-empty [idToken].
  bool get isOidc => idToken?.isNotEmpty ?? false;

  /// RECOMMENDED.
  ///
  /// The lifetime in seconds of the access token.
  ///
  /// For example, the value 3600 denotes that the access token will expire in
  /// one hour from the time the response was generated.
  ///
  /// If omitted, the authorization server SHOULD provide the expiration time
  /// via other means or document the default value.
  @JsonKey(
    name: OidcConstants_AuthParameters.expiresIn,
    fromJson: OidcInternalUtilities.durationFromJson,
  )
  Duration? expiresIn;

  /// OPTIONAL.
  ///
  /// The refresh token, which can be used to obtain new access tokens based on
  /// the grant passed in the corresponding token request.
  @JsonKey(name: OidcConstants_AuthParameters.refreshToken)
  String? refreshToken;

  /// The session state used in the session management spec.
  @JsonKey(name: OidcConstants_AuthParameters.sessionState)
  String? sessionState;
}
