import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;

import '../e2e_events/recorder.dart';
import '../e2e_events/schema.dart';
import 'observed_client_stub.dart'
    if (dart.library.io) 'observed_client_io.dart';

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

/// The bound on one attempt of a request that can be sent again. A healthy GET
/// takes about 3 s, so 20 s is ample, and it leaves room in
/// [conformanceRetryBudget] for many attempts.
const conformanceAttemptTimeout = Duration(seconds: 20);

/// How long a conformance manager keeps sending an idempotent request again
/// after transport failures. The stalls seen on hosted macOS runners outlasted
/// three 45 s attempts (more than 138 s), so this is a time budget and not a
/// number of attempts.
const conformanceRetryBudget = Duration(minutes: 5);

/// The longest wait between two attempts.
const _maxRetryDelay = Duration(seconds: 10);

/// Starts the line each attempt is reported on. tool/conformance_http.dart
/// reads these back from a job's logs.
const conformanceEventMarker = 'OIDC_E2E_EVENT';

/// [text] without the query of any URL in it. A query can carry a state, a
/// code or a token, so no logged line keeps one.
String redactQueries(Object? text) =>
    '$text'.replaceAll(RegExp(r'\?[^\s,]*'), '');

/// Thrown when a conformance manager's request gets no complete response
/// within [ConformanceHttpClient.timeout].
class ConformanceHttpTimeoutException implements Exception {
  ConformanceHttpTimeoutException(
    this.method,
    this.url,
    this.timeout, {
    required this.elapsed,
    this.phase = initialAttemptPhase,
  });

  final String method;
  final Uri url;
  final Duration timeout;

  /// How long the attempt had run when it was given up.
  final Duration elapsed;

  /// How far the attempt got, as on the conformance_http_attempt line.
  final String phase;

  @override
  String toString() =>
      'ConformanceHttpTimeoutException: $method ${redactQueries(url)} got no '
      'complete response within ${timeout.inSeconds}s';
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
/// the whole attempt (headers and body). When the bound is hit, the inner
/// client is closed, which aborts the attempt, and it fails with
/// [ConformanceHttpTimeoutException].
///
/// With a [retryBudget], a GET, HEAD or OPTIONS request whose attempt failed
/// in transport (a [ConformanceHttpTimeoutException] or an
/// [http.ClientException], such as "Connection closed before full header was
/// received") is sent again on a new connection, after [retryDelay], then
/// twice that, and so on up to 10 s, for as long as the next attempt would
/// start within the budget. Each of its attempts is bounded by
/// [retryableTimeout] and reported on one [conformanceEventMarker] line.
/// Nothing else is retried: not a POST (a token request redeems a one-time
/// code, and a connection error can follow a request the server already acted
/// on), not an HTTP error response (the caller gets it as it came), and not
/// any other error. Those are sent once, bounded by [timeout].
class ConformanceHttpClient extends http.BaseClient {
  ConformanceHttpClient({
    this.timeout = conformanceRequestTimeout,
    Duration? retryableTimeout,
    this.retryBudget = Duration.zero,
    this.retryDelay = const Duration(seconds: 1),
    http.Client Function(void Function() onConnected)? innerFactory,
    void Function(String message)? log,
  }) : retryableTimeout = retryableTimeout ?? timeout,
       _innerFactory = innerFactory ?? createObservedClient,
       _record = _recorder(log);

  /// The bound on a request that is sent once.
  final Duration timeout;

  /// The bound on one attempt of a request that can be sent again.
  final Duration retryableTimeout;

  /// How long after the first attempt a later one may still start. Zero means
  /// every request is sent once.
  final Duration retryBudget;

  /// The wait before the first retry; each later retry waits twice as long.
  final Duration retryDelay;

  final http.Client Function(void Function() onConnected) _innerFactory;
  final void Function(String type, Map<String, Object?> fields) _record;

