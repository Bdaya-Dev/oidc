# oidc_cli

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

<p align="center">
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/logo.svg" alt="oidc_cli logo" width="200">
</p>

A command-line tool for signing in to any OpenID Connect provider. It runs the authorization code flow with a local loopback redirect, stores the session in a JSON file, and prints a fresh access token when you ask for one. It is meant for local development and scripting.

## Install

```sh
dart pub global activate oidc_cli
```

This puts an `oidc` executable on your path. Run `oidc --help` to list the commands.

To install from a clone of this repository instead:

```sh
dart pub global activate --source path packages/oidc_cli
```

## Quickstart

```sh
# Sign in. Opens your browser and listens on http://localhost:3000.
oidc login interactive --issuer https://issuer.example.com --client-id your-client-id

# Check who is signed in.
oidc status

# Print the access token, refreshing it first if it is about to expire.
oidc token get

# Revoke the tokens and clear the local session.
oidc logout
```

Register `http://localhost:3000` as a redirect URI for the client at your provider first, or pass another port with `--redirect-port`.

The session lives in plaintext in `~/.oidc_cli/store.json`, so treat that file like a password.

## Documentation

Every command, option and the store format are in the [CLI reference](https://bdaya-dev.github.io/oidc/oidc_cli/).
