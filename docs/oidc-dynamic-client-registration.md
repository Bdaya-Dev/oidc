---
description: "Register an OAuth client at startup with OpenID Connect Dynamic Client Registration (RFC 7591 and 7592) using package:oidc."
---

# Dynamic client registration

With dynamic client registration, the app asks the provider to create its OAuth client at startup instead of you creating it by hand in the provider's admin console. `package:oidc` implements [OpenID Connect Dynamic Client Registration 1.0](https://openid.net/specs/openid-connect-registration-1_0.html) and [RFC 7591](https://www.rfc-editor.org/rfc/rfc7591), plus the management calls of [RFC 7592](https://www.rfc-editor.org/rfc/rfc7592).

Use it when the provider offers a `registration_endpoint` and you want each install, tenant or environment to get its own client. If you already have a `client_id`, you don't need this page; pass it as `clientCredentials` as usual.

## Enable it

Set `OidcUserManagerSettings.dynamicClientRegistration`. `init()` then registers the client at the discovery document's `registration_endpoint` and runs as the credentials the provider issues.

```dart
final manager = OidcUserManager.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://idp.example.com'),
  ),
  // A seed that stands in until the registration is issued.
  clientCredentials: const OidcClientAuthentication.none(clientId: 'unregistered'),
  store: OidcDefaultStore(
    secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
  ),
  settings: OidcUserManagerSettings(
    redirectUri: Uri.parse('com.my.app://oauth2redirect'),
    dynamicClientRegistration: OidcDynamicClientRegistrationSettings(
      buildRequest: (metadata) => OidcClientRegistrationRequest(
        clientName: 'My app',
      ),
      // initialAccessToken: '...', // if the provider requires one
    ),
  ),
);

await manager.init();
```

The `clientCredentials` you pass to the constructor are only a pre-registration seed. After `init()`, `manager.clientCredentials` holds what the provider issued, and `manager.clientRegistration` holds the full registration response.

`OidcDynamicClientRegistrationSettings` takes:

- `buildRequest`: builds the `OidcClientRegistrationRequest` from the provider metadata. Required.
- `initialAccessToken`: sent as a bearer token when the endpoint is protected.
- `preferredTokenEndpointAuthMethod`: used only when the provider states no method of its own.
- `extraHeaders`: extra HTTP headers for the registration call.
- `grantTypes` and `responseTypes`: what the manager registers when your request leaves them null. The default grant types are `authorization_code` and `refresh_token`; the default response type is `code`.

## What the manager fills in

When your `buildRequest` leaves a field null, the manager derives it from your settings: `redirect_uris`, `scope`, `post_logout_redirect_uris`, `grant_types`, `response_types` and `application_type`.

- Grant and response types. RFC 7591 §2 would register a client for `authorization_code` alone, which breaks automatic refresh. So the defaults include `refresh_token`. Flows you opt into must be declared: add `OidcConstants_GrantType.deviceCode` for the device flow, or `implicit` with the matching `responseTypes` for implicit or hybrid.
- `application_type` comes from your redirect URIs, not from the platform. OpenID Connect Registration §2 says a `native` client may only register custom-scheme or loopback `http` redirects, and a `web` client must use `https` and not `localhost`. An Android or iOS app whose redirect is an App Link or Universal Link (`https://app.example.com/callback`) therefore registers as `web`. Set `applicationType` in your request to override.
- What the provider returns wins. RFC 7591 §3.2.1 lets the provider substitute its own values. The `client_id`, `token_endpoint_auth_method`, `scope`, `redirect_uris` and `post_logout_redirect_uris` in the response are what later requests use, not the ones you asked for.
- The issued auth method can't be overridden. OpenID Connect Core §3.1.3.1 and §12.1 require a client to authenticate with the method registered for its `client_id`.
- Public clients work. `client_secret` is optional in RFC 7591 §3.2.1. A provider that issues only a `client_id` and states no auth method yields a public client using `none`.

## Registration is persisted and reused

The manager registers once per issuer, then leaves the registration alone.

- The result is stored as one immutable record in `OidcStoreNamespace.secureTokens`, under the key `client_registration.<issuer>`. Like every other store key it is also scoped by the manager's `id`.
- Later launches restore it with no network call.
- It survives `forgetUser()`, because it identifies the app install, not the user.
- It's registered again only when the request this build would send no longer matches the one the record was issued for, or when its `client_secret` has expired.

"Matches" is judged on the request as actually sent, after the defaults above are applied, so a change you make inside `buildRequest` counts. The comparison covers `redirect_uris`, `post_logout_redirect_uris`, `scope`, `grant_types`, `response_types` and `application_type`. It ignores `software_statement`, `jwks` and descriptive fields such as `client_name` and `logo_uri`. You change those with an RFC 7592 update, which doesn't orphan the client.

Two behaviors worth knowing:

- Loopback ports don't count. Following [RFC 8252 §7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3), loopback `http` redirects are compared without their port. A desktop app that binds a random port each launch matches its stored registration instead of creating a new client every run, and the authorization request still carries the live port. All other URIs, including `https`, compare exactly.
- Nothing is deleted to make room. The only removal is `forgetClientRegistration()`, which you call. A record that can't be read (a locked keychain, an Android key invalidated by biometric re-enrollment) or parsed counts as a cache miss and is left in place; the replacement overwrites it only after it has been issued and saved. So an app update that changes the request and then starts offline keeps running as the previously issued client. A registration that can't be saved throws an `OidcException` instead of silently creating another client on every launch, since registration isn't idempotent.

