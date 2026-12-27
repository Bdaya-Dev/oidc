import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';
part 'source.g.dart';

/// A source of aggregated or distributed claims, named in a UserInfo
/// response's `_claim_sources` member (OpenID Connect Core 1.0, section 5.6.2).
///
/// [OidcClaimSource.fromJson] returns an [OidcAggregatedClaimSource] when the
/// object has a `JWT` member and an [OidcDistributedClaimSource] when it has an
/// `endpoint` member.
///
/// {@category Protocol endpoints}
final class OidcClaimSource extends JsonBasedResponse {
  /// Creates a claim source from its raw JSON in [src].
  const OidcClaimSource({
    required super.src,
  });

  /// Parses a claim source object.
  ///
  /// Throws an [ArgumentError] when the object has neither a `JWT` nor an
  /// `endpoint` member.
  factory OidcClaimSource.fromJson(Map<String, dynamic> json) {
    final jwt = json[OidcConstants_JWTClaims.jwt];
    if (jwt != null) {
      return OidcAggregatedClaimSource.fromJson(json);
    }
    final endpoint = json[OidcConstants_JWTClaims.endpoint];
    if (endpoint != null) {
      return OidcDistributedClaimSource.fromJson(json);
    }
    // The names only: the values can hold an access token.
    throw ArgumentError(
      'Unknown claim source with fields: ${json.keys.join(', ')}.',
      'json',
    );
  }
}

/// A claim source whose claims are carried in a JWT inside the response itself
/// (an aggregated claim source).
///
/// {@category Protocol endpoints}
@JsonSerializable(
  constructor: '_',
  createFactory: true,
  createToJson: false,
)
final class OidcAggregatedClaimSource extends OidcClaimSource {
  const OidcAggregatedClaimSource._({
    required super.src,
    required this.jwt,
  });

  /// Parses an aggregated claim source from its JSON object.
  factory OidcAggregatedClaimSource.fromJson(Map<String, dynamic> json) {
    return _$OidcAggregatedClaimSourceFromJson(json);
  }

  /// The `JWT` member: a JWT, issued by the claims provider, that contains the
  /// claims.
  @JsonKey(name: 'JWT')
  final String jwt;
}

/// A claim source that the client fetches from a separate endpoint (a
/// distributed claim source).
///
/// {@category Protocol endpoints}
@JsonSerializable(
  constructor: '_',
  createFactory: true,
  createToJson: false,
)
final class OidcDistributedClaimSource extends OidcClaimSource {
  const OidcDistributedClaimSource._({
    required super.src,
    required this.endpoint,
    this.accessToken,
  });

  /// Parses a distributed claim source from its JSON object.
  factory OidcDistributedClaimSource.fromJson(Map<String, dynamic> json) {
    return _$OidcDistributedClaimSourceFromJson(json);
  }

  /// The `endpoint` member: the URL the claims are fetched from.
  @JsonKey(name: OidcConstants_JWTClaims.endpoint)
  final Uri endpoint;

  /// The `access_token` member: a token to present at [endpoint].
  ///
  /// Null when the source does not supply one.
  @JsonKey(name: OidcConstants_AuthParameters.accessToken)
  final String? accessToken;
}
