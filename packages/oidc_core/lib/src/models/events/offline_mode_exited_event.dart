import 'package:oidc_core/oidc_core.dart';

/// An event that gets raised when the user manager exits offline mode.
///
/// This occurs when the provider can be reached again, and when the user it
/// began for is no longer signed in.
///
/// {@category Events}
class OidcOfflineModeExitedEvent extends OidcEvent {
  ///
  const OidcOfflineModeExitedEvent({
    required this.networkRestored,
    required super.at,
    this.newToken,
    this.lastSuccessfulServerContact,
    super.additionalInfo,
  });

  ///
  OidcOfflineModeExitedEvent.now({
    required this.networkRestored,
    this.newToken,
    this.lastSuccessfulServerContact,
    super.additionalInfo,
  }) : super.now();

  /// Whether the provider was reached. When this is `false`, nobody knows
  /// whether the network is back: offline mode ended because nobody is signed in
  /// any more, for example.
  final bool networkRestored;

  /// The new token obtained after exiting offline mode (if token was refreshed).
  final OidcToken? newToken;

  /// The timestamp when server contact was re-established.
  /// This should be the current time when exiting offline mode.
  final DateTime? lastSuccessfulServerContact;
}
