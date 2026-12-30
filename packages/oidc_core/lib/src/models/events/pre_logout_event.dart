import 'package:oidc_core/oidc_core.dart';

/// An event raised when a stored session is about to be deleted, or when
/// somebody else has signed in and is about to replace the user.
///
/// It is not raised when a session is kept, or when the sign-in of somebody else
/// fails before the new session is saved.
///
/// A `logout()`, or a logout by the provider, that arrives while the event of a
/// new sign-in is delivered can still undo that sign-in, and the earlier user can
/// then stay signed in. So delete data you can't get back only once
/// [OidcUserManagerBase.userChanges] has reported somebody else or `null`.
///
/// After a sign-in of somebody else, the store already has the new session, and
/// [OidcUserManagerBase.currentUser] is still the earlier user. The new one is
/// published right after the event. When this happens in another tab or window,
/// only that one raises the event.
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

  /// The signed-in user that will get logged out or replaced, or null when the
  /// stored session never signed anybody in.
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
