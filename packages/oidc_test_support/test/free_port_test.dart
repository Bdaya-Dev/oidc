@TestOn('vm')
library;

import 'dart:io';

import 'package:oidc_test_support/oidc_test_support.dart';
import 'package:test/test.dart';

void main() {
  group('ephemeralPortRange', () {
    test('reads the real range on Linux, Windows and macOS', () async {
      final range = await ephemeralPortRange();
      // ignore: avoid_print
      print('ephemeral port range: $range');
      expect(range.first, lessThanOrEqualTo(range.last));
      if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
        expect(
          range.source,
          isNot(startsWith('IANA default')),
          reason:
              'the OS range could not be read, so the helper fell back to '
              '49152-65535 and may hand out ports the OS also hands out',
        );
      }
      if (Platform.isLinux) {
        final raw = File(
          '/proc/sys/net/ipv4/ip_local_port_range',
        ).readAsStringSync().trim().split(RegExp(r'\s+'));
        expect(
          (range.first, range.last),
          (int.parse(raw[0]), int.parse(raw[1])),
        );
      }
    });

    test('parses netsh output, whatever the label language', () {
      const english = '''

Protocol tcp Dynamic Port Range
---------------------------------
Start Port      : 49152
Number of Ports : 16384
''';
      const german = '''

Dynamischer Portbereich für tcp-Protokoll
---------------------------------
Startport       : 10000
Anzahl der Ports: 5000
''';
      final a = parseNetshDynamicPortRange(english, source: 'netsh');
      expect((a.first, a.last), (49152, 65535));
      final b = parseNetshDynamicPortRange(german, source: 'netsh');
      expect((b.first, b.last), (10000, 14999));
      expect(
        () => parseNetshDynamicPortRange('no numbers here', source: 'netsh'),
        throwsFormatException,
      );
    });

    test('parses /proc and sysctl output', () {
      final linux = parsePortPairRange('32768\t60999\n', source: '/proc');
      expect((linux.first, linux.last), (32768, 60999));
      final mac = parsePortPairRange('49152\n65535\n', source: 'sysctl');
      expect((mac.first, mac.last), (49152, 65535));
      expect(
        () => parsePortPairRange('60999 32768', source: 'x'),
        throwsFormatException,
      );
    });
  });

  test('freeLoopbackPort returns a bindable port the OS never hands out '
      'on its own', () async {
    final range = await ephemeralPortRange();
    for (var i = 0; i < 20; i++) {
      final port = await freeLoopbackPort();
      expect(
        range.contains(port),
        isFalse,
        reason:
            'port $port is inside the ephemeral range $range, so a '
            'concurrent bind(0) or outgoing connection could take it before '
            'the test binds it',
      );
      final server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await server.close();
    }
  });

  test('deadLoopbackPort returns a refused port outside the ephemeral '
      'range', () async {
    final range = await ephemeralPortRange();
    for (var i = 0; i < 5; i++) {
      final port = await deadLoopbackPort();
      expect(
        range.contains(port),
        isFalse,
        reason:
            'port $port is inside the ephemeral range $range, so a '
            'concurrent bind(0) could start listening on it',
      );
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
    }
  });

  // A listening socket opened to probe a port can be copied into a process
  // that another isolate forks, and keep holding the port after it is closed.
  // Whether that happens is down to timing, so this checks the cause.
  test('the port helpers never listen on a port to probe it', () async {
    await IOOverrides.runZoned(
      () async {
        await freeLoopbackPort();
        await deadLoopbackPort();
      },
      // An Error, so the helpers do not take it for a port that is in use.
      serverSocketBind:
          (address, port, {backlog = 0, v6Only = false, shared = false}) =>
              throw StateError('a probe listened on port $port'),
    );
  }, testOn: '!windows');

  // A listener whose accept queue is full does not answer, so the connect
  // times out instead of being refused.
  test('a port whose connect times out is not returned', () async {
    int? unanswered;
    final port = await IOOverrides.runZoned(
      freeLoopbackPort,
      socketConnect:
          (host, port, {sourceAddress, sourcePort = 0, timeout}) async {
            if (unanswered == null) {
              unanswered = port;
              // What `Socket.connect` throws when its timeout runs out.
              throw const SocketException(
                'Connection timed out',
                osError: OSError('Connection timed out', 110),
              );
            }
            throw const SocketException(
              'Connection refused',
              osError: OSError('Connection refused', 111),
            );
          },
    );
    expect(unanswered, isNotNull);
    expect(port, isNot(unanswered));
  }, testOn: '!windows');
}
