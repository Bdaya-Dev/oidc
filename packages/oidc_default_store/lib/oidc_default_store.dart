/// The default OidcStore implementation for package:oidc
library oidc_default_store;

// The types createHardenedSecureStorage() and the recommended* options take,
// so an app can pass them without depending on flutter_secure_storage.
export 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show AndroidOptions, IOSOptions, KeychainAccessibility, MacOsOptions;

export 'src/oidc_default_store.dart';
