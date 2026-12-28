// A failing request must end a command with one line on stderr and an exit
// code, not with an unhandled exception and a stack trace.
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/command_runner.dart';
import 'package:oidc_cli/src/file_oidc_store.dart';
import 'package:pub_updater/pub_updater.dart';
import 'package:test/test.dart';

class _MockLogger extends Mock implements Logger {}

class _MockPubUpdater extends Mock implements PubUpdater {}

class _MockProgress extends Mock implements Progress {}

const _password = 'secret-password-51d0';
const _clientSecret = 'secret-client-9ac2';

void main() {
  late Directory tempDir;
  late String storePath;
  late String issuer;
  late List<String> errors;
  late Logger logger;
  late PubUpdater pubUpdater;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('oidc_cli_errors_');
    storePath = '${tempDir.path}/store.json';

    // A port nothing listens on.
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    issuer = 'http://127.0.0.1:${socket.port}';
    await socket.close();

    errors = [];
    logger = _MockLogger();
    when(() => logger.err(any())).thenAnswer((i) {
      errors.add('${i.positionalArguments.first}');
    });
    pubUpdater = _MockPubUpdater();
  });

  tearDown(() => tempDir.delete(recursive: true));

  Future<int> run(List<String> args) => OidcCliCommandRunner(
    logger: logger,
    pubUpdater: pubUpdater,
    hasTerminal: () => false,
  ).run(['--store', storePath, ...args]);

  Future<void> saveConfig() => FileOidcStore.fromPath(storePath).setConfig({
    'issuer': issuer,
    'clientId': 'my-client',
    'clientSecret': _clientSecret,
    'scopes': ['openid'],
    'port': 0,
    'hostedUrl': 'https://pub.example.com',
  });

  void expectOneLine() {
    expect(errors, hasLength(1));
    final line = errors.single;
    expect(line, isNot(contains('\n')));
    expect(line, isNot(contains(_password)));
    expect(line, isNot(contains(_clientSecret)));
  }

  final commands = <String, List<String> Function()>{
    'login password': () => [
      'login',
      'password',
      '--username',
      'alice',
      '--password',
      _password,
      '--issuer',
      issuer,
      '--client-id',
      'my-client',
      '--client-secret',
      _clientSecret,
    ],
    'login device': () => [
      'login',
      'device',
      '--issuer',
      issuer,
      '--client-id',
      'my-client',
    ],
    'login interactive': () => [
      'login',
      'interactive',
      '--issuer',
      issuer,
      '--client-id',
      'my-client',
      '--redirect-port',
      '0',
    ],
    'discovery': () => ['discovery', '--issuer', issuer],
    'status': () => ['status'],
    'token get': () => ['token', 'get'],
    'token refresh': () => ['token', 'refresh'],
    'dart pub': () => ['dart', 'pub', 'get'],
  };

  group('an unreachable provider', () {
    for (final MapEntry(key: name, value: args) in commands.entries) {
      test('$name: one line on stderr, exit code unavailable', () async {
        await saveConfig();

        expect(await run(args()), ExitCode.unavailable.code);

        expectOneLine();
        expect(errors.single, contains(issuer));
      });
    }

    test('--verbose adds the stack trace', () async {
      await saveConfig();

      expect(await run(['--verbose', 'status']), ExitCode.unavailable.code);

      expect(errors, hasLength(2));
      expect(errors.first, isNot(contains('\n')));
      expect(errors.last, contains('#0'));
    });
  });

  for (final status in [401, 403]) {
    // `discovery` gets the exception itself, `status` one that wraps it.
    for (final name in ['discovery', 'status']) {
      test('$name: a $status without an error body ends with noPerm', () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          request.response
            ..statusCode = status
            ..headers.contentType = ContentType.json
            ..write('{}');
          await request.response.close();
        });
        issuer = 'http://127.0.0.1:${server.port}';
        await saveConfig();

        expect(await run(commands[name]!()), ExitCode.noPerm.code);

        expectOneLine();
      });
    }
  }

  test('a failed update check for `update` is one line', () async {
    final progress = _MockProgress();
    when(() => logger.progress(any())).thenReturn(progress);
    when(() => pubUpdater.getLatestVersion(any())).thenThrow(
      const SocketException('Failed host lookup:\n pub.dev'),
    );

    expect(await run(['update']), ExitCode.unavailable.code);

    expectOneLine();
  });

  test('a store that cannot be written ends with ioError', () async {
    // The store's parent directory is a file.
    await File('${tempDir.path}/file').create();
    storePath = '${tempDir.path}/file/store.json';

    expect(await run(commands['login device']!()), ExitCode.ioError.code);

    expectOneLine();
  });
}
