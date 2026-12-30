import 'package:http/http.dart' as http;

import 'retry_http_client.dart';
import 'timeout_http_client.dart';

/// The bound on each JWKS request when the caller set none.
///
/// A JWKS fetch is a small, safe `GET`, so unlike a token request it can be
/// cut off early and sent again.
const Duration _jwksTimeout = Duration(seconds: 10);

/// The largest JWKS response that is read. A key set is a few kilobytes, or
/// tens of kilobytes with certificate chains.
const int _jwksMaxBytes = 1024 * 1024;

/// The client a JWKS fetch goes through, given the client the caller would
/// otherwise use (the manager's request client, an app's own client, or
/// `null`).
///
/// Each attempt is bounded in time and size. A [OidcTimeoutHttpClient] keeps
/// its own timeout; anything else gets [_jwksTimeout]. With an
/// [OidcRetryHttpClient] the bounds sit inside the retry, so every attempt has
/// its own.
///
/// A loader that uses this client must be built with `timeout: null`, so its
/// own timeout does not cover all the attempts together.
http.Client oidcJwksHttpClient(http.Client? client) => switch (client) {
  OidcRetryHttpClient() => client.safeGetsThrough(_bounded(client.inner)),
  _ => _bounded(client),
};

http.Client _bounded(http.Client? client) => switch (client) {
  OidcTimeoutHttpClient(:final timeout, :final inner) => OidcTimeoutHttpClient(
    timeout: timeout,
    inner: inner,
    maxResponseBytes: _jwksMaxBytes,
  ),
  _ => OidcTimeoutHttpClient(
    timeout: _jwksTimeout,
    inner: client,
    maxResponseBytes: _jwksMaxBytes,
  ),
};
