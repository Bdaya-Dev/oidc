@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_test_support/oidc_test_support.dart';
import 'package:test/test.dart';

Future<bool> _isListening(int port) async {
  try {
    final s = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(milliseconds: 500),
    );
    s.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

Future<Future<Uri?>> _start(int port, {String? state, String? ownerId}) async {
  final c = Completer<HttpServer>();
  final f = OidcLoopbackListener(
    port: port,
    state: state,
    ownerId: ownerId,
  ).listenForSingleResponse(serverCompleter: c);
  unawaited(f.then<void>((_) {}, onError: (_) {}));
  await c.future;
  return f;
}

void main() {
  group('cancel (instance)', () {
    test(
      'ends only its own flow, not a newer one from the same owner',
      () async {
        final port = await freeLoopbackPort();
        final stale = OidcLoopbackListener(
          port: port,
          state: 'A',
          ownerId: 'm1',
        );
        final aServer = Completer<HttpServer>();
        final a = stale.listenForSingleResponse(serverCompleter: aServer);
        unawaited(a.then<void>((_) {}, onError: (_) {}));
        await aServer.future;
        // The retry replaces A, as the owner rule says.
        final b = await _start(port, state: 'B', ownerId: 'm1');
        expect(await a, isNull);

        stale.cancel();

        expect(await _isListening(port), isTrue);
        final res = await http.get(
          Uri.parse('http://127.0.0.1:$port/?code=c&state=B'),
        );
        expect(res.statusCode, 200);
        expect((await b)!.queryParameters['code'], 'c');
      },
    );

    test('returns false once the flow has ended with its redirect', () async {
      final port = await freeLoopbackPort();
      final l = OidcLoopbackListener(port: port, state: 'A');
      final c = Completer<HttpServer>();
      final f = l.listenForSingleResponse(serverCompleter: c);
      await c.future;
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=c&state=A'));

      expect((await f)!.queryParameters['code'], 'c');
      expect(l.cancel(), isFalse);
    });

    test('one instance running two flows: cancel reaches the newest and '
        'stays reachable after the older one ends', () async {
      final l = OidcLoopbackListener();
      final cA = Completer<HttpServer>();
      final cB = Completer<HttpServer>();
      final a = l.listenForSingleResponse(serverCompleter: cA);
      final b = l.listenForSingleResponse(serverCompleter: cB);
      final portA = (await cA.future).port;
      await cB.future;

      await http.get(Uri.parse('http://127.0.0.1:$portA/?code=a'));
      expect((await a)!.queryParameters['code'], 'a');

      // The older flow ending must not unregister the newer one.
      expect(l.cancel(), isTrue);
      expect(await b, isNull);
    });

    test('frees the port when it was the last flow', () async {
      final port = await freeLoopbackPort();
      final l = OidcLoopbackListener(port: port, state: 'A');
      final c = Completer<HttpServer>();
      final f = l.listenForSingleResponse(serverCompleter: c);
      await c.future;
      l.cancel();
      expect(await f, isNull);
      expect(await _isListening(port), isFalse);
    });
  });

  group('cancelOwner', () {
    test("completes only that owner's flow with null", () async {
      final port = await freeLoopbackPort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      final b = await _start(port, state: 'B', ownerId: 'm2');
      expect(OidcLoopbackListener.cancelOwner('m1'), 1);
      expect(await a, isNull);
      // m2 is untouched and the shared server stays up for it.
      expect(await _isListening(port), isTrue);
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=B&code=ok'));
      expect((await b)!.queryParameters['code'], 'ok');
    });

    test('closes the server when it was the last flow', () async {
      final port = await freeLoopbackPort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      OidcLoopbackListener.cancelOwner('m1');
      expect(await a, isNull);
      expect(await _isListening(port), isFalse);
    });

    test('works for ephemeral-port flows too', () async {
      final a = await _start(0, ownerId: 'm1');
      OidcLoopbackListener.cancelOwner('m1');
      expect(await a, isNull);
    });

    test('unknown owner cancels nothing', () async {
      final port = await freeLoopbackPort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      expect(OidcLoopbackListener.cancelOwner('nobody'), 0);
      expect(OidcLoopbackListener.cancelAll(), 1);
      expect(await a, isNull);
    });

    test('a settled flow is no longer cancellable', () async {
      final port = await freeLoopbackPort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=1'));
      await a;
      expect(OidcLoopbackListener.cancelOwner('m1'), 0);
    });
  });

  group('cancelAll', () {
    test('cancels every owner and anonymous flows', () async {
      final port = await freeLoopbackPort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      final b = await _start(port, state: 'B', ownerId: 'm2');
      final c = await _start(port, state: 'C');
      expect(OidcLoopbackListener.cancelAll(), 3);
      expect(await a, isNull);
      expect(await b, isNull);
      expect(await c, isNull);
      expect(await _isListening(port), isFalse);
    });
  });

  group('same owner starts again', () {
    test(
      'on port 0 the earlier flow completes with null and its server closes',
      () async {
        final c1 = Completer<HttpServer>();
        final first = OidcLoopbackListener(
          ownerId: 'm1',
        ).listenForSingleResponse(serverCompleter: c1);
        unawaited(first.then<void>((_) {}, onError: (_) {}));
        final firstServer = await c1.future;
        final second = await _start(0, ownerId: 'm1');
        expect(await first, isNull);
        // Asked of the server object, not of its port number: `second` also
        // binds port 0 and can be given the port `first` has just released.
        expect(() => firstServer.port, throwsA(isA<HttpException>()));
        OidcLoopbackListener.cancelAll();
        expect(await second, isNull);
      },
    );

    test('a different owner on port 0 is left alone', () async {
      final a = await _start(0, ownerId: 'm1');
      final b = await _start(0, ownerId: 'm2');
      var aDone = false;
      unawaited(a.then((_) => aDone = true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(aDone, isFalse);
      OidcLoopbackListener.cancelAll();
      expect(await a, isNull);
      expect(await b, isNull);
    });

    test('across ports: a fixed-port retry replaces the port 0 flow', () async {
      final port = await freeLoopbackPort();
      final first = await _start(0, ownerId: 'm1');
      final second = await _start(port, state: 'B', ownerId: 'm1');
      expect(await first, isNull);
      OidcLoopbackListener.cancelAll();
      expect(await second, isNull);
    });
  });
}
