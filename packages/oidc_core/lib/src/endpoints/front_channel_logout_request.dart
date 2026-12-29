import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';

part 'front_channel_logout_request.g.dart';

/// The query parameters of a front-channel logout request that an OP sends to
/// the RP's logout URI (OpenID Connect Front-Channel Logout 1.0).
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createToJson: false,
  createFactory: true,
  constructor: '_',
)
class OidcFrontChannelLogoutIncomingRequest extends JsonBasedResponse {
  const OidcFrontChannelLogoutIncomingRequest._({
    required super.src,
    this.iss,
    this.sid,
    this.managerId,
  });

  /// Parses the query parameters of an incoming front-channel logout request.
  factory OidcFrontChannelLogoutIncomingRequest.fromJson(
    Map<String, dynamic> src,
  ) => _$OidcFrontChannelLogoutIncomingRequestFromJson(src);

  /// The `iss` parameter: the issuer identifier of the OP that sent the request.
  ///
  /// Null when the OP did not include it.
  @JsonKey(name: OidcConstants_AuthParameters.iss)
  final Uri? iss;

  /// OPTIONAL.
  ///
  /// Session ID - String identifier for a Session.
  ///
  /// This represents a Session of a User Agent or device for a logged-in
  /// End-User at an RP.
  ///
  /// Different sid values are used to identify distinct sessions at an OP.
  ///
  /// The sid value need only be unique in the context of a particular issuer.
  ///
  /// Its contents are opaque to the RP.
  ///
  /// Its syntax is the same as an OAuth 2.0 Client Identifier.
  @JsonKey(name: OidcConstants_JWTClaims.sid)
  final String? sid;

  /// The identifier of the user manager that should handle this logout.
  ///
  /// Not an OP parameter. It is read from the `managerId` query parameter and is
  /// null when absent.
  @JsonKey(name: OidcConstants_Store.managerId)
  final String? managerId;
}
