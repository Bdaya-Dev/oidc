@TestOn('vm')
library;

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

Future<Future<Uri?>> _start(
  int port, {
  String? state,
  String? ownerId,
}) async {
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
  group('cancelOwner', () {
    test('completes only that owner\'s flow with null', () async {
      final port = await _freePort();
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
      final port = await _freePort();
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
      final port = await _freePort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      expect(OidcLoopbackListener.cancelOwner('nobody'), 0);
      expect(OidcLoopbackListener.cancelAll(), 1);
      expect(await a, isNull);
    });

    test('a settled flow is no longer cancellable', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A', ownerId: 'm1');
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=1'));
      await a;
      expect(OidcLoopbackListener.cancelOwner('m1'), 0);
    });
  });

  group('cancelAll', () {
    test('cancels every owner and anonymous flows', () async {
      final port = await _freePort();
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
}