  /// Numbers the requests, so the events of one can be told from another's.
  static var _requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Only an http.Request can be rebuilt for another attempt: its body is
    // already in memory. oidc_core sends every request as one.
    if (request is! http.Request ||
        retryBudget <= Duration.zero ||
        !_retryableMethods.contains(request.method.toUpperCase())) {
      return _sendOnce(request, timeout, _Attempt());
    }
    final id = '${DateTime.now().millisecondsSinceEpoch}-${++_requests}';
    // clock's, so a test can run the schedule on a fake one.
    final sinceFirst = clock.stopwatch()..start();
    var delay = retryDelay;
    var current = request;
    for (var attempt = 1; ; attempt++) {
      // Copy before sending: sending finalizes the request.
      final next = _copy(current);
      final state = _Attempt();
      final took = clock.stopwatch()..start();
      void report(String outcome, [Object? detail]) => _report(
        request: request,
        id: id,
        attempt: attempt,
        outcome: outcome,
        phase: state.phase,
        elapsed: took.elapsed,
        detail: detail,
      );
      try {
        final response = await _sendOnce(current, retryableTimeout, state);
        report('response', response.statusCode);
        return response;
      } on Object catch (e) {
        final transport =
            e is ConformanceHttpTimeoutException || e is http.ClientException;
        if (!transport) {
          report('error', e.runtimeType);
          rethrow;
        }
        report(
          e is ConformanceHttpTimeoutException ? 'timeout' : 'connection_error',
          e,
        );
        if (sinceFirst.elapsed + delay >= retryBudget) {
          rethrow;
        }
        await Future<void>.delayed(delay);
        delay = delay * 2 > _maxRetryDelay ? _maxRetryDelay : delay * 2;
        current = next;
      }
    }
  }

  void _report({
    required http.BaseRequest request,
    required String id,
    required int attempt,
    required String outcome,
    required String phase,
    required Duration elapsed,
    Object? detail,
  }) {
    _record('conformance_http_attempt', {
      'request': id,
      'method': request.method,
      // Without the query, which is where a secret would be.
      'url': '${request.url.origin}${request.url.path}',
      'attempt': attempt,
      'outcome': outcome,
      'phase': phase,
      'elapsed_ms': elapsed.inMilliseconds,
      if (outcome == 'response') 'status': detail else 'error': _short(detail),
    });
  }

  /// Hands the marker line that tool/conformance_http.dart reads to [log], or
  /// prints it and writes the attempt to this process's event stream.
  static void Function(String type, Map<String, Object?> fields) _recorder(
    void Function(String line)? log,
  ) {
    return (type, fields) {
      (log ?? print)(
        '$conformanceEventMarker '
        '${jsonEncode({'schema': e2eEventSchema, 'type': type, ...fields})}',
      );
      if (log == null) {
        e2eEvents().emit(type, fields);
      }
    };
  }

  /// The error without any URL's query, which is where a secret would be, and
  /// short enough for a platform log not to cut the event's line.
  static String _short(Object? error) {
    final text = redactQueries(error);
    return text.length <= 200 ? text : text.substring(0, 200);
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

  /// One attempt on its own inner client, bounded by [bound].
  Future<http.StreamedResponse> _sendOnce(
    http.BaseRequest request,
    Duration bound,
    _Attempt state,
  ) async {
    final inner = _innerFactory(() => state.phase = 'awaiting_headers');
    // clock's, like the retry schedule.
    final took = clock.stopwatch()..start();
    Future<http.StreamedResponse> sendAndBuffer() async {
      final response = await inner.send(request);
      state.phase = 'reading_body';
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
        bound,
        onTimeout: () {
          // Closing aborts the in-flight request. Its own error then goes to
          // the future that timeout() already listens to and drops.
          inner.close();
          throw ConformanceHttpTimeoutException(
            request.method,
            request.url,
            bound,
            elapsed: took.elapsed,
            phase: state.phase,
          );
        },
      );
    } finally {
      inner.close();
    }
  }
}

/// How far one attempt got.
class _Attempt {
  String phase = initialAttemptPhase;
}
