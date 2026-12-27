import 'dart:io';
import 'dart:math';

/// The range of ports the OS hands out on its own: to a `bind(0)` and as the
/// source port of an outgoing connection.
class EphemeralPortRange {
  /// Creates a range from [first] to [last], inclusive.
  const EphemeralPortRange(this.first, this.last, {required this.source});

  /// The first port of the range.
  final int first;

  /// The last port of the range.
  final int last;

  /// Where the range was read from, or why the default was used instead.
  final String source;

  /// Whether [port] is in this range.
  bool contains(int port) => port >= first && port <= last;

  @override
  String toString() => '$first-$last ($source)';
}

/// The IANA dynamic range, the default on Windows and macOS. Only used when
/// the real range cannot be read.
const _ianaDynamicFirst = 49152;
const _ianaDynamicLast = 65535;

Future<EphemeralPortRange>? _range;

/// The OS's ephemeral port range, read once per isolate.
///
/// Linux: `/proc/sys/net/ipv4/ip_local_port_range`. Windows:
/// `netsh int ipv4 show dynamicport tcp`. macOS: `sysctl -n
/// net.inet.ip.portrange.first net.inet.ip.portrange.last`. When that read
/// fails, the result is the IANA range 49152-65535 and
/// [EphemeralPortRange.source] says why.
Future<EphemeralPortRange> ephemeralPortRange() => _range ??= _readRange();

Future<EphemeralPortRange> _readRange() async {
  try {
    if (Platform.isLinux) {
      const path = '/proc/sys/net/ipv4/ip_local_port_range';
      return parsePortPairRange(File(path).readAsStringSync(), source: path);
    }
    if (Platform.isWindows) {
      const args = ['int', 'ipv4', 'show', 'dynamicport', 'tcp'];
      return parseNetshDynamicPortRange(
        await _run('netsh', args),
        source: 'netsh ${args.join(' ')}',
      );
    }
    if (Platform.isMacOS) {
      const args = [
        '-n',
        'net.inet.ip.portrange.first',
        'net.inet.ip.portrange.last',
      ];
      return parsePortPairRange(
        await _run('sysctl', args),
        source: 'sysctl ${args.join(' ')}',
      );
    }
    return const EphemeralPortRange(
      _ianaDynamicFirst,
      _ianaDynamicLast,
      source: 'IANA default: no reader for this OS',
    );
  } on Object catch (e) {
    return EphemeralPortRange(
      _ianaDynamicFirst,
      _ianaDynamicLast,
      source: 'IANA default: reading the OS range failed: $e',
    );
  }
}

Future<String> _run(String executable, List<String> args) async {
  final result = await Process.run(executable, args);
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      args,
      '${result.stderr}'.trim(),
      result.exitCode,
    );
  }
  return '${result.stdout}';
}

/// Parses two whitespace-separated ports, first then last: the format of
/// `/proc/sys/net/ipv4/ip_local_port_range` and of `sysctl -n` with the
/// `first` and `last` keys.
EphemeralPortRange parsePortPairRange(String text, {required String source}) {
  final parts = text.trim().split(RegExp(r'\s+'));
  if (parts.length != 2) {
    throw FormatException('expected 2 ports from $source', text);
  }
  return _checked(int.parse(parts[0]), int.parse(parts[1]), source: source);
}

/// Parses `netsh int ipv4 show dynamicport tcp`, which prints a start port
/// and a number of ports. The labels are localized, so this reads the two
/// numbers that follow a colon.
EphemeralPortRange parseNetshDynamicPortRange(
  String text, {
  required String source,
}) {
  final values = RegExp(
    r':\s*(\d+)',
  ).allMatches(text).map((m) => int.parse(m.group(1)!)).toList();
  if (values.length != 2) {
    throw FormatException('expected 2 numbers from $source', text);
  }
  return _checked(values[0], values[0] + values[1] - 1, source: source);
}

