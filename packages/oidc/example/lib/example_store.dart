import 'package:flutter/foundation.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// True where the example keeps tokens in plaintext on purpose.
///
/// Linux CI runners have no keyring daemon (libsecret has nothing to talk to)
/// and the macOS example is unsigned, without the Keychain Sharing
/// entitlement, so `.secure()` would throw there. Everywhere else the example
/// and the conformance harness run with `.secure()`.
bool get exampleUsesInsecureStore =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// The store used by the example app and the conformance harness.
OidcDefaultStore createExampleStore() => exampleUsesInsecureStore
    ? OidcDefaultStore.insecure()
    : OidcDefaultStore.secure();
