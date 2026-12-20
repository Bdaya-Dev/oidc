import 'package:oidc_core/oidc_core.dart';

/// Native stub: there is no encrypted web delegate off the web, so this
/// returns `null` and `OidcDefaultStore.secure()` uses secure storage instead.
OidcStore? createWebSecureTokensStore({required String? storagePrefix}) => null;