EphemeralPortRange _checked(int first, int last, {required String source}) {
  if (first < 1 || last > 65535 || first > last) {
    throw FormatException('invalid port range $first-$last from $source');
  }
  return EphemeralPortRange(first, last, source: source);
}

/// A loopback port that is free right now and that the OS never hands out on
/// its own. Use it for a test that has to bind a port by number.
///
/// Two things can take a port between this call and the test's own bind:
///
/// * Another socket. A port from `bind(0)` comes from the ephemeral range, so
///   any other `bind(0)` or outgoing connection in the `dart test` process can
///   get it. This helper only returns ports outside that range, which are
///   taken only by someone who asks for the number.
/// * The probe itself. Where processes are started with `fork`, the child has
///   a copy of every open socket until it execs, and suites share one process
///   (`FileOidcStore` starts `chmod` on every write). A listening socket that
///   was opened here to test the port, and then closed, can still be holding
///   it. So, except on Windows, the port is checked by connecting to it and
///   **must not** be checked by listening on it. For the same reason a test
///   that itself closes a server and binds the port again can fail while
///   another suite in the process is starting processes.
///
/// The connect only finds listeners. A socket that is bound to the port but
/// not listening refuses the connection too (and Linux does not list it in
/// `/proc/net/tcp`), so such a port can be returned and the bind then fails.
///
/// On macOS, reading the ephemeral range starts `sysctl` once per isolate, so
/// there the helpers themselves leave a very small window for another suite.
Future<int> freeLoopbackPort() async {
  final range = await ephemeralPortRange();
  for (final port in _candidates(range)) {
    if (await _unused(port)) return port;
  }
  throw StateError('No free loopback port outside the ephemeral range $range.');
}

/// A loopback port where a connection is refused, and stays refused for the
/// rest of the test. Use it for a test that needs a dead endpoint.
///
/// A port from `bind(0)` that was closed again is refused now, but it is in
/// the ephemeral range, so another suite's `bind(0)` can start listening on it
/// before the test connects. This port is outside that range, and a connect
/// to it failed before it was returned.
Future<int> deadLoopbackPort() async {
  final range = await ephemeralPortRange();
  for (final port in _candidates(range)) {
    if (await _unused(port) && await _refused(port)) return port;
  }
  throw StateError('No dead loopback port outside the ephemeral range $range.');
}

final _random = Random();

/// Ports from 10000 up that are outside [range], starting at a random one so
/// two test processes on one machine do not walk them in the same order.
Iterable<int> _candidates(EphemeralPortRange range) sync* {
  final ports = <int>[
    for (var port = 10000; port <= 65535; port++)
      if (!range.contains(port)) port,
  ];
  if (ports.isEmpty) {
    throw StateError(
      'The ephemeral port range $range leaves no port above 10000 that the '
      'OS does not hand out on its own.',
    );
  }
  final start = _random.nextInt(ports.length);
  for (var i = 0; i < ports.length; i++) {
    yield ports[(start + i) % ports.length];
  }
}

/// Whether nothing holds [port] on the IPv4 loopback address.
///
/// Windows does not fork, and it reserves port ranges that refuse connections
/// but cannot be bound, so it is checked with a bind there. Elsewhere the
/// check must not open a listening socket: see [freeLoopbackPort].
Future<bool> _unused(int port) =>
    Platform.isWindows ? _bindable(port) : _refused(port);

Future<bool> _bindable(int port) async {
  final ServerSocket socket;
  try {
    socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  } on SocketException {
    // In use, or reserved (Windows keeps excluded port ranges).
    return false;
  }
  await socket.close();
  return true;
}

/// ECONNREFUSED on Linux and macOS, and Windows' two codes for it.
const _connectionRefused = {111, 61, 1225, 10061};

Future<bool> _refused(int port) async {
  try {
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 5),
    );
    socket.destroy();
    return false;
  } on SocketException catch (e) {
    // Only a refusal says nothing listens. A timeout (it has an OS error too)
    // means something holds the port and did not answer.
    return _connectionRefused.contains(e.osError?.errorCode);
  }
}
