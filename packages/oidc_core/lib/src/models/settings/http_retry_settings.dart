import 'package:oidc_core/oidc_core.dart';

/// How the manager retries a discovery or JWKS fetch that failed before the
/// whole response had arrived. Set it as [OidcUserManagerSettings.httpRetry].
///
/// Only two kinds of request are retried, and both are `GET`s: the discovery
/// document and the JWKS (the provider's signing keys, fetched to verify ID
/// tokens, JARM responses, signed UserInfo and signed metadata). `GET` is a
/// safe, idempotent method (RFC 9110 §9.2.1 and §9.2.2), so sending it again
/// cannot change anything on the provider. Every other request the manager
/// sends, `POST`s such as the token request included, is sent once.
///
/// A request is retried only when it failed with one of these errors:
///
/// - [OidcHttpTimeoutException], when [OidcUserManagerSettings.httpTimeout]
///   cut off a request that stalled;
/// - a `TimeoutException`;
/// - a `SocketException` on native platforms (the connection could not be
///   opened or was reset);
/// - a `ClientException` from package:http, which is how the package:http
///   clients report a transport failure. A `RequestAbortedException` (the
///   request was aborted on purpose) is not retried.
///
/// A complete HTTP response is never retried, whatever its status, 5xx
/// included: the provider was reached and answered. A response that breaks off
/// partway, or that a timeout cuts off, counts as a failed request and is
/// retried. The one exception is a discovery fetch through your own
/// `httpClient` without [OidcUserManagerSettings.httpTimeout]: if its response
/// breaks off, it fails at once.
///
/// Whether a TLS failure (for example a certificate the platform rejects) is
/// retried depends on the client, because the retry only sees the error type:
///
/// - `IOClient`, the default client on native platforms: it passes a TLS
///   `HandshakeException` through as it is, so it is not retried.
/// - `BrowserClient`, the default on the web: the browser does not tell the
///   app why a request failed, so every failure, a TLS one included, is a
///   `ClientException` and is retried.
/// - `CronetClient` (cronet_http) and `CupertinoClient` (cupertino_http):
///   they report every transport failure, a TLS one included, as a
///   `ClientException`, so it is retried.
///
/// A `ClientException` can also mean a failure that a retry cannot fix, such
/// as `IOClient`'s "client is already closed" or "redirect limit exceeded".
/// Those are retried too, so they cost at most `maxAttempts - 1` extra
/// attempts and the waits between them before the same error is thrown.
///
/// Before attempt `n + 1` the manager waits
/// `min(initialDelay * 2^(n - 1), maxDelay)`, with [jitter] applied. Every
/// attempt is a new request; without an `httpClient` it also opens a new
/// connection. When the last attempt fails, its error is thrown as it is, so
/// callers see the same error type as without a retry.
///
/// A stalled request only fails when something ends it, so set
/// [OidcUserManagerSettings.httpTimeout] together with this setting. Without
/// it, each JWKS request still ends after 10 seconds, but a stalled discovery
/// request is never retried; only its connection failures are. The worst case
/// for one fetch is `maxAttempts * httpTimeout` plus the delays between
/// attempts. Outside a browser, each redirect of a JWKS fetch (up to 5) is a
/// request of its own with the same limit, so the whole fetch can take six
/// times as long. In a browser, a request and its redirects share one
/// `httpTimeout`.
///
/// {@category Configuration}
class OidcHttpRetrySettings {
  /// Creates retry settings. The defaults send a failed request once more,
  /// after a wait of 250 to 500 ms.
  ///
  /// Throws an [ArgumentError] when [maxAttempts] is below 1, [initialDelay]
  /// is negative or [maxDelay] is not positive.
  OidcHttpRetrySettings({
    this.maxAttempts = 2,
    this.initialDelay = const Duration(milliseconds: 500),
    this.maxDelay = const Duration(seconds: 5),
    this.jitter = true,
  }) {
    if (maxAttempts < 1) {
      throw ArgumentError.value(
        maxAttempts,
        'maxAttempts',
        'must be at least 1',
      );
    }
    if (initialDelay < Duration.zero) {
      throw ArgumentError.value(
        initialDelay,
        'initialDelay',
        'must not be negative',
      );
    }
    if (maxDelay <= Duration.zero) {
      throw ArgumentError.value(maxDelay, 'maxDelay', 'must be positive');
    }
  }

  /// The most times one request is sent, the first attempt included.
  ///
  /// `1` sends it once, the same as not setting
  /// [OidcUserManagerSettings.httpRetry].
  ///
  /// Defaults to 2, a single retry. RFC 9110 §9.2.2 says a client "SHOULD NOT
  /// automatically retry a failed automatic retry", so a higher value is a
  /// choice you make knowingly. Each extra attempt also adds load on a
  /// provider that may already be struggling.
  final int maxAttempts;

  /// The wait before the second attempt. Each later wait doubles, up to
  /// [maxDelay]. Must not be negative; zero retries at once. Defaults to
  /// 500 ms.
  final Duration initialDelay;

  /// The longest wait between two attempts. Must be positive. Defaults to
  /// 5 s.
  final Duration maxDelay;

  /// Whether each wait is a random length between half of the computed delay
  /// and all of it, instead of exactly the computed delay.
  ///
  /// Many installs of an app can lose the provider at the same moment, for
  /// example during a network outage. Without jitter they all retry on the
  /// same schedule and reach the provider together when it comes back.
  /// Jitter spreads them out. Keeping at least half of the delay means a
  /// retry never fires right after the failure. Defaults to `true`.
  final bool jitter;

  /// The wait before attempt `attempt + 1`, where [attempt] (starting at 1) is
  /// the attempt that just failed, before [jitter] is applied. It is never
  /// more than [maxDelay], whatever [attempt] is.
  Duration delayAfter(int attempt) {
    if (initialDelay == Duration.zero) return Duration.zero;
    final cap = maxDelay;
    var delay = initialDelay;
    for (var i = 1; i < attempt && delay < cap; i++) {
      // Doubling past the cap would only be clamped back to it.
      delay = delay > cap ~/ 2 ? cap : delay * 2;
    }
    return delay > cap ? cap : delay;
  }
}
