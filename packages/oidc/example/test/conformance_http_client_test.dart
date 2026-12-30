@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../integration_test/conformance/http_client.dart';
import '../integration_test/conformance/manager.dart';
import '../tool/conformance_http.dart';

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

/// The event on an attempt's line.
Map<String, dynamic> _event(String line) {
  expect(line, startsWith('$conformanceEventMarker '));
  return jsonDecode(line.substring(conformanceEventMarker.length + 1))
      as Map<String, dynamic>;
}

// On GitHub-hosted macOS runners a conformance manager's request sometimes
// hangs for 100 to 140 s before failing, so the test sat for two minutes and
// then reported only "Couldn't fetch the discoveryDocument". These tests pin
// that every request is bounded, that the bound covers the body as well as
// the headers, that nothing is retried unless a retryBudget asks for it, and
// that no connection is shared between requests or attempts.
void main() {
  final url = Uri.parse(
    'https://www.certification.openid.net/test/abc/.well-known/openid-configuration',
  );

  test('passes a response through and closes its inner client', () async {
    final inners = <_FakeInner>[];
    final client = ConformanceHttpClient(
      innerFactory: (_) {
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
      innerFactory: (_) => inner,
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
      innerFactory: (_) => inner,
    );

    await expectLater(
      client.get(url),
      throwsA(isA<ConformanceHttpTimeoutException>()),
    );
    expect(inner.closed, isTrue);
  });

  test(
    'a timeout carries how long the attempt ran and how far it got',
    () async {
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 100),
        innerFactory: (onConnected) {
          onConnected();
          return _FakeInner((_) => Completer<http.StreamedResponse>().future);
        },
      );

      await expectLater(
        client.post(url),
        throwsA(
          isA<ConformanceHttpTimeoutException>()
              .having((e) => e.method, 'method', 'POST')
              .having((e) => e.url, 'url', url)
              .having((e) => e.phase, 'phase', 'awaiting_headers')
              .having(
                (e) => e.elapsed,
                'elapsed',
                greaterThanOrEqualTo(const Duration(milliseconds: 90)),
              ),
        ),
      );
    },
  );

  test(
    'a transport error passes through unchanged and is not retried',
    () async {
      final inner = _FakeInner(
        (_) async => throw http.ClientException(
          'Connection closed before full header was received',
          url,
        ),
      );
      final client = ConformanceHttpClient(innerFactory: (_) => inner);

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
  group('with a retry budget', () {
    final discovery = utf8.encode('{"issuer":"x"}');

    http.StreamedResponse ok(http.BaseRequest request) =>
        http.StreamedResponse(Stream.value(discovery), 200, request: request);

    test('a GET that stalls is sent again on a new connection', () async {
      final inners = <_FakeInner>[];
      final logs = <String>[];
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 100),
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: logs.add,
        innerFactory: (_) {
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
      expect(
        [for (final e in logs.map(_event)) (e['attempt'], e['outcome'])],
        [(1, 'timeout'), (2, 'response')],
      );
    });

    test(
      'a GET whose connection closes before the headers is sent again',
      () async {
        final inners = <_FakeInner>[];
        final client = ConformanceHttpClient(
          retryBudget: const Duration(minutes: 1),
          retryDelay: Duration.zero,
          log: (_) {},
          innerFactory: (_) {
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
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: (_) => _FakeInner((request) async {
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
        retryBudget: const Duration(minutes: 1),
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
      expect(logs, hasLength(3));
      expect(
        logs.first,
        contains('Connection closed before full header was received'),
      );
    });

    test('keeps going past three attempts while the budget lasts', () async {
      var sends = 0;
      final client = ConformanceHttpClient(
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: (_) => _FakeInner((request) async {
          if (++sends < 6) {
            throw http.ClientException('Connection reset', url);
          }
          return http.StreamedResponse(
            const Stream.empty(),
            200,
            request: request,
          );
        }),
      );

      expect((await client.get(url)).statusCode, 200);
      expect(sends, 6);
    });

    test('20 s attempts, delays of 1, 2, 4, 8 then 10 s, and no attempt that '
        'would start after 5 minutes', () {
      fakeAsync((async) {
        final starts = <int>[];
        final ends = <int>[];
        final inners = <_FakeInner>[];
        final client = ConformanceHttpClient(
          retryableTimeout: conformanceAttemptTimeout,
          retryBudget: conformanceRetryBudget,
          log: (_) => ends.add(async.elapsed.inSeconds),
          innerFactory: (_) {
            starts.add(async.elapsed.inSeconds);
            final inner = _FakeInner(
              (_) => Completer<http.StreamedResponse>().future,
            );
            inners.add(inner);
            return inner;
          },
        );
        Object? error;
        unawaited(
          client.get(url).then<void>((_) {}, onError: (Object e) => error = e),
        );

        async.elapse(const Duration(minutes: 10));

        expect(starts, [0, 21, 43, 67, 95, 125, 155, 185, 215, 245, 275]);
        expect(ends, [for (final start in starts) start + 20]);
        expect(error, isA<ConformanceHttpTimeoutException>());
        expect(inners.every((i) => i.sends == 1 && i.closed), isTrue);
      });
    });

    test('an event never carries a query, not even in the error', () async {
      final secret = url.replace(query: 'secret=s');
      final lines = <String>[];
      var sends = 0;
      final client = ConformanceHttpClient(
        retryableTimeout: const Duration(milliseconds: 50),
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: lines.add,
        innerFactory: (_) => _FakeInner((request) async {
          if (++sends == 1) {
            throw http.ClientException('Connection reset', secret);
          }
          if (sends == 2) {
            return Completer<http.StreamedResponse>().future;
          }
          return http.StreamedResponse(
            const Stream.empty(),
            200,
            request: request,
          );
        }),
      );

      await client.get(secret);

      expect(lines, hasLength(3));
      expect(lines.join(), isNot(contains('secret')));
      expect(
        '${ConformanceHttpTimeoutException('GET', secret, Duration.zero, elapsed: Duration.zero)}',
        isNot(contains('secret')),
      );
      expect(_event(lines[0])['error'], contains('Connection reset'));
      expect(_event(lines[1])['error'], contains(url.path));
    });

    test('a request sent once has its own, longer bound', () async {
      final client = ConformanceHttpClient(
        timeout: const Duration(milliseconds: 500),
        retryableTimeout: const Duration(milliseconds: 20),
        retryBudget: const Duration(minutes: 1),
        innerFactory: (_) => _FakeInner((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return http.StreamedResponse(
            const Stream.empty(),
            200,
            request: request,
          );
        }),
      );

      expect((await client.post(url)).statusCode, 200);
    });

    test('over a real socket: no request or attempt arrives on an earlier '
        "one's connection", () async {
      // A kept-alive connection that has gone silent (a NAT dropping it, say)
      // must not carry a later request or attempt.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final ports = <int>[];
      server.listen((request) async {
        ports.add(request.connectionInfo!.remotePort);
        if (ports.length == 2) {
          return; // never answered, connection left open
        }
        request.response.write('ok');
        await request.response.close();
      });
      final events = <Map<String, dynamic>>[];
      final client = ConformanceHttpClient(
        retryableTimeout: const Duration(seconds: 1),
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (line) => events.add(_event(line)),
      );

      final url = Uri.parse('http://127.0.0.1:${server.port}/jwks?secret=s');
      final bodies = await HttpOverrides.runWithHttpOverrides(
        () async => [
          (await client.get(url)).body,
          (await client.get(url)).body,
        ],
        _RealSockets(),
      );

      expect(bodies, ['ok', 'ok']);
      expect(ports.toSet(), hasLength(3), reason: 'ports: $ports');
      expect(
        [for (final e in events) (e['attempt'], e['outcome'], e['phase'])],
        [
          (1, 'response', 'reading_body'),
          (1, 'timeout', 'awaiting_headers'),
          (2, 'response', 'reading_body'),
        ],
      );
      expect(events[1]['request'], events[2]['request']);
      expect(events[0]['request'], isNot(events[1]['request']));
      expect(events[1]['elapsed_ms'], greaterThanOrEqualTo(1000));
      expect(events[2]['status'], 200);
      expect(events[0]['url'], 'http://127.0.0.1:${server.port}/jwks');
    });

    test('over a real socket: an attempt that never finishes TLS is reported '
        'as still connecting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = <Socket>[];
      addTearDown(() async {
        for (final socket in accepted) {
          socket.destroy();
        }
        await server.close();
      });
      server.listen(accepted.add);
      final events = <Map<String, dynamic>>[];
      final client = ConformanceHttpClient(
        retryableTimeout: const Duration(seconds: 1),
        retryBudget: const Duration(milliseconds: 1),
        log: (line) => events.add(_event(line)),
      );

      await HttpOverrides.runWithHttpOverrides(
        () => expectLater(
          client.get(Uri.parse('https://127.0.0.1:${server.port}/')),
          throwsA(isA<ConformanceHttpTimeoutException>()),
        ),
        _RealSockets(),
      );

      expect(events.single['phase'], 'connecting');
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
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: (_) => inner,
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
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: (_) {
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
        retryBudget: const Duration(minutes: 1),
        retryDelay: Duration.zero,
        log: (_) {},
        innerFactory: (_) => inner,
      );

      await expectLater(client.get(url), throwsA(isA<StateError>()));
      expect(inner.sends, 1);
    });
  });

  test("the report tool sees a hole in the client's own numbering", () async {
    final lines = <String>[];
    final client = ConformanceHttpClient(
      retryBudget: const Duration(seconds: 5),
      innerFactory: (_) => _FakeInner(
        (_) async => http.StreamedResponse(const Stream.empty(), 200),
      ),
      log: lines.add,
    );
    for (var i = 0; i < 3; i++) {
      await client.get(url);
    }
    // This client's numbers start wherever the earlier tests left them, so
    // only the holes between its own requests are looked at.
    final ids = extractAttempts([
      lines.join('\n'),
    ]).map((a) => a['request']).toList();
    List<Object?> between(List<Object?> ids) => [
      for (final hole in missingRequests(ids))
        if (hole['after'] != null) hole['count'],
    ];

    expect(ids, hasLength(3));
    expect(between(ids), isEmpty);
    expect(between([ids.first, ids.last]), [1]);
  });

  testWidgets('conformance managers retry their GETs on a time budget', (
    tester,
  ) async {
    final manager = conformanceManager(
      'https://www.certification.openid.net/test/abc/',
      clientId: 'client',
      clientSecret: 'secret',
      redirectUri: Uri.parse('com.example.app:/oauthredirect'),
    );
    final client = manager.httpClient! as ConformanceHttpClient;
    expect(client.retryableTimeout, const Duration(seconds: 20));
    expect(client.retryBudget, const Duration(minutes: 5));
    expect(client.timeout, conformanceRequestTimeout);
  });
}
