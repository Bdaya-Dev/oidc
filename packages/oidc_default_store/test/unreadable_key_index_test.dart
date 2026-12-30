import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/html_stub.dart'
    if (dart.library.js_interop) 'package:oidc_default_store/src/html_web.dart'
    as html;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _namespaces = [
  OidcStoreNamespace.state,
  OidcStoreNamespace.stateResponse,
  OidcStoreNamespace.secureTokens,
  OidcStoreNamespace.session,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    html.window.localStorage.clear();
    html.window.sessionStorage.clear();
  });

  Future<OidcDefaultStore> start() async {
    // .insecure(): only the key index is under test, and the strict default
    // needs the real encrypted web store, which the VM doesn't have.
    final store = OidcDefaultStore.insecure()..testIsWeb = true;
    await store.init();
    return store;
  }

  group('an index of stored keys that cannot be read', () {
    const unreadable = {
      'cut off': '["a","',
      'not a list': '{"a":1}',
      'a string': '"a"',
      'a number': '7',
      'null': 'null',
      'empty text': '',
    };

    for (final entry in unreadable.entries) {
      for (final namespace in _namespaces) {
        test('${entry.key} in ${namespace.value} reads as empty, on two '
            'starts, and the next write repairs it', () async {
          (namespace == OidcStoreNamespace.session
                  ? html.window.sessionStorage
                  : html.window.localStorage)
              .setItem('oidc.keys.${namespace.value}', entry.value);

          for (var i = 0; i < 2; i++) {
            final store = await start();
            expect(await store.getAllKeys(namespace), isEmpty);
            expect(await store.getStatesWithResponses(), isEmpty);
          }

          await (await start()).setMany(namespace, values: {'k': 'v'});
          expect(await (await start()).getAllKeys(namespace), {'k'});
          await (await start()).removeMany(namespace, keys: {'k'});
          expect(await (await start()).getAllKeys(namespace), isEmpty);
        });
      }
    }

    test('keeps the keys that are text in a partly readable list', () async {
      html.window.localStorage.setItem('oidc.keys.state', '["a",1,null,"b"]');

      expect(await (await start()).getAllKeys(OidcStoreNamespace.state), {
        'a',
        'b',
      });
    });

    test('in the shared session index of an earlier version does not stop '
        'the tab from starting', () async {
      html.window.localStorage.setItem('oidc.keys.session', '["a","');
      html.window.sessionStorage.setItem('oidc.keys.session', '{');
      html.window.sessionStorage.setItem('oidc.session.a', 'v');

      for (var i = 0; i < 2; i++) {
        expect(await (await start()).getAllKeys(OidcStoreNamespace.session), {
          'a',
        });
      }
    });
  });

  group('an index that is rebuilt', () {
    const tokens = OidcStoreNamespace.secureTokens;
    const index = 'oidc.keys.secureTokens';
    final storage = html.window.localStorage;

    test('has a key that begins like a namespace', () async {
      storage
        ..setItem('oidc.secureTokens.state.user', 'v')
        ..setItem('oidc.secureTokens.keys.state', '["other"]')
        ..setItem(index, 'damaged');

      expect(await (await start()).getAllKeys(tokens), {'state.user'});
    });

    test('leaves the values and indexes of a manager whose id begins like a '
        'namespace to that manager', () async {
      const customer = 'secureTokens.customer';
      final store = await start();
      await store.set(tokens, key: 'own', value: 'v');
      for (final namespace in _namespaces) {
        await store.set(namespace, key: 'k', value: 'v', managerId: customer);
      }
      storage
        // The session values are kept per tab, with their index.
        ..setItem('oidc.$customer.session.k', 'of an earlier version')
        ..setItem(index, 'damaged');

      final next = await start();
      expect(await next.getAllKeys(tokens), {'own'});
      expect(await next.getAllKeys(tokens, managerId: customer), {'k'});
    });

    test("leaves a key out if another manager's index can't be read", () async {
      for (final other in ['damaged', '["k",1]']) {
        storage
          ..setItem('oidc.secureTokens.state.k', 'v')
          ..setItem('oidc.secureTokens.keys.state', other)
          ..setItem(index, 'damaged');

        expect(
          await (await start()).getAllKeys(tokens),
          isEmpty,
          reason: other,
        );
      }
    });

    test("with two that can't be read, a token stays with its manager, "
        'whichever index is read first', () async {
      for (final (namespace, id) in [
        (tokens, 'secureTokens.customer'),
        (OidcStoreNamespace.state, 'state'),
        (OidcStoreNamespace.session, 'session'),
      ]) {
        for (final managerFirst in [true, false]) {
          storage
            ..setItem('oidc.$id.secureTokens.currentToken', 'token')
            ..setItem('oidc.$id.keys.secureTokens', 'damaged')
            ..setItem('oidc.keys.${namespace.value}', 'damaged');
          final reason = '$id, manager first: $managerFirst';

          final store = await start();
          if (!managerFirst) {
            expect(await store.getAllKeys(namespace), isEmpty, reason: reason);
          }
          expect(
            await store.get(tokens, key: 'currentToken', managerId: id),
            'token',
            reason: reason,
          );
          expect(await store.getAllKeys(namespace), isEmpty, reason: reason);
          expect(await store.getAllKeys(tokens, managerId: id), {
            'currentToken',
          }, reason: reason);
        }
      }
    });
  });

  test('a token that the index does not name is not used, and is '
      'deleted', () async {
    const tokens = OidcStoreNamespace.secureTokens;
    const name = 'oidc.secureTokens.currentToken';
    html.window.localStorage.setItem('oidc.keys.secureTokens', '[]');
    html.window.localStorage.setItem(name, 'left behind');

    for (var i = 0; i < 2; i++) {
      expect(await (await start()).get(tokens, key: 'currentToken'), isNull);
      expect(html.window.localStorage.getItem(name), isNull);
    }

    await (await start()).set(tokens, key: 'currentToken', value: 'new');
    expect(await (await start()).get(tokens, key: 'currentToken'), 'new');
  });

  group('signing out when the index of keys cannot be read', () {
    const tokens = OidcStoreNamespace.secureTokens;
    const session = {
      'currentToken': 'token',
      'currentUserInfo': 'info',
      'code_verifier.abc': 'verifier',
    };
    const damaged = {
      'cut off': '["curr',
      'not a list': '{}',
      'partly readable': '["currentUserInfo",1]',
    };

    for (final MapEntry(key: damage, value: index) in damaged.entries) {
      for (final managerId in [null, 'm']) {
        test('removes every key of ${managerId ?? 'the default manager'} and '
            'of no other ($damage)', () async {
          // Ids that equal a namespace name write under the default prefix.
          final others = [null, 'm', 'other', 'secureTokens', 'state']
            ..remove(managerId);
          final first = await start();
          await first.setMany(tokens, values: session, managerId: managerId);
          for (final other in others) {
            await first.setMany(
              tokens,
              values: {'currentToken': 'of $other'},
              managerId: other,
            );
          }
          html.window.localStorage.setItem(
            ['oidc', ?managerId, 'keys', 'secureTokens'].join('.'),
            index,
          );

          final store = await start();
          final keys = await store.getAllKeys(tokens, managerId: managerId);
          expect(keys, session.keys.toSet());
          await store.removeMany(tokens, keys: keys, managerId: managerId);

          final next = await start();
          expect(
            await next.getMany(
              tokens,
              keys: session.keys.toSet(),
              managerId: managerId,
            ),
            isEmpty,
          );
          expect(await next.getAllKeys(tokens, managerId: managerId), isEmpty);
          for (final other in others) {
            expect(
              await next.get(tokens, key: 'currentToken', managerId: other),
              'of $other',
            );
          }
        });
      }
    }
  });
}
