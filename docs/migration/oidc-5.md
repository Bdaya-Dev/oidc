# Upgrading to oidc 5.0

Version 5.0 rejects discovery documents whose issuer does not match, and moves the default store to `flutter_secure_storage` 11. Apps on Azure AD B2C or some Microsoft Entra authorities need one setting. Android apps need `minSdkVersion` 24.

| Package | From | To |
| --- | --- | --- |
| oidc | 4.0.0 | 5.0.0 |
| oidc_core | 3.0.0 | 4.0.0 |
| oidc_default_store | 1.1.2 | 2.0.0 |
| oidc_android | 3.0.0 | 3.0.1 |
| oidc_darwin | 1.1.2 | 1.1.3 |
| oidc_web_core | 1.2.0 | 1.2.1 |
| jose_plus | 1.0.0 | 1.0.1 |
| oidc_platform_interface, oidc_web, oidc_linux, oidc_windows | 1.0.3 | 1.0.4 |

`oidc_core` 4.0.0 and `oidc_default_store` 2.0.0 shipped together with `oidc` 5.0.0.

## Before you start

```yaml
dependencies:
  oidc: ^5.0.0
  oidc_core: ^4.0.0
  oidc_default_store: ^2.0.0
```

`oidc` 5 needs Flutter 3.44 and Dart 3.12 (it was Flutter 3.41 and Dart 3.11). The floor comes from `oidc_android` 3.0.1, which every Flutter app resolves. `oidc_core` still needs Dart 3.9.

Pure Dart apps use `oidc_core` `^4.0.0` and `oidc_web_core` `^1.2.1`. `oidc_default_store` is Flutter only.

## Discovery issuer mismatches are rejected

`OidcUserManagerSettings.strictIssuerValidation` now defaults to `true`. A discovery document whose `issuer` differs from the issuer it was fetched for makes `init()` throw `OidcException` ("Issuer mismatch"). Before, the mismatch was only logged and the login went on. The rejected document is never stored or used.

Who is affected: providers whose issuer differs from their discovery URL. Most providers match. Known cases:

- Azure AD B2C with the default issuer format.
- Microsoft Entra ID with a tenant addressed by domain name, with `/consumers/v2.0`, or the v1 `/common` endpoint.

Fix it by setting `expectedIssuer` to the issuer the provider actually returns:

```dart
OidcUserManagerSettings(
  expectedIssuer: Uri.parse(
    'https://fabrikamb2c.b2clogin.com/775527ff-9a37-4307-8b3d-cc311f58d925/v2.0/',
  ),
  // ...
)
```

A provider-side alternative for B2C is to switch the issuer format to `AuthorityWithTfp`. The exact values for every Entra authority are in [Discovery document issuer validation](../oidc_core.md#discovery-document-issuer-validation). `strictIssuerValidation: false` brings back the warning-only behaviour, as a last resort.

What the check tolerates: a trailing `/` on the document's issuer when you set no `expectedIssuer`, and an Entra `{tenantid}` template matched against a concrete tenant. A cached discovery document that fails the check is deleted and fetched again.

Two behaviours follow from rejecting a document:

- After a failed `init()`, every flow throws `OidcException`. That includes `getAccessToken()`, which used to return `null`. Code that checks for `null` after a failed init needs a `try`/`catch`.
- With the default cache-first init, a rejected background refresh keeps the previous valid document, and the restored session is still re-verified against it. Before, the restored session could stay signed in unverified.

## flutter_secure_storage 11

This affects Flutter apps. `oidc_default_store` 2.0.0 depends on `flutter_secure_storage` `^11.0.0`.

- Android needs `minSdkVersion` 24, up from 23. Flutter's own default has been 24 since Flutter 3.35, so an app on `flutter.minSdkVersion` is fine. Check that you did not pin a lower number.
- `oidc_default_store` needs Dart 3.8, below the floor `oidc` 5 already sets.
- `flutter_secure_storage` 11 removed the `encryptedSharedPreferences` and `sharedPreferencesName` options of `AndroidOptions`. If you build your own `FlutterSecureStorage` and pass it to `OidcDefaultStore`, delete those arguments:

```dart
// before
const FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
)

// after
const FlutterSecureStorage()
```

No stored-data migration is needed when you come from `oidc` 0.14 or later. Those versions already used `flutter_secure_storage` 10, which moved data off the encrypted-shared-preferences backend. The recommended hardened options from `oidc_default_store` are unchanged. If your app depends on `flutter_secure_storage` itself, raise its constraint to `^11.0.0` too, and check its own changelog for platform setup.

## id_token validation takes a context

Only code that subclasses `OidcUserManagerBase` or calls these methods directly is affected. The `authorizationCode` and `maxAge` parameters moved into an `OidcIdTokenValidationContext`:

```dart
// before
validateUser(user: user, metadata: metadata, authorizationCode: code, maxAge: maxAge);

// after
validateUser(
  user: user,
  metadata: metadata,
  context: OidcIdTokenValidationContext(authorizationCode: code, maxAge: maxAge),
);
```

`validateAndSaveUser` and `createUserFromToken` change the same way. For an id_token that came from the authorization endpoint, pass `source: OidcIdTokenSource.authorizationEndpoint` and the response's access token as `accessToken`, so `at_hash` and `c_hash` are checked correctly. The full rules are in [ID token validation](../oidc_core.md#id-token-validation).

Behaviour changes that come with it:

- An implicit `id_token token` response whose id_token has no `at_hash` is rejected. A hybrid front-channel id_token must carry the `c_hash` and `at_hash` it is owed.
- A refresh that keeps the old id_token no longer fails the `at_hash` check.
- `validateAndSaveUser` no longer deletes the stored session when validation fails, so a bad login or refresh response leaves a signed-in user in place. If your subclass relied on the deletion, call `forgetUser()` yourself.
- `shouldRemoveInvalidToken` returning `false` now keeps the stored token. Before, it had already been deleted.

## Other changes worth knowing

- `userChangesAfterInit()` tells "not initialized yet" apart from "signed out".
- After RP-initiated logout with a session management iframe, `OidcEndSessionConfirmationEvent` reports the post-logout session check.
- Mutual TLS client authentication is new in `oidc_core`, and the manager now rotates dynamic registration credentials when the app calls `updateClientRegistration()`. See the [dynamic client registration guide](../oidc-dynamic-client-registration.md).
