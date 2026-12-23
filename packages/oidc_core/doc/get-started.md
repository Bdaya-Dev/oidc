# Get started

`oidc_core` holds the protocol logic of the oidc packages in pure Dart. Most apps don't use it directly:

- Flutter apps depend on [`oidc`](https://pub.dev/packages/oidc) and create an `OidcUserManager`.
- Dart web apps without Flutter depend on [`oidc_web_core`](https://pub.dev/packages/oidc_web_core) and create an `OidcUserManagerWeb`.

Use `oidc_core` directly to write a CLI, a server or your own platform layer. Subclass `OidcUserManagerBase` and implement the platform steps it can't do itself: opening the authorization URL in a browser and receiving the redirect. The [CLI example](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_core/example/main.dart) does this with a loopback listener.

Every manager has the same life cycle: create it with an `OidcStore` and `OidcUserManagerSettings`, call `init()`, sign in with one of the login methods, read the user from `currentUser` or `userChanges()`, and call `dispose()` when you are done.

More: the [oidc_core guide](https://bdaya-dev.github.io/oidc/oidc_core/).
