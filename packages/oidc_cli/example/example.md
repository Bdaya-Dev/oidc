# oidc_cli example

Install the `oidc` command:

```sh
dart pub global activate oidc_cli
```

Sign in to the public [Duende demo provider](https://demo.duendesoftware.com) with the authorization code flow. The CLI opens your browser and listens for the redirect on `http://localhost:3000`. Log in as `bob` / `bob`:

```sh
oidc login interactive --issuer https://demo.duendesoftware.com --client-id interactive.public \
  --scopes "openid profile email offline_access api"
```

The `api` scope is for the demo API called below.

Then use the session:

```sh
# Who is signed in (e-mail or subject), and when the token expires.
oidc status

# Print the access token, refreshing it first if it is about to expire.
oidc token get

# Call an API with it. The token is the last line: a refresh notice can come first.
curl -H "Authorization: Bearer $(oidc token get | tail -n 1)" https://demo.duendesoftware.com/api/test

# Sign out and delete the stored session.
oidc logout
```

`oidc discovery --issuer <issuer>` prints a provider's metadata without signing in. For your own provider, register `http://localhost:3000` (or the port you pass with `--redirect-port`) as a redirect URI for the client first.

Every command and option is in the [oidc_cli docs](https://bdaya-dev.github.io/oidc/oidc_cli/).
