import 'package:oidc_core/oidc_core.dart';

/// An event raised when a stored session is about to be deleted.
///
/// It is not raised when a session is kept, so an app can safely remove the
/// user's local data when it arrives.
///
/// {@category Events}
class OidcPreLogoutEvent extends OidcEvent {
  ///
  const OidcPreLogoutEvent({
    required this.currentUser,
    required super.at,
    this.unverifiedSubject,
    this.unverifiedIssuer,
    super.additionalInfo,
  });

  ///
  OidcPreLogoutEvent.now({
    required this.currentUser,
    this.unverifiedSubject,
    this.unverifiedIssuer,
    super.additionalInfo,
  }) : super.now();

  /// The signed-in user that will get logged out, or null when the stored
  /// session never signed anybody in.
  final OidcUser? currentUser;

  /// The `sub` claim of the stored ID token when [currentUser] is null, read
  /// without verifying the token.
  ///
  /// Use it only to choose which local data to remove, never to show, grant or
  /// unlock anything. Match it together with [unverifiedIssuer], because a
  /// subject is only unique within one issuer. After a signature that was
  /// definitely wrong, this is the value of the token that failed.
  ///
  /// Null when [currentUser] is set, when there is no stored ID token, or when
  /// it can't be parsed.
  final String? unverifiedSubject;

  /// The `iss` claim of the stored ID token; see [unverifiedSubject].
  final Uri? unverifiedIssuer;
}
