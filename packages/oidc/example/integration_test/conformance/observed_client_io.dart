import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Where an attempt is before anything is heard from it.
const initialAttemptPhase = 'connecting';

/// A new client with its own connections that calls [onConnected] once its
/// request has one (TCP, and TLS for https), so a failed attempt can say
/// whether it died before or after that.
http.Client createObservedClient(void Function() onConnected) =>
    IOClient(_ObservedHttpClient(HttpClient(), onConnected));

/// The part of [HttpClient] that [IOClient] uses, watched.
class _ObservedHttpClient implements HttpClient {
  _ObservedHttpClient(this._inner, this._onConnected);

  final HttpClient _inner;
  final void Function() _onConnected;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _inner.openUrl(method, url);
    _onConnected();
    return request;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
