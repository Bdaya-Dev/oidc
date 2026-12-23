// The library doc comment links to classes this library exports. dartdoc
// resolves those links; the analyzer only sees imported names.
// ignore_for_file: comment_references

/// An OpenID Connect and OAuth 2.0 client for Flutter apps on Android, iOS,
/// macOS, Windows, Linux and the web.
///
/// Create one [OidcUserManager] per identity provider, give it an [OidcStore]
/// (for example `OidcDefaultStore` from `package:oidc_default_store`) and
/// [OidcUserManagerSettings], call [OidcUserManagerBase.init], then
/// [OidcUserManagerBase.loginAuthorizationCodeFlow]:
///
/// ```dart
/// final manager = OidcUserManager.lazy(
///   discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
///     Uri.parse('https://accounts.example.com'),
///   ),
///   clientCredentials: const OidcClientAuthentication.none(
///     clientId: 'my-client-id',
///   ),
///   store: OidcDefaultStore(),
///   settings: OidcUserManagerSettings(
///     redirectUri: Uri.parse('com.example.app:/oauth2redirect'),
///   ),
/// );
///
/// await manager.init();
/// final user = await manager.loginAuthorizationCodeFlow();
/// print(user?.claims.subject);
/// ```
///
/// This library also exports `package:oidc_core` (the protocol models and
/// [OidcUserManagerBase]), `package:oidc_platform_interface` and
/// `package:jose_plus`, so one import is enough.
///
/// Each platform needs some setup (redirect URIs, manifest entries, a
/// redirect page on the web). See
/// https://bdaya-dev.github.io/oidc/oidc-getting-started/.
library;

// import 'package:oidc_platform_interface/oidc_platform_interface.dart';
export 'package:jose_plus/jose.dart';
export 'package:oidc_core/oidc_core.dart';
export 'package:oidc_platform_interface/oidc_platform_interface.dart';

export 'src/_exports.dart';

// OidcPlatform get _platform => OidcPlatform.instance;
