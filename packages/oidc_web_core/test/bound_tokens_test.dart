// Encrypted tokens belong to the name they are stored under, and tabs take turns
// to write them.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'support/web_crypto_1_2_2.dart';

const _prefix = 'bound-tokens';
const _tokens = OidcStoreNamespace.secureTokens;
const _list = '$_prefix.keys.secureTokens';

const _store = OidcWebStore(storagePrefix: _prefix);
const _strict = OidcWebStore(
  storagePrefix: _prefix,
  encryption: OidcWebStoreEncryption.required,
);

final _bound = matches(r'^oidcenc\.v1\.[\w=-]+\.[\w=-]+\.name$');

@JS('eval')
external JSAny? _eval(String code);

String? _raw(String name) => web.window.localStorage.getItem('$_prefix.$name');

void _put(String name, String value) =>
    web.window.localStorage.setItem('$_prefix.$name', value);

/// Replaces `crypto.subtle.encrypt` with [body], in which `original` is the
/// browser's own.
void _replaceEncrypt(String body) {
  _eval('''
    globalThis.oidcTestEncrypt = SubtleCrypto.prototype.encrypt;
    SubtleCrypto.prototype.encrypt = function (...args) {
      const original = () => globalThis.oidcTestEncrypt.apply(this, args);
      $body
    };
  ''');
  addTearDown(
    () => _eval('SubtleCrypto.prototype.encrypt = globalThis.oidcTestEncrypt'),
  );
}

/// Makes every encryption wait until the returned function is called, and tells
/// through [reached] when the first one does.
void Function() _holdEncrypt(Completer<void> reached) {
  globalContext['oidcTestReached'] = (() {
    if (!reached.isCompleted) {
      reached.complete();
    }
  }).toJS;
  _eval('''
    globalThis.oidcTestGate = new Promise((go) => {
      globalThis.oidcTestGo = go;
    });
  ''');
  _replaceEncrypt('''
    globalThis.oidcTestReached();
    return globalThis.oidcTestGate.then(original);
  ''');
  return () => _eval('globalThis.oidcTestGo()');
}

