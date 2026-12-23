@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../integration_test/conformance/http_client.dart';
import '../integration_test/conformance/manager.dart';

/// An inner client that records how it was used and answers with [onSend].
class _FakeInner extends http.BaseClient {
  _FakeInner(this.onSend);

  final Future<http.StreamedResponse> Function(http.BaseRequest) onSend;
  int sends = 0;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    return onSend(request);
  }

  @override
  void close() => closed = true;
}

// On GitHub-hosted macOS runners a conformance manager's request sometimes
// hangs for 100 to 140 s before failing, so the test sat for two minutes and
// then reported only "Couldn't fetch the discoveryDocument". These tests pin
// that every request is bounded, that the bound covers the body as well as
// the headers, that nothing is retried, and that no connection is shared
// between requests.
void main() {
  final url = Uri.parse(
    'https://www.certification.openid.net/test/abc/.well-known/openid-configuration',
  );

  test('passes a response through and closes its inner client', () async {
    final inners = <_FakeInner>[];
    final client = ConformanceHttpClient(
      innerFactory: () {
        final inner = _FakeInner(
          (request) async => http.StreamedResponse(
            Stream.value(utf8.encode('{"issuer":"x"}')),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          ),
        );
        inners.add(inner);
        return inner;
      },
    );

    final first = await client.get(url);
    final second = await client.get(url);

    expect(first.statusCode, 200);
    expect(first.body, '{"issuer":"x"}');
    expect(first.headers['content-type'], 'application/json');
    expect(second.body, '{"issuer":"x"}');
    // One fresh inner client per request, each closed when its request ended.
    expect(inners, hasLength(2));
    expect(inners.every((i) => i.sends == 1 && i.closed), isTrue);
  });

  test('fails with a named timeout when no headers arrive', () async {
    final inner = _FakeInner((_) => Completer<http.StreamedResponse>().future);
    final client = ConformanceHttpClient(
      timeout: const Duration(milliseconds: 100),
      innerFactory: () => inner,
    );

    final sw = Stopwatch()..start();
    await expectLater(
      client.get(url),
      throwsA(
        isA<ConformanceHttpTimeoutException>().having(
          (e) => e.toString(),
          'toString',
          allOf(contains('GET'), contains(url.toString())),
        ),
      ),
    );
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    expect(inner.closed, isTrue, reason: 'closing aborts the hung request');
    expect(inner.sends, 1, reason: 'a timed-out request is not retried');
  });

  test('the timeout also covers a body that never finishes', () async {
    final inner = _FakeInner(
      (request) async => http.StreamedResponse(
        // Headers arrive, then the body stalls forever.
        StreamController<List<int>>().stream,
        200,
        request: request,
      ),
    );
    final client = ConformanceHttpClient(
      timeout: const Duration(milliseconds: 100),
      innerFactory: () => inner,
    );

    await expectLater(
      client.get(url),
      throwsA(isA<ConformanceHttpTimeoutException>()),
    );
    expect(inner.closed, isTrue);
  });

  test(
    'a transport error passes through unchanged and is not retried',
    () async {
      final inner = _FakeInner(
        (_) async => throw http.ClientException(
          'Connection closed before full header was received',
          url,
        ),
      );
      final client = ConformanceHttpClient(innerFactory: () => inner);

      await expectLater(
        client.get(url),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            'Connection closed before full header was received',
          ),
        ),
      );
      expect(inner.sends, 1);
      expect(inner.closed, isTrue);
    },
  );

  testWidgets('conformance managers use the bounded client', (tester) async {
    final manager = conformanceManager(
      'https://www.certification.openid.net/test/abc/',
      clientId: 'client',
      clientSecret: 'secret',
      redirectUri: Uri.parse('com.example.app:/oauthredirect'),
    );
    expect(manager.httpClient, isA<ConformanceHttpClient>());
  });
}
