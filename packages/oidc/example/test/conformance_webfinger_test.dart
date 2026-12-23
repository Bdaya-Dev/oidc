@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../integration_test/conformance/http_client.dart';
import '../integration_test/conformance/webfinger.dart';

/// An inner client that records how it was used and answers with [onSend].
class _FakeInner extends http.BaseClient {
  _FakeInner(this.onSend);

  final Future<http.StreamedResponse> Function(http.BaseRequest) onSend;
  final requests = <Uri>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request.url);
    return onSend(request);
  }

  @override
  void close() => closed = true;
}

// The conformance harness resolves the issuer for the two WebFinger modules
// before any manager exists. It used to call the library with the default
// client and an outer `.timeout(30s)`, which abandons the request without
// aborting it: the socket kept running after the harness had given up. These
// tests pin that the lookup goes through the supplied client, that a hang
// ends in ConformanceHttpTimeoutException, and that the request is aborted.
void main() {
  const identifier = 'acct:alice@example.com';

  test('resolves the issuer from a JRD answered through the client', () async {
    final inners = <_FakeInner>[];
    final client = ConformanceHttpClient(
      innerFactory: () {
        final inner = _FakeInner(
          (request) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'subject': identifier,
                  'links': [
                    {
                      'rel': 'http://openid.net/specs/connect/1.0/issuer',
                      'href': 'https://issuer.example.com/abc',
                    },
                  ],
                }),
              ),
            ),
            200,
            headers: {'content-type': 'application/jrd+json'},
            request: request,
          ),
        );
        inners.add(inner);
        return inner;
      },
    );
    addTearDown(client.close);

    final issuer = await resolveIssuerViaWebFinger(identifier, client: client);

    expect(issuer, Uri.parse('https://issuer.example.com/abc'));
    expect(inners, hasLength(1), reason: 'the lookup went through the client');
    expect(inners.single.requests.single.host, 'example.com');
    expect(inners.single.requests.single.path, '/.well-known/webfinger');
    expect(inners.single.closed, isTrue);
  });

  test(
    'a lookup that never answers fails with ConformanceHttpTimeoutException '
    'and aborts the request',
    () async {
      final inners = <_FakeInner>[];
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 100),
        innerFactory: () {
          // Never answers: only close() can end this request.
          final inner = _FakeInner(
            (_) => Completer<http.StreamedResponse>().future,
          );
          inners.add(inner);
          return inner;
        },
      );
      addTearDown(client.close);

      final stopwatch = Stopwatch()..start();
      await expectLater(
        resolveIssuerViaWebFinger(identifier, client: client),
        throwsA(
          isA<ConformanceHttpTimeoutException>()
              .having((e) => e.url.host, 'url.host', 'example.com')
              .having((e) => e.method, 'method', 'GET'),
        ),
      );

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(inners, hasLength(1));
      expect(
        inners.single.closed,
        isTrue,
        reason: 'the timed-out request must be aborted, not abandoned',
      );
      expect(inners.single.requests, hasLength(1), reason: 'never retried');
    },
  );
}
