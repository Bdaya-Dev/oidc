import 'package:oidc_core/oidc_core.dart';

/// The encrypted store that `OidcDefaultStore` keeps `secureTokens` in on web.
abstract interface class WebSecureTokensStore implements OidcStore {
  /// Deletes plaintext of [keys] that the key list doesn't name. Every version
  /// lists a key before it writes the value, and a sign-out takes it off the
  /// list. So the value was left behind, for example by a user who signed out
  /// after the app had begun to pass a storage.
  ///
  /// Before a write, call this before the keys are listed: from then on,
  /// plaintext counts as current.
  Future<void> removeUnlisted(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  });
}
