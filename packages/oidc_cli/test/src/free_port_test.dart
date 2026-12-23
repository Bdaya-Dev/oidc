import 'dart:io';

import 'package:test/test.dart';

import 'support/free_port.dart';

void main() {
  test(
    'freeNonEphemeralLoopbackPort returns a bindable port the OS never hands '
    'out on its own',
    () async {
      final range = ephemeralPortRange();
      for (var i = 0; i < 20; i++) {
        final port = await freeNonEphemeralLoopbackPort();
        expect(
          port < range.first || port > range.last,
          isTrue,
          reason:
              'port $port is inside the ephemeral range '
              '${range.first}-${range.last}, so a concurrent bind(0) or '
              'outgoing connection could take it before the test binds it',
        );
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        await server.close(force: true);
      }
    },
  );

  test('ephemeralPortRange matches the kernel setting on Linux', () {
    final range = ephemeralPortRange();
    expect(range.first, lessThanOrEqualTo(range.last));
    if (Platform.isLinux) {
      final raw = File(
        '/proc/sys/net/ipv4/ip_local_port_range',
      ).readAsStringSync().trim().split(RegExp(r'\s+'));
      expect((range.first, range.last), (int.parse(raw[0]), int.parse(raw[1])));
    }
  });
}
