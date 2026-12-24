# Protocol endpoints

`OidcEndpoints` calls a provider's endpoints directly: discovery, authorization, token, UserInfo, revocation, introspection, pushed authorization requests, device authorization and dynamic client registration. `OidcEndSessionRequest.generateUri` builds the end-session URL. Each request and response is a Dart model, for example `OidcProviderMetadata` for the discovery document and `OidcTokenResponse` for the token endpoint. The manager uses these, and you can use them without a manager.

More: [OidcEndpoints](https://bdaya-dev.github.io/oidc/oidc_core/#oidcendpoints).
