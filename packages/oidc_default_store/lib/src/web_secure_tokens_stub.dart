import 'web_secure_tokens.dart';

/// Native stub: there is no encrypted web delegate off the web, so this
/// returns `null` and `OidcDefaultStore` uses secure storage instead.
WebSecureTokensStore? createWebSecureTokensStore({
  required String? storagePrefix,
}) => null;
