import 'dart:async';

import 'package:http/http.dart' as http;

/// How long one request from a conformance manager may take, from sending it
/// to the last byte of the response body.
///
/// Fresh-connection GETs to certification.openid.net take at most about 3 s
/// from every machine probed (hosted Linux, a Mac host, an iOS simulator on
/// that Mac), and the slowest whole manager init seen in the iOS jobs' logs
/// took 24 s. On GitHub-hosted macOS runners a request now and then hangs for
/// 100 to 140 s and then fails with "Connection closed before full header was
/// received". 45 s leaves room for the slow-but-healthy case and turns the hang
/// into a failure that names the request, instead of a test that sits for two
/// minutes and then reports a generic discovery error.
const conformanceRequestTimeout = Duration(seconds: 45);

/// How many times a conformance manager sends an idempotent request that
/// failed in transport. The harness's own GETs to the suite get the same
/// number (`ConformanceRetryInterceptor.maxAttempts` in `api.dart`).
const conformanceManagerRequestAttempts = 3;

/// Thrown when a conformance manager's request gets no complete response
/// within [ConformanceHttpClient.timeout].
class ConformanceHttpTimeoutException implements Exception {
  ConformanceHttpTimeoutException(this.method, this.url, this.timeout);

  final String method;
  final Uri url;
  final Duration timeout;

  @override
  String toString() =>
      'ConformanceHttpTimeoutException: $method $url got no complete '
      'response within ${timeout.inSeconds}s';
}

/// The HTTP methods [ConformanceHttpClient] may send more than once: the ones
/// RFC 9110 section 9.2.1 calls safe, which a server must be able to see twice.
const _retryableMethods = {'GET', 'HEAD', 'OPTIONS'};

/// The HTTP client the conformance managers use.
///
/// Without an `httpClient`, oidc_core opens a new `http.Client` for every
/// request and closes it afterwards. This client keeps that: every attempt
/// gets its own inner client, closed when the attempt ends, so no connection
/// is ever reused between requests or between attempts. It adds a bound on
/// the whole attempt (headers and body) of [timeout]. When the bound is hit,
/// the inner client is closed, which aborts the attempt, and it fails with
/// [ConformanceHttpTimeoutException].
///
/// With [maxAttempts] above 1, a GET, HEAD or OPTIONS request whose attempt
/// failed in transport (a [ConformanceHttpTimeoutException] or an
/// [http.ClientException], such as "Connection closed before full header was
/// received") is sent again on a new connection, after [retryDelay], then
/// twice that, and so on, up to [maxAttempts] attempts in all. Each retry is
/// logged as an `[e2e] retry` line. Nothing else is retried: not a POST (a
/// token request redeems a one-time code, and a connection error can follow a
/// request the server already acted on), not an HTTP error response (the
/// caller gets it as it came), and not any other error.
class ConformanceHttpClient extends http.BaseClient {
  ConformanceHttpClient({
    this.timeout = conformanceRequestTimeout,
    this.maxAttempts = 1,
    this.retryDelay = const Duration(seconds: 1),
    http.Client Function()? innerFactory,
    void Function(String message)? log,
  }) : assert(maxAttempts >= 1, 'maxAttempts must be at least 1'),
       _innerFactory = innerFactory ?? http.Client.new,
       _log = log ?? print;

  /// The bound on one attempt, from sending it to the last byte of the body.
  final Duration timeout;

  /// How many times a retryable request is sent at most.
  final int maxAttempts;

  /// The wait before the first retry; each later retry waits twice as long.
  final Duration retryDelay;

  final http.Client Function() _innerFactory;
  final void Function(String message) _log;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Only an http.Request can be rebuilt for another attempt: its body is
    // already in memory. oidc_core sends every request as one.
    final original =
        request is http.Request &&
            maxAttempts > 1 &&
            _retryableMethods.contains(request.method.toUpperCase())
        ? request
        : null;
    var current = request;
    for (var attempt = 1; ; attempt++) {
      // Copy before sending: sending finalizes the request.
      final next = original != null && attempt < maxAttempts
          ? _copy(original)
          : null;
      try {
        return await _sendOnce(current);
      } on Object catch (e) {
        final transport =
            e is ConformanceHttpTimeoutException || e is http.ClientException;
        if (next == null || !transport) {
          rethrow;
        }
        final delay = retryDelay * (1 << (attempt - 1));
        _log(
          '[e2e] retry ${request.method} ${request.url} after '
          '${e.runtimeType} (attempt $attempt/$maxAttempts failed, next in '
          '${delay.inMilliseconds}ms): $e',
        );
        await Future<void>.delayed(delay);
        current = next;
      }
    }
  }

  static http.Request _copy(http.Request request) {
    final copy = http.Request(request.method, request.url)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..headers.addAll(request.headers);
    if (request.bodyBytes.isNotEmpty) {
      copy.bodyBytes = request.bodyBytes;
    }
    return copy;
  }

  /// One attempt on its own inner client, bounded by [timeout].
  Future<http.StreamedResponse> _sendOnce(http.BaseRequest request) async {
    final inner = _innerFactory();
    Future<http.StreamedResponse> sendAndBuffer() async {
      final response = await inner.send(request);
      // Read the body here so the timeout covers it too and the inner
      // client can be closed before the caller sees the response.
      final body = await response.stream.toBytes();
      return http.StreamedResponse(
        http.ByteStream.fromBytes(body),
        response.statusCode,
        contentLength: body.length,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    }

    try {
      return await sendAndBuffer().timeout(
        timeout,
        onTimeout: () {
          // Closing aborts the in-flight request. Its own error then goes to
          // the future that timeout() already listens to and drops.
          inner.close();
          throw ConformanceHttpTimeoutException(
            request.method,
            request.url,
            timeout,
          );
        },
      );
    } finally {
      inner.close();
    }
  }
}
