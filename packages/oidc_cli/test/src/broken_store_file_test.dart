import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/command_runner.dart';
import 'package:test/test.dart';

class _MockLogger extends Mock implements Logger {}

void main() {
  test('status runs at every start when the store is not an object', () async {
    final tempDir = Directory.systemTemp.createTempSync('oidc_cli_broken_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}/store.json')..writeAsStringSync('[]');
    final logger = _MockLogger();
    final runner = OidcCliCommandRunner(
      logger: logger,
      hasTerminal: () => false,
    );

    for (var start = 1; start <= 2; start++) {
      expect(
        await runner.run(['--store', file.path, 'status']),
        ExitCode.success.code,
      );
    }

    verify(
      () => logger.info('Not logged in (no configuration found).'),
    ).called(2);
  });

  test('logout fails when the store is not an object, and leaves it', () async {
    final tempDir = Directory.systemTemp.createTempSync('oidc_cli_broken_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}/store.json')
      ..writeAsStringSync('["made-up-token"]');
    final logger = _MockLogger();
    final runner = OidcCliCommandRunner(
      logger: logger,
      hasTerminal: () => false,
    );

    expect(
      await runner.run(['--store', file.path, 'logout']),
      ExitCode.ioError.code,
    );

    final errors = verify(() => logger.err(captureAny())).captured.join();
    expect(errors, contains('still logged in'));
    expect(errors, isNot(contains('made-up-token')));
    expect(file.readAsStringSync(), '["made-up-token"]');
  });
}
