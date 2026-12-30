/// The default `OidcStore` for `package:oidc`, which persists a manager's
/// state, session and tokens in the platform's storage.
///
/// `OidcDefaultStore` documents where each namespace is kept on each
/// platform. The options are described at
/// https://bdaya-dev.github.io/oidc/oidc_default_store/.
library;

export 'src/oidc_default_store.dart';
export 'src/secure_storage.dart';
