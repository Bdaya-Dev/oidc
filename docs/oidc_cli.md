---
description: "oidc_cli is a command-line tool that signs in to any OpenID Connect provider with the authorization code flow and prints a fresh access token."
---


# [![package:oidc_cli][package_image]][package_link]

`oidc_cli` is a command-line tool for signing in to any OpenID Connect (OIDC) provider. It runs the authorization code flow with a local loopback redirect (see [oidc_loopback_listener](oidc_loopback_listener.md)), stores the session in a JSON file, and prints a fresh access token on request. It is meant for local development and scripting.

## Install

From pub.dev:

```bash title="Install from pub.dev"
dart pub global activate oidc_cli
```

From this repo:

```bash title="Activate from this repo"
dart run melos run oidc:activate
```

```bash title="Activate directly (path)"
dart pub global activate --source path packages/oidc_cli
```

The executable is `oidc`. Run `oidc --help` to list the commands.

## Quickstart

```bash title="Log in, check status, get a token, log out"
oidc login interactive --issuer https://issuer.example.com --client-id your-client-id
oidc status
oidc token get
oidc logout
```

Register `http://localhost:3000` (or the port you pass with `--redirect-port`) as a redirect URI for the client at your provider first.

## Configuration

### Global options

| Option | Meaning |
| --- | --- |
| `--version`, `-v` | Print version and exit. |
| `--[no-]verbose` | Verbose logging. |
| `--store <path>` | Use a specific store file. Useful to keep several isolated sessions. |

### Store override

| Mechanism | Notes |
| --- | --- |
| `--store <path>` | Highest priority. |
| `OIDC_CLI_STORE` | Used when `--store` isn't set. |
| default | `~/.oidc_cli/store.json` (`%USERPROFILE%\.oidc_cli\store.json` on Windows) |

If neither `HOME` nor `USERPROFILE` is set, the CLI uses `./.oidc_cli/store.json`. Run `oidc store-path` to see the resolved path.

## Commands

### `login`

Logs in and persists provider configuration (issuer/client/scopes/etc.) to the store.

#### `login interactive`

Authorization Code flow with a local loopback redirect.

```bash title="Interactive login"
oidc login interactive --issuer <issuer> --client-id <clientId> [options]
```

| Option | Required | Default | Notes |
| --- | --- | --- | --- |
| `--issuer`, `-i` | yes |  | Issuer URL. |
| `--client-id`, `-c` | yes |  | Client ID. |
| `--client-secret`, `-s` | no |  | Client secret. |
| `--scopes`, `-S` | no | `openid profile email offline_access` | Space-separated scopes. |
| `--redirect-port`, `-p` | no | `3000` | Loopback listener port. |
| `--[no-]auto-refresh` | no | enabled | Refresh if expiring soon. |
| `--add-to-dart-pub <hostedUrl>` | no |  | Runs `dart pub token add` after login. |

The CLI prints an authorization URL and tries to open it in your default browser (`rundll32` on Windows, `open` on macOS, `xdg-open` on Linux). If that fails, copy the URL into a browser yourself.

The redirect URI is `http://localhost:<port>`, and the CLI listens on both `127.0.0.1` and `::1` so it works whichever address your browser resolves `localhost` to. With `--redirect-port 0` the OS picks a free port, but many providers only accept redirect URIs registered exactly, so check yours before using it.

#### `login password`

Resource Owner Password Credentials grant.

```bash title="Password login"
oidc login password --username <username> --password <password> [options]
```

!!! warning "Provider support varies"
    Many providers disable this grant. Prefer `login interactive` or `login device`.

| Option | Required | Default | Notes |
| --- | --- | --- | --- |
| `--username`, `-u` | yes |  | Username. |
| `--password` | yes |  | Password. |
| `--issuer`, `-i` | no | (saved) | Falls back to `config.issuer`. |
| `--client-id`, `-c` | no | (saved) | Falls back to `config.clientId`. |
| `--client-secret`, `-s` | no | (saved) | Falls back to `config.clientSecret`. |
| `--scopes`, `-S` | no | `openid profile email offline_access` | Space-separated scopes. |
| `--redirect-port`, `-p` | no | `3000` | Saved for future interactive logins; not used here. |
| `--[no-]auto-refresh` | no | enabled | Refresh if expiring soon. |
| `--add-to-dart-pub <hostedUrl>` | no |  | Runs `dart pub token add` after login. |

#### `login device`

Device Authorization Grant (`device_code`).

```bash title="Device login"
oidc login device [options]
```

| Option | Required | Default | Notes |
| --- | --- | --- | --- |
| `--issuer`, `-i` | no | (saved) | Falls back to `config.issuer`. |
| `--client-id`, `-c` | no | (saved) | Falls back to `config.clientId`. |
| `--client-secret`, `-s` | no |  | Client secret. |
| `--scopes`, `-S` | no | `openid profile email offline_access` | Space-separated scopes. |
| `--add-to-dart-pub <hostedUrl>` | no |  | Runs `dart pub token add` after login. |

### `token`

#### `token get`

Print the access token (refreshes if expiring soon).

```bash title="Get token"
oidc token get [--no-auto-refresh]
```

| Option | Default | Notes |
| --- | --- | --- |
| `--[no-]auto-refresh` | enabled | Refresh if expiring soon. |

The token is the only thing `token get` and `token refresh` write to stdout. Progress such as "Refreshing..." and errors go
to stderr, so you can capture the token directly:

