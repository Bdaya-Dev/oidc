// A cache-first check that ends with an error leaves nobody signed in and the
// stored session in place.

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Fails the check's own read of the stored session, after [gate].
class _FailingStore extends OidcMemoryStore {
  _FailingStore({this.gate});

  final Completer<void>? gate;
  var _reads = 0;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    // The read before this one restores the user.
    if (namespace == OidcStoreNamespace.secureTokens &&
        keys.contains(OidcConstants_Store.currentToken) &&
        ++_reads == 3) {
      await gate?.future;
      throw StateError('stored-text');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

void _expectOneFailedCheck(Harness h) {
  final kept = h.events.whereType<OidcStoredSessionKeptEvent>().single;
  expect(kept.reason, OidcStoredSessionKeptReason.checkFailed);
  expect(kept.retryMayHelp, isTrue);
  expect(kept.oauthErrorCode, isNull);
  expect(kept.httpStatusCode, isNull);
  expect(kept.additionalInfo, isEmpty);
  expect(h.manager.keptSession, same(kept));
}

Future<void> _expectKeptThenRestored(Harness h) async {
  _expectOneFailedCheck(h);
  expect(h.signedIn, isFalse);
  expect(h.users.last, isNull);
  expect(await h.sessionKept, isTrue);
  expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);

  h.scenario.refresh = Refresh.ok;
  final restored = await h.manager.restoreSession();
  expect(restored?.keystore, isNotNull);
}

void main() {
  for (final offlineAuth in [false, true]) {
    test('a store read that fails, offline auth $offlineAuth', () async {
      final records = <LogRecord>[];
      final logs = Logger.root.onRecord.listen(records.add);
      addTearDown(logs.cancel);
      await inFakeTime(() async {
        final h = Harness(Scenario(offlineAuth: offlineAuth));
        await h.prepare(
          OidcInitMode.cacheFirst,
          secureStore: _FailingStore(),
        );
        await h.manager.init();
        await h.settle();

        expect(h.users.whereType<OidcUser>(), isNotEmpty);
        expect(h.signedIn, isFalse);
        expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
        _expectOneFailedCheck(h);
        final restored = await h.manager.restoreSession();
        expect(restored?.keystore, isNotNull);
        await h.manager.dispose();
      });
      final text = records.map(
        (r) => '${r.message} ${r.error} ${r.stackTrace}',
      );
      expect(text.join(), contains('StateError'));
      expect(text.join(), isNot(contains('stored-text')));
    });
  }

  test('a shouldRemoveInvalidToken that throws', () async {
    await inFakeTime(() async {
      var throws = true;
      final h = Harness(
        Scenario(
          refresh: Refresh.status503,
          accessTokenExpired: true,
          storedKeys: true,
          shouldRemoveInvalidToken: (user, errors) =>
              throws ? throw StateError('policy') : null,
        ),
      );
      await h.start(OidcInitMode.cacheFirst);
      throws = false;
      await _expectKeptThenRestored(h);
      await h.manager.dispose();
    });
  });

  test('a copy of the restored user goes too', () async {
    await inFakeTime(() async {
      late Harness h;
      var first = true;
      h = Harness(
        Scenario(
          refresh: Refresh.noIdToken,
          accessTokenExpired: true,
          storedKeys: true,
          shouldRemoveInvalidToken: (user, errors) =>
              throw StateError('policy'),
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (first) {
                  first = false;
                  await h.manager.refreshToken();
                  h.scenario.refresh = Refresh.status503;
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.cacheFirst);

      expect(h.signedIn, isFalse);
      expect(await h.storedRefreshToken(), 'rt-2');
      _expectOneFailedCheck(h);
      await h.manager.dispose();
    });
  });

  test('a sign-out that overtakes the check is all that happens', () async {
    await inFakeTime(() async {
      final gate = Completer<void>();
      final h = Harness(Scenario());
      await h.prepare(
        OidcInitMode.cacheFirst,
        secureStore: _FailingStore(gate: gate),
      );
      await h.manager.init();
      // The check is at its read.
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.manager.forgetUser();
      gate.complete();
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(h.manager.keptSession, isNull);
      expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
      await h.manager.dispose();
    });
  });

  test('somebody who signed in meanwhile stays signed in', () async {
    await inFakeTime(() async {
      final gate = Completer<void>();
      final h = Harness(Scenario());
      await h.prepare(
        OidcInitMode.cacheFirst,
        secureStore: _FailingStore(gate: gate),
      );
      await h.manager.init();
      await h.signInAsOther();
      gate.complete();
      await h.settle();

      expect(h.manager.currentUser?.uid, 'user-2');
      expect(h.manager.keptSession, isNull);
      expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
      await h.manager.dispose();
    });
  });
}
