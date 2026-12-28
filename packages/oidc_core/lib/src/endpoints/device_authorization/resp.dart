import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/json_based_object.dart';
part 'resp.g.dart';

/// A successful device authorization response (RFC 8628, section 3.2).
///
/// Show [userCode] and [verificationUri] to the user, and poll the token
/// endpoint with [deviceCode] meanwhile.
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: true,
  createToJson: false,
  converters: OidcInternalUtilities.commonConverters,
  constructor: '_',
)
class OidcDeviceAuthorizationResponse extends JsonBasedResponse {
  const OidcDeviceAuthorizationResponse._({
    required super.src,
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.verificationUriComplete,
    required this.expiresIn,
    required this.interval,
  });

  ///
  factory OidcDeviceAuthorizationResponse.fromJson(Map<String, dynamic> src) =>
      _$OidcDeviceAuthorizationResponseFromJson(src);

  /// The `device_code` parameter (RFC 8628, section 3.2).
  ///
  /// The code the client sends to the token endpoint while polling.
  @JsonKey(name: OidcConstants_AuthParameters.deviceCode)
  final String deviceCode;

  /// The `user_code` parameter (RFC 8628, section 3.2).
  ///
  /// The code the user enters at [verificationUri].
  @JsonKey(name: OidcConstants_AuthParameters.userCode)
  final String userCode;

  /// The `verification_uri` parameter (RFC 8628, section 3.2).
  ///
  /// The page where the user enters [userCode].
  @JsonKey(name: OidcConstants_AuthParameters.verificationUri)
  final Uri verificationUri;

  /// The `verification_uri_complete` parameter (RFC 8628, section 3.2).
  ///
  /// A verification URI that already includes [userCode]. Null when the server
  /// did not send one.
  @JsonKey(name: OidcConstants_AuthParameters.verificationUriComplete)
  final Uri? verificationUriComplete;

  /// The `expires_in` parameter (RFC 8628, section 3.2).
  ///
  /// How long [deviceCode] and [userCode] stay valid. The wire value is in
  /// seconds.
  @JsonKey(name: OidcConstants_AuthParameters.expiresIn)
  final Duration expiresIn;

  /// The `interval` parameter (RFC 8628, section 3.2).
  ///
  /// The minimum time to wait between polling requests to the token endpoint. The
  /// wire value is in seconds. Null when the server did not send one.
  @JsonKey(name: OidcConstants_AuthParameters.interval)
  final Duration? interval;
}
