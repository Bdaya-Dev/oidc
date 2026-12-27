@TestOn('vm')
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/timeout_http_client.dart';
import 'package:test/test.dart';

// The stored-copy loader's log lines name the key set URL without its query,
// and do not carry the error, which can print the whole URL.

const _marker = 'SECRET-MARKER';

final Uri _uri = Uri.parse('https://op.example.com/jwks?token=$_marker');

final String _jwks = jsonEncode({'keys': <Object>[]});

class _ReadOnlyStore extends OidcMemoryStore {
  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async => throw StateError('cannot write ${values.keys.first}');
}

Future<List<LogRecord>> _read(
  OidcStore store,
  Future<http.Response> Function(http.Request) answer,
) async {
  final records = <LogRecord>[];
  final sub = Logger.root.onRecord.listen(records.add);
  addTearDown(sub.cancel);
  await OidcJwksStoreLoader(
    store: store,
    httpClient: MockClient(answer),
  ).readAsString(_uri);
  return records;
}

void _check(List<LogRecord> records, String type) {
  final warning = records.singleWhere((r) => r.level >= Level.WARNING);
  expect(warning.message, contains('https://op.example.com/jwks'));
  expect(warning.message, contains(type));
  for (final r in records) {
    expect('${r.message} ${r.error}', isNot(contains(_marker)));
  }
}

void main() {
  test('a failed fetch served from the stored copy', () async {
    final store = OidcMemoryStore();
    await store.init();
    await store.setMany(
      OidcStoreNamespace.discoveryDocument,
      values: {
        '$_uri': _jwks,
        '$_uri::oidc_jwks_fetched_at': '${clock.now().millisecondsSinceEpoch}',
      },
    );
    final records = await _read(
      store,
      (request) async => throw http.ClientException('down', request.url),
    );
    _check(records, 'ClientException');
  });

  test('a failed store write', () async {
    final store = _ReadOnlyStore();
    await store.init();
    final records = await _read(
      store,
      (_) async => http.Response(_jwks, 200),
    );
    _check(records, 'StateError');
  });

  test(
    'a body over the limit: the exception does not carry the query',
    () async {
      final client = OidcTimeoutHttpClient(
        timeout: const Duration(seconds: 5),
        inner: MockClient((_) async => http.Response('x' * 2048, 200)),
        maxResponseBytes: 1024,
      );

      await expectLater(
        client.get(_uri),
        throwsA(
          isA<JoseException>().having(
            (e) => e.message,
            'message',
            allOf(contains('op.example.com/jwks'), isNot(contains(_marker))),
          ),
        ),
      );
    },
  );
}
