import 'dart:convert';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/file_oidc_store.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

class _MockLogger extends Mock implements Logger {}

void main() {
  group('FileOidcStore', () {
    late Directory tempDir;
    late File storeFile;
    late FileOidcStore store;
    late Logger logger;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('oidc_cli_store_test_');
      storeFile = File('${tempDir.path}/store.json');
      logger = _MockLogger();
      when(() => logger.err(any())).thenReturn(null);
      store = FileOidcStore(file: storeFile, logger: logger);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('getConfig returns empty map when store file is missing', () async {
      final config = await store.getConfig();
      expect(config, isEmpty);
    });

    test('can be instantiated with a default (non-injected) logger', () {
      final defaultStore = FileOidcStore(file: storeFile);
      expect(defaultStore, isNotNull);
    });

    test(
      'userHome() builds a path under HOME/USERPROFILE/.oidc_cli/store.json',
      () {
        final home =
            Platform.environment['HOME'] ??
            Platform.environment['USERPROFILE'] ??
            '.';
        final userHomeStore = FileOidcStore.userHome(logger: logger);
        expect(userHomeStore.file.path, contains(home));
        expect(userHomeStore.file.path, contains('.oidc_cli'));
        expect(userHomeStore.file.path, endsWith('store.json'));
      },
    );

    test('getConfig returns empty map when the store file is empty', () async {
      storeFile
        ..createSync(recursive: true)
        ..writeAsStringSync('');

      final config = await store.getConfig();
      expect(config, isEmpty);
    });

    test(
      'setConfig creates missing parent directories before writing',
      () async {
        final nestedFile = File(
          '${tempDir.path}/nested/does/not/exist/store.json',
        );
        final nestedStore = FileOidcStore(file: nestedFile, logger: logger);

        await nestedStore.setConfig({'issuer': 'https://example.com'});

        expect(nestedFile.existsSync(), isTrue);
        final config = await nestedStore.getConfig();
        expect(config['issuer'], 'https://example.com');
      },
    );

    test('setConfig persists and getConfig reads it back', () async {
      await store.setConfig({'issuer': 'https://example.com'});

      final config = await store.getConfig();
      expect(config['issuer'], 'https://example.com');

      final raw =
          jsonDecode(storeFile.readAsStringSync()) as Map<String, dynamic>;
      expect(raw['config'], isA<Map<String, dynamic>>());
    });

    test('setMany/getMany are namespaced and manager-scoped', () async {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        values: {
          'k1': 'v1',
          'k2': 'v2',
        },
      );
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm2',
        values: {
          'k1': 'v3',
        },
      );

      final m1 = await store.getMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        keys: {'k1', 'k2'},
      );
      expect(m1, {'k1': 'v1', 'k2': 'v2'});

      final m2 = await store.getMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm2',
        keys: {'k1', 'k2'},
      );
      expect(m2, {'k1': 'v3'});
    });

    test('getAllKeys returns keys without prefix for a managerId', () async {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        values: {
          'k1': 'v1',
          'k2': 'v2',
        },
      );

      final keys = await store.getAllKeys(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
      );

      expect(keys, {'k1', 'k2'});
    });

    test('removeMany deletes only requested keys', () async {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        values: {
          'k1': 'v1',
          'k2': 'v2',
        },
      );

      await store.removeMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        keys: {'k2'},
      );

      final remaining = await store.getMany(
        OidcStoreNamespace.secureTokens,
        managerId: 'm1',
        keys: {'k1', 'k2'},
      );
      expect(remaining, {'k1': 'v1'});
    });

    test(
      'written store file is created with 0600 (owner rw only) on POSIX',
      () async {
        await store.setConfig({'issuer': 'https://example.com'});

        expect(storeFile.existsSync(), isTrue);
        // 0x1FF masks the permission bits; 0x180 == 0o600 (owner read+write).
        expect(storeFile.statSync().mode & 0x1FF, 0x180);
      },
      // dart:io has no chmod; the 0600 enforcement shells out to `chmod`,
      // which only applies on POSIX. On Windows access is governed by the
      // per-user profile ACL instead.
      skip: Platform.isWindows ? 'POSIX-only file permission check' : false,
    );

    test('overwriting an existing store stays 0600 on POSIX', () async {
      await store.setConfig({'issuer': 'https://first.example'});
      await store.setConfig({'issuer': 'https://second.example'});

      final config = await store.getConfig();
      expect(config['issuer'], 'https://second.example');
      if (!Platform.isWindows) {
        expect(storeFile.statSync().mode & 0x1FF, 0x180);
      }
      // The temp file used for the atomic write must not linger.
      expect(File('${storeFile.path}.tmp').existsSync(), isFalse);
    });

    group('manager isolation', () {
      const ns = OidcStoreNamespace.session;
      const ids = ['a', 'session', 'response', 'a.b'];

      Future<void> seed() async {
        await store.setMany(ns, values: {'k': 'default-k', 'only': 'd'});
        for (final id in ids) {
          await store.setMany(ns, managerId: id, values: {'k': 'm-$id'});
        }
      }

      test('getAllKeys(managerId: null) returns only default keys', () async {
        await seed();
        expect(await store.getAllKeys(ns), {'k', 'only'});
      });

      test('each named manager sees only its own keys', () async {
        await seed();
        await store.setMany(ns, managerId: 'a', values: {'extra': 'x'});
        expect(await store.getAllKeys(ns, managerId: 'a'), {'k', 'extra'});
        for (final id in ids.where((i) => i != 'a')) {
          expect(await store.getAllKeys(ns, managerId: id), {'k'}, reason: id);
          expect(
            await store.getMany(ns, managerId: id, keys: {'k'}),
            {'k': 'm-$id'},
          );
        }
        expect(await store.getMany(ns, keys: {'k'}), {'k': 'default-k'});
      });

      test('a default-manager sweep does not delete named data', () async {
        await seed();
        final swept = await store.getAllKeys(ns);
        await store.removeMany(ns, keys: swept);
        expect(await store.getAllKeys(ns), isEmpty);
        for (final id in ids) {
          expect(
            await store.getMany(ns, managerId: id, keys: {'k'}),
            {'k': 'm-$id'},
            reason: id,
          );
        }
      });

      test('no manager id can alias a default key', () async {
        // discoveryDocument keys are URLs, so default keys can hold `/`.
        const dd = OidcStoreNamespace.discoveryDocument;
        await store.setMany(dd, values: {'a/k': 'default-slash'});
        await store.setMany(dd, managerId: 'a', values: {'k': 'm-a'});
        expect(
          await store.getMany(dd, keys: {'a/k'}),
          {'a/k': 'default-slash'},
        );
        expect(await store.getAllKeys(dd), {'a/k'});
        expect(
          await store.getMany(dd, managerId: 'a', keys: {'k'}),
          {'k': 'm-a'},
        );
        await store.setMany(dd, managerId: 'x/y', values: {'k': 'xy'});
        expect(await store.getAllKeys(dd, managerId: 'x'), isEmpty);
        expect(await store.getAllKeys(dd, managerId: 'x/y'), {'k'});
      });

      test('default keys keep the layout written by oidc_cli 1.0.4', () async {
        await store.setMany(ns, values: {'k': 'v'});
        final raw =
            jsonDecode(storeFile.readAsStringSync()) as Map<String, dynamic>;
        expect(raw, {'session/k': 'v'});
      });
    });

    group('upgrade from the oidc_cli 1.0.4 layout', () {
      // 1.0.4 joined `<namespace>/<managerId>/<key>` for named managers and
      // `<namespace>/<key>` for the default manager.
      void writeLegacy(Map<String, String> entries) {
        storeFile
          ..createSync(recursive: true)
          ..writeAsStringSync(jsonEncode(entries));
      }

      Map<String, dynamic> raw() =>
          jsonDecode(storeFile.readAsStringSync()) as Map<String, dynamic>;

      test(
        'named managers keep their data and the default stays clean',
        () async {
          writeLegacy({
            'session/k': 'default',
            'session/a/k': 'm-a',
            'session/a.b/k': 'm-a.b',
            'session/response/k': 'm-response',
          });
          // A default-manager operation never moves a named manager's data,
          // and does not list it either.
          expect(await store.getAllKeys(OidcStoreNamespace.session), {'k'});
          expect(raw().keys, contains('session/a/k'));
          expect(
            await store.getMany(
              OidcStoreNamespace.session,
              managerId: 'a.b',
              keys: {'k'},
            ),
            {'k': 'm-a.b'},
          );
          expect(
            await store.getAllKeys(
              OidcStoreNamespace.session,
              managerId: 'response',
            ),
            {'k'},
          );
          expect(
            await store.getMany(
              OidcStoreNamespace.session,
              managerId: 'a',
              keys: {'k'},
            ),
            {'k': 'm-a'},
          );
          final after = raw();
          expect(after['session/k'], 'default');
          // Once each named manager has run, the default view is clean.
          expect(await store.getAllKeys(OidcStoreNamespace.session), {'k'});
          expect(after.keys.where((k) => k.startsWith('session/a/')), isEmpty);
          expect(
            after.keys.where((k) => k.startsWith('session/response/')),
            isEmpty,
          );
        },
      );

      test(
        'a failed write leaves the old entries in place and readable',
        () async {
          when(() => logger.warn(any())).thenReturn(null);
          writeLegacy({'session/k': 'default', 'session/a/k': 'm-a'});
          // Make the atomic-write temp path unusable so persisting fails.
          Directory('${storeFile.path}.tmp').createSync();
          expect(
            await store.getMany(
              OidcStoreNamespace.session,
              managerId: 'a',
              keys: {'k'},
            ),
            {'k': 'm-a'},
          );
          expect(raw()['session/a/k'], 'm-a');
          expect(raw()['session/k'], 'default');
        },
      );

      group("the default manager's forgetUser sweep", () {
        const ns = OidcStoreNamespace.secureTokens;
        const registration = 'client_registration.https://op.example.com';
        const named = {'refresh_token': 'work-rt', registration: 'work-reg'};

        // What `OidcUserManagerBase.forgetUser` does through `cleanUpStore`
        // for a manager with a null id.
        Future<void> sweep() async {
          final keys = await store.getAllKeys(ns);
          await store.removeMany(
            ns,
            keys: keys
                .where((k) => !k.startsWith('client_registration.'))
                .toSet(),
          );
        }

        Future<Map<String, String>> readWork() => store.getMany(
          ns,
          managerId: 'work',
          keys: named.keys.toSet(),
        );

        setUp(() {
          writeLegacy({
            'secureTokens/refresh_token': 'default-rt',
            'secureTokens/$registration': 'default-reg',
            'secureTokens/work/refresh_token': 'work-rt',
            'secureTokens/work/$registration': 'work-reg',
          });
        });

        Future<void> expectDefaultSwept() async {
          expect(
            await store.getMany(ns, keys: {'refresh_token', registration}),
            {registration: 'default-reg'},
          );
        }

        test('before the named manager runs keeps its data', () async {
          await sweep();
          expect(await readWork(), named);
          await expectDefaultSwept();
        });

        test('after the named manager ran keeps its data', () async {
          expect(await readWork(), named);
          await sweep();
          expect(await readWork(), named);
          await expectDefaultSwept();
        });
      });

      test('an exact default key containing "/" stays usable', () async {
        const ns = OidcStoreNamespace.secureTokens;
        writeLegacy({'secureTokens/x/y': 'v'});
        expect(await store.getMany(ns, keys: {'x/y'}), {'x/y': 'v'});
        await store.setMany(ns, values: {'x/y': 'w'});
        expect(await store.getMany(ns, keys: {'x/y'}), {'x/y': 'w'});
        await store.removeMany(ns, keys: {'x/y'});
        expect(await store.getMany(ns, keys: {'x/y'}), isEmpty);
      });

      group('default keys that contain "/" or "."', () {
        const ns = OidcStoreNamespace.secureTokens;
        const keys = [
          'client_registration.https://op.example.com',
          'client_registration.https://op.example.com/realms/a',
        ];
        const dd = OidcStoreNamespace.discoveryDocument;
        const urlKey =
            'https://op.example.com/.well-known/openid-configuration';
        const sidecar = '$urlKey::oidc_discovery_fetched_at';

        test('round-trip when freshly written', () async {
          for (final k in keys) {
            await store.setMany(ns, values: {k: 'record'});
            expect(await store.getMany(ns, keys: {k}), {k: 'record'});
          }
          await store.setMany(dd, values: {urlKey: 'd', sidecar: '1'});
          expect(await store.getMany(dd, keys: {urlKey, sidecar}), {
            urlKey: 'd',
            sidecar: '1',
          });
          expect(await store.getAllKeys(ns), keys.toSet());
          final file = raw();
          for (final k in keys) {
            expect(file['secureTokens/$k'], 'record');
          }
        });

        test('stay default keys when loaded from a 1.0.4 file', () async {
          writeLegacy({
            for (final k in keys) 'secureTokens/$k': 'record',
            'discoveryDocument/$urlKey': 'd',
            'discoveryDocument/$sidecar': '1',
          });
          expect(await store.getAllKeys(ns), keys.toSet());
          expect(await store.getMany(ns, keys: keys.toSet()), {
            for (final k in keys) k: 'record',
          });
          expect(await store.getMany(dd, keys: {urlKey, sidecar}), {
            urlKey: 'd',
            sidecar: '1',
          });
          // A named manager's run does not take them either.
          expect(
            await store.getMany(ns, managerId: 'm', keys: keys.toSet()),
            isEmpty,
          );
          expect(raw()['secureTokens/${keys.first}'], 'record');
        });
      });

      test('a named manager moves only its own entries, and only when it '
          'runs', () async {
        writeLegacy({
          'session/k': 'default',
          'session/a/k': 'm-a',
          'session/b/k': 'm-b',
          'secureTokens/a/client_registration.https://op.example.com/x':
              'reg-a',
        });
        await store.getMany(OidcStoreNamespace.session, keys: {'k'});
        await store.setMany(
          OidcStoreNamespace.session,
          values: {'z': '1'},
        );
        await store.removeMany(OidcStoreNamespace.session, keys: {'z'});
        expect(raw().keys, contains('session/a/k'));
        expect(raw().keys, contains('session/b/k'));

        await store.getAllKeys(OidcStoreNamespace.session, managerId: 'a');
        final afterA = raw();
        expect(afterA.keys, isNot(contains('session/a/k')));
        expect(
          afterA.keys,
          isNot(
            contains(
              'secureTokens/a/client_registration.https://op.example.com/x',
            ),
          ),
        );
        expect(afterA.keys, contains('session/b/k'));
        expect(
          await store.getMany(
            OidcStoreNamespace.secureTokens,
            managerId: 'a',
            keys: {'client_registration.https://op.example.com/x'},
          ),
          {'client_registration.https://op.example.com/x': 'reg-a'},
        );
        expect(
          await store.getMany(
            OidcStoreNamespace.session,
            managerId: 'b',
            keys: {'k'},
          ),
          {'k': 'm-b'},
        );
      });

      test('discoveryDocument entries are copied, never moved', () async {
        // A default-manager key is a URL, so `discoveryDocument/a/<url>`
        // cannot be told apart from a default key and must stay readable.
        const url = 'https://issuer.example/.well-known/openid-configuration';
        writeLegacy({
          'discoveryDocument/$url': 'd',
          'discoveryDocument/a/$url': 'm',
        });
        expect(
          await store.getMany(
            OidcStoreNamespace.discoveryDocument,
            managerId: 'a',
            keys: {url},
          ),
          {url: 'm'},
        );
        expect(
          await store.getMany(
            OidcStoreNamespace.discoveryDocument,
            keys: {url},
          ),
          {url: 'd'},
        );
        expect(raw()['discoveryDocument/a/$url'], 'm');
      });
    });

    test('invalid JSON store content is treated as empty (no throw)', () async {
      storeFile
        ..createSync(recursive: true)
        ..writeAsStringSync('this is not json');

      final config = await store.getConfig();
      expect(config, isEmpty);

      final keys = await store.getAllKeys(OidcStoreNamespace.secureTokens);
      expect(keys, isEmpty);

      // One error log for each read.
      verify(() => logger.err(any())).called(2);
    });

    group('a store file that is not what we wrote', () {
      const notObjects = ['[]', 'null', '5', '"secret-value"'];

      for (final content in notObjects) {
        test('$content reads as empty at every start', () async {
          storeFile.writeAsStringSync(content);

          for (var start = 1; start <= 2; start++) {
            final next = FileOidcStore(file: storeFile, logger: logger);
            expect(await next.getConfig(), isEmpty);
            expect(
              await next.getAllKeys(OidcStoreNamespace.secureTokens),
              isEmpty,
            );
          }
        });

        test('$content is replaced by the next write', () async {
          storeFile.writeAsStringSync(content);

          await store.setConfig({'issuer': 'https://example.com'});

          final next = FileOidcStore(file: storeFile, logger: logger);
          expect(await next.getConfig(), {'issuer': 'https://example.com'});
        });
      }

      test('a config that is not an object reads as empty', () async {
        storeFile.writeAsStringSync('{"config": "secret-value"}');

        for (var start = 1; start <= 2; start++) {
          final next = FileOidcStore(file: storeFile, logger: logger);
          expect(await next.getConfig(), isEmpty);
        }
      });

      test('the content of an unreadable file is not logged', () async {
        for (final content in [
          '{"k": "secret-value',
          '"secret-value"',
          '{"config": "secret-value"}',
        ]) {
          storeFile.writeAsStringSync(content);
          await store.getConfig();
        }

        final logged = verify(() => logger.err(captureAny())).captured;
        expect(logged, hasLength(3));
        expect(logged.join('\n'), isNot(contains('secret-value')));
      });
    });
  });
}