```bash title="Use the token in a script"
curl -H "Authorization: Bearer $(oidc token get)" https://api.example.com/
```

#### `token refresh`

Force a refresh and print the new access token.

```bash title="Refresh token"
oidc token refresh
```

### `status`

```bash title="Show current status"
oidc status
```

Prints whether you are logged in, the user's `email` (or `sub` if there is no email), and when the token expires.

### `logout`

```bash title="Logout"
oidc logout
```

Logout revokes the refresh token and then the access token, and removes the stored session. It keeps your saved configuration, so you can log in again without retyping the issuer and client ID. With a provider that has no revocation endpoint, it only removes the stored session.

If the provider can't be reached or refuses the revocation, the stored session is removed all the same, stderr says that the session at the provider may still be open, and the exit code is the one [for that error](#errors-and-exit-codes), such as `69`. If the stored session can't be removed, the command says so and exits with `74`.

### `dart` / `flutter` (pub proxy)

Proxy `dart pub ...` / `flutter pub ...` while keeping a hosted pub token up-to-date.

```bash title="Proxy pub commands"
oidc dart pub <args...>
oidc flutter pub <args...>
```

| Option | Default | Notes |
| --- | --- | --- |
| `--hosted-url <url>` | (saved) | Overrides saved `config.hostedUrl`. |
| `--[no-]auto-refresh` | enabled | Refresh token before using it for pub. |

The proxy uses the stored session's token, the same one `oidc token get` prints, and reads `config.issuer`, `config.clientId`, `config.clientSecret`, `config.scopes` and `config.hostedUrl` from the store. To use another session, pass the global `--store <path>`.

??? note "Explicit token commands"
    If the proxied args are explicitly `pub token add`, the proxy won't inject a token.

???+ note "Less common commands"
    `discovery` prints the provider's discovery document.

    ```bash
    oidc discovery [--issuer <issuer> | --well-known <uri>]
    ```

    `store-path` prints the resolved store path.

    ```bash
    oidc store-path
    ```

    `update` updates the CLI.

    ```bash
    oidc update
    ```

## Shell completion was removed

`oidc` no longer completes commands in your shell. Older versions set completion up by themselves on bash and zsh. To
remove it, run `oidc uninstall-completion-files` while you still have the old version, then update with
`dart pub global activate oidc_cli` (`oidc update` runs the old version, which may set completion up again).

If you have updated already, the old script still calls `oidc completion`, which is now an unknown command. In zsh, each
Tab after `oidc` then prints an error and the usage text; bash only completes file names. To clean up:

1. Delete `oidc.bash` or `oidc.zsh` in `~/.dart-cli-completion` (in `$XDG_CONFIG_HOME/.dart-cli-completion` if you set
   that variable, in `%LOCALAPPDATA%\DartCLICompletion` on Windows).
2. In `bash-config.bash` or `zsh-config.zsh` in the same folder, delete the lines from `## [oidc]` to `## [/oidc]`.

Your `.bashrc`, `.bash_profile` or `.zshrc` has a block from `## [Completion]` to `## [/Completion]`. Other Dart tools use
it too, so delete it only if that folder has no other tool left.

Then open a new shell. A shell that is already open keeps the completion it has loaded.

## Output (for scripts)

??? info "Token output"
    - `oidc token get`, `oidc token refresh`, and `oidc login device` print the raw token.
    - `oidc login interactive` and `oidc login password` print `Access Token: ...`.

## Errors and exit codes

A command that fails writes one line to stderr, saying what failed and why. Add `--verbose` before the command to print the stack trace too.

| Exit code | Meaning |
| --- | --- |
| `0` | Success. |
| `64` | Wrong or missing arguments. |
| `69` | The provider could not be reached, timed out or answered with a server error. |
| `70` | Any other failure. |
| `74` | A file, such as the store, could not be read or written. |
| `77` | The provider refused the request, or you need to log in again. |

A store that exists but can't be read or parsed is reported on stderr and then treated as empty, so `token get` ends with `77`, not `74`. `logout` ends with `74`, since it can't tell whether a session is still in the file.

`oidc dart pub` and `oidc flutter pub` return the exit code of `dart` or `flutter` once they start it.

## Store format and security

!!! warning "Treat the store like a password"
    The store is a plaintext JSON file and may contain refresh tokens. `oidc login` also prints the access token to stdout, so avoid running it where terminal output is logged.

The file is a single JSON object. The `config` key holds what `login` saved:

| Key | Type | Notes |
| --- | --- | --- |
| `issuer` | string | |
| `clientId` | string | |
| `clientSecret` | string or null | |
| `scopes` | array of strings | |
| `port` | number | |
| `hostedUrl` | string | Only if you passed `--add-to-dart-pub`. |

Session data is stored as extra top-level keys named `<namespace>/<key>`. Tokens are under `secureTokens`: `secureTokens/currentToken`, `secureTokens/userInfo` and `secureTokens/userAttributes`, each a JSON string.

## Troubleshooting

!!! tip "Common fixes"
    - Browser didn't open: copy the printed URL into a browser.
    - Port already in use: pick another with `--redirect-port`.
    - Redirect rejected: make sure `http://localhost:<port>` is registered with your provider.
    - "No active session": run `oidc login` first, and check that you use the same store (`--store` or `OIDC_CLI_STORE`).

---

[package_link]: https://pub.dev/packages/oidc_cli
[package_image]: https://img.shields.io/badge/package-oidc__cli-0175C2?logo=dart&logoColor=white
