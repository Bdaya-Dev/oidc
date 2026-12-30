// The manager and its store each have locks of the browser that all tabs share.
// They are always taken in the same order, so no two tabs wait for each other.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'support/tab.dart';

const _prefix = 'lock-order';

/// Notes which locks the page holds whenever it asks for one more.
Set<String> _noteLocks() {
  final asked = <String>{};
  final held = <String>[];
  // The purpose is enough, the rest is a hash or the prefix.
  String purpose(String name) => name.split('.').take(2).join('.');
  final locks = web.window.navigator.locks;
  final noting = JSObject()
    // A tear-off of an external member isn't allowed.
    // ignore: unnecessary_lambdas
    ..['query'] = (() => locks.query()).toJS
    ..['request'] = ((JSString jsName, JSObject options, JSFunction onAnswer) {
      final name = jsName.toDart;
      JSPromise<JSAny?> answer(web.Lock? lock) {
        final work = onAnswer.callAsFunction(null, lock)! as JSPromise<JSAny?>;
        if (lock == null) {
          return work;
        }
        held.add(name);
        return work.toDart.whenComplete(() => held.remove(name)).toJS;
      }

      Future<JSAny?> request() async {
        // A lock that was just given back isn't held any more after this.
        await Future<void>.delayed(Duration.zero);
        asked.add([...held, name].map(purpose).join(' > '));
        return locks.request(name, options, answer.toJS).toDart;
      }

      return request().toJS;
    }).toJS;
  final descriptor = JSObject()
    ..['value'] = noting
    ..['configurable'] = true.toJS;
  globalContext
      .getProperty<JSObject>('Object'.toJS)
      .callMethod<JSAny?>(
        'defineProperty'.toJS,
        web.window.navigator,
        'locks'.toJS,
        descriptor,
      );
  // Deleting the page's own value shows the browser's again.
  addTearDown(() => (web.window.navigator as JSObject).delete('locks'.toJS));
  return asked;
}

void main() {
  late Provider provider;

  setUp(() {
    provider = Provider(_prefix)..forgetStored();
    OidcWebCrypto.debugReset();
  });
  tearDown(() {
    provider.forgetStored();
    OidcWebCrypto.debugReset();
  });

  test("the store's lock is the last one a tab asks for", () async {
    final asked = _noteLocks();

    final tab = await provider.openTab();
    expect(
      await tab.loginPassword(username: 'user', password: 'pass'),
      isNotNull,
    );
    expect(await tab.refreshToken(), isNotNull);
    await tab.dispose();

    // What an earlier version stored is converted while it is loaded.
    for (final key in provider.storedSession) {
      final value = await provider.store.get(
        OidcStoreNamespace.secureTokens,
        key: key,
      );
      provider.putRaw(key, value!);
    }
    final reloaded = await provider.openTab();
    expect(reloaded.currentUser, isNotNull);
    expect(await reloaded.refreshToken(), isNotNull);
    await reloaded.forgetUser();
    expect(provider.storedSession, isEmpty);

    // Nobody asks for another lock while holding the one of the store.
    expect(asked, contains('oidc.refresh > oidc.store > oidc.tokens'));
    expect(asked.where((order) => order.contains('oidc.tokens > ')), isEmpty);
    expect(asked.where((order) => order.contains('oidc.store > ')), {
      'oidc.refresh > oidc.store > oidc.tokens',
      'oidc.store > oidc.tokens',
    });
  });

  test('a sign-in and a sign-out in two tabs never wait for each other for '
      'ever', () async {
    // A tab that waits too long for a lock takes it over and says so. That
    // would end a wait for each other, but it must not come to that.
    final warnings = <String>[];
    final logs = Logger.root.onRecord
        .where((record) => record.loggerName == 'Oidc.OidcWebLock')
        .listen((record) => warnings.add('${record.message} ${record.error}'));
    addTearDown(logs.cancel);

    final first = await provider.openTab();
    final second = await provider.openTab();
    for (var round = 0; round < 6; round++) {
      final (signsIn, signsOut) = round.isEven
          ? (first, second)
          : (second, first);
      // So that there is something to delete.
      await signsOut.loginPassword(username: 'user', password: 'pass');
      // Converted by a read, for which a manager holds no lock.
      provider.putRaw('old', 'v');

      final works = [
        () => signsIn.loginPassword(username: 'user', password: 'pass'),
        signsOut.forgetUser,
        () => signsOut.store.get(OidcStoreNamespace.secureTokens, key: 'old'),
      ];
      await Future.wait([
        for (final work in round % 4 < 2 ? works : works.reversed) work(),
      ]).timeout(const Duration(seconds: 20));

      final stored = provider.storedSession;
      expect(stored, anyOf(isEmpty, sessionKeys), reason: 'round $round');
      expect(
        (await first.store.getAllKeys(
          OidcStoreNamespace.secureTokens,
        )).intersection(sessionKeys),
        stored,
        reason: 'round $round',
      );
    }
    expect(warnings, isEmpty);
  });
}
