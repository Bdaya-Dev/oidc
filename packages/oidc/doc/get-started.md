# Get started

Add the package and a store:

```sh
flutter pub add oidc oidc_default_store
```

Create one `OidcUserManager` per identity provider, call `init()`, then `loginAuthorizationCodeFlow()`. Each platform needs a one-time setup for the redirect URI: see [Getting started](https://bdaya-dev.github.io/oidc/oidc-getting-started/).

`oidc` re-exports `oidc_core`, so the settings, events, store interface and exceptions documented there are available from `package:oidc/oidc.dart`.
