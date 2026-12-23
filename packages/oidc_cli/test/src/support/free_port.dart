import 'dart:io';
import 'dart:math';

/// The ports the OS hands out on its own: to `bind(0)` and as the source port
/// of an outgoing connection.
///
/// Read from `/proc` on Linux. Elsewhere this is the default dynamic range of
/// Windows and macOS (IANA 49152-65535).
({int first, int last}) ephemeralPortRange() {
  final procRange = File('/proc/sys/net/ipv4/ip_local_port_range');
  if (Platform.isLinux && procRange.existsSync()) {
    final parts = procRange.readAsStringSync().trim().split(RegExp(r'\s+'));
    return (first: int.parse(parts[0]), last: int.parse(parts[1]));
  }
  return (first: 49152, last: 65535);
}

/// Returns a loopback port that is free right now and that the OS never
/// hands out on its own.
///
/// A test that needs a specific free port usually binds port 0, reads the
/// port and closes the socket, then binds that port again. The OS picked that
/// port from its ephemeral range, so in the gap any other `bind(0)` or
/// outgoing connection in the test process (other suites run concurrently in
/// the same process) can get the same port, and the second bind fails with
/// "Address already in use". A port outside the ephemeral range is only ever
/// taken by someone who asks for it by number.
Future<int> freeNonEphemeralLoopbackPort() async {
  final range = ephemeralPortRange();
  final candidates = <int>[
    for (var port = 10000; port < range.first; port++) port,
    for (var port = range.last + 1; port <= 65535; port++) port,
  ];
  if (candidates.isEmpty) {
    throw StateError(
      'The ephemeral port range ${range.first}-${range.last} leaves no port '
      'above 10000 that the OS does not hand out on its own.',
    );
  }
  // Start at a random candidate so two test processes on one machine do not
  // walk the list in the same order.
  final start = Random().nextInt(candidates.length);
  for (var i = 0; i < candidates.length; i++) {
    final port = candidates[(start + i) % candidates.length];
    final HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      // In use, or reserved (Windows keeps excluded port ranges): next one.
      continue;
    }
    await server.close(force: true);
    return port;
  }
  throw StateError('No free loopback port outside the ephemeral range.');
}
