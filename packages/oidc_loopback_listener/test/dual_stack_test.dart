@TestOn('vm')
library;

// ignore_for_file: prefer_const_constructors

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_test_support/oidc_test_support.dart';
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

Future<Future<Uri?>> _start(
  int port, {
  String? host,
  String? state,
  String? ownerId,
  Duration? timeout,
}) async {
  final c = Completer<HttpServer>();
  final f = OidcLoopbackListener(
    port: port,
    host: host,
    state: state,
    ownerId: ownerId,
  ).listenForSingleResponse(serverCompleter: c, timeout: timeout);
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
      final port = await freeLoopbackPort();
      final f = await _start(port, host: 'localhost');
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=v4'));
      expect((await f)!.queryParameters['code'], 'v4');
    });

    test('a request over IPv6 completes the flow', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await freeLoopbackPort();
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
      final port = await freeLoopbackPort();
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
      final port = await freeLoopbackPort();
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
      final port = await freeLoopbackPort();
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
        final port = await freeLoopbackPort();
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
      final port = await freeLoopbackPort();
      final f = await _start(port, host: '::1');
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isFalse);
      await http.get(Uri.parse('http://[::1]:$port/?code=c'));
      await f;
    });
  });

  group('only loopback addresses are ever bound', () {
    for (final host in ['::', '0.0.0.0', '[::]', 'example.test']) {
      test('host $host falls back to 127.0.0.1 only', () async {
        final port = await freeLoopbackPort();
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

    test('a LAN address is not bound either', () async {
      final lan = <InternetAddress>[];
      for (final i in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )) {
        lan.addAll(i.addresses.where((a) => !a.isLoopback));
      }
      if (lan.isEmpty) {
        markTestSkipped('no non-loopback IPv4 address on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final f = await _start(port, host: lan.first.address);
      expect(await _isListening(lan.first, port), isFalse);
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isTrue);
      await http.get(Uri.parse('http://127.0.0.1:$port/?code=c'));
      await f;
    });
  });

  group('flows with different hosts on one shared port', () {
    test('[::1] flow first, then a 127.0.0.1 flow: both complete', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final a = await _start(port, host: '::1', state: 'A');
      final b = await _start(port, host: '127.0.0.1', state: 'B');
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=B&code=bb'));
      await http.get(Uri.parse('http://[::1]:$port/?state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
      expect((await b)!.queryParameters['code'], 'bb');
    });

    test('127.0.0.1 flow first, then a [::1] flow: both complete', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final a = await _start(port, host: '127.0.0.1', state: 'A');
      final b = await _start(port, host: '::1', state: 'B');
      await http.get(Uri.parse('http://[::1]:$port/?state=B&code=bb'));
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
      expect((await b)!.queryParameters['code'], 'bb');
    });

    test('a joining flow whose family cannot be bound fails fast', () async {
      if (!ipv6) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final a = await _start(port, host: '127.0.0.1', state: 'A');
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        port,
        v6Only: true,
      );
      addTearDown(blocker.close);
      await expectLater(
        OidcLoopbackListener(
          port: port,
          host: '::1',
          state: 'B',
        ).listenForSingleResponse(),
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('could not also bind'),
              contains('::1'),
              contains('(the address that failed)'),
            ),
          ),
        ),
      );
      // The first flow is unharmed.
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
    });
  });

  group('both sockets are released when a flow ends without a response', () {
    Future<void> expectReleased(int port) async {
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isFalse);
      if (ipv6) {
        expect(await _isListening(InternetAddress.loopbackIPv6, port), isFalse);
      }
    }

    test('timeout', () async {
      final port = await freeLoopbackPort();
      final f = await _start(
        port,
        host: 'localhost',
        timeout: const Duration(milliseconds: 200),
      );
      await expectLater(f, throwsA(isA<TimeoutException>()));
      await expectReleased(port);
    });

    test('cancelOwner', () async {
      final port = await freeLoopbackPort();
      final f = await _start(port, host: 'localhost', ownerId: 'o');
      expect(OidcLoopbackListener.cancelOwner('o'), 1);
      expect(await f, isNull);
      await expectReleased(port);
    });

    test('cancelAll', () async {
      final port = await freeLoopbackPort();
      final f = await _start(port, host: 'localhost');
      expect(OidcLoopbackListener.cancelAll(), greaterThanOrEqualTo(1));
      expect(await f, isNull);
      await expectReleased(port);
    });
  });

  group('a 127.x.y.z literal binds that very address', () {
    Future<bool> canBind(String a) async {
      try {
        final s = await ServerSocket.bind(InternetAddress(a), 0);
        await s.close();
        return true;
      } on SocketException {
        return false;
      }
    }

    test('127.0.0.2 is served on 127.0.0.2, not on 127.0.0.1', () async {
      if (!await canBind('127.0.0.2')) {
        markTestSkipped('127.0.0.2 is not assignable on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final f = await _start(port, host: '127.0.0.2');
      expect(await _isListening(InternetAddress('127.0.0.2'), port), isTrue);
      expect(await _isListening(InternetAddress.loopbackIPv4, port), isFalse);
      await http.get(Uri.parse('http://127.0.0.2:$port/?code=c'));
      expect((await f)!.queryParameters['code'], 'c');
    });

    test('127.0.0.1 then 127.0.0.2 on one port: both are bound', () async {
      if (!await canBind('127.0.0.2')) {
        markTestSkipped('127.0.0.2 is not assignable on this machine');
        return;
      }
      final port = await freeLoopbackPort();
      final a = await _start(port, host: '127.0.0.1', state: 'A');
      final b = await _start(port, host: '127.0.0.2', state: 'B');
      await http.get(Uri.parse('http://127.0.0.2:$port/?state=B&code=bb'));
      await http.get(Uri.parse('http://127.0.0.1:$port/?state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
      expect((await b)!.queryParameters['code'], 'bb');
    });
  });
}
