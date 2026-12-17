@TestOn('vm')
library;

// ignore_for_file: prefer_const_constructors

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:test/test.dart';

Future<int> _freePort() async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

Uri _uri(int port, String query) =>
    Uri.parse('http://127.0.0.1:$port/cb?$query');

void main() {
  group('same fixed port', () {
    test('second flow binds only after the first resolves', () async {
      final port = await _freePort();
      final first = Completer<HttpServer>();
      final second = Completer<HttpServer>();
      final r1 = OidcLoopbackListener(
        port: port,
      ).listenForSingleResponse(serverCompleter: first);
      final r2 = OidcLoopbackListener(
        port: port,
      ).listenForSingleResponse(serverCompleter: second);

      await first.future;
      var secondBound = false;
      unawaited(second.future.then((_) => secondBound = true));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(secondBound, isFalse);

      await http.get(_uri(port, 'code=one'));
      expect((await r1)!.queryParameters['code'], 'one');

      await second.future;
      await http.get(_uri(port, 'code=two'));
      expect((await r2)!.queryParameters['code'], 'two');
    });

    test('is FIFO across three flows', () async {
      final port = await _freePort();
      final order = <int>[];
      final futures = <Future<Uri?>>[];
      for (var i = 0; i < 3; i++) {
        final c = Completer<HttpServer>();
        unawaited(c.future.then((_) => order.add(i)));
        futures.add(
          OidcLoopbackListener(
            port: port,
          ).listenForSingleResponse(serverCompleter: c),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await http.get(_uri(port, 'code=$i'));
        expect((await futures[i])!.queryParameters['code'], '$i');
      }
      expect(order, [0, 1, 2]);
    });

    test('a timed-out first flow still lets the second bind', () async {
      final port = await _freePort();
      final r1 = OidcLoopbackListener(port: port).listenForSingleResponse(
        timeout: const Duration(milliseconds: 150),
      );
      final r1Check = expectLater(r1, throwsA(isA<TimeoutException>()));
      final c2 = Completer<HttpServer>();
      final r2 = OidcLoopbackListener(
        port: port,
      ).listenForSingleResponse(serverCompleter: c2);

      await r1Check;
      await c2.future;
      await http.get(_uri(port, 'code=two'));
      expect((await r2)!.queryParameters['code'], 'two');
    });

    test('the timeout does not count time spent queued', () async {
      final port = await _freePort();
      final c1 = Completer<HttpServer>();
      final r1 = OidcLoopbackListener(
        port: port,
      ).listenForSingleResponse(serverCompleter: c1);
      await c1.future;
      final r2 = OidcLoopbackListener(port: port).listenForSingleResponse(
        timeout: const Duration(milliseconds: 300),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await http.get(_uri(port, 'code=one'));
      await r1;
      // Bound just now; a queued-time timeout would already have fired.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await http.get(_uri(port, 'code=two'));
      expect((await r2)!.queryParameters['code'], 'two');
    });

    test('a failed bind releases the port queue for later flows', () async {
      final port = await _freePort();
      // An external listener holds the port, so every bind fails.
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      final r1 = OidcLoopbackListener(port: port).listenForSingleResponse();
      final r2 = OidcLoopbackListener(port: port).listenForSingleResponse();
      await expectLater(r1, throwsA(isA<SocketException>()));
      // r2 was not stuck behind the failed r1; it ran its own bind and failed.
      await expectLater(r2, throwsA(isA<SocketException>()));

      await blocker.close();
      final c3 = Completer<HttpServer>();
      final r3 = OidcLoopbackListener(
        port: port,
      ).listenForSingleResponse(serverCompleter: c3);
      await c3.future.timeout(const Duration(seconds: 2));
      await http.get(_uri(port, 'code=three'));
      expect((await r3)!.queryParameters['code'], 'three');
    });
  });

  test('port 0 flows run concurrently', () async {
    final c1 = Completer<HttpServer>();
    final c2 = Completer<HttpServer>();
    final r1 = OidcLoopbackListener().listenForSingleResponse(
      serverCompleter: c1,
    );
    final r2 = OidcLoopbackListener().listenForSingleResponse(
      serverCompleter: c2,
    );
    final s1 = await c1.future.timeout(const Duration(seconds: 2));
    final s2 = await c2.future.timeout(const Duration(seconds: 2));
    expect(s1.port, isNot(s2.port));
    await http.get(_uri(s2.port, 'code=b'));
    await http.get(_uri(s1.port, 'code=a'));
    expect((await r1)!.queryParameters['code'], 'a');
    expect((await r2)!.queryParameters['code'], 'b');
  });

  test('a failed bind completes serverCompleter with the bind error', () async {
    final port = await _freePort();
    final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    addTearDown(blocker.close);
    final c = Completer<HttpServer>();
    final r = OidcLoopbackListener(
      port: port,
    ).listenForSingleResponse(serverCompleter: c);
    await Future.wait([
      expectLater(
        c.future.timeout(const Duration(seconds: 2)),
        throwsA(isA<SocketException>()),
      ),
      expectLater(r, throwsA(isA<SocketException>())),
    ]);
  });
}
