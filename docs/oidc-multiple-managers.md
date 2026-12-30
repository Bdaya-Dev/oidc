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

That has these consequences:

- Keep the `id` the same on every launch. If you change it, the manager looks for its saved session under the new name, doesn't find it, and the user appears signed out. The old data stays in the store, orphaned.
- Don't reuse an `id`. Two managers with the same `id` on one store read and overwrite each other's tokens.
- Two managers with the same `id`, issuer and client ID also take turns to refresh, as [the tabs of a web app](oidc-usage-accesstoken.md#several-tabs-or-windows) do, even if each has its own store.
- Don't leave out the `id` on more than one. A manager with no `id` uses the keys without an `id` segment. At most one manager per store can do that safely.

A stable value that describes what the manager is for (`'google'`, `'tenant-acme'`, `'work'`) works well. Don't derive it from something that changes, such as a user's email. If your app runs on Linux and passes a storage of its own to `OidcDefaultStore`, the `id` must not contain quotes, backslashes or control characters ([why](oidc_default_store.md#platform-notes-for-secure-storage)).

If your app also saves entries of its own in the store, under a manager's `id`, don't put a dot in the `id`, and don't use `keys`, `response` or the name of a namespace (`session`, `state`, `request`, `discoveryDocument`, `secureTokens`) as the `id`. Otherwise two entries can get the same name in the store.

### Call `init()` and `dispose()` on each manager

Every manager runs its own startup and its own background work (token refresh, front-channel logout listening). Call `await manager.init()` on each one before you use it, and `dispose()` each one when you're done with it.

### They can share one store

You can pass the same `OidcStore` instance to every manager. The `id` keeps their data apart, so there's no need for one store per manager.

### Starting sign-ins together

You can start sign-ins and sign-outs from several managers at the same time. What happens depends on the platform. The queue, the modes and `interactiveFlowMaxWait` below apply to Android, iOS and macOS in the default `ASWebAuthenticationSession` mode only. Desktop loopback flows and the web don't queue: each flow opens its own listener, tab or popup.

On Android, iOS and macOS only one sign-in browser is open at a time. By default the second manager waits until the first has finished, then opens its own browser. Neither call is cancelled, so this works:

```dart
await Future.wait([acme.loginAuthorizationCodeFlow(), globex.loginAuthorizationCodeFlow()]);
await Future.wait([acme.logout(), globex.logout()]); // both sessions end at the provider
```

A manager that starts a new flow while its own earlier flow is still open replaces it, and the earlier call returns `null`, as if the user had closed the browser. Each manager's `events()` stream only carries the browser events of its own flows.

You can change how a manager behaves when another manager's flow holds the browser with `OidcUserManagerSettings.interactiveFlowMode`:

- `queue` (the default) waits for its turn.
- `reject` throws `OidcInteractionInProgressException` at once.
- `supersede` ends the other manager's flow, which throws `OidcInteractionSupersededException`, and takes over.

`interactiveFlowMaxWait` limits how long a flow waits in the queue. It stops counting when the flow's turn comes, so a flow that was promoted while the Android app is in the background still waits for the app to come back, whatever the limit says.

On the same platforms, a visible `prompt=none` request never waits and never takes over. If another flow is running or queued, it throws `OidcInteractionInProgressException`.

### Ending a flow from your code

`manager.cancelInteraction()` ends that manager's running or waiting flow. The call that started it returns `null`. Other managers' flows aren't touched. `dispose()` does the same, so disposing a manager mid-sign-in doesn't leave a browser waiting for it.

What gets closed depends on the platform:

- Android, iOS and macOS: the running flow's browser session and any flow waiting in the queue. On Android the Custom Tab or Auth Tab is closed by bringing your app back to the front, so the next queued flow starts without the user closing a stale tab. On iOS a flow cancelled before its sign-in sheet is on screen is closed once the sheet appears, and the next flow starts after that (a little over a second later on the iOS simulator). The wait lasts at most 60 seconds, or until `flowTimeoutSeconds` runs out if that comes first.
- Linux and Windows (and macOS in `loopbackSystemBrowser` mode): the flow's loopback listener, on a fixed port and on port `0`. The browser tab itself stays open, because the app didn't open it.
- Web: the flow's popup, tab or hidden iframe. A popup or tab stays open if a `Cross-Origin-Opener-Policy` header has [cut it off from the app](oidc-getting-started.md#when-the-user-cancels-goes-back-or-closes-the-tab). If the manager is still preparing the request, for example because it has to push it to the provider first, the empty popup or tab closes once the request is ready. The provider's page isn't loaded. With `samePage`, the page still goes to the provider.

### Set a timeout

A flow that nobody finishes can wait for ever, because the app often can't tell that the user closed the tab. Set `flowTimeoutSeconds` in the platform options so an abandoned flow ends with an `OidcFlowTimeoutException` instead. That is a different outcome from `null`, which means the user cancelled. On Linux and Windows nothing else notices that the tab was closed. The ways out are the timeout, `cancelInteraction()`, `dispose()`, and a new login from the same manager, which replaces its earlier flow on a fixed port and on port `0`. On the web a new login opens a second tab or popup instead of replacing the first. If the user closed the first one, its flow ends [after they have been back in the app for 60 seconds](oidc-getting-started.md#when-the-user-cancels-goes-back-or-closes-the-tab).

### Desktop: several flows on one fixed port

On Windows and Linux, and on macOS in `loopbackSystemBrowser` mode, each flow listens on the redirect URI's port. Give each manager port `0`, as in `http://127.0.0.1:0/callback`, so every flow takes any free port.

If your provider needs exact redirect URIs, managers can share one fixed port. The flows then share one listener, and each redirect goes to the flow whose `state` it carries. A redirect that matches no flow, or has no `state`, is handled like this:

- With exactly one flow waiting, the redirect goes to that flow, which fails at once with "Didn't receive correct state value".
- With two or more waiting, nobody can tell whose redirect it is, so it is ignored and the page says the sign-in has expired. Those flows end at their own `flowTimeoutSeconds`.

A stale browser tab from an abandoned sign-in is the usual cause of a redirect like this.

### Web

The default `newPage` mode opens a new tab per flow. Popup mode gives every flow its own window name, so concurrent popup flows no longer collide. A popup can't tell whose redirect an unmatched one is, so a redirect with a foreign or missing `state` ends at `flowTimeoutSeconds` rather than failing at once.

### Web: one `redirect.html` is enough

On web, all managers can share the same [`redirect.html`](oidc-getting-started.md#web) and the same broadcast channel. The page broadcasts every redirect it receives, and each manager keeps only the responses whose `state` carries its own `id`. For front-channel logout, add the manager's id to the logout URI so the right manager handles it:

```dart
frontChannelLogoutUri: htmlPageLink.replace(
  queryParameters: {
    'requestType': 'front-channel-logout',
    OidcConstants_Store.managerId: 'acme',
  },
),
```

Each manager handles only the requests that have the path and the query parameters of its own logout URI. A logout URI without a path matches any path. Add the `managerId` to all of them, also when only some of your managers use front-channel logout. Managers with the same URI all act on a request while the app is running, but one that arrives while it's closed reaches only the manager that starts first.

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
final store = OidcDefaultStore();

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
  // Starting both together also works: on native the second waits for the
  // first browser to finish. One after the other keeps the screens simple.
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

## Try it

The example app's **Multiple managers** page (drawer, then Multiple managers) lets you add managers with a given mode, a short flow timeout or the visible `prompt=none` option, start their logins or logouts together, cancel or dispose one mid-flow, and see the typed error each flow ended with.

## See also

- [Usage](oidc-usage.md) for everything a single manager can do.
- [Getting started](oidc-getting-started.md#web) for the web redirect page.
- [Dynamic client registration](oidc-dynamic-client-registration.md): each manager registers and stores its own client.
