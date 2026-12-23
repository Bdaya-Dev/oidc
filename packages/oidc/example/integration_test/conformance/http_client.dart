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

/// The HTTP client the conformance managers use.
///
/// Without an `httpClient`, oidc_core opens a new `http.Client` for every
/// request and closes it afterwards. This client keeps that: every request
/// gets its own inner client, closed when the request ends, so no connection
/// is ever reused between requests. It adds one thing, a bound on the whole
/// request (headers and body) of [timeout]. When the bound is hit, the inner
/// client is closed, which aborts the request, and the call fails with
/// [ConformanceHttpTimeoutException]. Nothing is retried.
class ConformanceHttpClient extends http.BaseClient {
  ConformanceHttpClient({
    this.timeout = conformanceRequestTimeout,
    http.Client Function()? innerFactory,
  }) : _innerFactory = innerFactory ?? http.Client.new;

  final Duration timeout;
  final http.Client Function() _innerFactory;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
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
