import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';

part 'state.g.dart';

/// Represents a state that takes a snapshot of the request parameters
/// and some settings to ensure nothing changes during the flow.
///
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: true,
  createToJson: true,
  converters: OidcInternalUtilities.commonConverters,
)
class OidcEndSessionState extends OidcState {
  ///
  OidcEndSessionState({
    required this.postLogoutRedirectUri,
    required this.originalUri,
    required this.options,
    this.sessionState,
    super.createdAt,
    super.data,
    super.id,
    super.managerId,
  }) : super(
         operationDiscriminator:
             OidcConstants_OperationDiscriminators.endSession,
       );

  ///
  factory OidcEndSessionState.fromJson(Map<String, dynamic> src) =>
      _$OidcEndSessionStateFromJson(src);

  /// A serializable subset of the platform options the logout was started with.
  ///
  /// On web it holds `webLaunchMode`, which the redirect page reads to decide
  /// whether to return to the original URI. On other platforms it is empty.
  @JsonKey(name: OidcConstants_Store.options)
  final Map<String, dynamic>? options;

  /// The `post_logout_redirect_uri` that was sent in the logout request.
  @JsonKey(name: OidcConstants_AuthParameters.postLogoutRedirectUri)
  final Uri postLogoutRedirectUri;

  /// The uri to go back to after the page in `redirectUri`
  /// processes the response.
  @JsonKey(name: OidcConstants_Store.originalUri)
  final Uri? originalUri;

  /// A snapshot of the ending session's `session_state` (OIDC Session
  /// Management 1.0 §2), captured from [OidcUserManagerBase.currentUser] at
  /// the moment [OidcUserManagerBase.logout] built this state. Only set when
  /// [OidcSessionManagementSettings.enabled] is `true`.
  ///
  /// [OidcUserManagerBase.handleEndSessionResponse] passes it to
  /// [OidcUserManagerBase.startEndSessionConfirmation], which asks the OP's
  /// `check_session_iframe` about the ended session in the background and
  /// reports an [OidcEndSessionConfirmationEvent]. On a web `samePage`
  /// navigation the browser fully reloads at `post_logout_redirect_uri`, so
  /// [OidcUserManagerBase.currentUser] is no longer available when the
  /// response is handled -- this field is the only way that path still has it.
  @JsonKey(name: OidcConstants_AuthParameters.sessionState)
  final String? sessionState;

  @override
  Map<String, dynamic> toJson() => _$OidcEndSessionStateToJson(this);
}
