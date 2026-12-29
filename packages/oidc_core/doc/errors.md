# Errors

Failures are thrown as `OidcException`, with some exceptions: mutual TLS on the web, for example, throws an `UnsupportedError`. Its subclasses mark failures that need a specific reaction, for example `OidcInteractionRequiredException` when the session can't be renewed without the user, and `OidcFlowTimeoutException` when no redirect arrived in time. An error response from the provider is in `OidcException.errorResponse`.

More: [OidcException](https://bdaya-dev.github.io/oidc/oidc_core/#oidcexception).
