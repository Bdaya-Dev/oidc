import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';

/// Bounds every request sent through it at [timeout], headers and body.
///
/// The manager wraps its client in this only when
/// [OidcUserManagerSettings.httpTimeout] is set.
///
/// With no [inner] client, every request gets its own `http.Client`, closed
/// when the request ends, which is what the manager does without a timeout.
/// When the bound is hit, that client is closed, which cancels the request.
///
/// With an [inner] client (the app's `httpClient`), the request is sent as an
/// [http.Abortable] request and aborted when the bound is hit. Clients that
/// support aborting (`IOClient` and `BrowserClient` from package:http do)
/// cancel it; with a client that does not, the manager still stops waiting,
/// but the request may keep running inside that client. The app's client is
/// never closed.
///
/// Either way the call fails with [OidcHttpTimeoutException].
class OidcTimeoutHttpClient extends http.BaseClient {
  /// Creates a client that bounds each request at [timeout].
  OidcTimeoutHttpClient({
    required this.timeout,
    this.inner,
    this.maxResponseBytes,
  });

  /// The bound on each request.
  final Duration timeout;

  /// The app's own client, or `null` to use a fresh client per request.
  final http.Client? inner;

  /// The largest response body that is read, or `null` for no limit. A larger
  /// body stops being read and fails with a [JoseException], which the retry
  /// client does not retry.
  final int? maxResponseBytes;

  /// [url] with only scheme, host, port and path, for messages.
  static String _printable(Uri url) => Uri(
    scheme: url.scheme,
    host: url.host,
    port: url.hasPort ? url.port : null,
    path: url.path,
  ).toString();

  Future<List<int>> _readBody(http.StreamedResponse response, Uri uri) async {
    final limit = maxResponseBytes;
    if (limit == null) {
      return response.stream.toBytes();
    }
    final body = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      body.add(chunk);
      if (body.length > limit) {
        throw JoseException(
          'The response from ${_printable(uri)} is larger than $limit '
          'bytes.',
        );
      }
    }
    return body.takeBytes();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final owned = inner == null;
    final client = inner ?? http.Client();
    final abort = Completer<void>();
    final toSend = _abortable(request, abort.future);

    Future<http.StreamedResponse> sendAndRead() async {
      final response = await client.send(toSend);
      // Read the body inside the bound, so a body that stalls after the
      // headers also times out.
      final body = await _readBody(response, request.url);
      final url = response is http.BaseResponseWithUrl
          ? (response as http.BaseResponseWithUrl).url
          : null;
      final buffered = http.StreamedResponse(
        http.ByteStream.fromBytes(body),
        response.statusCode,
        contentLength: body.length,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
      // Keep where the response came from: the JWKS loader checks it.
      return url == null ? buffered : _ResponseWithUrl(buffered, url);
    }

    try {
      return await sendAndRead().timeout(
        timeout,
        onTimeout: () {
          // Cancel the request. Its own error (RequestAbortedException or a
          // ClientException from the closed client) goes to the future that
          // timeout() already listens to, and is dropped there.
          abort.complete();
          if (owned) {
            client.close();
          }
          throw OidcHttpTimeoutException(
            method: request.method,
            uri: request.url,
            timeout: timeout,
          );
        },
      );
    } finally {
      if (owned) {
        client.close();
      }
    }
  }

  /// The app's client belongs to the app, so closing this wrapper leaves it
  /// open.
  @override
  void close() {}

  /// Copies a plain [http.Request] into an [http.AbortableRequest] tied to
  /// [trigger]. Any other request type is sent as it is; the manager only
  /// sends plain requests.
  static http.BaseRequest _abortable(
    http.BaseRequest request,
    Future<void> trigger,
  ) {
    if (request is! http.Request || request is http.Abortable) {
      return request;
    }
    final copy =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: trigger,
          )
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection
          ..headers.addAll(request.headers);
    if (request.bodyBytes.isNotEmpty) {
      copy.bodyBytes = request.bodyBytes;
    }
    return copy;
  }
}

class _ResponseWithUrl extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _ResponseWithUrl(http.StreamedResponse response, this.url)
    : super(
        response.stream,
        response.statusCode,
        contentLength: response.contentLength,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );

  @override
  final Uri url;
}
