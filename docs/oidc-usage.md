---
description: "Reference for package:oidc: construct OidcUserManager, log in, log out, listen to user changes, and configure OidcUserManagerSettings per platform."
---

# Using the plugin 

Every class this plugin exposes starts with `Oidc`.

## OidcUserManager

### Construction

`OidcUserManager` is the main class in this plugin. It manages the current user session.

You can construct it two ways, depending on the availability of the [Discovery Document](https://openid.net/specs/openid-connect-discovery-1_0.html#ProviderConfig).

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

##### Constructing multiple user managers

This section moved to [Multiple managers](oidc-multiple-managers.md).

#### clientCredentials

An `OidcClientAuthentication` describes [how the client authenticates with the identity provider](https://openid.net/specs/openid-connect-core-1_0.html#ClientAuthentication), which has the following constructors:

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
5. `.privateKeyJwt`: similar to `clientSecretJwt`, but you first have to create an Asymmetric key pair, and sign the JWT using the private key.
    ```dart
    OidcClientAuthentication.privateKeyJwt(
        clientId: 'my_client_id',
        clientAssertion: 'PHNhbWxwOl ... ZT',
    )
    ```

How you create the JWT is up to you; [![package:jose_plus][jose_plus_image]][jose_plus_link] can help.

6. `.tlsClientAuth` / `.selfSignedTlsClientAuth`: mutual-TLS client authentication ([RFC 8705](https://www.rfc-editor.org/rfc/rfc8705)), using a CA-issued (§2.1) or a self-signed (§2.2) client certificate. Only `client_id` goes into the request; the proof is the certificate on the TLS connection.

    The certificate lives in the transport, never in `OidcClientAuthentication`. Build a cert-bearing client with `OidcMtls.createHttpClient` and pass it as the manager's [`httpClient`](#httpclient):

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

    - Endpoint aliases (RFC 8705 §5). With `useMtlsEndpointAliases: true`, every request the client makes directly to the provider (token for all grants, UserInfo, revocation, introspection, PAR, device authorization and dynamic client registration) goes to the alias in `mtls_endpoint_aliases` when the provider publishes one, and to the normal endpoint otherwise. The setting is opt-in and never inferred from the auth method. The authorization, end-session and check-session endpoints are visited by the browser, not called by the client, so their aliases are ignored as §5 requires. `jwks_uri` always uses the top-level value: it is a public read that needs no client certificate.
    - Certificate-bound access tokens (RFC 8705 §3). The RP has two jobs here: present the certificate at the token endpoint, and present the same certificate when it uses the token. Because the manager sends UserInfo through the same `httpClient`, that is already covered. Call your resource servers with the same `mtlsClient` as well. Checking the token's `cnf` / `x5t#S256` is the resource server's job, not this library's.
    - Dynamic client registration. A registration response with `token_endpoint_auth_method` set to `tls_client_auth` or `self_signed_tls_client_auth` becomes the matching mTLS credentials. The certificate still comes from `httpClient`.
    - Platforms. VM, Android, iOS, macOS, Windows and Linux are supported through `dart:io`'s `SecurityContext`. If you already have a `SecurityContext`, you can pass `IOClient(HttpClient(context: context))` directly. Web is not supported: browsers give `fetch`/XHR no way to present a client certificate. On web, `OidcMtls.isSupported` is `false`, `OidcMtls.createHttpClient` throws an `UnsupportedError`, and `init()` throws an `UnsupportedError` before any network call when the manager is configured with an mTLS method (or a registration hands it one).


#### store

An instance of `OidcStore`. Three stores are available, depending on your use case:

1. `OidcMemoryStore` from [package:oidc_core](oidc_core.md). It keeps the auth state in memory, which suits CLI apps and tests.
2. `OidcDefaultStore` from [package:oidc_default_store](oidc_default_store.md). It persists the auth state on disk, or in `localStorage` on web, and by default encrypts tokens (platform secure storage on native, AES-GCM on web). `OidcDefaultStore.insecure()` stores them unencrypted.
3. `OidcWebStore` from [package:oidc_web_core](oidc_web_core.md). It persists the auth state in `localStorage` or `sessionStorage` on web.

#### settings

Settings that control the behavior of the instance.

- `bool supportOfflineAuth = false`: whether the app should keep expired tokens if it's not able to contact the server.

    !!! Warning
        Enabling offline auth can be a security risk, as it allows the app to keep tokens that are no longer valid.
        And it may open up unexpected attack vectors.

    !!! Tip
        For detailed information about offline authentication, including security best practices, error handling, and implementation examples, see the [Offline Authentication Guide](oidc-offline-auth.md).

- ID-token (and signed UserInfo / signed discovery `signed_metadata`) signature
  verification is always strict (fail-closed): a token/response whose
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
        `OidcClientAuthentication`. The manager registers it as the HS256
        verification key during `init()`. Without a `clientSecret`, an
        HS256-signed id_token cannot be verified and login will fail-closed.
- `Uri redirectUri`: the redirect URI you registered with the provider.
- `Uri? postLogoutRedirectUri`: the post-logout redirect URI you registered with the provider.
- `Uri? frontChannelLogoutUri`: the URI the provider calls to sign the user out (front-channel logout). Register it with the provider first. It works on web only, see [Logout by the provider](#logout-by-the-provider).
- `Future<String?> Function(OidcToken token) getIdToken`: pass this function to control how the ID token is read from a token response. For example, you can make the manager treat a JWT `access_token` as the `id_token`.
- `frontChannelRequestListeningOptions`: the options for listening to front-channel logout requests.
    ```dart
    frontChannelRequestListeningOptions: OidcFrontChannelRequestListeningOptions(
        // Only web is supported.
        web: OidcFrontChannelRequestListeningOptions_Web(
            broadcastChannel: 'oidc_flutter_web/request'
        )
    )
    ```
> The channel name must match the one your [redirect.html](oidc-getting-started.md#web) page uses. If you change it, set `data-request-channel` on the page's `oidc-card` element.


- `Duration expiryTolerance`: also known as clock skew. It lengthens the token expiry time slightly to account for communication delays. The default is 1 minute.

- `Duration? Function(OidcToken token)? refreshBefore`: a function that controls how you want the automatic refresh_token handling to work.
    It receives a token and returns how early to refresh it. For example:
    - if `Duration.zero` is returned, the token gets refreshed once it's expired.
    - if `null` is returned, automatic refresh is disabled.

    By default it returns `Duration(minutes: 1)` for every token, so tokens are refreshed 1 minute before they expire.

- `Duration? Function(OidcTokenResponse tokenResponse)? getExpiresIn`: a function that overrides a token's `expires_in` value. Use it when your provider doesn't send one but you know how long its access tokens live, or in tests.

- `Duration? httpTimeout`: the longest the manager waits for one HTTP request, from sending it to the end of the response body. It covers every request the manager makes: discovery, JWKS, token, UserInfo, revocation, pushed authorization requests, dynamic client registration and the other back-channel calls. A request that takes longer is cancelled and fails with `OidcHttpTimeoutException`, which names the method and the URL. When a wrapping call fails because of it (for example `init()` failing to fetch the discovery document), that exception is the cause. The default is `null`, which means no timeout, except for JWKS requests, which are given 10 seconds. See [httpClient](#httpclient) for how it works with your own client.

    !!! Warning "Keep it generous"
        A timeout only stops the manager waiting; the server may still have processed the request. If a refresh-token request times out after the server already rotated the refresh token, the manager keeps the old one, the next refresh fails with `invalid_grant`, and the user has to sign in again. Use tens of seconds, not a few.

- `OidcHttpRetrySettings? httpRetry`: sends the discovery and JWKS fetches again when they fail before the whole response has arrived. The default is `null`, which sends every request once.

    Only those two requests are retried. Both are `GET`s, which are safe to repeat (RFC 9110, section 9.2.2). The token request, revocation and every other `POST` are sent once. So is every other `GET`, UserInfo included.

    A request is retried after a timeout from `httpTimeout`, a `TimeoutException`, a `SocketException`, or a package:http `ClientException` (how the package:http clients report a failed connection). An aborted request (`RequestAbortedException`) is not retried. A complete HTTP response is never retried, whatever its status, 5xx included, because the provider was reached and answered. A response that breaks off partway, or that a timeout cuts off, counts as a failed request and is retried. The one exception is a discovery fetch through your own `httpClient` without `httpTimeout`: if its response breaks off, it fails at once.

    Whether a TLS failure, such as a rejected certificate, is retried depends on the client, because the retry only sees the error type:

    | Client | How a TLS failure arrives | Retried |
    | --- | --- | --- |
    | `IOClient` (the default on Android, iOS, macOS, Windows and Linux) | `HandshakeException` | No |
    | `BrowserClient` (the default on the web) | `ClientException`; the browser does not say why a request failed | Yes |
    | `CronetClient` (cronet_http) | `ClientException` (`CronetException`) | Yes |
    | `CupertinoClient` (cupertino_http) | `ClientException` (`NSErrorClientException`) | Yes |

    A `ClientException` can also mean a failure that a retry can't fix, such as `IOClient`'s "client is already closed" or "redirect limit exceeded". Those are retried too, so they cost at most `maxAttempts - 1` extra attempts and the waits in between before the same error is thrown.

    ```dart
    OidcUserManagerSettings(
      redirectUri: redirectUri,
      httpTimeout: const Duration(seconds: 20),
      httpRetry: OidcHttpRetrySettings(),
    )
    ```

    `OidcHttpRetrySettings` has four fields:

    - `maxAttempts`: how many times one request is sent, the first time included. The default is 2, a single retry.
    - `initialDelay`: the wait before the second attempt. Each later wait doubles. The default is 500 ms.
    - `maxDelay`: the longest wait between two attempts. The default is 5 s.
    - `jitter`: when `true` (the default), each wait is a random length between half of the computed delay and all of it, so many installs that lost the provider at the same moment don't all come back at once.

    When the last attempt fails, its error is thrown unchanged, so `init()` fails with the same cause it would have without a retry. Disposing the manager ends a wait between attempts at once: no further attempt is sent, and the request fails with the error of the attempt before the wait.

    The constructor throws an `ArgumentError` if `maxAttempts` is below 1, `initialDelay` is negative or `maxDelay` is not positive.

    !!! Note "Set httpTimeout too"
        Each attempt gets its own `httpTimeout`. Without one, a JWKS request is still cut off after 10 seconds and retried, but a discovery request that stalls never ends, so it is never retried; only failed connections are. The longest one fetch can take is `maxAttempts` times `httpTimeout`, plus the waits in between. Outside a browser, each redirect of a JWKS fetch (up to 5) is a request of its own with the same limit, so the whole fetch can take six times as long. In a browser, a request and its redirects share one `httpTimeout`. Retries also delay the fallbacks that run after a failed fetch: a cached discovery document, and a stored JWKS within `jwksCacheMaxAge`.

    With your own [httpClient](#httpclient), every attempt goes through it. Without one, each attempt uses a new client and so a new connection, which is what gets past a connection that stalled.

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

    - Android, `OidcNativeOptionsAndroid`:
        - `useAuthTab`: `OidcAuthTabMode.auto` (default) uses the Auth Tab API when the browser supports it (Chrome 137 or newer) and a Custom Tab otherwise. `force` always uses Auth Tab and fails when it's unavailable. `never` always uses a Custom Tab.
        - `ephemeralBrowsing` (default `false`): ask for a private session that doesn't share cookies. Ignored when the browser doesn't support it.
        - `flowTimeoutSeconds` (default `null`, no timeout): if no redirect arrives in time, the call throws an `OidcFlowTimeoutException` (an `OidcException`, not `null`, which means the user cancelled). Mainly useful for CI and unattended runs. It also bounds the wait for a Custom Tab the user minimized into Chrome's floating window and closed from there, which Chrome reports only to users who allow usage reporting.
        - Appearance of the Custom Tab: `colorSchemes`, `shareState`, `showTitle`, `urlBarHidingEnabled`, `closeButtonPosition`, `partialCustomTabs` (a bottom-sheet tab), and `rawIntentExtras` for serializable extras the plugin forwards to the intent. An Auth Tab ignores these settings.
        - `allowInsecureConnections` has no effect on the default Custom Tabs transport, because the browser decides what TLS to accept.
        - `preferredBrowserPackages` and `warmup` are declared but not wired up yet; setting them does nothing today.
    - iOS and macOS, `OidcNativeOptionsApple` (set on `ios` and `macos` separately):
        - `prefersEphemeralWebBrowserSession` (default `false`): use a private `ASWebAuthenticationSession` that doesn't share cookies with Safari.
        - `callbackMode`: `OidcAppleCallbackMode.auto` (default) picks a custom-scheme or HTTPS callback from your `redirect_uri`. `customScheme` and `https` force one; `https` needs an Associated Domains entitlement and iOS 17.4 or macOS 14.4.
        - `additionalHeaderFields`: extra headers for the first authorization request (iOS 17.4 and macOS 14.4 or newer; ignored before that).
        - `flowTimeoutSeconds`: same as on Android, including the `OidcFlowTimeoutException`. Useful on simulators, where the redirect may never arrive.
        - `navigationMode` (macOS only; iOS ignores it): `OidcAppleNavigationMode.asWebAuthenticationSession` (default) or `loopbackSystemBrowser`, which opens the default browser and catches a `http://127.0.0.1:{port}` redirect the way Windows and Linux do. With `loopbackSystemBrowser`, `successfulPageResponse`, `methodMismatchResponse` and `notFoundResponse` work as described below, and a browser that can't be opened fails the sign-in at once with an `OidcBrowserLaunchException` instead of waiting for `flowTimeoutSeconds`.
        - `rawSessionOptions` is declared but not read yet.
    - Windows and Linux, `OidcPlatformSpecificOptions_Native` (these platforms use a [loopback redirect](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3); see [Getting started](oidc-getting-started.md#windows-and-linux)):
        - `String? successfulPageResponse`: the HTML the browser shows once the redirect is received.
        - `String? methodMismatchResponse`: what to return for a request that isn't `GET` or `POST`.
        - `String? notFoundResponse`: what to return for a request to a different path.
        - `int? flowTimeoutSeconds`: stop waiting for the redirect after this many seconds and throw an `OidcFlowTimeoutException`. Without it, the flow waits until the redirect arrives, a new login from the same manager replaces it, or `cancelInteraction()` or `dispose()` ends it. If the browser can't be opened (the launcher throws or reports `false`), the flow doesn't wait for either: it frees the redirect port and fails at once, with an `OidcBrowserLaunchException` (code `browser_launch_failed`). When the launcher threw, its error is in `internalException`.
    - Web, `OidcPlatformSpecificOptions_Web`:
        - `navigationMode`:
            - `newPage` (default, recommended): opens a new tab.
            - `popup`: opens a popup window. Not recommended, because some browsers block popups. `popupWidth` and `popupHeight` set its size.
            - `samePage`: navigates the current tab. Not recommended: your app reloads and loses its UI state.
            - `hiddenIFrame`: loads the request in a hidden iframe. For silent `prompt=none` renewal only; `hiddenIframeTimeout` (default 10 seconds) bounds the wait.
        - `String broadcastChannel`: the channel the app listens on for the redirect page's message; defaults to `oidc_flutter_web/redirect`. It must match the channel your [redirect.html](oidc-getting-started.md#web) uses; if you change it, set `data-redirect-channel` on the page's `oidc-card` element.
        - `int? flowTimeoutSeconds`: for `popup` and `newPage`, fail with an `OidcFlowTimeoutException` (an `OidcException`) after this many seconds if no redirect comes back. Without it, the call waits until the user finishes or cancels at the provider, or `cancelInteraction()` or `dispose()` ends it. After the tab or popup was closed, it also ends once the user has been back in your app for 60 seconds.
        - `bool closedWindowEndsFlow` (default `false`): for `popup` and `newPage`, don't wait for those 60 seconds. The call fails with an `OidcException` whose `extra['reason']` is `window_closed` as soon as the browser reports the tab or popup as closed. Set it only if neither your app nor any sign-in page sends a `Cross-Origin-Opener-Policy` header. See [when the user cancels, goes back or closes the tab](oidc-getting-started.md#when-the-user-cancels-goes-back-or-closes-the-tab).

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

We depend on [![package:http][http_image]][http_link], and you can provide your own http client which will let you intercept and modify request/response behavior. The manager sends all of its requests through it, including the JWKS fetches it makes to verify id_tokens, JARM responses and signed UserInfo responses.

This is also where mutual-TLS gets its client certificate: pass the client from `OidcMtls.createHttpClient` (see [clientCredentials](#clientcredentials), item 6).

If you set `settings.httpTimeout`, it applies to your client too. The manager sends each request as an abortable request and aborts it when the timeout hits. package:http's `IOClient` and `BrowserClient` support aborting and cancel the request. A client that doesn't support it may keep the request running after the manager has stopped waiting and thrown `OidcHttpTimeoutException`. The manager never closes your client.

#### keyStore

A custom keystore from [![package:jose_plus][jose_plus_image]][jose_plus_link], if you want to maintain your own store.
this is used for validating the JWT signature.
The provider's keys are used as well, but the manager doesn't add them to your store. Use `manager.keyStore` to look up both.

### Initialization

After constructing the manager with the proper settings, you need to call `manager.init()`. It does the following:

1. If `init()` has already run (the `hasInit` flag), it returns immediately.
2. It initializes the store you passed (`OidcStore.init()`).
3. It starts listening for front-channel logout requests, and carries out one that arrived while the app was closed.
4. It retrieves the discovery document, if you used the lazy constructor.
5. It takes the `jwks_uri` from the discovery document, if there is one. The keys are loaded from there when a signature has to be checked.
6. It loads state results (from `samePage` redirects, or from a sign-in during which Android closed the app). If there are none, or [the sign-in failed](#sign-ins-that-failed-after-a-redirect), it tries to load cached tokens.
7. If the loaded ID token or access token has expired, it refreshes them when a refresh token exists. Without one, it removes the session from the store when the ID token has expired. With `supportOfflineAuth` on, it keeps the session.
8. It starts listening for token expiry events, to refresh the token automatically.

### Login

#### loginAuthorizationCodeFlow

If you provided the [settings](#settings) earlier, there are no required parameters here, so you can just call `manager.loginAuthorizationCodeFlow()`.
These parameters are also available:

- `originalUri`: mainly used for `samePage` navigation on web; this is the Uri the user will navigate to after they are redirected to the `redirect.html` page. It must be an [address of your app's own site](oidc-getting-started.md#where-a-samepage-redirect-returns-to).
- `extraStateData`: arbitrary data that you want to persist in the state parameter, it must be JSON serializable.
- `idTokenHintOverride`: pass an `id_token_hint`.
- `includeIdTokenHintFromCurrentUser`: if true, will include the current `id_token` as the `idTokenHint` parameter.
> Note that this is ignored if `idTokenHintOverride` is assigned.
- if you pass `options` here and at the [settings](#settings), they aren't merged, and the options from the login request take precedence. 
- `extraParameters`: extra parameters that will get passed to the auth server as part of the request.
    These are merged with `settings.extraAuthenticationParameters`.

- `extraTokenParameters`: extra parameters that will get passed to the auth server when making the token request. These are merged with `settings.extraTokenParameters`.
- `extraTokenHeaders`: extra parameters that will get passed to the auth server when making the token request. These are merged with `settings.extraTokenHeaders`.

#### loginImplicitFlow

Takes the same parameters as `loginAuthorizationCodeFlow`, except `extraTokenParameters` and `extraTokenHeaders` (there is no token request), and you must specify the `responseType`.

Possible values are in `OidcConstants_AuthorizationEndpoint_ResponseType`:

- `idToken`
- `token`
- `code`

and any combination of them.

!!! Warning
    A `responseType` of just `idToken` is valid OpenID Connect ([Core §3.2](https://openid.net/specs/openid-connect-core-1_0.html#ImplicitFlowAuth)) and nothing discourages it. Response types that put an access token in the front channel (`token`, or `idToken` with `token`) are a different matter. [RFC 9700 §2.1.2](https://datatracker.ietf.org/doc/html/rfc9700#section-2.1.2) says clients SHOULD NOT use them unless access token injection is prevented and the token leakage vectors are mitigated, and OAuth 2.1 drops `response_type=token`. The manager logs a warning when you request `token`. Where your provider supports it, prefer `loginAuthorizationCodeFlow`, which uses PKCE and doesn't need a `client_secret`.

#### loginPassword

Pass the `username` and `password`. You can also pass `scopeOverride` to override `settings.scope`.

#### Switching to another account

A user doesn't have to sign out before signing in to another account. Pass `promptOverride: ['select_account']` if your provider supports it, so that it asks which account to use:

```dart
await manager.loginAuthorizationCodeFlow(promptOverride: ['select_account']);
```

If somebody else signs in, they replace the current user. Your app gets an [OidcPreLogoutEvent](#listening-to-events) for the earlier user, and then `userChanges()` reports the new one. Nothing of the earlier user is carried over. Their tokens are revoked if both users come from the same issuer, unless `revokeTokensOnLogout` is off. If the sign-in fails, or the user picks the same account, the current user stays signed in.

### Logout

The word "Logout" can have different behaviors depending on the context:

#### Forgetting the user

- Call `forgetUser()`. It clears the cache and unsets `currentUser`.
- It doesn't tell the identity provider that the user logged out, and it doesn't revoke the token.

!!! Note
    A user who signs in again after being forgotten might not be asked for their username and password, so they can't switch accounts.

    To avoid that, pass `prompt` when logging in (for example `prompt: ['login']`), or log out at the identity provider.

#### Logging out from the identity provider.

This can be done by calling `logout` with the following optional parameters:

- `logoutHint`: can be the email/username or any documented value.
- `postLogoutRedirectUriOverride`: if assigned, overrides the value passed in `settings.postLogoutRedirectUri`.
- `originalUri`: mainly used for `samePage` navigation on web; this is the Uri the user will navigate to after they are redirected to the `redirect.html` page. It must be an [address of your app's own site](oidc-getting-started.md#where-a-samepage-redirect-returns-to).
- `extraStateData`: arbitrary data to persist in the state parameter. It must be JSON serializable.
- `uiLocalesOverride`: overrides the value passed in `settings.uiLocales`.
- `options`: platform-specific navigation options, which are the same as `settings.options`.
- `extraParameters`: extra parameters to pass to the logout request.

#### Logout by the provider

On web, the provider can sign the user out by loading your `frontChannelLogoutUri`, for example when they sign out in another app. The manager then deletes the stored session, unless the request names another `iss` or `sid` than the session has. A request that names neither of them deletes it too.

A request that arrives while the app is closed waits for the next `init()`, or until somebody signs in. The tokens are deleted on the device without being revoked.

A sign-in that is still open in the browser goes on. One that has already come back but isn't finished yet is over, unless its ID token names another session. The user then has to sign in again. A `signInSilent()` under way is over as well, unless the request is about another session.

If your provider has the setting `frontchannel_logout_session_required`, turn it on. The provider then sends `iss` and `sid`, and a logout ends only the session it is meant for. That matters most when a user signs out at the provider and signs in with another account in one go.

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

For example, to make an API call before the user is logged out, or replaced by [another account](#switching-to-another-account):

```dart
manager.events().listen((event) {
  switch (event) {
    case OidcPreLogoutEvent(:final currentUser):
      // make an api call with the currentUser. It is null when the session
      // being deleted never signed anybody in.
      break;
    default:
  }
});
```

#### Sign-ins that Android interrupted

If Android closes the app while the user is in the browser, the manager finishes the sign-in when the app runs again: during `init()` if the redirect is already there, or later, when the user returns from the browser. In the second case `currentUser` is still `null` after `init()`, so listen to `userChanges()`.

#### Sign-ins that failed after a redirect

With `samePage` navigation on the web, or when Android closed the app meanwhile, the user comes back to an app that has just started. No login call is waiting there any more, so `init()` finishes the sign-in. When that fails, for example because the user cancelled or the authorization code expired, `init()` doesn't throw. It loads and checks the session from before as on any other start. Read the failure from `failedRedirectSignIn`:

```dart
await manager.init();
if (manager.failedRedirectSignIn case final failure?) {
  if (failure.isTemporary) {
    // The network or the provider had a problem. Offer "Try again", which
    // starts a new sign-in.
  } else {
    // `failure.error` says why. `failure.oauthErrorCode` is the error code of
    // the provider, if it sent one.
  }
}
```

If a user was signed in and tried to switch to another account, the earlier user is signed in again after such a failure. So check `failedRedirectSignIn` before you treat `currentUser` as the result of the new sign-in.

`access_denied` can mean that the user cancelled, or that the provider doesn't let them in.

You can log `failure.toString()`: it has no tokens, codes or complete redirect URLs. Other fields of `failure.error`, such as `rawRequest`, can have them.

`events()` emits the same object as an `OidcRedirectSignInFailedEvent`. Listen for it on Android, where the user can come back after `init()`. To get the one from `init()` too, subscribe before you call it.

`init()` still throws in these cases:

- The configuration is wrong.
- The discovery document can't be loaded and no copy of it is stored.
- You use dynamic client registration, no usable registration is stored, and the provider refuses a new one or can't be reached.
- The store can't be opened, or it can't read something other than the session or a sign-in, for example its list of the answers that came back.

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

Parameters:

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

Parameters:

- `discoveryDocumentOverride`: Optional discovery document to use instead of the default
- `options`: Platform-specific options for the revocation request
- `forgetUser`: Whether to forget the current user after successful revocation (defaults to `true`)
- `overrideRefreshToken`: Specific refresh token to revoke instead of the current user's token
- `revocationEndpointOverride`: Custom revocation endpoint URL to use
- `extraBodyFields`: Additional fields to include in the revocation request body
- `headers`: Additional HTTP headers to include in the request

Both methods return early if there's no current user, if the token isn't available to revoke, or if the authorization server doesn't provide a revocation endpoint. After a successful revocation they call `forgetUser()` when `forgetUser` is `true`. That also ends every sign-in that began before your call. One that began after it isn't affected. Both run through the hooks system, so you can customize the revocation.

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

If a refresh of the same token is already running, for example the automatic one, `refreshToken()` waits for it and returns its user or throws its error. The refresh token is sent once.

Calls with `overrideRefreshToken`, `extraBodyFields` or `discoveryDocumentOverride` send their own request:

- With `extraBodyFields`, or a `discoveryDocumentOverride` of the same provider, the request goes out when the running refresh has ended and has the refresh token the session has by then.
- An `overrideRefreshToken` is sent as you pass it, also right after the provider has refused it. It only waits when a refresh with the same token is running.

A call that waits returns `null` without a request if nobody or somebody else is signed in by the time it goes on. If the provider refuses the refresh token with `invalid_grant` in the meantime, the call throws the same error and doesn't send that token again.

Set `httpTimeout` in the settings to end requests without an answer. Without it, a call that has joined a refresh waits as long as the provider takes. A call that sends its own request goes ahead after 30 seconds. If that request is refused, it may wait for the earlier one for another 30 seconds.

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

### Customising the sign-in browser step

The manager runs the browser part of a sign-in through `getAuthorizationRedirect`. It returns the redirect the browser came back with, as an `OidcAuthorizeRedirect`, and the manager parses it. That lets the manager verify a JARM (`response_mode=jwt`) response with the provider's keys.

To customise that step, for example to show your own sign-in UI, subclass the manager (`OidcUserManager`, `CliUserManager` or `OidcUserManagerWeb`) or the platform class (`OidcAndroid`, `OidcDarwin`, `OidcWeb`, or a class using the `OidcDesktop` mixin) and override `getAuthorizationRedirect`. Return `OidcAuthorizeRedirect.uri(...)` with the raw redirect, or `null` when the user cancels.

#### Migrating from `getAuthorizationResponse`

Earlier versions called `getAuthorizationResponse` instead, and the built-in managers and platform classes no longer call it during sign-in. If your subclass overrides `getAuthorizationResponse` on one of the classes above, move that code to `getAuthorizationRedirect` and return the redirect `Uri` instead of a parsed response:

```dart
@override
Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
  OidcProviderMetadata metadata,
  OidcAuthorizeRequest request,
  OidcPlatformSpecificOptions options,
  Map<String, dynamic> preparationResult,
) async {
  final Uri? redirect = await myCustomBrowserFlow(request);
  return redirect == null ? null : OidcAuthorizeRedirect.uri(redirect);
}
```

A subclass of `OidcUserManagerBase` that implements only `getAuthorizationResponse`, and a platform that extends `OidcPlatform` directly and implements only `getAuthorizationResponse`, keep working: the default `getAuthorizationRedirect` calls it. They just can't support JARM.

### Dispose

If you aren't maintaining a single instance of the `OidcUserManager` class, you might want to `dispose()` it when you are done with the instance.

This will stop refreshing the tokens, and stop listening to logout requests. It doesn't sign the user out: the stored session stays for the next manager.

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
/// Web only. On other platforms this returns an empty stream.
static Stream<OidcFrontChannelLogoutIncomingRequest> listenToFrontChannelLogoutRequests({
    required Uri listenTo,
    OidcFrontChannelRequestListeningOptions options = const OidcFrontChannelRequestListeningOptions(),
});
```



[http_link]: https://pub.dev/packages/http
[http_image]: https://img.shields.io/badge/package-http-0175C2?logo=dart&logoColor=white

[jose_plus_link]: https://pub.dev/packages/jose_plus#create-a-jwt
[jose_plus_image]: https://img.shields.io/badge/package-jose__plus-0175C2?logo=dart&logoColor=white
