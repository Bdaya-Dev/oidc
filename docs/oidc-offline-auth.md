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
  store: OidcDefaultStore(),
  settings: OidcUserManagerSettings(
    redirectUri: Uri.parse('your-redirect-uri'),
    scope: ['openid', 'profile', 'email', 'offline_access'],
    supportOfflineAuth: true, // Enable offline authentication
  ),
);
```

### Tune refresh timing

Two callbacks help you control when the manager refreshes tokens:

- `refreshBefore` decides how early to refresh **before** a token expires.
- `offlineRefreshRetryDelay` decides how long to wait **between retry attempts** while offline.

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

Shorter retry delays make the app recover sooner when the connection returns. Longer ones save battery and server load.

## How it works

### Normal sign-in

When network is available:

1. User authenticates with the identity provider
2. Tokens (ID token, access token, refresh token) are stored securely
3. Token metadata and userinfo are cached
4. Discovery document is cached for offline use

### Offline mode

When the server is unreachable:

1. The app attempts token refresh
2. If refresh fails due to network/server errors, offline mode activates
3. Cached tokens are used even if expired
4. User remains authenticated with cached data
5. An `OidcOfflineModeEnteredEvent` is emitted

### Network recovery

When connectivity is restored:

1. The app automatically attempts to refresh tokens
2. Tokens are validated with the server
3. User data is updated
4. An `OidcOfflineModeExitedEvent` is emitted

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

The `OfflineModeReason` enum indicates why offline mode was activated:

- `networkUnavailable` - Device has no internet connection
- `serverUnavailable` - Authentication server is down or unreachable
- `tokenRefreshFailed` - Token refresh failed due to network/server errors
- `discoveryDocumentUnavailable` - Cannot fetch discovery document
- `userInfoUnavailable` - UserInfo endpoint is offline

### Warning types

The `OfflineAuthWarningType` enum provides security warnings:

- `usingExpiredToken` - App is using an expired token
- `extendedOfflineDuration` - User has been offline for an extended period
- `tokenValidationSkipped` - Cannot validate token with server
- `staleUserInfo` - User information may be outdated
- `repeatRefreshFailure` - Multiple refresh attempts have failed

## Error handling

### Network errors versus authentication errors

The offline auth system distinguishes between different error types:

**Continue in Offline Mode (keepUser logged in):**
- Network unavailable (SocketException)
- Connection timeouts
- Server errors (5xx HTTP status codes)
- SSL/TLS errors

**Force Logout (authenticationErrors):**
- Invalid credentials (401, 403)
- Invalid grant or token
- Access denied
- Client errors (4xx HTTP status codes)

### Example

```dart
try {
  await manager.loginAuthorizationCodeFlow();
} on OidcException catch (e) {
  if (e.errorResponse != null) {
    // Authentication error - user needs to re-authenticate
    print('Auth error: ${e.errorResponse!.error}');
  } else {
    // Network or other error - user may stay logged in with offline auth
    print('Error: ${e.message}');
  }
}
```

## Security considerations

### Risks

1. **Expired tokens stay in use.** In offline mode the app keeps tokens that may have expired.
2. **No server validation.** The provider can't confirm the tokens are still valid, or that the user wasn't signed out or disabled in the meantime.
3. **Stale data.** User info and permissions can be out of date.
4. **A larger attack surface.** Keeping tokens past their lifetime gives anyone who gets hold of the device or its storage a longer window to use them.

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
    // Try to refresh
    try {
      await manager.refreshToken();
    } catch (e) {
      // If refresh fails and we're using cached data, deny operation
      throw Exception('Cannot perform this operation while offline');
    }
  }

  // Proceed with operation
}
```

#### Validate tokens when the network returns

```dart
manager.events().listen((event) async {
  if (event is OidcOfflineModeExitedEvent) {
    // Network restored - validate token
    try {
      // This will refresh if needed
      await manager.refreshToken();
    } catch (e) {
      // Token is no longer valid - force re-authentication
      await manager.forgetUser();
    }
  }
});
```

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

**Causes:**
- Authentication error (401, 403, invalid_grant) occurred
- Token was removed due to another error
- supportOfflineAuth was false when error occurred

**Solution:**
- Check error logs to identify the error type
- Ensure supportOfflineAuth is true before errors occur
- Handle authentication errors separately

### Offline mode never starts

**Causes:**
- supportOfflineAuth is set to false
- Error is not network-related (e.g., 401)
- Discovery document was never cached

**Solution:**
- Verify supportOfflineAuth setting
- Ensure user successfully authenticated at least once
- Check network error types in logs

### Token refresh loops

**Causes:**
- Refresh token is expired
- Server repeatedly returns errors
- Network is unstable

**Solution:**
- Implement exponential backoff for refresh attempts
- Check refresh token expiration
- Monitor network stability

### Stale user data

**Causes:**
- Extended offline duration
- UserInfo not being refreshed

**Solution:**
- Force re-authentication after extended offline period
- Update UI to show data staleness
- Attempt userinfo refresh when network returns

## API Reference

### Settings

```dart
class OidcUserManagerSettings {
  /// Whether to support offline authentication.
  /// When enabled, expired tokens will NOT be removed if the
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
