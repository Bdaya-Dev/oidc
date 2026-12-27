import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';

part 'request.g.dart';

/// A token revocation request (RFC 7009, section 2.1).
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: false,
  includeIfNull: false,
  explicitToJson: true,
  converters: OidcInternalUtilities.commonConverters,
)
class OidcRevocationRequest extends JsonBasedRequest {
  /// Creates a revocation request for [token].
  OidcRevocationRequest({
    required this.token,
    this.tokenTypeHint,
    this.clientId,
    this.clientSecret,
    super.extra,
  });

  /// The `token` parameter (RFC 7009, section 2.1).
  ///
  /// The token to revoke.
  @JsonKey(name: OidcConstants_RevocationParameters.token)
  String token;

  /// The `token_type_hint` parameter (RFC 7009, section 2.1).
  ///
  /// A hint about the type of [token], such as `access_token` or `refresh_token`.
  @JsonKey(name: OidcConstants_RevocationParameters.tokenTypeHint)
  String? tokenTypeHint;

  /// The `client_id` parameter, added to the request body whenever it is
  /// non-null.
  @JsonKey(name: OidcConstants_AuthParameters.clientId)
  String? clientId;

  /// The `client_secret` parameter, added to the request body whenever it is
  /// non-null.
  ///
  /// Client authentication normally comes from the `credentials` argument of
  /// [OidcEndpoints.revokeToken]. If you set this as well and `credentials` authenticate
  /// with the `Authorization` header, the secret is also sent in the body.
  @JsonKey(name: OidcConstants_AuthParameters.clientSecret)
  String? clientSecret;

  @override
  Map<String, dynamic> toMap() => {
    ...super.toMap(),
    ..._$OidcRevocationRequestToJson(this),
  };
}
