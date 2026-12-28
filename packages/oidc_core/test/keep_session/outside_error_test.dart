// An error of the store or of a callback in the app's settings says nothing
// about the stored session, so start-up keeps it.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Refuses to write the session while [broken] is set.
class _BrokenStore extends OidcMemoryStore {
  bool broken = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (broken && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('write');
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

/// Whether the callbacks below throw.
var _throws = false;

T _maybeThrow<T>(T value) =>
    _throws ? throw StateError('the app server is down') : value;

/// A start in which one thing outside the session fails.
final Map<String, Scenario Function({required bool offlineAuth})> _failures = {
  'saving the checked session': ({required offlineAuth}) => Scenario(
    offlineAuth: offlineAuth,
    // Asked about sessions that were refused, not about this.
    shouldRemoveInvalidToken: (_, _) => true,
  ),
  'saving a refreshed session': ({required offlineAuth}) =>
      Scenario(offlineAuth: offlineAuth, accessTokenExpired: true),
  'getIdToken': ({required offlineAuth}) => Scenario(
    offlineAuth: offlineAuth,
    getIdToken: (_) async => _maybeThrow(null),
  ),
  'getExpiresIn': ({required offlineAuth}) => Scenario(
    offlineAuth: offlineAuth,
    accessTokenExpired: true,
    getExpiresIn: (_) => _maybeThrow(null),
  ),
  'isLoadedTokenAcceptable': ({required offlineAuth}) => Scenario(
    offlineAuth: offlineAuth,
    isLoadedTokenAcceptable: (_, _) => _maybeThrow(null),
  ),
};

void main() {
  setUp(() => _throws = false);

  for (final MapEntry(key: name, value: scenario) in _failures.entries) {
    for (final offlineAuth in [false, true]) {
      for (final mode in OidcInitMode.values) {
        test('$name fails, offline auth $offlineAuth (${mode.name})', () async {
          await inFakeTime(() async {
            final store = _BrokenStore();
            final h = Harness(scenario(offlineAuth: offlineAuth));
            await h.prepare(mode, secureStore: store);
            store.broken = name.startsWith('saving');
            _throws = true;
            await h.manager.init();
            await h.settle();

            expect(await h.sessionKept, isTrue);
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            if (offlineAuth && name == 'getExpiresIn') {
              // Counts as a refresh that failed, which offline auth absorbs.
              expect(h.signedIn, isTrue);
              await h.manager.dispose();
              return;
            }
            expect(h.signedIn, isFalse);
            final kept = h.events.whereType<OidcStoredSessionKeptEvent>();
            expect(kept.single, same(h.manager.keptSession));
            expect(
              kept.single.reason,
              name.startsWith('saving')
                  ? OidcStoredSessionKeptReason.storeWriteFailed
                  : OidcStoredSessionKeptReason.checkFailed,
            );
            expect(kept.single.retryMayHelp, isTrue);

            store.broken = false;
            _throws = false;
            expect((await h.manager.restoreSession())?.uid, 'user-1');
            expect(h.manager.keptSession, isNull);
            await h.manager.dispose();
          });
        });
      }
    }
  }

  for (final mode in OidcInitMode.values) {
    test(
      'a getExpiresIn that throws after a refresh keeps the new refresh token '
      '(${mode.name})',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              accessTokenExpired: true,
              getExpiresIn: (_) => _maybeThrow(null),
            ),
          )..rotating = true;
          _throws = true;
          await h.start(mode);
          expect(await h.storedRefreshToken(), 'rt-2');

          _throws = false;
          expect((await h.manager.restoreSession())?.uid, 'user-1');
          await h.manager.dispose();
        });
      },
    );

    // The refresh that follows is the one an expired access token gets.
    for (final offlineAuth in [false, true]) {
      test(
        'UserInfo 401, then an answer with a wrong signature, offline auth '
        '$offlineAuth (${mode.name})',
        () async {
          await withStarted(
            Scenario(
              offlineAuth: offlineAuth,
              userInfo: UserInfo.rejectsStoredToken,
              refresh: Refresh.forgedSigner,
            ),
            mode,
            (h) async {
              expect(h.signedIn, isFalse);
              expect(await h.sessionKept, isTrue);
              expect(h.kept, [OidcStoredSessionKeptReason.newIdTokenRejected]);
              expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
              expect(h.events.whereType<OidcUserInfoFailedEvent>(), isEmpty);
            },
          );
        },
      );
    }
  }
}
