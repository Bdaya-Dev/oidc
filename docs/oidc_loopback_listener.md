---
description: "oidc_loopback_listener starts a local HTTP server on the loopback interface to receive the OAuth redirect in CLI and desktop apps (RFC 8252)."
---

# [![package:oidc_loopback_listener][package_image]][package_link]

A pure Dart package that starts a small HTTP server on the loopback interface and waits for one authorization response. CLI apps and desktop Flutter apps use it as the redirect target, because they have no web page to receive the redirect (see [RFC 8252 section 7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)).

`oidc_desktop`, `oidc_darwin` and [oidc_cli](oidc_cli.md) already use it, so you only need it when you write your own integration.

## Choose the host

Pass the host of your redirect URI as `host`:

- `localhost` binds the port on both `127.0.0.1` and `::1`, so the browser connects whichever address it resolves the name to. If IPv6 is unavailable, or the port is taken there, the listener carries on with IPv4 alone.
- `127.0.0.1` or `::1` binds only that address.
- Anything that is not a loopback address (`::`, `0.0.0.0`, a LAN address) is ignored and the listener binds `127.0.0.1`, so it is never reachable from other machines.
- With no `host`, the listener binds `127.0.0.1`.

Flows that share a fixed port get one server, and a flow that names a family the server doesn't have yet adds it. If that family can't be bound, the flow fails at once with a `SocketException`.

Prefer the IP literal when you pick the redirect URI yourself. RFC 8252 section 8.3 recommends it because it does not depend on name resolution.

## Use it

```dart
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
final redirectUri = Uri.parse('http://127.0.0.1:${server.port}/callback');

// Send the user to the provider with this redirectUri, then wait.
final responseUri = await responseFuture; // path and query, no host
```

`listenForSingleResponse` answers the first request that matches `path`, shows the user a "Please return to the app" page (it redirects to google.com after 10 seconds; override it with `successfulPageResponse`), closes the socket, and returns the request URI. Requests with another path get a 404 and requests with a method other than `GET` or `POST` get a 405, and neither ends the wait. `POST` is accepted for `response_mode=form_post`. When you set `timeout`, a `TimeoutException` is thrown if nothing arrives in time, and the socket is always released.

The browser loads these pages at a URL that holds the authorization response, so every response is sent with `Referrer-Policy: no-referrer` and `Cache-Control: no-store`. That covers your own `successfulPageResponse` too: whatever it loads or links to gets no Referer, so the code or tokens in the URL don't leak to another site.

If you write your own `successfulPageResponse`:

- Don't loosen the referrer policy with a `<meta name="referrer">` tag or a `referrerpolicy` attribute. Either one overrides the header.
- Copy this line from the default page into your `<head>`, for every flow. A code flow lands on your page at `?code=...&state=...`, and the line takes that out of the address bar. An implicit or hybrid flow (and `response_mode=form_post`) reaches your page by a form POST, and the browser keeps the posted form, tokens included, with that history entry; Chrome writes it to its session file. The line replaces the entry, so the form isn't kept:

```html
<script>window.history.replaceState(null, '', window.location.pathname);</script>
```

A `POST` is read only on a path a waiting flow listens on, and only up to 64 KiB, which is far more than an authorization response needs. A `POST` to another path, or one whose `Content-Length` is over the cap, gets a 404 or a 413 without its body being read. A chunked body over the cap is read and discarded, then gets a 413.

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `path` | `null` | Only answer this exact path. `null` answers every path. |
| `port` | `0` | Port to bind. `0` picks a free one. Some providers need the redirect URI registered exactly, so pass a fixed port for those. |
| `captureFragment` | `false` | Recover a response sent in the URI fragment. See below. |
| `successfulPageResponse` | built-in page | HTML shown after a matching request. |
| `notFoundResponse` | empty | HTML for a request with the wrong `path`. |
| `methodMismatchResponse` | empty | HTML for an unsupported method. |

### Fragment responses

The `id_token` and `code id_token` response types use `response_mode=fragment` by default. A browser never sends the fragment to a server, so a plain listener would receive an empty query. With `captureFragment: true`, the listener answers the first request with a page that reads the fragment and sends it back to the same path in a form POST, and it completes on that second request. For implicit and hybrid flows the fragment holds the tokens, so the page never copies it into another URL: it removes it from the address bar and posts it in the request body. It costs one extra round trip and only works when the client is a real browser running JavaScript.

[package_link]: https://pub.dev/packages/oidc_loopback_listener
[package_image]: https://img.shields.io/badge/package-oidc__loopback__listener-0175C2?logo=dart&logoColor=white
