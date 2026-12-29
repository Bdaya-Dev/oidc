/// The default `OidcStore` for `package:oidc`, which persists a manager's
/// state, session and tokens in the platform's storage.
///
/// `OidcDefaultStore` documents where each namespace is kept on each
/// platform. The options are described at
/// https://bdaya-dev.github.io/oidc/oidc_default_store/.
library;

// The types createHardenedSecureStorage() and the recommended* options take,
// so an app can pass them without depending on flutter_secure_storage.
export 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show AndroidOptions, IOSOptions, KeychainAccessibility, MacOsOptions;

export 'src/oidc_default_store.dart';
