import 'package:oidc_core/oidc_core.dart';

/// An event that gets raised before a token expires.
///
/// {@category Events}
class OidcTokenExpiringEvent extends OidcEvent {
  ///
  const OidcTokenExpiringEvent({
    required this.currentToken,
    required super.at,
    super.additionalInfo,
  });

  ///
  OidcTokenExpiringEvent.now({
    required this.currentToken,
    super.additionalInfo,
  }) : super.now();

  /// The current token that is expiring.
  final OidcToken currentToken;
}
