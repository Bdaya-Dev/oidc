import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';

part 'response.g.dart';

/// The response to an RP-Initiated Logout request, delivered as query parameters
/// on the `post_logout_redirect_uri` (OpenID Connect RP-Initiated Logout 1.0).
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: true,
  createToJson: false,
  converters: OidcInternalUtilities.commonConverters,
  constructor: '_',
)
class OidcEndSessionResponse extends JsonBasedResponse {
  const OidcEndSessionResponse._({
    required super.src,
    this.state,
  });

  /// Parses the query parameters of the post-logout redirect.
  factory OidcEndSessionResponse.fromJson(Map<String, dynamic> src) =>
      _$OidcEndSessionResponseFromJson(src);

  /// The `state` parameter.
  ///
  /// The value of the request's `state`, passed back by the OP. Null when the
  /// request had no `state`.
  @JsonKey(name: OidcConstants_AuthParameters.state)
  final String? state;
}
