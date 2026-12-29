---
description: "Keep users signed in without network access using package:oidc offline authentication, and the security trade-offs of doing so."
---

# Offline authentication

## Overview

With offline authentication on, a user stays signed in when the device can't reach the identity provider. The manager keeps the cached tokens, even expired ones, until it can refresh them. That helps apps used on flaky connections or in places with poor coverage, such as mobile and desktop apps.

The trade-off is security: while the user is offline, nothing checks their tokens against the provider. Read [Security considerations](#security-considerations) before you turn it on.

## Enable offline authentication

It's off by default. Set `supportOfflineAuth` to `true` in your `OidcUserManagerSettings`:

```dart
final manager = OidcUserManager.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://your-auth-server.com'),
  ),
  clientCredentials: const OidcClientAuthentication.none(
    clientId: 'your-client-id',
  ),
  store: OidcDefaultStore(
    secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
  ),
  settings: OidcUserManagerSettings(
    redirectUri: Uri.parse('your-redirect-uri'),
    scope: ['openid', 'profile', 'email', 'offline_access'],
    supportOfflineAuth: true, // Enable offline authentication
  ),
);
```

### Tune refresh timing

Two callbacks help you control when the manager refreshes tokens:

- `refreshBefore` sets how long before a token expires the manager refreshes it.
- `offlineRefreshRetryDelay` sets how long the manager waits between retry attempts while offline.

The defaults refresh one minute before expiry and retry with exponential backoff (30 seconds, 1 minute, 2, 4, then 5 minutes). Override them to fit your app:

```dart
settings: OidcUserManagerSettings(
  supportOfflineAuth: true,
  refreshBefore: (token) {
    // Refresh five minutes before expiry during normal operation
    return const Duration(minutes: 5);
  },
  offlineRefreshRetryDelay: (consecutiveFailures) {
    // Retry aggressively while offline: 15s, 30s, 45s, then cap at 1 minute
    final delay = Duration(seconds: 15 * consecutiveFailures);
    return delay > const Duration(minutes: 1)
        ? const Duration(minutes: 1)
        : delay;
  },
),
```

Every refresh that fails for a temporary reason schedules a retry: the automatic one, the one at start-up, and one that your app asked for with `getAccessToken()`, `signInSilent()` or `refreshToken()`. The retry sends a refresh request even if the access token is still valid, or if the provider didn't say when it expires. The first retry that works ends offline mode.

Shorter retry delays make the app recover sooner when the connection returns. Longer ones save battery and server load. The manager doesn't watch the network itself. To leave offline mode before the next retry, call `getAccessToken(forceRefresh: true)`, for example when the device is online again.

The manager keeps one retry scheduled at a time, and never waits less than 1 second between retries. A successful refresh, a refusal by the provider, a sign-in, a sign-out or `dispose()` cancels the scheduled retry.

While a retry is scheduled, `getAccessToken()` returns the cached token. If that token hasn't expired yet, it returns it without calling the token endpoint. Once it has expired, `getAccessToken()` tries the token endpoint again if the last attempt was at least 30 seconds ago, so your app gets a fresh token within about 30 seconds of the server becoming reachable, and sends at most about 120 refresh requests an hour however often it asks for a token. `getAccessToken(forceRefresh: true)` and `signInSilent()` always contact the server. A failed attempt replaces the scheduled retry instead of adding another one.

During an outage the cached access token can be expired, and a resource server will reject it. Check `isInOfflineMode` or the token's expiry if your app needs to know, and when a request comes back with a 401, call `getAccessToken(forceRefresh: true)` before you treat the user as signed out.

### Retry-After

A busy provider can say how long to wait with the `Retry-After` header. The automatic refresh and its retries then wait at least that long, also with offline authentication off. `getAccessToken()` sends no request in that time either. It returns the cached token while that is valid. Once it has expired, the call returns it with offline authentication on, and throws an `OidcException` of kind `transient` with it off. `getAccessToken(forceRefresh: true)`, `refreshToken()` and `signInSilent()` ask the provider all the same. The wait is only kept in memory, so it ends when the app closes.

In a browser, the app sees this header only if the provider lists it in `Access-Control-Expose-Headers`. Otherwise the usual retry delay applies.

## How it works

### Normal sign-in

While the network is available, the user signs in with the provider. The manager stores the tokens (ID token, access token, refresh token), caches the token metadata and userinfo, and caches the discovery document for offline use.

### Offline mode

If a refresh fails because of a network or server error, offline mode starts: the manager keeps using the cached tokens, even expired ones, and the user stays authenticated with cached data. It emits an `OidcOfflineModeEnteredEvent`. Offline mode also starts when the refresh works but the new user can't be saved, for example because the store or your own `saveUser()` throws.

Offline mode also starts when the UserInfo request at a sign-in or at start-up fails because of a network or server error. The retry is a refresh then too, and it asks the UserInfo endpoint again.

A failure doesn't start offline mode when there is nothing to retry. That is the case when nobody is signed in, when the session has no refresh token, or when `refreshToken()` was called with the discovery document of another provider.

### Network recovery

When connectivity returns, the next retry refreshes the tokens, validates them with the server and updates the user data. Once the new user is saved and `currentUser` has the new token, offline mode ends and the manager emits an `OidcOfflineModeExitedEvent`. If saving the user fails, offline mode goes on and the refresh is tried again as usual. Offline mode also ends when the provider refuses the refresh, or when its answer isn't accepted, because the provider can be reached again. `newToken` of the event is `null` then, and the refresh isn't tried again until your app asks for a token.

Offline mode ends as well when nobody is signed in any more, for example after `logout()` or `forgetUser()`. Nothing is known about the connection then, so `networkRestored` of the event is `false`. If somebody else signs in, it is `true`, because that sign-in reached the provider.

## Monitor offline mode

### Listen to events

Subscribe to offline mode events to update your UI:

```dart
manager.events().listen((event) {
  if (event is OidcOfflineModeEnteredEvent) {
    // Show offline indicator in UI
    print('Entered offline mode: ${event.reason}');
    print('Using cached token: ${event.currentToken != null}');
    
    // Show last sync time
    if (event.lastSuccessfulServerContact != null) {
      final timeSinceSync = DateTime.now().difference(event.lastSuccessfulServerContact!);
      print('Last synced: ${timeSinceSync.inMinutes} minutes ago');
    }
  } else if (event is OidcOfflineModeExitedEvent) {
    // Hide offline indicator
    // networkRestored is false if it ended because the user signed out.
    print('Exited offline mode, network restored: ${event.networkRestored}');
    print('Synced at: ${event.lastSuccessfulServerContact}');
  } else if (event is OidcOfflineAuthWarningEvent) {
    // Show warning to user
    print('Offline auth warning: ${event.message}');
  }
});

// You can also check the last successful server contact at any time:
final lastSync = manager.lastSuccessfulServerContact;
if (lastSync != null) {
  print('Last successful server contact: $lastSync');
}
```

### Offline mode reasons

The `OfflineModeReason` enum tells you why offline mode started:

- `networkUnavailable`: the device has no internet connection.
- `serverUnavailable`: the authentication server is down or unreachable.
- `tokenRefreshFailed`: the token refresh failed because of a network or server error.
- `discoveryDocumentUnavailable`: the discovery document can't be fetched.
- `userInfoUnavailable`: the UserInfo endpoint is unreachable.

### Warning types

The `OfflineAuthWarningType` enum names the security warnings:

- `usingExpiredToken`: the app is using an expired token.
- `extendedOfflineDuration`: the user has been offline for a long time.
- `tokenValidationSkipped`: the token can't be validated with the server.
- `staleUserInfo`: the user information may be out of date, because the UserInfo endpoint can't be reached or answers with a server error.
- `repeatRefreshFailure`: several refresh attempts have failed.

## Error handling

### Network errors versus authentication errors

What happens when a refresh fails depends on whether the provider refused it, and how:

| The refresh | In a running app | At start-up |
| --- | --- | --- |
| fails without an answer (no network, a timeout, an SSL/TLS error), or with a status of 408, 429 or 5xx | the user stays signed in, offline mode starts, and the manager retries | the user is signed in offline, and the manager retries |
| is refused with `invalid_grant` | the user is signed out and the session is deleted | the session is deleted |
| is refused with another error, such as `invalid_client` | the user stays signed in, offline mode ends, and nothing is retried until your app asks for a token | the session is kept, but nobody is signed in |
| brings an ID token with a wrong signature or claim | the same, and the new refresh token is saved | the session is kept with the new refresh token, but nobody is signed in |

`invalid_grant` means that the provider no longer accepts the refresh token: it was revoked, it has expired, or it was used before. The user is signed out whichever call sent it, `getAccessToken()` included, and with offline authentication on or off. `userChanges()` then reports `null`. If [another tab has renewed the session](oidc-migrating-to-6.md#a-session-that-another-tab-renewed-is-used), that session is used instead.

When a session is kept at start-up, `keptSession` says why, and `restoreSession()` tries again. See [Migrating to 6.0](oidc-migrating-to-6.md).

### Example

```dart
try {
  await manager.loginAuthorizationCodeFlow();
} on OidcException catch (e) {
  if (e.errorResponse != null) {
    // The provider refused the sign-in.
    print('Auth error: ${e.errorResponse!.error}');
  } else {
    // A network or other error. A user who was signed in before still is.
    print('Error: ${e.message}');
  }
}
```

## Security considerations

### Risks

1. Expired tokens stay in use. In offline mode the app keeps tokens that may have expired.
2. Nothing is validated with the server. The provider can't confirm the tokens are still valid, or that the user wasn't signed out or disabled in the meantime.
3. Data goes stale. User info and permissions can be out of date.
4. The attack surface grows. Keeping tokens past their lifetime gives anyone who gets hold of the device or its storage a longer window to use them.

### Best practices

#### Cap the offline duration

```dart
// Track when offline mode started
DateTime? offlineModeStart;

manager.events().listen((event) {
  if (event is OidcOfflineModeEnteredEvent) {
    offlineModeStart = event.at;
  } else if (event is OidcOfflineModeExitedEvent) {
    offlineModeStart = null;
  }
});

// Check offline duration periodically
Timer.periodic(const Duration(hours: 1), (timer) async {
  if (offlineModeStart != null) {
    final offlineDuration = DateTime.now().difference(offlineModeStart!);
    if (offlineDuration > Duration(days: 7)) {
      // Force re-authentication after 7 days offline
      await manager.forgetUser();
      // Navigate to login screen
    }
  }
});
```

#### Show an offline indicator

Always inform users when they're using cached authentication:

```dart
Widget buildAuthStatus() {
  return StreamBuilder<OidcEvent>(
    stream: manager.events(),
    builder: (context, snapshot) {
      if (snapshot.data is OidcOfflineModeEnteredEvent) {
        return Banner(
          message: 'OFFLINE MODE',
          location: BannerLocation.topEnd,
          child: YourApp(),
        );
      }
      return YourApp();
    },
  );
}
```

#### Limit sensitive operations

Restrict certain actions when in offline mode:

```dart
Future<void> performSensitiveOperation() async {
  final user = manager.currentUser;
  if (user == null) {
    throw Exception('Not authenticated');
  }

  // Check if token is expired
  if (user.token.isAccessTokenExpired()) {
    // Try to refresh. This throws if the provider refuses it
    await manager.refreshToken();
  }

  // Deny the operation if we're still using cached data
  final token = manager.currentUser?.token;
  if (token == null || token.isAccessTokenExpired() || manager.isInOfflineMode) {
    throw Exception('Cannot perform this operation while offline');
  }

  // Proceed with operation
}
```

With `supportOfflineAuth`, `refreshToken()` doesn't throw when the provider can't be reached. It returns the current user with the old token, so check the token after the call.

#### Let the manager check the session when the network returns

The manager refreshes the tokens itself when the provider can be reached again, and signs the user out if the session is over. Show your login page when `userChanges()` reports `null`:

```dart
manager.userChanges().listen((user) {
  if (user == null) {
    // Navigate to login screen
  }
});
```

Don't call `forgetUser()` because a refresh threw. Most failures pass, and the user would have to sign in again for nothing.

#### Request a refresh token

Always request `offline_access` scope to get refresh tokens:

```dart
settings: OidcUserManagerSettings(
  scope: ['openid', 'profile', 'email', 'offline_access'],
  supportOfflineAuth: true,
),
```

## Test offline scenarios

### Simulate network failures

For testing, you can simulate network failures:

```dart
// 1. Using mock HTTP client
final mockClient = MockClient((request) async {
  // Simulate network failure
  throw SocketException('Network unreachable');
});

final manager = OidcUserManager.lazy(
  httpClient: mockClient,
  // ... other settings
);

// 2. Disconnecting device
// - Enable airplane mode on device
// - Disable WiFi and mobile data
// - Use network link conditioner tools

// 3. Mocking server failures
final serverErrorClient = MockClient((request) async {
  // Simulate server error
  return http.Response('Server Error', 503);
});
```

### Use the example app

The example app includes offline mode testing:

1. Enable offline auth in settings
2. Authenticate normally
3. Toggle "Simulate Offline Mode" switch
4. Observe offline behavior and events

## Troubleshooting

### The user is signed out even though offline auth is on

The provider probably refused the refresh token with `invalid_grant`, which ends the session with offline authentication on too. Listen for `OidcTokenRefreshFailedEvent` and look at `oauthErrorCode`. If nobody is signed in only after a restart, look at `keptSession`: the session may still be stored.

### Offline mode never starts

Either `supportOfflineAuth` is `false`, the provider answered and refused the refresh (a 401, for example), or the discovery document was never cached. Check the setting, make sure the user has signed in successfully at least once, and look at the network error types in your logs.

### Token refresh loops

The refresh token may have expired, the server may keep returning errors, or the network may be unstable. Check when the refresh token expires and how stable the connection is. If you override `offlineRefreshRetryDelay`, use a delay that grows with each failure, and cap it without letting it overflow: the callback can be called with large failure counts during a long outage. The manager raises any delay shorter than 1 second to 1 second, and uses the default delay if the callback throws.

### Stale user data

This happens after a long offline period or when the userinfo isn't being refreshed. Force a new sign-in after an extended offline period, show users that the data may be out of date, and refresh the userinfo when the network returns.

## API reference

### Settings

```dart
class OidcUserManagerSettings {
  /// Whether to support offline authentication.
  /// When enabled, the user stays signed in with expired tokens while the
  /// server can't be contacted.
  /// This parameter is disabled by default due to security concerns.
  final bool supportOfflineAuth;

  /// Controls the retry delay when automatic refresh attempts fail offline.
  /// Receives the number of consecutive failures and returns the
  /// delay before the next attempt. Defaults to exponential backoff.
  final OidcOfflineRefreshRetryDelayCallback offlineRefreshRetryDelay;
}
```

### Events

```dart
/// Emitted when entering offline mode
class OidcOfflineModeEnteredEvent extends OidcEvent {
  final OfflineModeReason reason;
  final OidcToken? currentToken;
  final DateTime? lastSuccessfulServerContact;
}

/// Emitted when exiting offline mode
class OidcOfflineModeExitedEvent extends OidcEvent {
  final bool networkRestored;
  final OidcToken? newToken;
  final DateTime? lastSuccessfulServerContact;
}

/// Emitted for security warnings
class OidcOfflineAuthWarningEvent extends OidcEvent {
  final OfflineAuthWarningType warningType;
  final String message;
  final Duration? tokenExpiredSince;
}
```

### Public API

```dart
class OidcUserManagerBase {
  /// Gets the last time the manager successfully communicated with the server.
  /// This can be useful for displaying "Last synced" information in the UI.
  /// Returns null if no successful server contact has been made yet.
  DateTime? get lastSuccessfulServerContact;
}
```

### Utility methods

Both are static methods on `OidcOfflineAuthErrorHandler`:

```dart
/// Whether this error should keep the user signed in while offline.
static bool shouldContinueInOfflineMode({
  required Object error,
  required bool supportOfflineAuth,
});

/// Classifies an error as network, server, authentication, and so on.
static OfflineAuthErrorType categorizeError(Object error);
```

## Related pages

- [Usage](./oidc-usage.md)
- [Using the access token](./oidc-usage-accesstoken.md)
- [Getting started](./oidc-getting-started.md)
- [oidc_core](./oidc_core.md)
