@TestOn('browser')
library;

// ignore_for_file: prefer_const_constructors

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Flips a single character of a base64url segment, keeping it a
/// well-formed base64url string (so decoding still succeeds) but changing
/// the underlying bytes -- used to simulate a corrupted/tampered ciphertext
/// (GCM auth-tag mismatch) rather than a malformed envelope.
String _tamperBase64Url(String segment) {
  const alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  final chars = segment.split('');
  final index = chars.lastIndexWhere((c) => c != '=');
  final current = chars[index];
  final replacement =
      alphabet[(alphabet.indexOf(current) + 1) % alphabet.length];
  chars[index] = replacement;
  return chars.join();
}

/// Simulates two tabs of one origin: `localStorage` is shared, while each
/// tab keeps its own `sessionStorage`, swapped into the page by [activate].
class _Tab {
  final Map<String, String> _session = {};
  static _Tab? _active;

  void activate() {
    if (identical(_active, this)) {
      return;
    }
    final previous = _active;
    if (previous != null) {
      previous._session.clear();
      final storage = web.window.sessionStorage;
      for (var i = 0; i < storage.length; i++) {
        final key = storage.key(i)!;
        previous._session[key] = storage.getItem(key)!;
      }
    }
    web.window.sessionStorage.clear();
    for (final entry in _session.entries) {
      web.window.sessionStorage.setItem(entry.key, entry.value);
    }
    _active = this;
  }

  void close() {
    if (identical(_active, this)) {
      web.window.sessionStorage.clear();
      _active = null;
    }
    _session.clear();
  }
}

/// The `storagePrefix` of every store here.
const _prefixes = [
  'roundtrip',
  'ciphertext',
  'cv',
  'ivunique',
  'legacy',
  'corrupt',
  'remove',
  'plain',
  'session-default',
  'session-missing',
  'session-local',
  'other-namespaces',
  'fallback-preferred',
  'fallback-required',
  'tabs',
  'mig',
];

/// Removes what these tests write. Other test files share this origin's
/// localStorage and may run at the same time, so nothing here clears it all.
void _forgetStored() {
  final storage = web.window.localStorage;
  final own = [
    for (var i = 0; i < storage.length; i++)
      if (_prefixes.any((prefix) => storage.key(i)!.startsWith('$prefix.')))
        storage.key(i)!,
  ];
  for (final key in own) {
    storage.removeItem(key);
  }
}

