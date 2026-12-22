@TestOn('vm')
library;

// ignore_for_file: prefer_const_constructors

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:test/test.dart';

Future<bool> _hasIPv6Loopback() async {
  try {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv6, 0);
    await s.close();
    return true;
  } on SocketException {
    return false;
  }
}

Future<int> _freePort() async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

Future<Future<Uri?>> _start(int port, {String? host, String? state}) async {
  final c = Completer<HttpServer>();
  final f = OidcLoopbackListener(
    port: port,
    host: host,
    state: state,
  ).listenForSingleResponse(serverCompleter: c);
  unawaited(f.then<void>((_) {}, onError: (_) {}));
  await c.future;
  return f;
}

Future<bool> _isListening(InternetAddress address, int port) async {
  try {
    final s = await Socket.connect(
      address,
      port,
      timeout: const Duration(milliseconds: 500),
    );
    s.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

void main() {
  late bool ipv6;
  setUpAll(() async => ipv6 = await _hasIPv6Loopback());

  group('host: localhost binds both loopback families', () {
    test('a request over IPv4 completes the flow', () async {
      final port = await _freePort();
      final f = await _start(port, host: 'localhost');
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=v4'));
      expect((await f)!.queryParameters['code'], 'v4');
    });

    test('a request over IPv6 completes the flow', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await _freePort();
      final f = await _start(port, host: 'localhost');
      await http.get(Uri.parse('http://[::1]:$port/?code=v6'));
      expect((await f)!.queryParameters['code'], 'v6');
    });

    test('port 0 gives the same port on both families', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final c = Completer<HttpServer>();
      final f = OidcLoopbackListener(
        host: 'localhost',
      ).listenForSingleResponse(serverCompleter: c);
      final port = (await c.future).port;
      await http.get(Uri.parse('http://[::1]:$port/?code=z'));
      expect((await f)!.queryParameters['code'], 'z');
    });

    test('shared port: state routing works across both families', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await _freePort();
      final a = await _start(port, host: 'localhost', state: 'A');
      final b = await _start(port, host: 'localhost', state: 'B');
      await http.get(Uri.parse('http://[::1]:$port/?state=B&code=bb'));
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
      expect((await b)!.queryParameters['code'], 'bb');
    });

    test('both sockets are released when the last flow ends', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await _freePort();
      final f = await _start(port, host: 'localhost');
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=x'));
      await f;
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isFalse);
      expect(await _isListening(InternetAddress.loopbackIPv6, port), isFalse);
    });

    test('IPv6 unavailable (::1 port taken): still served over IPv4', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await _freePort();
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        port,
        v6Only: true,
      );
      addTearDown(blocker.close);
      final f = await _start(port, host: 'localhost');
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=only4'));
      expect((await f)!.queryParameters['code'], 'only4');
    });
  });

  group('IP literals and the default bind a single address', () {
    for (final host in ['127.0.0.1', null]) {
      test('host $host: IPv4 only', () async {
        final port = await _freePort();
        final f = await _start(port, host: host);
        expect(await _isListening(InternetAddress.loopbackIPv4, port), isTrue);
        if (ipv6) {
          expect(
            await _isListening(InternetAddress.loopbackIPv6, port),
            isFalse,
          );
        }
        await http.get(Uri.parse('http://127.0.0.1:$port/?code=c'));
        await f;
      });
    }

    test('host ::1: IPv6 only', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await _freePort();
      final f = await _start(port, host: '::1');
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isFalse);
      await http.get(Uri.parse('http://[::1]:$port/?code=c'));
      await f;
    });
  });
}
