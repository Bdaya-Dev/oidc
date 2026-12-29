# oidc_loopback_listener

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

A small pure Dart HTTP server that waits on the loopback interface for one authorization response. Command-line tools and desktop apps use it as the redirect target when there is no web page or custom URL scheme to receive the redirect (RFC 8252 section 7.3).

You normally don't depend on this package directly. `oidc_desktop`, `oidc_darwin` and `oidc_cli` already use it. Install it if you are writing your own CLI or desktop integration.

## Install

```sh
dart pub add oidc_loopback_listener
```

## Use it

```dart
import 'dart:async';
import 'dart:io';

import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';

Future<void> main() async {
  const listener = OidcLoopbackListener(
    path: '/callback', // null accepts any path
    port: 0, // 0 picks a free port
  );

  final serverCompleter = Completer<HttpServer>();
  final responseFuture = listener.listenForSingleResponse(
    serverCompleter: serverCompleter,
    timeout: const Duration(minutes: 2),
  );

  // The port is only known once the server is bound.
  final server = await serverCompleter.future;
  final redirectUri = 'http://127.0.0.1:${server.port}/callback';
  print('Send the user to the provider with redirect_uri=$redirectUri');

  // Completes with the request URI (path and query string, no host).
  final responseUri = await responseFuture;
  print('Got $responseUri');
}
```

`listenForSingleResponse` answers one matching `GET` (or `POST`, for `response_mode=form_post`) request, closes the socket, and returns the request URI. If you set `timeout`, it throws a `TimeoutException` when nothing arrives in time.

Set `captureFragment: true` if you use `response_mode=fragment`, which is the default for the `id_token` and `code id_token` response types. Browsers never send the fragment to a server, so the listener serves a short page that sends it back in a form POST. It never copies the fragment, which holds the tokens, into another URL. This only works when the client is a real browser.

Every page the listener serves is sent with `Referrer-Policy: no-referrer` and `Cache-Control: no-store`, because the browser loads it at a URL that holds the authorization response. If you set your own `successfulPageResponse`, don't add a referrer meta tag that loosens that policy, and copy `<script>window.history.replaceState(null, '', window.location.pathname);</script>` from the default page, for every flow. It takes a code flow's `?code=` out of the address bar. For implicit and hybrid flows (and `response_mode=form_post`) it stops the browser from keeping the posted form, tokens included, with the page's history entry, which Chrome writes to its session file.

Pass the host of your redirect URI as `host`. Only loopback addresses are ever bound: a host such as `::` or a LAN address is ignored and the listener binds `127.0.0.1`. A flow that joins a fixed port with a family the server doesn't have yet adds it, and fails at once if it can't. For `localhost` the listener binds the port on both `127.0.0.1` and `::1` (and carries on with IPv4 alone if IPv6 is unavailable), so the browser connects whichever address it resolves the name to. For an IP literal such as `127.0.0.1` or `::1` it binds just that address. Without `host` it binds `127.0.0.1` only. RFC 8252 section 8.3 recommends the IP literal over `localhost` when you pick the redirect URI yourself, because it does not depend on name resolution.

You can also set the pages shown to the user with `successfulPageResponse`, `notFoundResponse` and `methodMismatchResponse`.

## Learn more

See the [docs page](https://bdaya-dev.github.io/oidc/oidc_loopback_listener/). For a complete flow built on this package, read the [CLI user manager in oidc_core](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_core/example/cli_user_manager.dart).

[pub_badge]: https://img.shields.io/pub/v/oidc_loopback_listener
[pub_link]: https://pub.dev/packages/oidc_loopback_listener
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
