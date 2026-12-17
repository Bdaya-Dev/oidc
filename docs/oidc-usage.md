# Using the plugin 

all the classes that are exposed by this plugin start with `Oidc*`.

## OidcUserManager

### Construction

`OidcUserManager` is the main class this plugin provides, as the name suggests, it manages the current user session.

you have two ways to construct it, depending on the availability of the [Discovery Document](https://openid.net/specs/openid-connect-discovery-1_0.html#ProviderConfig).

1. If you have the discovery document already:
    ```dart
    final manager = OidcUserManager(
        discoveryDocument: OidcProviderMetadata.fromJson({
            'issuer': 'https://server.example.com',
            'authorization_endpoint':
                'https://server.example.com/connect/authorize',
            'token_endpoint': 'https://server.example.com/connect/token',
            //...other metadata
        }),
        //...other parameters.
    );
    ```
2. If you don't have the discovery document
    ```dart
    final manager = OidcUserManager.lazy(
        // discoveryDocumentUri:
        //     Uri.parse('https://server.example.com/.well-known/openid-configuration'),
        //or
        discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
            Uri.parse('https://server.example.com'),
        ),
        //...other parameters.
    );
    ```

Apart from the discovery document, both constructors take the same parameters. `clientCredentials`, `store` and `settings` are required; `httpClient`, `keyStore` and `id` are optional.

#### id

An optional string that names this manager. Leave it out when your app has one manager. If you run more than one, give each a unique, stable `id`; see [Multiple managers](oidc-multiple-managers.md).

#### clientCredentials

an `OidcClientAuthentication` describes [how the client authenticates with the identity provider](https://openid.net/specs/openid-connect-core-1_0.html#ClientAuthentication), which has the following constructors:

1. `.none`: good for public clients, only the `clientId` is required.
    ```dart
    OidcClientAuthentication.none(clientId: 'my_client_id')
    ```
2. `.clientSecretBasic`: good for confidential clients that can keep a secret.
    ```dart
    OidcClientAuthentication.clientSecretBasic(
        clientId: 'my_client_id',
        clientSecret: 'my_client_secret',
    )
    ```
    this uses the HTTP Basic authentication scheme.
3. `.clientSecretPost`: same as `clientSecretBasic`, but passes the `clientId` and `clientSecret` as form parameters, instead of `Authorization` header.
    ```dart
    OidcClientAuthentication.clientSecretPost(
        clientId: 'my_client_id',
        clientSecret: 'my_client_secret',
    )
    ```
4. `.clientSecretJwt`: you create a JWT based on the `clientId` and `clientSecret`, instead of passing the secret directly.
    ```dart
    OidcClientAuthentication.clientSecretJwt(
        clientId: 'my_client_id',
        clientAssertion: 'PHNhbWxwOl ... ZT',
    )
    ```
5. `.privateKeyJwt`: similar to `clientSecretJwt`, but you first have to create an Asymmetric key pair, and sign the JWT using the public key.
    ```dart
    OidcClientAuthentication.privateKeyJwt(
        clientId: 'my_client_id',
        clientAssertion: 'PHNhbWxwOl ... ZT',
    )
    ```

how you create/obtain the jwt is outside the scope of this package.
you can use [![package:jose_plus][jose_plus_image]][jose_plus_link] to help you.

6. `.tlsClientAuth` / `.selfSignedTlsClientAuth`: mutual-TLS client authentication ([RFC 8705](https://www.rfc-editor.org/rfc/rfc8705)), using a CA-issued (§2.1) or a self-signed (§2.2) client certificate. Only `client_id` goes into the request; the proof is the certificate on the TLS connection.

    The certificate lives in the **transport**, never in `OidcClientAuthentication`. Build a cert-bearing client with `OidcMtls.createHttpClient` and pass it as the manager's [`httpClient`](#httpclient):

    ```dart
    final mtlsClient = OidcMtls.createHttpClient(
      certificate: OidcMtlsClientCertificate(
        certificateChain: File('client.pem').readAsBytesSync(), // leaf first
        privateKey: File('client.key').readAsBytesSync(),
        // password: '...', // for an encrypted key / PKCS#12 bundle
      ),
      // Optional: trust a private CA for the SERVER's certificate.
      // trustedCertificates: File('ca.pem').readAsBytesSync(),
    );

    final manager = OidcUserManager.lazy(
      discoveryDocumentUri: discoveryUri,
      clientCredentials: const OidcClientAuthentication.tlsClientAuth(
        clientId: 'my_client_id',
      ),
      httpClient: mtlsClient,
      store: OidcDefaultStore(),
      settings: OidcUserManagerSettings(
        redirectUri: redirectUri,
        // Use the provider's `mtls_endpoint_aliases` when it publishes them.
        useMtlsEndpointAliases: true,
      ),
    );
    ```

    - **Endpoint aliases (RFC 8705 §5).** With `useMtlsEndpointAliases: true`, every request the client makes directly to the provider — token (all grants), UserInfo, revocation, introspection, PAR, device authorization and dynamic client registration — goes to the alias in `mtls_endpoint_aliases` when the provider publishes one, and to the normal endpoint otherwise. The setting is opt-in and never inferred from the auth method. The authorization, end-session and check-session endpoints are visited by the browser, not called by the client, so their aliases are ignored as §5 requires. `jwks_uri` always uses the top-level value: it is a public read that needs no client certificate.
    - **Certificate-bound access tokens (RFC 8705 §3).** The RP has two jobs here: present the certificate at the token endpoint, and present the same certificate when it uses the token. Because the manager sends UserInfo through the same `httpClient`, that is already covered. Call your resource servers with the same `mtlsClient` as well. Checking the token's `cnf` / `x5t#S256` is the resource server's job, not this library's.
    - **Dynamic client registration.** A registration response with `token_endpoint_auth_method` set to `tls_client_auth` or `self_signed_tls_client_auth` becomes the matching mTLS credentials. The certificate still comes from `httpClient`.
    - **Platforms.** VM, Android, iOS, macOS, Windows and Linux are supported through `dart:io`'s `SecurityContext`. If you already have a `SecurityContext`, you can pass `IOClient(HttpClient(context: context))` directly. **Web is not supported:** browsers give `fetch`/XHR no way to present a client certificate. On web, `OidcMtls.isSupported` is `false`, `OidcMtls.createHttpClient` throws an `UnsupportedError`, and `init()` throws an `UnsupportedError` before any network call when the manager is configured with an mTLS method (or a registration hands it one).


#### store

an instance of `OidcStore`, we provide 3 types of stores out of the box, depending on your use case:

1. `OidcMemoryStore` from [package:oidc_core](oidc_core.md); which stores the auth state in memory (good for CLI apps or during testing).
2. `OidcDefaultStore` from [package:oidc_default_store](oidc_default_store.md); which persists the auth state on disk or `localStorage` on web, And tries to encrypt the data if possible.
3. `OidcWebStore` from [package:oidc_web_core](oidc_web_core.md); which persists the auth state on `localStorage`/`session_storage` on web.

#### settings

settings to control the behavior of the instance.

- `bool supportOfflineAuth = false`: whether the app should keep expired tokens if it's not able to contact the server.

    !!! Warning
        Enabling offline auth can be a security risk, as it allows the app to keep tokens that are no longer valid.
        And it may open up unexpected attack vectors.

    !!! Tip
        For detailed information about offline authentication, including security best practices, error handling, and implementation examples, see the [Offline Authentication Guide](oidc-offline-auth.md).

- ID-token (and signed UserInfo / signed discovery `signed_metadata`) signature
  verification is **always strict** (fail-closed): a token/response whose
  signature cannot be verified is rejected. There is no opt-out setting.

    !!! Info "Key rotation"
        A `kid` that isn't in the currently-cached JWKS (e.g. right after the
        OP rotates its signing keys) triggers one rate-limited, cache-busting
        JWKS refetch before failing, so a routine key rotation does not cause
        spurious login failures.

    !!! Warning "HS256 id_tokens (e.g. Auth0's default client signing algorithm)"
        Some OPs (Auth0 in particular, for confidential clients by default)
        sign id_tokens with `HS256`, a symmetric algorithm keyed by your
        `client_secret` rather than a JWKS-published public key. Verifying
        these requires passing `clientSecret` on your
        `OidcClientAuthentication` — the manager registers it as the HS256
        verification key during `init()`. Without a `clientSecret`, an
        HS256-signed id_token cannot be verified and login will fail-closed.
- `Uri redirectUri`: the redirect uri that was configured with the provider.
- `Uri? postLogoutRedirectUri`: the post logout redirect uri that was configured with the provider.
- `Uri? frontChannelLogoutUri`: the uri of the front channel logout flow. this Uri MUST be registered with the OP first. the OP will call this Uri when it wants to logout the user.
- `Future<String?> Function(OidcToken token) getIdToken`: pass this function to control how an idToken is fetched from a token response. This can be used to trick the user manager into using a JWT `access_token` as an `id_token` for example. 
- `frontChannelRequestListeningOptions`: the options to use when listening for front channel logout requests.
    ```dart
    frontChannelRequestListeningOptions: OidcFrontChannelRequestListeningOptions(
        //currently only supports web.
        web: OidcFrontChannelRequestListeningOptions_Web(
            broadcastChannel: 'oidc_flutter_web/request'
        )
    )
    ```
> Note that this channel needs to be the same as the one in your [redirect.html](oidc-getting-started.md#web) page.


- `Duration expiryTolerance`: also known as clock skew, it's a small duration that lengthens the token expiry time, to account for communication delays; default is 1 minute.

- `Duration? Function(OidcToken token)? refreshBefore`: a function that controls how you want the automatic refresh_token handling to work.
    you receive a token, and you decide for it how early the token gets refreshed.
    for example:
    - if `Duration.zero` is returned, the token gets refreshed once it's expired.
    - if `null` is returned, automatic refresh is disabled.

    by default, this is a function that returns `Duration(minutes: 1)` for every token, which means that all tokens are refreshed 1 minute before they expire.

- `Duration? Function(OidcTokenResponse tokenResponse)? getExpiresIn`: a function that overrides a token's expires_in value, it's not recommended to change this, since it's only used for testing.

- `OidcSessionManagementSettings sessionManagementSettings`: contains settings for the session management spec:
    - `bool enabled`: (default false) whether to enable checking the session.
    - `Duration interval`: (default 5 seconds) how often to check the current user session.
    - `bool stopIfErrorReceived`: (default true) whether to stop checking the current user session if the OP sends an `error` message.
    - `Duration endSessionConfirmationTimeout`: (default 10 seconds) how long the one-off post-logout `check_session_iframe` probe waits for the OP's answer before reporting `timedOut` (see [Confirming logout](oidc-session-management.md#confirming-logout-at-the-provider)). It never delays logout itself.

- `OidcPlatformSpecificOptions? options`: options that control how the auth request is launched. `OidcPlatformSpecificOptions` has one field per platform (`android`, `ios`, `macos`, `web`, `windows`, `linux`), and each has working defaults, so set only the ones you want to change. Passing `options` to a `login*` or `logout` call overrides the value here; the two aren't merged.

    ```dart
    options: const OidcPlatformSpecificOptions(
      android: OidcNativeOptionsAndroid(ephemeralBrowsing: true),
      ios: OidcNativeOptionsApple(prefersEphemeralWebBrowserSession: true),
    ),
    ```

    - **Android**, `OidcNativeOptionsAndroid`:
        - `useAuthTab`: `OidcAuthTabMode.auto` (default) uses the Auth Tab API when the browser supports it (Chrome 137 or newer) and a Custom Tab otherwise. `force` always uses Auth Tab and fails when it's unavailable. `never` always uses a Custom Tab.
        - `ephemeralBrowsing` (default `false`): ask for a private session that doesn't share cookies. Ignored when the browser doesn't support it.
        - `flowTimeoutSeconds` (default `null`, no timeout): cancel the flow if no redirect arrives in time. Mainly useful for CI and unattended runs.
        - Appearance of the Custom Tab: `colorSchemes`, `shareState`, `showTitle`, `urlBarHidingEnabled`, `closeButtonPosition`, `partialCustomTabs` (a bottom-sheet tab), and `rawIntentExtras` for serializable extras the plugin forwards to the intent.
        - `allowInsecureConnections` has no effect on the default Custom Tabs transport, because the browser decides what TLS to accept.
        - `preferredBrowserPackages` and `warmup` are declared but not wired up yet; setting them does nothing today.
    - **iOS and macOS**, `OidcNativeOptionsApple` (set on `ios` and `macos` separately):
        - `prefersEphemeralWebBrowserSession` (default `false`): use a private `ASWebAuthenticationSession` that doesn't share cookies with Safari.
        - `callbackMode`: `OidcAppleCallbackMode.auto` (default) picks a custom-scheme or HTTPS callback from your `redirect_uri`. `customScheme` and `https` force one; `https` needs an Associated Domains entitlement and iOS 17.4 or macOS 14.4.
        - `additionalHeaderFields`: extra headers for the first authorization request (iOS 17.4 and macOS 14.4 or newer; ignored before that).
        - `flowTimeoutSeconds`: same as on Android. Useful on simulators, where the redirect may never arrive.
        - `navigationMode` (macOS only; iOS ignores it): `OidcAppleNavigationMode.asWebAuthenticationSession` (default) or `loopbackSystemBrowser`, which opens the default browser and catches a `http://127.0.0.1:{port}` redirect the way Windows and Linux do. With `loopbackSystemBrowser`, `successfulPageResponse`, `methodMismatchResponse` and `notFoundResponse` work as described below.
        - `rawSessionOptions` is declared but not read yet.
    - **Windows and Linux**, `OidcPlatformSpecificOptions_Native` (these platforms use a [loopback redirect](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3); see [Getting started](oidc-getting-started.md#windows-and-linux)):
        - `String? successfulPageResponse`: the HTML the browser shows once the redirect is received.
        - `String? methodMismatchResponse`: what to return for a request that isn't `GET`.
        - `String? notFoundResponse`: what to return for a request to a different path.
        - `int? flowTimeoutSeconds`: stop waiting for the redirect after this many seconds. Without it, the flow waits until the redirect arrives.
    - **Web**, `OidcPlatformSpecificOptions_Web`:
        - `navigationMode`:
            - `newPage` (default, recommended): opens a new tab.
            - `popup`: opens a popup window. Not recommended, because some browsers block popups. `popupWidth` and `popupHeight` set its size.
            - `samePage`: navigates the current tab. Not recommended: your app reloads and loses its UI state.
            - `hiddenIFrame`: loads the request in a hidden iframe. For silent `prompt=none` renewal only; `hiddenIframeTimeout` (default 10 seconds) bounds the wait.
        - `String broadcastChannel`: the channel the app listens on for the redirect page's message; defaults to `oidc_flutter_web/redirect`. It must match the channel in your [redirect.html](oidc-getting-started.md#web).
        - `int? flowTimeoutSeconds`: for `popup` and `newPage`, fail with an `OidcException` after this many seconds if no redirect comes back.

##### Hooks

`OidcUserManagerHooks? hooks`: a set of hooks that allow you to customize the behavior of the user manager.

- All hooks inherit `OidcHookMixin<TRequest, TResponse>`, which is just a marker mixin.
- By default, we support the following hooks:
    - `token`: to hook into the token request and response.
    - `authorization`: to hook into the authorization request and response.

To define a hook you can either extend `OidcHookBase`, or use the `OidcHook` class directly.

###### Example: 

To remove the scope from the `refresh_token` request, you can define a hook like this:

```dart
OidcUserManagerSettings(
  hooks: OidcUserManagerHooks(
    token:  OidcHook(
      modifyRequest: (request) {
        if (request.request.grantType == 'refresh_token') {
          // Remove the scope from refresh_token requests
          request.request.scope = null;
        }
        return Future.value(request);
      },
    ),
  ),
),
```

You can also group multiple hooks together, for example:

```dart
hooks: OidcUserManagerHooks(
  token: OidcHookGroup(
    // Only modifyRequest, modifyResponse hooks can be chained.
    hooks: [
      OidcHook(
        modifyResponse: (response) {
          logger.info(
            'Modifying token response: ${response.src}',
          );
          return Future.value(response);
        },
      ),
    ],
    // Only a single executionHook can be defined for the group.
    executionHook: OidcHook(
      modifyExecution: (request, defaultExecution) async {
        logger.info(
          'Executing token request: ${request.request.toMap()}',
        );
        final response = await defaultExecution(request);
        logger.info(
          'Executed token request: ${response.src}',
        );
        return response;
      },
    ),
  ),
),
```

##### Default Auth request parameters

These are [parameters that you send with the auth request](https://openid.net/specs/openid-connect-core-1_0.html#AuthRequest), and you can either define them in the `login*` functions, or define the default values here.

- `List<String> scope`: possible values are in `OidcConstants_Scopes`
    - openid
    - profile
    - email
    - address
    - phone
- `List<String> prompt`: possible values are in `OidcConstants_AuthorizeRequest_Prompt`
    - none
    - login
    - consent
    - selectAccount
- `String? display`: possible values are in `OidcConstants_AuthorizeRequest_Display`
    - page
    - popup
    - touch
    - wap
- `List<String>? uiLocales`
- `List<String>? acrValues`
- `Duration? maxAge`
- `Map<String, dynamic>? extraAuthenticationParameters`: these are extra parameters that you can send with every authentication request.
- `Map<String, String>? extraTokenHeaders`: these are extra headers that you can send with every token request.
- `Map<String, dynamic>? extraTokenParameters`: these are extra parameters that you can send with every token request.


#### httpClient

We depend on [![package:http][http_image]][http_link], and you can provide your own http client which will let you intercept and modify request/response behavior.

This is also where mutual-TLS gets its client certificate: pass the client from `OidcMtls.createHttpClient` (see [clientCredentials](#clientcredentials), item 6).

#### keyStore

A custom keystore from [![package:jose_plus][jose_plus_image]][jose_plus_link], if you want to maintain your own store.
this is used for validating the JWT signature.

### Initialization

After constructing the manager with the proper settings, you MUST call the `manager.init()` function, which will do the following:

1. If the function has already been initialized (checked via the hasInit variable), it simply returns. This is because certain configurations and setups do not need to be repeated.
2. initialize the passed store (calls `OidcStore.init()`)
3. ensure that the discovery document has been retrieved (if the lazy constructor was used).
4. if the discovery document contains a `jwks_uri` adds it the to the keystore.
5. handle various state management tasks. It loads logout requests and state results (from samePage redirects), also attempts to load cached tokens if there are no state results or logout requests.
6. If the loaded token has expired and a refresh token exists, it attempts to refresh it, otherwise the token will be removed form the store.
7. Starts Listening to incoming Front Channel Logout requests.
8. Starts listening to token expiry events for automatic `refresh_token` circulation.

### Login

#### loginAuthorizationCodeFlow

If you provided the [settings](#settings) earlier, there are no required parameters here, so you can just call `manager.loginAuthorizationCodeFlow()`.
however there are some new parameters:

- `originalUri`: mainly used for `samePage` navigation on web; this is the Uri the user will navigate to after they are redirected to the `redirect.html` page
- `extraStateData`: arbitrary data that you want to persist in the state parameter, note that this MUST be json serializable.
- `idTokenHintOverride`: pass an `id_token_hint`.
- `includeIdTokenHintFromCurrentUser`: if true, will include the current `id_token` as the `idTokenHint` parameter.
> Note that this is ignored if `idTokenHintOverride` is assigned.
- if you pass `options` here and at the [settings](#settings), they WILL NOT get merged, and the options from the login request takes precedence. 
- `extraParameters`: extra parameters that will get passed to the auth server as part of the request.
    These ARE merged with `settings.extraAuthenticationParameters`.

- `extraTokenParameters`: extra parameters that will get passed to the auth server when making the token request. These ARE merged with `settings.extraTokenParameters`.
- `extraTokenHeaders`: extra parameters that will get passed to the auth server when making the token request. These ARE merged with `settings.extraTokenHeaders`.

#### loginImplicitFlow

Same parameters as `loginAuthorizationCodeFlow`, but you MUST specify the `responseType`.

possible values are in `OidcConstants_AuthorizationEndpoint_ResponseType`:

- `idToken`
- `token`
- `code`

and any combination of them.

!!! Warning
    This flow is [deprecated](https://datatracker.ietf.org/doc/html/draft-ietf-oauth-security-topics-23#name-implicit-grant) due to security concerns, and is only available for backward-compatibility with providers that don't support invoking the token endpoint without a client_secret (like [google](https://developers.google.com/identity/protocols/oauth2/javascript-implicit-flow)).

#### loginPassword

you only need to provide the `username` and the `password`.
you can also pass `scopeOverride` to override the scopes from `settings.scope`.

### Logout

The word "Logout" can have different behaviors depending on the context:

#### Forgetting the user

- this is as simple as calling `forgetUser()` which will clear the cache, and unassign the `currentUser`.
- this DOES NOT inform the identity provider that the user has logged out, nor revoke the token.

!!! Note
    A user that logs in after being forgotten, might not get prompted to enter their username/password again, keeping them in an infinite loop unable to change their credentials.

    To counter this, you need to specify the `prompt` parameter when logging in (e.g. `prompt: ["login"]`), or logout from the Identity provider.

#### Logging out from the identity provider.

This can be done by calling `logout` with the following optional parameters:

- `logoutHint`: can be the email/username or any documented value.
- `postLogoutRedirectUriOverride`: if assigned, overrides the value passed in `settings.postLogoutRedirectUri`.
- `originalUri`: mainly used for `samePage` navigation on web; this is the Uri the user will navigate to after they are redirected to the `redirect.html` page.
- `extraStateData`: arbitrary data that you want to persist in the state parameter, note that this MUST be json serializable.
- `uiLocalesOverride`: overrides the value passed in `settings.uiLocales`.
- `options`: platform-specific navigation options, which are the same as `settings.options`.
- `extraParameters`: extra parameters to pass to the logout request.

### Session management

On web, the manager can poll the provider's `check_session_iframe` ([OpenID Connect Session Management 1.0](https://openid.net/specs/openid-connect-session-1_0.html)) and react when the user's session at the provider ends. Turn it on with `sessionManagementSettings.enabled`. It's web-only by design; on Android, iOS, macOS, Windows and Linux you detect an ended session through other signals. [Session management](oidc-session-management.md) covers how it works, why it's web-only, and what to use on native.

### Listening to currentUser changes

Whenever a user logs in, logs out, or a token gets refreshed automatically, an event is added to the `userChanges()` stream.

This is similar to firebase auth, and can be used to track the current session.

You can also get access to the current authenticated user via `currentUser` property.

`userChanges()` replays the current user to every new listener, even before `init()` has completed. At that point the current user is still the initial `null`, so a listener attached before `init()` can't tell "not initialized yet" apart from "signed out".

If you need that distinction, for example because you subscribe before `init()` alongside `events()` (which has to happen before `init()` to observe an `invalid_grant` while the cached session is restored), use `userChangesAfterInit()` instead. It emits nothing until `init()` completes, then emits the settled user, then every later change. Any `null` it emits means signed out:

```dart
manager.events().listen(handleEvent);
manager.userChangesAfterInit().listen((user) {
  // Only runs once init() has completed; null here really means signed out.
});
await manager.init();
```

If `init()` fails, `userChangesAfterInit()` emits the error and closes. If the manager is disposed before `init()` completes, it closes without emitting.

### Listening to events

Events are an advanced form of user changes, since they occur in more places than the `currentUser` stream, and help the developer hook into every flow.

for example you might want to make an API call before logging out the user, then you would do:

```dart
manager.events().listen((event) {
  switch (event) {
    case OidcPreLogoutEvent(:final currentUser):
      // make an api call with the currentUser.
      break;
    default:
  }
});
```

#### Confirming logout at the OP (session management)

On web, with session management enabled, `logout()` asks the provider's `check_session_iframe` once whether the session it just ended is really gone, and reports the answer as an `OidcEndSessionConfirmationEvent`. Only an `unchanged` outcome is reliable. See [Confirming logout](oidc-session-management.md#confirming-logout-at-the-provider) for the outcomes and an example.

### Revoking tokens

The `OidcUserManager` provides methods to revoke tokens at the authorization server, making them invalid for future use.

#### revokeAccessToken

Revokes the current user's access token, making it invalid for accessing protected resources.

```dart
// Revoke current user's access token and forget user
await manager.revokeAccessToken();

// Revoke specific token without forgetting user
await manager.revokeAccessToken(
  overrideAccessToken: 'specific_token',
  forgetUser: false,
);

// Revoke with custom headers
await manager.revokeAccessToken(
  headers: {'Custom-Header': 'value'},
  extraBodyFields: {'custom_param': 'value'},
);
```

**Parameters:**
- `discoveryDocumentOverride`: Optional discovery document to use instead of the default
- `options`: Platform-specific options for the revocation request
- `forgetUser`: Whether to forget the current user after successful revocation (defaults to `true`)
- `overrideAccessToken`: Specific access token to revoke instead of the current user's token
- `revocationEndpointOverride`: Custom revocation endpoint URL to use
- `extraBodyFields`: Additional fields to include in the revocation request body
- `headers`: Additional HTTP headers to include in the request

#### revokeRefreshToken

Revokes the current user's refresh token, making it invalid for obtaining new access tokens.

```dart
// Revoke current user's refresh token
await manager.revokeRefreshToken();

// Revoke specific refresh token with custom endpoint
await manager.revokeRefreshToken(
  overrideRefreshToken: 'specific_refresh_token',
  revocationEndpointOverride: Uri.parse('https://custom.revoke.endpoint'),
);
```

**Parameters:**
- `discoveryDocumentOverride`: Optional discovery document to use instead of the default
- `options`: Platform-specific options for the revocation request
- `forgetUser`: Whether to forget the current user after successful revocation (defaults to `true`)
- `overrideRefreshToken`: Specific refresh token to revoke instead of the current user's token
- `revocationEndpointOverride`: Custom revocation endpoint URL to use
- `extraBodyFields`: Additional fields to include in the revocation request body
- `headers`: Additional HTTP headers to include in the request

**Behavior:**
- Both methods return early if no current user exists
- Both methods return early if the respective token is not available to revoke
- Both methods return early if the authorization server doesn't provide a revocation endpoint
- Both methods call `forgetUser()` automatically after successful revocation when `forgetUser` is `true`
- Both methods use the hooks system to allow customization of the revocation process

!!! Note
    Token revocation is a best-effort operation. Some authorization servers may not support token revocation, in which case these methods will return without error. Always check your authorization server's capabilities before relying on token revocation.

### Refreshing the token manually

You can refresh the token manually by calling `manager.refreshToken()`.

You can also override the refresh token `manager.refreshToken(overrideRefreshToken: 'my_refresh_token')`.

It will either return `OidcUser` with the new token, `null` or throw an [OidcException].

`null` is returned in the following cases:

- The discovery document doesn't have `grant_types_supported` include `refresh_token` 
- The current user is null.
- The current user's refresh token is null.

### Overriding the discovery document

There are cases where you want to change some properties in the retrieved discovery document, either permanently, or for a specific method.

e.g., you might want to have a register and a login button where the register button overrides the discovery document's `authorizationEndpoint` parameter, but the login button uses the idp provided value.

We use [package:copy_with_extension_gen](https://pub.dev/packages/copy_with_extension_gen) to generate `copyWith` extension methods to help consumers override specific parts of the `OidcProviderMetadata` discovery document.

#### Permanent override

You can do that via the `discoveryDocument` setter in `OidcUserManager`, e.g.

```dart
final userManager = OidcUserManager.lazy(/*...*/);
await userManager.init();
userManager.discoveryDocument = userManager.discoveryDocument.copyWith(/*...*/);
```

#### Per-method override

You can pass the `OidcProviderMetadata? discoveryDocumentOverride` parameter in some methods.

Example:

```dart
final userManager = OidcUserManager.lazy(/*...*/);
await userManager.init();
await userManager.loginAuthorizationCodeFlow(
    discoveryDocumentOverride: userManager.discoveryDocument.copyWith(
        authorizationEndpoint: Uri.parse('https://idp.com/register'), // the register page instead of login
    )
);
```

### Dispose

If you aren't maintaining a single instance of the `OidcUserManager` class, you might want to `dispose()` it when you are done with the instance.

This will stop refreshing the tokens, and stop listening to logout requests.

It will also raise a `done` event in the `userChanges()` stream.

## OidcFlutter

The class `OidcFlutter` exposes static methods for the underlying platform implementations, if you don't want to use the `OidcUserManager` class.

They are defined as such:

```dart
/// starts the authorization flow, and returns the response.
///
/// on android/ios/macos, if the `request.responseType` is set to anything other than `code`, it returns null.
///
/// NOTE: this DOES NOT do token exchange.
///
/// consider using [OidcEndpoints.getProviderMetadata] to get the [metadata] parameter if you don't have it.
static Future<OidcAuthorizeResponse?> getPlatformAuthorizationResponse({
    required OidcProviderMetadata metadata,
    required OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
    Map<String, dynamic> preparationResult = const {},
});

/// starts the end session flow, and returns the response.
///
/// consider using [OidcEndpoints.getProviderMetadata] to get the [metadata] parameter if you don't have it.
static Future<OidcEndSessionResponse?> getPlatformEndSessionResponse({
    required OidcProviderMetadata metadata,
    required OidcEndSessionRequest request,
    required Map<String, dynamic> preparationResult,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
});

/// Listens to incoming front channel logout requests.
///
/// [listenTo] parameter determines which path should be listened for to receive
/// the request.
///
/// on Windows, Linux and macOS this starts a server on the same port.
static Stream<OidcFrontChannelLogoutIncomingRequest> listenToFrontChannelLogoutRequests({
    required Uri listenTo,
    OidcFrontChannelRequestListeningOptions options = const OidcFrontChannelRequestListeningOptions(),
});
```



[http_link]: https://pub.dev/packages/http
[http_image]: https://img.shields.io/badge/package-http-0175C2?logo=dart&logoColor=white

[jose_plus_link]: https://pub.dev/packages/jose_plus#create-a-jwt
[jose_plus_image]: https://img.shields.io/badge/package-jose__plus-0175C2?logo=dart&logoColor=white
