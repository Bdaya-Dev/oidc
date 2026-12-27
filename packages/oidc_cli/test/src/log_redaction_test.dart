import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/file_oidc_store.dart';
import 'package:test/test.dart';

class _MockLogger extends Mock implements Logger {}

const _secret = 'secret-marker-77aa';

void main() {
  late Directory tempDir;
  late Logger logger;
  late List<String> written;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('oidc_cli_redaction_');
    logger = _MockLogger();
    written = [];
    for (final method in [
      logger.err,
      logger.detail,
      logger.info,
      logger.warn,
    ]) {
      when(() => method(any())).thenAnswer((invocation) {
        written.add('${invocation.positionalArguments.first}');
      });
    }
  });

  tearDown(() => tempDir.deleteSync(recursive: true));

  test('a corrupt store file is reported without its content', () async {
    final file = File('${tempDir.path}/store.json')
      ..writeAsStringSync('{"accessToken": "$_secret');

    await FileOidcStore(file: file, logger: logger).getConfig();

    expect(written.join('\n'), contains('Error reading store file'));
    expect(written.join('\n'), isNot(contains(_secret)));
  });
}