void main() {
  setUp(() {
    _Tab._active = null;
    web.window.sessionStorage.clear();
    _forgetStored();
    OidcWebCrypto.debugReset();
  });

  test(
    'isOidcWebEncryptedEnvelope tells ciphertext from legacy plaintext',
    () async {
      const store = OidcWebStore(storagePrefix: 'envelope-helper');
      await store.init();
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'access_token': 'v'},
      );
      final raw = web.window.localStorage.getItem(
        'envelope-helper.secureTokens.access_token',
      );
      expect(isOidcWebEncryptedEnvelope(raw!), isTrue);
      expect(isOidcWebEncryptedEnvelope('plain-token'), isFalse);
    },
  );

  group('OidcWebStore secureTokens encryption at rest', () {
    test('round-trips a value through setMany/getMany', () async {
      const store = OidcWebStore(storagePrefix: 'roundtrip');
      await store.init();

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'access_token': 'super-secret-token-value'},
      );
      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'access_token'},
      );

      expect(result['access_token'], 'super-secret-token-value');
    });

    test(
      'persists ciphertext (an oidcenc.v1. envelope), not plaintext',
      () async {
        const store = OidcWebStore(storagePrefix: 'ciphertext');
        await store.init();
        const plaintext = 'super-secret-token-value';

        await store.setMany(
          OidcStoreNamespace.secureTokens,
          values: {'access_token': plaintext},
        );

        final raw = web.window.localStorage.getItem(
          'ciphertext.secureTokens.access_token',
        );
        expect(raw, isNotNull);
        expect(raw, startsWith(oidcWebCryptoEnvelopePrefixV1));
        expect(raw, isNot(contains(plaintext)));
      },
    );

    test(
      'a state code_verifier (audit #324 item 20) is persisted as ciphertext',
      () async {
        const store = OidcWebStore(storagePrefix: 'cv');
        await store.init();
        const verifier = 'super-secret-code-verifier';

        await store.setStateCodeVerifier(
          state: 'state-1',
          codeVerifier: verifier,
        );

        // setStateCodeVerifier routes through the secureTokens namespace, so
        // the raw localStorage value is an encrypted envelope, not plaintext.
        final raw = web.window.localStorage.getItem(
          'cv.secureTokens.code_verifier.state-1',
        );
        expect(raw, isNotNull);
        expect(raw, startsWith(oidcWebCryptoEnvelopePrefixV1));
        expect(raw, isNot(contains(verifier)));

        // ...and it decrypts back to the original on the read path.
        expect(await store.getStateCodeVerifier('state-1'), verifier);
      },
    );

    test('uses a fresh random IV per write', () async {
      const store = OidcWebStore(storagePrefix: 'ivunique');
      await store.init();
      const rawKey = 'ivunique.secureTokens.k';

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'k': 'same-value'},
      );
      final first = web.window.localStorage.getItem(rawKey);

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'k': 'same-value'},
      );
      final second = web.window.localStorage.getItem(rawKey);

      expect(first, isNotNull);
      expect(second, isNotNull);
      // Same plaintext, same key -> different envelopes (different IVs).
      expect(first, isNot(equals(second)));

      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'k'},
      );
      expect(result['k'], 'same-value');
    });

    test('reads a legacy plaintext value through, then upgrades it to an '
        'envelope on the next write', () async {
      const store = OidcWebStore(storagePrefix: 'legacy');
      await store.init();
      const rawKey = 'legacy.secureTokens.refresh_token';

      // Simulate a value written before this feature existed.
      web.window.localStorage.setItem(rawKey, 'legacy-plaintext-value');

      final readBefore = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'refresh_token'},
      );
      expect(readBefore['refresh_token'], 'legacy-plaintext-value');
      // Reading doesn't rewrite -- still plaintext on disk.
      expect(web.window.localStorage.getItem(rawKey), 'legacy-plaintext-value');

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'refresh_token': 'legacy-plaintext-value'},
      );

      final rawAfter = web.window.localStorage.getItem(rawKey);
      expect(rawAfter, startsWith(oidcWebCryptoEnvelopePrefixV1));

      final readAfter = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'refresh_token'},
      );
      expect(readAfter['refresh_token'], 'legacy-plaintext-value');
    });

    test('an envelope of an unknown version is a miss and stays on disk, not '
        'plaintext', () async {
      // A later release's format, read after a rollback to this one.
      const store = OidcWebStore(storagePrefix: 'newer');
      await store.init();
      const rawKey = 'newer.secureTokens.refresh_token';
      const newer = 'oidcenc.v2.AAAAAAAAAAAAAAAA.BBBBBBBBBBBBBBBB';
      web.window.localStorage.setItem(rawKey, newer);

      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'refresh_token'},
      );

      expect(result, isEmpty);
      expect(web.window.localStorage.getItem(rawKey), newer);
    });

    test('a tampered envelope (bad GCM auth tag) is treated as a miss, not a '
        'throw', () async {
      const store = OidcWebStore(storagePrefix: 'corrupt');
      await store.init();
      const rawKey = 'corrupt.secureTokens.k';

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'k': 'value'},
      );
      final original = web.window.localStorage.getItem(rawKey)!;
      final parts = original
          .substring(oidcWebCryptoEnvelopePrefixV1.length)
          .split('.');
      final tampered =
          '$oidcWebCryptoEnvelopePrefixV1'
          '${parts[0]}.${_tamperBase64Url(parts[1])}';
      web.window.localStorage.setItem(rawKey, tampered);

      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'k'},
      );

      expect(result.containsKey('k'), isFalse);
    });

    test('removeMany deletes the stored value', () async {
      const store = OidcWebStore(storagePrefix: 'remove');
      await store.init();

      await store.setMany(OidcStoreNamespace.secureTokens, values: {'k': 'v'});
      expect(
        web.window.localStorage.getItem('remove.secureTokens.k'),
        isNotNull,
      );

      await store.removeMany(OidcStoreNamespace.secureTokens, keys: {'k'});

      expect(web.window.localStorage.getItem('remove.secureTokens.k'), isNull);
      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'k'},
      );
      expect(result.containsKey('k'), isFalse);
    });

    test('non-secureTokens namespaces (e.g. state) remain plaintext '
        '(regression guard)', () async {
      const store = OidcWebStore(storagePrefix: 'plain');
      await store.init();

      await store.setMany(
        OidcStoreNamespace.state,
        values: {'s': 'state-value'},
      );

      final raw = web.window.localStorage.getItem('plain.state.s');
      expect(raw, 'state-value');
    });
  });

  group(
    'OidcWebStore session namespace (sessionStorage location, default)',
    () {
      test(
        'setMany/getMany/removeMany round-trip through window.sessionStorage',
        () async {
          const store = OidcWebStore(storagePrefix: 'session-default');
          await store.init();

          await store.setMany(
            OidcStoreNamespace.session,
            values: {'sid': 'abc123'},
          );

          // Written to sessionStorage, NOT localStorage.
          expect(
            web.window.sessionStorage.getItem('session-default.session.sid'),
            'abc123',
          );
          expect(
            web.window.localStorage.getItem('session-default.session.sid'),
            isNull,
          );

          final result = await store.getMany(
            OidcStoreNamespace.session,
            keys: {'sid'},
          );
          expect(result['sid'], 'abc123');

          await store.removeMany(OidcStoreNamespace.session, keys: {'sid'});
          expect(
            web.window.sessionStorage.getItem('session-default.session.sid'),
            isNull,
          );
          final afterRemove = await store.getMany(
            OidcStoreNamespace.session,
            keys: {'sid'},
          );
          expect(afterRemove.containsKey('sid'), isFalse);
        },
      );

      test('a missing session key is simply absent from getMany', () async {
        const store = OidcWebStore(storagePrefix: 'session-missing');
        await store.init();

        final result = await store.getMany(
          OidcStoreNamespace.session,
          keys: {'nope'},
        );
        expect(result.containsKey('nope'), isFalse);
      });
    },
  );

  group('OidcWebStore session namespace (localStorage location)', () {
    test('setMany/getMany/removeMany round-trip through window.localStorage '
        'instead of sessionStorage', () async {
      const store = OidcWebStore(
        storagePrefix: 'session-local',
        webSessionManagementLocation:
            OidcWebStoreSessionManagementLocation.localStorage,
      );
      await store.init();

      await store.setMany(
        OidcStoreNamespace.session,
        values: {'sid': 'xyz789'},
      );

      expect(
        web.window.localStorage.getItem('session-local.session.sid'),
        'xyz789',
      );
      expect(
        web.window.sessionStorage.getItem('session-local.session.sid'),
        isNull,
      );

      final result = await store.getMany(
        OidcStoreNamespace.session,
        keys: {'sid'},
      );
      expect(result['sid'], 'xyz789');

      await store.removeMany(OidcStoreNamespace.session, keys: {'sid'});
      expect(
        web.window.localStorage.getItem('session-local.session.sid'),
        isNull,
      );
    });
  });

  group('OidcWebStore other namespaces (request, discoveryDocument, '
      'stateResponse) share the plain default* path with state', () {
    test('getMany/removeMany round-trip through the shared default storage '
        'path for the discoveryDocument namespace (regression guard: only '
        'setMany was exercised for a non-session/secureTokens namespace '
        'before)', () async {
      const store = OidcWebStore(storagePrefix: 'other-namespaces');
      await store.init();

      await store.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: {'doc': '{"issuer":"https://op.example.com"}'},
      );

      final result = await store.getMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'doc'},
      );
      expect(result['doc'], '{"issuer":"https://op.example.com"}');

      await store.removeMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'doc'},
      );
      final afterRemove = await store.getMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'doc'},
      );
      expect(afterRemove.containsKey('doc'), isFalse);
    });
  });

  group('when WebCrypto/IndexedDB are unavailable', () {
    test('OidcWebStoreEncryption.preferred falls back to a warned plaintext '
        'write', () async {
      const store = OidcWebStore(storagePrefix: 'fallback-preferred');
      OidcWebCrypto.debugForceUnavailable = true;
      await store.init();

      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'k': 'plain-fallback-value'},
      );

      final raw = web.window.localStorage.getItem(
        'fallback-preferred.secureTokens.k',
      );
      expect(raw, 'plain-fallback-value');

      final result = await store.getMany(
        OidcStoreNamespace.secureTokens,
        keys: {'k'},
      );
      expect(result['k'], 'plain-fallback-value');
    });

    test(
      'OidcWebStoreEncryption.required throws instead of writing plaintext',
      () async {
        const store = OidcWebStore(
          storagePrefix: 'fallback-required',
          encryption: OidcWebStoreEncryption.required,
        );
        OidcWebCrypto.debugForceUnavailable = true;
        await store.init();

        await expectLater(
          store.setMany(
            OidcStoreNamespace.secureTokens,
            values: {'k': 'value'},
          ),
          throwsA(isA<OidcException>()),
        );

        expect(
          web.window.localStorage.getItem('fallback-required.secureTokens.k'),
          isNull,
        );
      },
    );

    test('OidcWebStoreEncryption.required throws for a value it cannot decrypt '
        'without the key, keeps it, and reads it once the key is there '
        'again', () async {
      const store = OidcWebStore(
        storagePrefix: 'fallback-required',
        encryption: OidcWebStoreEncryption.required,
      );
      const rawKey = 'fallback-required.secureTokens.k';
      await store.init();
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {'k': 'value'},
      );
      final envelope = web.window.localStorage.getItem(rawKey);

      // The next page load.
      OidcWebCrypto.debugReset();
      OidcWebCrypto.debugForceUnavailable = true;
      await store.init();
      Future<Map<String, String>> read(String key) =>
          store.getMany(OidcStoreNamespace.secureTokens, keys: {key});
      await expectLater(read('k'), throwsA(isA<OidcException>()));
      expect(await read('never-stored'), isEmpty);
      expect(web.window.localStorage.getItem(rawKey), envelope);

      OidcWebCrypto.debugForceUnavailable = false;
      expect(await read('k'), {'k': 'value'});
    });

    test('OidcWebStoreEncryption.preferred encrypts again once the key can be '
        'loaded', () async {
      const store = OidcWebStore(storagePrefix: 'fallback-preferred');
      Future<String> write(String value) async {
        await store.setMany(
          OidcStoreNamespace.secureTokens,
          values: {'k': value},
        );
        return web.window.localStorage.getItem(
          'fallback-preferred.secureTokens.k',
        )!;
      }

      OidcWebCrypto.debugForceUnavailable = true;
      expect(await write('first'), 'first');

      OidcWebCrypto.debugForceUnavailable = false;
      expect(isOidcWebEncryptedEnvelope(await write('second')), isTrue);
    });
  });

  group('session namespace index is scoped to the tab', () {
    const session = OidcStoreNamespace.session;

    test('a removeMany in one tab does not drop the other tab keys', () async {
      const store = OidcWebStore(storagePrefix: 'tabs');
      final tabA = _Tab();
      final tabB = _Tab();

      tabA.activate();
      await store.setMany(session, values: {'user': 'a', 'a-only': '1'});
      tabB.activate();
      await store.setMany(session, values: {'user': 'b'});

      tabA.activate();
      await store.removeMany(session, keys: {'user'});
      expect(await store.getAllKeys(session), {'a-only'});

      tabB.activate();
      expect(await store.getMany(session, keys: {'user'}), {'user': 'b'});
      expect(await store.getAllKeys(session), {'user'});
    });

    test('keeps a per-manager index per tab', () async {
      const store = OidcWebStore(storagePrefix: 'tabs');
      final tabA = _Tab()..activate();
      await store.setMany(session, values: {'user': 'a'}, managerId: 'm');
      final tabB = _Tab()..activate();
      await store.setMany(session, values: {'user': 'b'}, managerId: 'm');
      tabA.activate();
      await store.removeMany(session, keys: {'user'}, managerId: 'm');
      tabB.activate();
      expect(await store.getAllKeys(session, managerId: 'm'), {'user'});
    });

    test('keys of a closed tab do not leak into later tabs', () async {
      const store = OidcWebStore(storagePrefix: 'tabs');
      final closed = _Tab()..activate();
      await store.setMany(session, values: {'old1': '1', 'old2': '2'});
      closed.close();

      _Tab().activate();
      expect(await store.getAllKeys(session), isEmpty);
    });

    test('localStorage location keeps the shared index', () async {
      const store = OidcWebStore(
        storagePrefix: 'tabs',
        webSessionManagementLocation:
            OidcWebStoreSessionManagementLocation.localStorage,
      );
      _Tab().activate();
      await store.setMany(session, values: {'k': '1'});
      _Tab().activate();
      expect(await store.getAllKeys(session), {'k'});
    });

    test('other namespaces keep their shared localStorage index', () async {
      const store = OidcWebStore(storagePrefix: 'tabs');
      _Tab().activate();
      await store.setMany(OidcStoreNamespace.state, values: {'s': '1'});
      _Tab().activate();
      expect(await store.getAllKeys(OidcStoreNamespace.state), {'s'});
    });
  });

  group('migration of the legacy localStorage session index', () {
    const session = OidcStoreNamespace.session;

    test('an upgraded open tab keeps the keys it holds, per manager, and drops '
        'the shared entries on the first read', () async {
      const store = OidcWebStore(storagePrefix: 'mig');
      _Tab().activate();
      web.window.sessionStorage
        ..setItem('mig.session.user', 'u')
        ..setItem('mig.m.session.mkey', 'mu')
        ..setItem('mig.session.', 'empty key')
        ..setItem('other.session.foreign', 'f')
        ..setItem('unrelated', 'x');
      web.window.localStorage
        ..setItem('mig.keys.session', '["user","gone"]')
        ..setItem('mig.m.keys.session', '["mkey"]');

      expect(await store.getAllKeys(session), {'user'});
      expect(web.window.localStorage.getItem('mig.keys.session'), isNull);
      expect(await store.getAllKeys(session, managerId: 'm'), {'mkey'});
      expect(web.window.localStorage.getItem('mig.m.keys.session'), isNull);
    });

    test(
      'a second tab upgraded after the first still finds its keys',
      () async {
        const store = OidcWebStore(storagePrefix: 'mig');
        final tabA = _Tab()..activate();
        web.window.sessionStorage.setItem('mig.session.user', 'a');
        final tabB = _Tab()..activate();
        web.window.sessionStorage.setItem('mig.session.user', 'b');
        web.window.localStorage.setItem('mig.keys.session', '["user"]');

        tabA.activate();
        expect(await store.getAllKeys(session), {'user'});
        tabB.activate();
        expect(await store.getAllKeys(session), {'user'});
        await store.removeMany(session, keys: {'user'});
        tabA.activate();
        expect(await store.getAllKeys(session), {'user'});
      },
    );

    test('merges legacy keys into an index the tab already has', () async {
      const store = OidcWebStore(storagePrefix: 'mig');
      _Tab().activate();
      web.window.sessionStorage
        ..setItem('mig.session.old', 'o')
        ..setItem('mig.session.new', 'n')
        ..setItem('mig.keys.session', '["new","ghost"]');
      web.window.localStorage.setItem('mig.keys.session', '["old"]');

      // `ghost` has no value but was in the tab's own index: it is kept.
      expect(await store.getAllKeys(session), {'old', 'new', 'ghost'});
      expect(web.window.localStorage.getItem('mig.keys.session'), isNull);
    });

    test('writing keys leaves no session index in localStorage', () async {
      const store = OidcWebStore(storagePrefix: 'mig');
      _Tab().activate();
      await store.setMany(session, values: {'k': '1'});
      expect(web.window.localStorage.getItem('mig.keys.session'), isNull);
      await store.removeMany(session, keys: {'k'});
      expect(web.window.localStorage.getItem('mig.keys.session'), isNull);
    });

    test('leaves the shared index alone when sessions live in '
        'localStorage', () async {
      const store = OidcWebStore(
        storagePrefix: 'mig',
        webSessionManagementLocation:
            OidcWebStoreSessionManagementLocation.localStorage,
      );
      web.window.localStorage.setItem('mig.keys.session', '["k"]');
      expect(await store.getAllKeys(session), {'k'});
      expect(web.window.localStorage.getItem('mig.keys.session'), isNotNull);
    });
  });

  group('an index of stored keys that cannot be read', () {
    const unreadable = {
      'cut off': '["a","',
      'not a list': '{"a":1}',
      'a string': '"a"',
      'a number': '7',
      'null': 'null',
      'empty text': '',
    };
    const namespaces = [
      OidcStoreNamespace.state,
      OidcStoreNamespace.stateResponse,
      OidcStoreNamespace.secureTokens,
      OidcStoreNamespace.session,
    ];

    for (final entry in unreadable.entries) {
      for (final namespace in namespaces) {
        test('${entry.key} in ${namespace.value} reads as empty, on two '
            'starts, and the next write repairs it', () async {
          final indexKey = 'oidc.keys.${namespace.value}';
          (namespace == OidcStoreNamespace.session
                  ? web.window.sessionStorage
                  : web.window.localStorage)
              .setItem(indexKey, entry.value);

          for (var start = 0; start < 2; start++) {
            const store = OidcWebStore();
            await store.init();
            expect(await store.getAllKeys(namespace), isEmpty);
            expect(await store.getStatesWithResponses(), isEmpty);
          }

          await const OidcWebStore().setMany(namespace, values: {'k': 'v'});
          expect(await const OidcWebStore().getAllKeys(namespace), {'k'});
          await const OidcWebStore().removeMany(namespace, keys: {'k'});
          expect(await const OidcWebStore().getAllKeys(namespace), isEmpty);
        });
      }
    }

    test('keeps the keys that are text in a partly readable list', () async {
      web.window.localStorage.setItem('oidc.keys.state', '["a",1,null,"b"]');

      expect(await const OidcWebStore().getAllKeys(OidcStoreNamespace.state), {
        'a',
        'b',
      });
    });

    test('in the shared session index of an earlier version does not stop '
        'the tab from starting', () async {
      web.window.localStorage.setItem('oidc.keys.session', '["a","');
      web.window.sessionStorage.setItem('oidc.keys.session', '{');
      web.window.sessionStorage.setItem('oidc.session.a', 'v');

      for (var start = 0; start < 2; start++) {
        expect(
          await const OidcWebStore().getAllKeys(OidcStoreNamespace.session),
          {'a'},
        );
      }
    });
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
    Future<OidcWebStore> start() async {
      const store = OidcWebStore();
      await store.init();
      return store;
    }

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
          web.window.localStorage.setItem(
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