void main() {
  void forgetStored() {
    for (final storage in [
      web.window.localStorage,
      web.window.sessionStorage,
    ]) {
      final names = [for (var i = 0; i < storage.length; i++) storage.key(i)!];
      for (final name in names) {
        if (name.startsWith('$_prefix.')) {
          storage.removeItem(name);
        }
      }
    }
    OidcWebCrypto.debugReset();
  }

  setUp(() async {
    forgetStored();
    await _store.init();
  });
  tearDown(forgetStored);

  group('an encrypted token belongs to its name', () {
    test('the names stay the same, the value says that it is bound', () async {
      await _store.setMany(_tokens, values: {'k': 'v'});
      await _store.setMany(_tokens, values: {'k': 'v'}, managerId: 'a');

      expect(_raw('secureTokens.k'), _bound);
      expect(_raw('a.secureTokens.k'), _bound);
      expect(_raw('keys.secureTokens'), '["k"]');
      expect(_raw('a.keys.secureTokens'), '["k"]');
    });

    test(
      'one that was moved to another key counts as missing and stays',
      () async {
        await _store.setMany(_tokens, values: {'at': 'AT', 'rt': 'RT'});
        final at = _raw('secureTokens.at')!;
        final rt = _raw('secureTokens.rt')!;
        _put('secureTokens.at', rt);
        _put('secureTokens.rt', at);

        for (final store in [_store, _strict]) {
          expect(await store.getMany(_tokens, keys: {'at', 'rt'}), isEmpty);
        }
        expect(_raw('secureTokens.at'), rt);
        expect(_raw('secureTokens.rt'), at);
      },
    );

    test('one that was copied to another manager counts as missing', () async {
      await _store.setMany(_tokens, values: {'k': 'of a'}, managerId: 'a');
      _put('b.secureTokens.k', _raw('a.secureTokens.k')!);

      expect(await _store.get(_tokens, key: 'k', managerId: 'b'), isNull);
      expect(await _store.get(_tokens, key: 'k', managerId: 'a'), 'of a');
    });

    test('1.2.2 takes it for missing and does not hand it out', () async {
      await _store.setMany(_tokens, values: {'k': 'v'});

      expect(
        await WebCrypto122.read(_raw('secureTokens.k')!, recordKey: _prefix),
        isNull,
      );
    });

    test('a format of a later version counts as missing and stays', () async {
      await _store.setMany(_tokens, values: {'k': 'v'});
      final later = _raw('secureTokens.k')!.replaceAll('.name', '.other');
      _put('secureTokens.k', later);

      expect(await _store.getMany(_tokens, keys: {'k'}), isEmpty);
      expect(_raw('secureTokens.k'), later);
    });
  });

  group('the first read converts', () {
    for (final (what, write) in <(String, Future<String> Function())>[
      ('plaintext', () async => 'v'),
      ('a value of 1.2.2', () => WebCrypto122.encrypt('v', recordKey: _prefix)),
    ]) {
      test(what, () async {
        _put('a.secureTokens.k', await write());
        _put('a.keys.secureTokens', '["k"]');

        for (var i = 0; i < 2; i++) {
          expect(await _store.get(_tokens, key: 'k', managerId: 'a'), 'v');
          expect(_raw('a.secureTokens.k'), _bound);
        }
        expect(_raw('a.keys.secureTokens'), '["k"]');
      });
    }

    test('and leaves a value of 1.2.2 alone if encrypting fails', () async {
      final old = await WebCrypto122.encrypt('v', recordKey: _prefix);
      _put('secureTokens.k', old);
      _replaceEncrypt("return Promise.reject(new Error('no'));");

      for (final store in [_store, _strict]) {
        expect(await store.get(_tokens, key: 'k'), 'v');
      }
      expect(_raw('secureTokens.k'), old);
    });

    test('and leaves plaintext alone if encrypting fails. Only a store that '
        'requires encryption throws', () async {
      _put('secureTokens.k', 'v');
      _replaceEncrypt("return Promise.reject(new Error('no'));");

      expect(await _store.get(_tokens, key: 'k'), 'v');
      await expectLater(
        _strict.get(_tokens, key: 'k'),
        throwsA(isA<OidcException>()),
      );
      expect(_raw('secureTokens.k'), 'v');
    });

    test('and leaves the value alone if localStorage is full', () async {
      final old = await WebCrypto122.encrypt('v', recordKey: _prefix);
      _put('secureTokens.k', old);
      _eval('''
        globalThis.oidcTestSetItem = Storage.prototype.setItem;
        Storage.prototype.setItem = function (name, value) {
          if (name === '$_prefix.secureTokens.k') {
            throw new DOMException('full', 'QuotaExceededError');
          }
          return globalThis.oidcTestSetItem.call(this, name, value);
        };
      ''');
      addTearDown(
        () => _eval('Storage.prototype.setItem = globalThis.oidcTestSetItem'),
      );

      for (final store in [_store, _strict]) {
        expect(await store.get(_tokens, key: 'k'), 'v');
      }
      expect(_raw('secureTokens.k'), old);
    });
  });

  group('two tabs', () {
    test(
      'a sign-out while the other tab converts the token is final',
      () async {
        _put('secureTokens.k', 'v');
        _put('keys.secureTokens', '["k"]');
        final converting = Completer<void>();
        final goOn = _holdEncrypt(converting);

        final read = _store.get(_tokens, key: 'k');
        await converting.future;
        final removal = _store.removeMany(_tokens, keys: {'k'});
        await Future<void>.delayed(const Duration(milliseconds: 100));
        goOn();
        await Future.wait([read, removal]);

        expect(_raw('secureTokens.k'), isNull);
        expect(_raw('keys.secureTokens'), '[]');
      },
    );

    test('a newer token that the other tab saves while this one converts the '
        'old one stays', () async {
      _put('secureTokens.k', 'old');
      _put('keys.secureTokens', '["k"]');
      final converting = Completer<void>();
      final goOn = _holdEncrypt(converting);

      final read = _store.get(_tokens, key: 'k');
      await converting.future;
      final write = _store.setMany(_tokens, values: {'k': 'new'});
      goOn();
      await Future.wait([read, write]);

      expect(await _store.get(_tokens, key: 'k'), 'new');
    });

    test('a removal that follows a write removes it', () async {
      final write = _store.setMany(_tokens, values: {'k': 'v'});
      final removal = _store.removeMany(_tokens, keys: {'k'});
      await Future.wait([write, removal]);

      expect(_raw('secureTokens.k'), isNull);
      expect(_raw('keys.secureTokens'), '[]');
    });

    test('two writes at the same time list both keys', () async {
      await Future.wait([
        _store.setMany(_tokens, values: {'x': 'v'}),
        _store.setMany(_tokens, values: {'y': 'v'}),
      ]);

      expect(
        jsonDecode(web.window.localStorage.getItem(_list)!),
        unorderedEquals(['x', 'y']),
      );
    });

    test('a tab that hangs with the lock keeps the others waiting only for a '
        'moment', () async {
      final frame = web.HTMLIFrameElement();
      web.document.body!.append(frame);
      // A tear-off of an external member isn't allowed.
      // ignore: unnecessary_lambdas
      addTearDown(() => frame.remove());
      final hangs = Completer<void>();
      frame.contentWindow!.navigator.locks
          .request(
            'oidc.tokens.$_prefix',
            web.LockOptions(),
            ((web.Lock? _) {
              hangs.complete();
              return Completer<void>().future.toJS;
            }).toJS,
          )
          .toDart
          .ignore();
      await hangs.future;

      final sinceWrite = Stopwatch()..start();
      await _store
          .setMany(_tokens, values: {'k': 'v'})
          .timeout(const Duration(seconds: 10));

      expect(sinceWrite.elapsedMilliseconds, greaterThan(500));
      expect(await _store.get(_tokens, key: 'k'), 'v');
    });

    test('without locks in the browser everything still works', () async {
      final navigator = web.window.navigator as JSObject;
      _eval('''
        Object.defineProperty(
          navigator, 'locks', {value: undefined, configurable: true})
      ''');
      addTearDown(() => navigator.delete('locks'.toJS));
      _put('secureTokens.old', 'v');

      await _store.setMany(_tokens, values: {'k': 'v'});
      expect(await _store.getMany(_tokens, keys: {'k', 'old'}), {
        'k': 'v',
        'old': 'v',
      });
      expect(_raw('secureTokens.old'), _bound);
      await _store.removeMany(_tokens, keys: {'k'});
      expect(_raw('secureTokens.k'), isNull);
    });
  });

  group('a rebuilt key list', () {
    // Not a list, as after a browser that lost part of its storage.
    const damaged = 'damaged';

    test('has a key that begins like a namespace', () async {
      _put('secureTokens.state.user', 'v');
      _put('keys.secureTokens', damaged);

      expect(await _store.getAllKeys(_tokens), {'state.user'});
    });

    test('has a key that another list could name but does not', () async {
      _put('secureTokens.state.user', 'v');
      _put('secureTokens.keys.state', '["other"]');
      _put('keys.secureTokens', damaged);

      expect(await _store.getAllKeys(_tokens), {'state.user'});
    });

    test('leaves the values and lists of a manager whose id begins like a '
        'namespace to that manager', () async {
      const customer = 'secureTokens.customer';
      const ofState = OidcStoreNamespace.state;
      const ofResponse = OidcStoreNamespace.stateResponse;
      await _store.set(_tokens, key: 'own', value: 'v');
      await _store.set(_tokens, key: 'k', value: 'v', managerId: customer);
      await _store.set(ofState, key: 'k', value: 'v', managerId: customer);
      await _store.set(ofResponse, key: 'k', value: 'v', managerId: customer);
      // Kept per tab, with the list.
      await _store.set(
        OidcStoreNamespace.session,
        key: 'k',
        value: 'v',
        managerId: customer,
      );
      _put('$customer.session.k', 'of an earlier version');
      _put('keys.secureTokens', damaged);

      expect(await _store.getAllKeys(_tokens), {'own'});
      expect(await _store.getAllKeys(_tokens, managerId: customer), {'k'});
    });

    test(
      "leaves a key out if the other manager's list can't be read",
      () async {
        for (final list in [damaged, '["k",1]']) {
          _put('secureTokens.state.k', 'v');
          _put('secureTokens.keys.state', list);
          _put('keys.secureTokens', damaged);

          expect(await _store.getAllKeys(_tokens), isEmpty, reason: list);
        }
      },
    );

    test("with two that can't be read, a key goes to the manager with the "
        'longer id, whichever list is read first', () async {
      for (final (namespace, id) in [
        (_tokens, 'secureTokens.customer'),
        (OidcStoreNamespace.state, 'state'),
        (OidcStoreNamespace.session, 'session'),
      ]) {
        for (final managerFirst in [true, false]) {
          _put('$id.secureTokens.k', 'v');
          _put('$id.keys.secureTokens', damaged);
          _put('keys.${namespace.value}', damaged);
          final reason = '$id, manager first: $managerFirst';

          if (!managerFirst) {
            expect(await _store.getAllKeys(namespace), isEmpty, reason: reason);
          }
          expect(await _store.getAllKeys(_tokens, managerId: id), {
            'k',
          }, reason: reason);
          expect(await _store.getAllKeys(namespace), isEmpty, reason: reason);
        }
      }
    });
  });
}
