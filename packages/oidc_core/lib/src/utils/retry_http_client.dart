import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';

import '_io_error_checker_stub.dart'
    if (dart.library.io) '_io_error_checker_io.dart'
    as io_checker;

final _logger = Logger('Oidc.RetryHttpClient');

/// The manager's request client when [OidcUserManagerSettings.httpRetry] is
/// set.
///
/// [send] sends each request once through [inner], exactly as the manager
/// would without a retry. Only requests sent through [safeGets] are retried.
/// The manager sends its discovery and JWKS fetches that way (see
/// [safeGetsOf]), so they are the only requests that are retried.
///
/// With no [inner] client, each attempt gets its own `http.Client`, closed
/// when the attempt ends, so a retry opens a new connection. The app's client
/// is never closed.
///
/// Each manager builds its own instance, so managers with different settings
/// never share retry state.
class OidcRetryHttpClient extends http.BaseClient {
  /// Creates a client that retries the requests sent through [safeGets] as
  /// [retry] says. [random] picks the jitter; tests pass a seeded one.
  OidcRetryHttpClient({required this.retry, this.inner, Random? random})
    : _random = random ?? Random();

  /// How requests sent through [safeGets] are retried.
  final OidcHttpRetrySettings retry;

  /// The client each attempt goes through: the manager's timeout client, the
  /// app's own client, or `null` for a fresh client per attempt.
  final http.Client? inner;

  final Random _random;

  /// Returns the retrying view of [client] when it is an
  /// [OidcRetryHttpClient], and [client] itself otherwise.
  ///
  /// Call this where a discovery or JWKS fetch picks its client. Any other
  /// client, or `null`, is returned as it is, so callers that never set
  /// [OidcUserManagerSettings.httpRetry] see no change.
  static http.Client? safeGetsOf(http.Client? client) =>
      client is OidcRetryHttpClient ? client.safeGets : client;

  /// A view of this client that retries `GET` requests on a timeout or a
  /// connection failure. Any other method is sent once.
  late final http.Client safeGets = _OidcSafeGetRetryClient(this);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _sendOnce(request);

  Future<http.StreamedResponse> _sendOnce(http.BaseRequest request) async {
    final inner = this.inner;
    if (inner != null) {
      return inner.send(request);
    }
    final client = http.Client();
    try {
      final response = await client.send(request);
      // Read the body before this attempt's client is closed.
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
    } finally {
      client.close();
    }
  }

  /// Whether [error], thrown before any response reached this client, is a
  /// timeout or a connection failure.
  static bool _isRetryable(Object error) {
    if (error is OidcHttpTimeoutException || error is TimeoutException) {
      return true;
    }
    if (error is http.RequestAbortedException) {
      // Aborted on purpose by the caller.
      return false;
    }
    // IOClient reports a SocketException as a ClientException that also
    // implements SocketException; the browser client reports every transport
    // failure as a ClientException.
    return error is http.ClientException || io_checker.isSocketException(error);
  }

  Duration _delayAfter(int attempt) {
    final delay = retry.delayAfter(attempt);
    if (!retry.jitter || delay <= Duration.zero) {
      return delay;
    }
    // "Equal jitter": half the delay, plus a random part of the other half.
    final half = delay.inMicroseconds ~/ 2;
    return Duration(
      microseconds: half + _random.nextInt(delay.inMicroseconds - half + 1),
    );
  }

  /// The app's client belongs to the app, so closing this wrapper leaves it
  /// open.
  @override
  void close() {}
}

class _OidcSafeGetRetryClient extends http.BaseClient {
  _OidcSafeGetRetryClient(this._parent);

  final OidcRetryHttpClient _parent;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Only a plain GET can be sent again: it is safe (RFC 9110 §9.2.1), and
    // its contents can be copied into a new request for each attempt. A
    // request someone else can abort is sent once, so an abort is never
    // undone by a retry.
    if (request.method != 'GET' ||
        request is! http.Request ||
        request is http.Abortable) {
      return _parent._sendOnce(request);
    }
    final maxAttempts = max(1, _parent.retry.maxAttempts);
    final method = request.method;
    final url = request.url;
    final headers = Map.of(request.headers);
    final body = request.bodyBytes;
    final followRedirects = request.followRedirects;
    final maxRedirects = request.maxRedirects;
    final persistentConnection = request.persistentConnection;

    // A sent request is finalized and cannot be sent again, so every attempt
    // gets a new one.
    http.Request copy() {
      final r = http.Request(method, url)
        ..followRedirects = followRedirects
        ..maxRedirects = maxRedirects
        ..persistentConnection = persistentConnection
        ..headers.addAll(headers);
      if (body.isNotEmpty) {
        r.bodyBytes = body;
      }
      return r;
    }

    for (var attempt = 1; ; attempt++) {
      try {
        return await _parent._sendOnce(copy());
      } on Object catch (e) {
        if (attempt >= maxAttempts || !OidcRetryHttpClient._isRetryable(e)) {
          // The error of the last attempt, unchanged.
          rethrow;
        }
        final delay = _parent._delayAfter(attempt);
        _logger.info(
          'GET ${_printable(url)} failed on attempt $attempt of $maxAttempts '
          '(${e.runtimeType}); retrying in ${delay.inMilliseconds} ms.',
        );
        await Future<void>.delayed(delay);
      }
    }
  }
}

/// [uri] without its query, fragment and user info, for log lines.
String _printable(Uri uri) => Uri(
  scheme: uri.scheme,
  host: uri.host,
  port: uri.hasPort ? uri.port : null,
  path: uri.path,
).toString();
