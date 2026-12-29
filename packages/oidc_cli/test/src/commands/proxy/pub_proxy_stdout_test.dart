// `oidc dart pub ... --json` is read by programs, so stdout must hold only what
// `dart` wrote. The CLI runs in its own process here, because the proxied tool
// writes to that process's streams.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/command_runner.dart';
import 'package:pub_updater/pub_updater.dart';
import 'package:test/test.dart';

import '../../support/oidc_test_server.dart';

class _MockLogger extends Mock implements Logger {}

class _MockPubUpdater extends Mock implements PubUpdater {}

void main() {
  late TestOidcServer server;
  late Directory tempDir;
  late String storePath;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('oidc_cli_proxy_stdout_');
    storePath = '${tempDir.path}/store.json';
    File('${tempDir.path}/pubspec.yaml').writeAsStringSync(
      'name: probe\nenvironment:\n  sdk: ^3.9.0\n',
    );
    server = await TestOidcServer.start(
      onToken: (form, callCount) =>
          server.tokenResponseJson(sub: 'user-1', expiresIn: 3600),
    );

    final login =
        await OidcCliCommandRunner(
          logger: _MockLogger(),
          pubUpdater: _MockPubUpdater(),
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
        ]);
    expect(login, ExitCode.success.code);
  });

  tearDown(() async {
    await server.close();
    tempDir.deleteSync(recursive: true);
  });

  test('a proxied --json command prints only its JSON on stdout', () async {
    final packageConfig = await Isolate.packageConfig;
    final library = await Isolate.resolvePackageUri(
      Uri.parse('package:oidc_cli/src/command_runner.dart'),
    );
    // `dart pub token add` writes to the user's configuration directory, so
    // every variable it can be derived from points into the temporary one.
    final environment = {
      'APPDATA': tempDir.path,
      'HOME': tempDir.path,
      'XDG_CONFIG_HOME': tempDir.path,
    };

    Future<ProcessResult> run(List<String> args) => Process.run(
      Platform.resolvedExecutable,
      args,
      workingDirectory: tempDir.path,
      environment: environment,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );

    final resolved = await run(['pub', 'get', '--offline']);
    expect(resolved.exitCode, 0, reason: '${resolved.stderr}');

    final result = await run([
      '--packages=${packageConfig!.toFilePath()}',
      library!.resolve('../../bin/oidc.dart').toFilePath(),
      '--store',
      storePath,
      'dart',
      'pub',
      '--hosted-url',
      'https://pub.example.com',
      'deps',
      // Options of the proxied tool come after `--`.
      '--',
      '--json',
    ]);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(jsonDecode(result.stdout as String), containsPair('root', 'probe'));
    expect(result.stderr, contains('Adding token to dart pub'));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
