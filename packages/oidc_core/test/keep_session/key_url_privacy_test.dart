// The query of the key set URL is in no log line and no error text.

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _secret = 'SECRETMARKER42';

/// Fails to read, with an error that names the keys it was asked for.
class _UnreadableStore extends OidcMemoryStore {
  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async => throw StateError('cannot read ${keys.join(',')}');
}

void main() {
  final uri = Uri.parse('https://op.example.com/jwks?key=$_secret');

  for (final MapEntry(key: name, value: (store, logged)) in {
    'nothing is stored': (OidcMemoryStore(), 'no stored copy can be used'),
    'the store cannot be read': (
      _UnreadableStore(),
      'Reading the stored JWKS',
    ),
  }.entries) {
    test('a key set that fails to load when $name', () async {
      final records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final sub = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        await sub.cancel();
        Logger.root.level = previousLevel;
      });
      final cause = http.ClientException('offline', uri);

      await expectLater(
        OidcJwksStoreLoader(
          store: store,
          httpClient: MockClient((_) async => throw cause),
        ).readAsString(uri),
        throwsA(
          isA<OidcKeySetUnavailableException>()
              .having(
                (e) => '${e.message} $e',
                'text',
                allOf(
                  contains('https://op.example.com/jwks'),
                  isNot(contains(_secret)),
                ),
              )
              .having((e) => e.uri, 'uri', uri)
              .having((e) => e.internalException, 'cause', same(cause)),
        ),
      );

      expect(records.map((r) => r.message), contains(contains(logged)));
      for (final record in records) {
        expect(
          '${record.message} ${record.error} ${record.object}',
          isNot(contains(_secret)),
        );
      }
    });
  }
}