## Web clients are always public

A browser app has nowhere safe to keep a secret ([OAuth 2.0 for Browser-Based Apps](https://datatracker.ietf.org/doc/html/draft-ietf-oauth-browser-based-apps)). The registration lives in `OidcStoreNamespace.secureTokens`, which on web is browser storage unless you pass a `FlutterSecureStorage` to `OidcDefaultStore`, and any injected script can read it. So on web the manager:

- asks for `token_endpoint_auth_method: "none"` unless your `buildRequest` sets one, because RFC 7591 §2 would otherwise default to the confidential `client_secret_basic`;
- refuses a response that issues a `client_secret`, with a typed `OidcException` thrown before anything is written, and applies the same refusal to a stored record that carries one, so a client registered on another platform is never replayed in a browser;
- leaves `registration_access_token` and `registration_client_uri` out of the stored record, since they are bearer credentials for the same client.

A provider that insists on issuing a secret to a browser client is telling you the client belongs on a backend.

## Manage the client with RFC 7592

The manager can read and update its own registration:

```dart
// RFC 7592 §2.2: replaces the client's metadata. You edit the request the
// manager builds from the registration the provider holds.
await manager.updateClientRegistration(
  edit: (request) => request..clientName = 'New name',
);

// RFC 7592 §2.1: reads the registration back.
await manager.readClientRegistration();
```

Both calls adopt the provider's response as the manager's identity and persist it. If the response carries a new `client_secret` or `registration_access_token`, the manager drops the old ones at once (RFC 7592 §2.2 requires it), so the next request already uses the rotated secret and the next launch restores it. Members the response omits (`registration_access_token`, `registration_client_uri`, and `client_secret` unless the client became public) are carried over. A response for a different `client_id` is refused, and calls run one at a time so each presents the token the last one rotated in. If the store can't take the write, the manager still switches to the new credentials, because the old ones are dead, and throws a typed `OidcException`.

The full RFC 7592 surface is also available without the manager as `OidcEndpoints.registerClient`, `readClientConfiguration`, `updateClientConfiguration` and `deleteClientConfiguration`. Calls made that way don't update the manager or the store, so a rotation they trigger isn't seen. `manager.clientRegistration` gives you the `registration_client_uri` and `registration_access_token` those calls need.

## Registered out of band instead

If you register the client yourself, with `OidcEndpoints.registerClient` or through a backend, leave `dynamicClientRegistration` unset and build the credentials from the response:

```dart
clientCredentials: OidcClientAuthentication.fromRegistrationResponse(response),
```

Keeping that response, and its RFC 7592 credentials, is then your job.

## What the manager doesn't do

These are left to you on purpose. Each needs durable control state (a retry budget, an attempt counter, a ledger of minted clients) that the very failure it guards against could reset. The store holds one record per issuer and nothing else, and `packages/oidc_core/test/dcr_invariants_test.dart` checks that mechanically: one write, one removal, one read, and no read-modify-write.

- No automatic `client_secret` rotation. RFC 7592 Appendix A.1 says the authorization server decides how often credentials rotate, not the client. If your provider rotates on a schedule, the session breaks at expiry with a typed `OidcException`. Catch it and call `manager.readClientRegistration()`, which persists the rotated credentials. Or call `forgetClientRegistration()`, build a new manager and `init()` it; that costs a re-login and one orphaned client at the provider.
- No automatic re-registration when the provider drops the client. RFC 6749 §5.2 makes `invalid_client` ambiguous (unknown client, no authentication, or an unsupported method), and OpenID Connect Registration §4.4 forbids the 404 that would tell them apart. The rejection reaches you untouched. The same `forgetClientRegistration()` handler applies.
- No automatic cleanup of registered clients. RFC 7591 §5 leaves removal of unused clients to the provider. Orphaned clients accumulate: one per cache miss, request change, expired secret, storage fault, race between managers, and web page load. Nothing counts or reaps them, so a provider with a per-tenant client quota will eventually refuse new registrations. Call `OidcEndpoints.deleteClientConfiguration` (RFC 7592 §2.3) before `forgetClientRegistration()` to retire a client at the provider.
- No coordination between managers, tabs or processes. `OidcStore` has no compare-and-set. Two managers, two browser tabs, or two stores over one backing store can each create a client, and the last writer wins the key. Managers that should be independent need distinct `id`s; see [Multiple managers](oidc-multiple-managers.md).
- No detection of a `client_id` the provider rotated on its own, and no recovery from a registration whose response was lost in transit.
- No automation for `private_key_jwt`, because the signing key can't be derived from a registration response. Build `OidcClientAuthentication.privateKeyJwtGenerated` yourself and register out of band. Mutual-TLS registrations (`tls_client_auth` and `self_signed_tls_client_auth`, [RFC 8705](https://www.rfc-editor.org/rfc/rfc8705)) are handled, because they need only the `client_id`; the certificate comes from the `httpClient` you built with `OidcMtls.createHttpClient`. On web, the derived mTLS credentials are rejected with an `UnsupportedError`.

## See also

- [Usage](oidc-usage.md) for the other settings.
- [Multiple managers](oidc-multiple-managers.md) if you register more than one client.
