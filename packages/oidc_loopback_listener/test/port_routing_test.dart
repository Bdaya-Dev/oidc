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

/// Starts a flow and waits until its server is bound.
Future<Future<Uri?>> _start(
  int port, {
  String? state,
  String? ownerId,
  Duration? timeout,
  bool captureFragment = false,
}) async {
  final c = Completer<HttpServer>();
  final f = OidcLoopbackListener(
    port: port,
    state: state,
    ownerId: ownerId,
    captureFragment: captureFragment,
  ).listenForSingleResponse(serverCompleter: c, timeout: timeout);
  // Observe early failures so they are not reported as unhandled.
  unawaited(f.then<void>((_) {}, onError: (_) {}));
  await c.future;
  return f;
}

void main() {
  group('shared fixed port, routed by state', () {
    test('two flows with different states both complete', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B');
      // Answer out of order: B first.
      await http.get(_uri(port, 'state=B&code=bb'));
      await http.get(_uri(port, 'state=A&code=aa'));
      expect((await a)!.queryParameters['code'], 'aa');
      expect((await b)!.queryParameters['code'], 'bb');
    });

    test('both flows get the same server (single bind)', () async {
      final port = await _freePort();
      final c1 = Completer<HttpServer>();
      final c2 = Completer<HttpServer>();
      final f1 = OidcLoopbackListener(
        port: port,
        state: 'A',
      ).listenForSingleResponse(serverCompleter: c1);
      final f2 = OidcLoopbackListener(
        port: port,
        state: 'B',
      ).listenForSingleResponse(serverCompleter: c2);
      expect(identical(await c1.future, await c2.future), isTrue);
      await http.get(_uri(port, 'state=A&code=1'));
      await http.get(_uri(port, 'state=B&code=2'));
      await f1;
      await f2;
    });

    test('an unknown state gets the expired page, keeps listening', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final resp = await http.get(_uri(port, 'state=ZZZ&code=x'));
      expect(resp.body, contains('expired'));
      expect(resp.body, isNot(contains('Please return to the app.')));
      await http.get(_uri(port, 'state=A&code=ok'));
      expect((await a)!.queryParameters['code'], 'ok');
    });

    test('a response without state goes to the oldest waiter', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B');
      await http.get(_uri(port, 'code=nostate'));
      expect((await a)!.queryParameters['code'], 'nostate');
      await http.get(_uri(port, 'state=B&code=b'));
      expect((await b)!.queryParameters['code'], 'b');
    });

    test('re-registering the same owner replaces the old flow', () async {
      final port = await _freePort();
      final old = await _start(port, state: 'A', ownerId: 'm1');
      final other = await _start(port, state: 'X', ownerId: 'm2');
      final fresh = await _start(port, state: 'B', ownerId: 'm1');
      expect(await old, isNull);
      // The old state is now unknown.
      final resp = await http.get(_uri(port, 'state=A&code=late'));
      expect(resp.body, contains('expired'));
      await http.get(_uri(port, 'state=B&code=new'));
      expect((await fresh)!.queryParameters['code'], 'new');
      await http.get(_uri(port, 'state=X&code=x'));
      expect((await other)!.queryParameters['code'], 'x');
    });

    test('the server closes when the last flow settles', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B');
      await http.get(_uri(port, 'state=A&code=1'));
      await a;
      expect(await _isListening(port), isTrue);
      await http.get(_uri(port, 'state=B&code=2'));
      await b;
      expect(await _isListening(port), isFalse);
    });

    test('the port can be reused after the server closed', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      await http.get(_uri(port, 'state=A&code=1'));
      await a;
      final b = await _start(port, state: 'B');
      await http.get(_uri(port, 'state=B&code=2'));
      expect((await b)!.queryParameters['code'], '2');
    });

    test('form_post routes by the state in the body', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B');
      await http.post(
        Uri.parse('http://127.0.0.1:$port/cb'),
        body: {'state': 'B', 'code': 'post-b'},
      );
      expect((await b)!.queryParameters['code'], 'post-b');
      await http.get(_uri(port, 'state=A&code=a'));
      await a;
    });

    test('fragment relay routes by the promoted state', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A', captureFragment: true);
      final b = await _start(port, state: 'B', captureFragment: true);
      // First hop (no fragment visible): relay page, nobody completes.
      final relay = await http.get(_uri(port, ''));
      expect(relay.body, contains(kOidcFragmentRelayMarker));
      // Second hop for B, as the page script would issue it.
      await http.get(_uri(port, 'state=B&code=fb&$kOidcFragmentRelayMarker=1'));
      final r = (await b)!;
      expect(r.queryParameters['code'], 'fb');
      expect(r.queryParameters.containsKey(kOidcFragmentRelayMarker), isFalse);
      await http.get(_uri(port, 'state=A&code=fa&$kOidcFragmentRelayMarker=1'));
      expect((await a)!.queryParameters['code'], 'fa');
    });

    test('a stateless response with a capturing flow present is relayed '
        'once, then goes to the oldest waiter', () async {
      final port = await _freePort();
      // Oldest flow does not capture; a newer one does.
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B', captureFragment: true);
      // First hop has no state (it may be hiding in the fragment): relay page,
      // nobody completes.
      final relay = await http.get(_uri(port, ''));
      expect(relay.body, contains(kOidcFragmentRelayMarker));
      var aDone = false;
      unawaited(a.then((_) => aDone = true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(aDone, isFalse);
      // Second hop, still stateless: the oldest waiter takes it, marker
      // stripped, and the other flow is untouched.
      await http.get(_uri(port, 'code=end&$kOidcFragmentRelayMarker=1'));
      final r = (await a)!;
      expect(r.queryParameters['code'], 'end');
      expect(r.queryParameters.containsKey(kOidcFragmentRelayMarker), isFalse);
      await http.get(_uri(port, 'state=B&code=b&$kOidcFragmentRelayMarker=1'));
      expect((await b)!.queryParameters['code'], 'b');
    });

    test('a stateless response is not relayed when no flow captures', () async {
      final port = await _freePort();
      final a = await _start(port, state: 'A');
      final b = await _start(port, state: 'B');
      final resp = await http.get(_uri(port, 'code=plain'));
      expect(resp.body, isNot(contains(kOidcFragmentRelayMarker)));
      expect((await a)!.queryParameters['code'], 'plain');
      await http.get(_uri(port, 'state=B&code=b'));
      await b;
    });

    test('a timed-out flow leaves the other flow running', () async {
      final port = await _freePort();
      final a = await _start(
        port,
        state: 'A',
        timeout: const Duration(milliseconds: 150),
      );
      final aCheck = expectLater(a, throwsA(isA<TimeoutException>()));
      final b = await _start(port, state: 'B');
      await aCheck;
      expect(await _isListening(port), isTrue);
      await http.get(_uri(port, 'state=B&code=b'));
      expect((await b)!.queryParameters['code'], 'b');
      expect(await _isListening(port), isFalse);
    });

    test('the last flow timing out closes the server', () async {
      final port = await _freePort();
      final a = await _start(
        port,
        state: 'A',
        timeout: const Duration(milliseconds: 100),
      );
      await expectLater(a, throwsA(isA<TimeoutException>()));
      expect(await _isListening(port), isFalse);
    });

    test('a failed bind fails every waiting flow, then recovers', () async {
      final port = await _freePort();
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      final r1 = OidcLoopbackListener(
        port: port,
        state: 'A',
      ).listenForSingleResponse();
      final r2 = OidcLoopbackListener(
        port: port,
        state: 'B',
      ).listenForSingleResponse();
      await expectLater(r1, throwsA(isA<SocketException>()));
      await expectLater(r2, throwsA(isA<SocketException>()));
      await blocker.close();
      final c = await _start(port, state: 'C');
      await http.get(_uri(port, 'state=C&code=c'));
      expect((await c)!.queryParameters['code'], 'c');
    });
  });

  test('port 0 flows run concurrently, one server each', () async {
    final c1 = Completer<HttpServer>();
    final c2 = Completer<HttpServer>();
    final r1 = OidcLoopbackListener(
      state: 'A',
    ).listenForSingleResponse(serverCompleter: c1);
    final r2 = OidcLoopbackListener(
      state: 'B',
    ).listenForSingleResponse(serverCompleter: c2);
    final s1 = await c1.future.timeout(const Duration(seconds: 2));
    final s2 = await c2.future.timeout(const Duration(seconds: 2));
    expect(s1.port, isNot(s2.port));
    await http.get(_uri(s2.port, 'state=B&code=b'));
    await http.get(_uri(s1.port, 'state=A&code=a'));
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
