---
description: "Run more than one OidcUserManager in a Flutter app for several identity providers or tenants, with stable ids, separate stores and distinct redirect URIs."
---

# Multiple managers

One `OidcUserManager` handles one signed-in user at one identity provider. If your app needs more than one session, create more than one manager. This page covers when to do that and the rules that keep the managers from interfering with each other.

## When you need more than one

- Several providers. The app lets users sign in with Google or Microsoft, or with a company SSO.
- Several tenants. One provider hosts a separate tenant, with its own client, for each customer.
- Several accounts at the same provider. The user is signed in as their work account and their personal account at once.

If your app only ever has one user at a time, use one manager and skip this page.

## The rules

### Give each manager a unique, stable `id`

Pass `id` to the constructor:

```dart
final manager = OidcUserManager.lazy(
  id: 'acme',
  // ...
);
```

The `id` is the manager's name, and the library uses it in two places:

- In store keys. Every value the manager saves (tokens, discovery document, state, a dynamic registration) is stored under a key that includes the `id`. With `OidcDefaultStore` the key looks like `<prefix>.<id>.<namespace>.<key>`.
- In the OIDC `state`. The `id` is recorded in the `state` of every sign-in and sign-out request. When a redirect comes back, a manager checks the state's `id` and ignores a state that belongs to another manager.

That has three consequences:

- Keep the `id` the same on every launch. If you change it, the manager looks for its saved session under the new name, doesn't find it, and the user appears signed out. The old data stays in the store, orphaned.
- Don't reuse an `id`. Two managers with the same `id` on one store read and overwrite each other's tokens.
- Don't leave out the `id` on more than one. A manager with no `id` uses the keys without an `id` segment. At most one manager per store can do that safely.

A stable value that describes what the manager is for (`'google'`, `'tenant-acme'`, `'work'`) works well. Don't derive it from something that changes, such as a user's email.

### Call `init()` and `dispose()` on each manager

Every manager runs its own startup and its own background work (token refresh, front-channel logout listening). Call `await manager.init()` on each one before you use it, and `dispose()` each one when you're done with it.

### They can share one store

You can pass the same `OidcStore` instance to every manager. The `id` keeps their data apart, so there's no need for one store per manager.

### Sign in one at a time on native platforms

On Android, iOS and macOS, only one browser sign-in or sign-out can run at a time. If you start a second while the first is still open, the second cancels the first, and the first returns `null` as if the user had closed the browser. So start them one after another, and wait for each to finish:

```dart
// Don't: the second login cancels the first.
await Future.wait([acme.loginAuthorizationCodeFlow(), globex.loginAuthorizationCodeFlow()]);

// Do:
await acme.loginAuthorizationCodeFlow();
await globex.loginAuthorizationCodeFlow();
```

The restriction covers interactive browser flows. On desktop, each flow uses its own listener. On web, the default `newPage` mode opens a new tab per flow, but popup mode reuses one named window, so concurrent popup flows collide. Either way, sign-in is easiest to reason about when you run one at a time.

### Web: one `redirect.html` is enough

On web, all managers can share the same `redirect.html` and the same broadcast channel. The page broadcasts every redirect it receives, and each manager keeps only the responses whose `state` carries its own `id`. For front-channel logout, add the manager's id to the logout URI so the right manager handles it:

```dart
frontChannelLogoutUri: htmlPageLink.replace(
  queryParameters: {
    'requestType': 'front-channel-logout',
    OidcConstants_Store.managerId: 'acme',
  },
),
```

A front-channel logout request is handled only by the manager whose `id` matches its `managerId` parameter.

### Desktop: avoid port clashes

On Windows and Linux, each browser flow starts a loopback listener on the redirect URI's port. Give each manager port `0`, as in `http://127.0.0.1:0/callback`, so every flow takes any free port. If your provider needs exact redirect URIs, give each manager its own fixed port and register each one. Two flows that try to listen on the same fixed port at the same time can't both bind it.

### Mobile: one redirect scheme is fine

The same custom scheme can serve every manager. On Android that means the single `oidcRedirectScheme` manifest placeholder covers all of them, because the `state` tells the managers apart, not the scheme.

## Example: two managers

This app lets the user sign in to two tenants at the same provider and keeps both sessions alive.

```dart
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

Uri get redirectUri {
  if (kIsWeb) return Uri.parse('http://localhost:22433/redirect.html');
  if (Platform.isWindows || Platform.isLinux) {
    return Uri.parse('http://127.0.0.1:0/callback');
  }
  return Uri.parse('com.my.app://oauth2redirect');
}

// One store, shared by both managers. Each manager's `id` keeps its data apart.
final store = OidcDefaultStore(
  secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
);

OidcUserManager createManager({
  required String id,
  required String issuer,
  required String clientId,
}) {
  return OidcUserManager.lazy(
    id: id,
    discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse(issuer),
    ),
    clientCredentials: OidcClientAuthentication.none(clientId: clientId),
    store: store,
    settings: OidcUserManagerSettings(
      redirectUri: redirectUri,
      scope: const ['openid', 'profile', 'email', 'offline_access'],
    ),
  );
}

final acme = createManager(
  id: 'acme',
  issuer: 'https://idp.example.com/tenants/acme',
  clientId: 'acme-client',
);
final globex = createManager(
  id: 'globex',
  issuer: 'https://idp.example.com/tenants/globex',
  clientId: 'globex-client',
);

Future<void> start() async {
  // Each manager restores its own saved session.
  await acme.init();
  await globex.init();

  acme.userChanges().listen((user) => print('acme: ${user?.uid}'));
  globex.userChanges().listen((user) => print('globex: ${user?.uid}'));
}

Future<void> signInToBoth() async {
  // One after the other: a second browser flow would cancel the first.
  await acme.loginAuthorizationCodeFlow();
  await globex.loginAuthorizationCodeFlow();
}

Future<void> stop() async {
  await acme.dispose();
  await globex.dispose();
}
```

For two accounts at the same provider and the same client, only the `id` differs. The browser may still hold a provider session for the first account and sign the second in automatically. Ask the provider to show its account picker or login form for the second sign-in:

```dart
await personal.loginAuthorizationCodeFlow(
  promptOverride: const [OidcConstants_AuthorizeRequest_Prompt.selectAccount],
);
```

## See also

- [Usage](oidc-usage.md) for everything a single manager can do.
- [Getting started](oidc-getting-started.md#web) for the web redirect page.
- [Dynamic client registration](oidc-dynamic-client-registration.md): each manager registers and stores its own client.
