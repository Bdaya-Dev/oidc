// The library doc comment links to classes this library exports. dartdoc
// resolves those links; the analyzer only sees imported names.
// ignore_for_file: comment_references

/// The pure Dart core of an OpenID Connect and OAuth 2.0 relying party.
///
/// It holds the protocol logic that doesn't depend on a platform:
///
/// * [OidcUserManagerBase] runs sign-in, token refresh, sign-out and session
///   restore, and keeps the current [OidcUser]. It is configured with
///   [OidcUserManagerSettings] and reports what happens through
///   [OidcUserManagerBase.events].
/// * [OidcStore] is the storage interface the manager persists its state to.
///   [OidcMemoryStore] keeps it in memory.
/// * [OidcEndpoints] calls the provider's endpoints directly: discovery,
///   token, userinfo, revocation, introspection, device authorization and
///   more. Each request and response has a Dart model, such as
///   [OidcProviderMetadata] and [OidcTokenResponse].
/// * [OidcException] and its subclasses describe failures.
///
/// [OidcUserManagerBase] can't open a browser or receive a redirect by
/// itself. Flutter apps use `package:oidc`, whose `OidcUserManager` adds that
/// for every platform, and Dart web apps use `package:oidc_web_core`. Use this
/// library directly to write a CLI, a server or your own platform layer, by
/// subclassing [OidcUserManagerBase].
///
/// Guides: https://bdaya-dev.github.io/oidc/oidc_core/
library;

export 'src/_exports.dart';
