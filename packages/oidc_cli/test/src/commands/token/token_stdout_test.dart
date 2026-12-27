// `oidc token get` and `oidc token refresh` are meant for
// `TOKEN=$(oidc token get)`. These tests run the commands with a real Logger
// and capture the process streams, so they check what a shell would actually
// read from stdout, not which Logger method was called.
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/command_runner.dart';
import 'package:pub_updater/pub_updater.dart';
import 'package:test/test.dart';

import '../../support/oidc_test_server.dart';

class _MockLogger extends Mock implements Logger {}

class _MockPubUpdater extends Mock implements PubUpdater {}

/// A [Stdout] that records what is written to it.
class _CapturedStream implements Stdout {
  final _buffer = StringBuffer();

  String get text => _buffer.toString();

  @override
  void write(Object? object) => _buffer.write(object);

  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _buffer.writeAll(objects, separator);

  @override
  bool get hasTerminal => false;

  @override
  bool get supportsAnsiEscapes => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What one CLI invocation wrote to stdout and stderr.
typedef _Run = ({int exitCode, String stdout, String stderr});

void main() {
  late TestOidcServer server;
  late Directory tempDir;
  late String storePath;
  late PubUpdater pubUpdater;

  /// Runs the CLI with a real [Logger] whose stdout and stderr are captured.
  Future<_Run> runCaptured(
    List<String> args, {
    bool hasTerminal = false,
  }) async {
    final out = _CapturedStream();
    final err = _CapturedStream();
    final exitCode = await IOOverrides.runZoned(
      () => OidcCliCommandRunner(
        // The Logger reads IOOverrides.current when it is constructed.
        logger: Logger(),
        pubUpdater: pubUpdater,
        hasTerminal: () => hasTerminal,
      ).run(['--store', storePath, ...args]),
      stdout: () => out,
      stderr: () => err,
    );
    return (exitCode: exitCode, stdout: out.text, stderr: err.text);
  }

  setUp(() async {
    pubUpdater = _MockPubUpdater();
    tempDir = Directory.systemTemp.createTempSync('oidc_cli_token_stdout_');
    storePath = File('${tempDir.path}/store.json').path;
    server = await TestOidcServer.start(
      onToken: (form, callCount) {
        if (form['grant_type'] == 'refresh_token') {
          return server.tokenResponseJson(
            sub: 'user-1',
            expiresIn: 3600,
            accessToken: 'refreshed-access-token',
          );
        }
        // A near-expiry token, so `token get` refreshes it.
        return server.tokenResponseJson(sub: 'user-1', expiresIn: 10);
      },
    );

    final login =
        await OidcCliCommandRunner(
          logger: _MockLogger(),
          pubUpdater: pubUpdater,
          hasTerminal: () => false,
        ).run([
          '--store',
          storePath,
          'login',
          'password',
          '--username',
          'alice',
          '--password',
          'secret',
          '--issuer',
          server.issuer.toString(),
          '--client-id',
          'my-client',
          '--no-auto-refresh',
        ]);
    expect(login, ExitCode.success.code);
  });

  tearDown(() async {
    await server.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'token get prints only the token on stdout while it refreshes',
    () async {
      final run = await runCaptured(['token', 'get']);

      expect(run.exitCode, ExitCode.success.code);
      expect(run.stdout, 'refreshed-access-token\n');
      expect(
        run.stderr,
        contains('Token expired or expiring soon. Refreshing...'),
      );
    },
  );

  test('token refresh prints only the token on stdout', () async {
    final run = await runCaptured(['token', 'refresh']);

    expect(run.exitCode, ExitCode.success.code);
    expect(run.stdout, 'refreshed-access-token\n');
    expect(run.stderr, contains('Refreshing token...'));
  });

  test('--verbose diagnostics go to stderr', () async {
    final run = await runCaptured(['--verbose', 'token', 'get']);

    expect(run.exitCode, ExitCode.success.code);
    expect(run.stdout, 'refreshed-access-token\n');
    expect(run.stderr, contains('Argument information:'));
  });

  test('the update notice goes to stderr, after the token', () async {
    when(
      () => pubUpdater.getLatestVersion(any()),
    ).thenAnswer((_) async => '99.0.0');

    final run = await runCaptured(['token', 'get'], hasTerminal: true);

    expect(run.exitCode, ExitCode.success.code);
    expect(run.stdout, 'refreshed-access-token\n');
    expect(run.stderr, contains('Update available!'));
  });

  // `TOKEN=$(oidc token get --bogus)` must not put the help text in TOKEN.
  for (final args in [
    ['token', 'get', '--bogus'],
    ['token', 'gett'],
    ['token'],
    ['--bogus', 'token', 'get'],
    ['discovery', '--issuer', ''],
    ['login', 'password'],
  ]) {
    test('a usage error of `${args.join(' ')}` leaves stdout empty', () async {
      if (args.first == 'discovery') File(storePath).deleteSync();

      final run = await runCaptured(args);

      expect(run.exitCode, ExitCode.usage.code);
      expect(run.stdout, isEmpty);
      // The end of every usage text; a command's own check has no header.
      expect(run.stderr, contains('--help'));
    });
  }

  test('--help stays on stdout', () async {
    final run = await runCaptured(['--help']);

    expect(run.exitCode, ExitCode.success.code);
    expect(run.stdout, contains('Usage:'));
  });
}
