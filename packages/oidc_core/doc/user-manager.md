# User manager

`OidcUserManagerBase` runs the flows and keeps the signed-in `OidcUser`. It loads the provider's discovery document, signs the user in (authorization code, implicit, hybrid, password or device flow), refreshes tokens before they expire, restores the session on the next start, and signs out.

`OidcUser` holds the tokens (`OidcToken`), the verified id_token claims and any UserInfo claims.

More: [Using the plugin](https://bdaya-dev.github.io/oidc/oidc-usage/) and [Access token usage](https://bdaya-dev.github.io/oidc/oidc-usage-accesstoken/).
