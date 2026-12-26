@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// Undoes flutter_test's fake [HttpClient] so a test can use real sockets.
class _RealSockets extends HttpOverrides {}

// On GitHub-hosted macOS runners a conformance manager's request sometimes
// hangs for 100 to 140 s before failing, so the test sat for two minutes and
// then reported only "Couldn't fetch the discoveryDocument". These tests pin
// that every request is bounded, that the bound covers the body as well as
// the headers, that nothing is retried unless maxAttempts asks for it, and
// that no connection is shared between requests or attempts.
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

  // Main run 51487873696 (ios light, hosted macos-26): Basic RP's discovery GET
  // got no response in 45 s and the plan failed with "Couldn't fetch the
  // discoveryDocument". A minute later, in the next test's fresh app process,
  // the harness's first Dio call (GET api/server) stalled for 78 s, closed
  // with "Connection closed before full header was received", and passed on
  // its retry. Both were fresh connections. The manager's GETs now get the
  // same bounded retry the harness's own GETs have.
  group('with maxAttempts', () {
    final discovery = utf8.encode('{"issuer":"x"}');

    http.StreamedResponse ok(http.BaseRequest request) =>
        http.StreamedResponse(Stream.value(discovery), 200, request: request);

    test('a GET that stalls is sent again on a new connection', () async {
      final inners = <_FakeInner>[];
      final logs = <String>[];
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 100),
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: logs.add,
        innerFactory: () {
          // The first attempt never answers; the second does.
          final inner = _FakeInner(
            inners.isEmpty
                ? (_) => Completer<http.StreamedResponse>().future
                : (request) async => ok(request),
          );
          inners.add(inner);
          return inner;
        },
      );

      final response = await client.get(url);

      expect(response.statusCode, 200);
      expect(response.body, '{"issuer":"x"}');
      expect(inners, hasLength(2), reason: 'each attempt gets its own client');
      expect(inners.every((i) => i.sends == 1 && i.closed), isTrue);
      expect(logs, [
        allOf(
          startsWith('[e2e] retry GET $url'),
          contains('ConformanceHttpTimeoutException'),
          contains('attempt 1/3'),
        ),
      ]);
    });

    test(
      'a GET whose connection closes before the headers is sent again',
      () async {
        final inners = <_FakeInner>[];
        final client = ConformanceHttpClient(
          maxAttempts: 3,
          retryDelay: Duration.zero,
          log: (_) {},
          innerFactory: () {
            final inner = _FakeInner(
              inners.isEmpty
                  ? (_) async => throw http.ClientException(
                      'Connection closed before full header was received',
                      url,
                    )
                  : (request) async => ok(request),
            );
            inners.add(inner);
            return inner;
          },
        );

        final response = await client.get(url, headers: {'x-probe': '1'});

        expect(response.statusCode, 200);
        expect(inners, hasLength(2));
        expect(inners.every((i) => i.sends == 1 && i.closed), isTrue);
      },
    );

    test('the retried request is a copy of the original', () async {
      final seen = <http.BaseRequest>[];
      var first = true;
      final client = ConformanceHttpClient(
        maxAttempts: 2,
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: () => _FakeInner((request) async {
          seen.add(request);
          if (first) {
            first = false;
            throw http.ClientException('reset', url);
          }
          return ok(request);
        }),
      );

      final original = http.Request('GET', url)
        ..headers['accept'] = 'application/json'
        ..followRedirects = false;
      await client.send(original);

      expect(seen, hasLength(2));
      expect(identical(seen[0], seen[1]), isFalse);
      final retried = seen[1] as http.Request;
      expect(retried.method, 'GET');
      expect(retried.url, url);
      expect(retried.headers, original.headers);
      expect(retried.followRedirects, isFalse);
    });

    test('over a real socket: the server drops the connection twice, then '
        'answers', () async {
      // The suite's side of the failure seen in CI: a connection accepted
      // and then closed with no response, which dart:io reports as
      // "Connection closed before full header was received".
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var hits = 0;
      server.listen((request) async {
        hits++;
        if (hits < 3) {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.destroy();
          return;
        }
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"issuer":"x"}');
        await request.response.close();
      });
      final logs = <String>[];
      final client = ConformanceHttpClient(
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: logs.add,
      );
      final local = Uri.parse(
        'http://127.0.0.1:${server.port}/.well-known/openid-configuration',
      );

      // flutter_test's binding answers every dart:io request with a 400;
      // this test needs real sockets.
      final response = await HttpOverrides.runWithHttpOverrides(
        () => client.get(local),
        _RealSockets(),
      );

      expect(response.statusCode, 200);
      expect(response.body, '{"issuer":"x"}');
      expect(hits, 3);
      expect(logs, hasLength(2));
      expect(
        logs.first,
        contains('Connection closed before full header was received'),
      );
    });

    test('gives up after maxAttempts with the last error', () async {
      final inners = <_FakeInner>[];
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 50),
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: () {
          final inner = _FakeInner(
            (_) => Completer<http.StreamedResponse>().future,
          );
          inners.add(inner);
          return inner;
        },
      );

      await expectLater(
        client.get(url),
        throwsA(isA<ConformanceHttpTimeoutException>()),
      );
      expect(inners, hasLength(3));
      expect(inners.every((i) => i.sends == 1 && i.closed), isTrue);
    });

    test('a POST is never sent twice', () async {
      // A token request redeems a one-time authorization code; a connection
      // error can follow a request the server already acted on.
      final inner = _FakeInner(
        (_) async => throw http.ClientException(
          'Connection closed before full header was received',
          url,
        ),
      );
      final client = ConformanceHttpClient(
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: () => inner,
      );

      await expectLater(
        client.post(url, body: {'grant_type': 'authorization_code'}),
        throwsA(isA<http.ClientException>()),
      );
      expect(inner.sends, 1);
    });

    test('an HTTP error response is returned, not retried', () async {
      final inners = <_FakeInner>[];
      final client = ConformanceHttpClient(
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: () {
          final inner = _FakeInner(
            (request) async => http.StreamedResponse(
              Stream.value(utf8.encode('down')),
              503,
              request: request,
            ),
          );
          inners.add(inner);
          return inner;
        },
      );

      final response = await client.get(url);

      expect(response.statusCode, 503);
      expect(inners, hasLength(1));
    });

    test('an error that is not a transport failure is not retried', () async {
      final inner = _FakeInner((_) async => throw StateError('bug'));
      final client = ConformanceHttpClient(
        maxAttempts: 3,
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: () => inner,
      );

      await expectLater(client.get(url), throwsA(isA<StateError>()));
      expect(inner.sends, 1);
    });
  });

  testWidgets('conformance managers retry their GETs', (tester) async {
    final manager = conformanceManager(
      'https://www.certification.openid.net/test/abc/',
      clientId: 'client',
      clientSecret: 'secret',
      redirectUri: Uri.parse('com.example.app:/oauthredirect'),
    );
    final client = manager.httpClient! as ConformanceHttpClient;
    expect(client.maxAttempts, conformanceManagerRequestAttempts);
    expect(conformanceManagerRequestAttempts, 3);
  });
}
