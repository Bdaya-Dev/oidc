// Two tabs of the app share one stored session. Whichever refreshes later uses
// what the other one saved, or waits for it.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// Whose reads and writes of the session can fail.
class _Store extends OidcMemoryStore {
  bool failsToRead = false;

  /// Runs before a read of the session.
  Future<void> Function()? onRead;

  /// How many writes still work, or null while all of them do. One that fails
  /// leaves nothing of what was stored.
  int? writesLeft;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (writesLeft case final left?
        when namespace == OidcStoreNamespace.secureTokens) {
      if (left == 0) {
        await removeMany(
          namespace,
          keys: values.keys.toSet(),
          managerId: managerId,
        );
        throw StateError('the store cannot be written');
      }
      writesLeft = left - 1;
    }
    return super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens && failsToRead) {
      throw StateError('the store cannot be read');
    }
    if (onRead case final onRead?
        when namespace == OidcStoreNamespace.secureTokens) {
      await onRead();
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Locks that fail before it is anybody's turn.
class _BrokenLocks extends FakeLocks {
  @override
  Future<T> run<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) => throw StateError('no locks now');
}

/// A store that can't load the whole session while [failsToLoad].
class _FlakyStore extends OidcMemoryStore {
  bool failsToLoad = false;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => failsToLoad && keys.length > 1
      ? throw StateError('locked')
      : super.getMany(namespace, keys: keys, managerId: managerId);
}

/// The calls that refresh the session, as the access token they return.
final _calls = <String, Future<String?> Function(OidcUserManagerBase manager)>{
  'getAccessToken()': (m) => m.getAccessToken(forceRefresh: true),
  'refreshToken()': (m) async => (await m.refreshToken())?.token.accessToken,
  'signInSilent()': (m) async => (await m.signInSilent())?.token.accessToken,
};

/// Two tabs over one store and one provider, which accepts each refresh token
/// once and takes two seconds for every request. The browser has no locks.
Future<(Harness, Harness)> _twoTabs(
  Scenario Function() scenario,
  OidcInitMode mode,
) async {
  final a = Harness(scenario())
    ..rotating = true
    ..nextRefreshToken = 'rt-a';
  final b = Harness(scenario(), issuer: a.issuer, store: a.store)
    ..rotating = true
    ..nextRefreshToken = 'rt-b';
  final spent = <String>{};
  for (final tab in [a, b]) {
    tab.onRequest = (request) async {
      if (request.url.path == '/token') {
        final sent = request.bodyFields['refresh_token']!;
        if (!spent.add(sent)) tab.spend(sent);
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    };
  }
  await b.prepare(mode);
  await a.prepare(mode);
  for (final tab in [a, b]) {
    tab.manager
      ..web = true
      ..locks = (FakeLocks()..exist = false);
  }
  return (a, b);
}

/// Refreshes with a field of the app, which never shares a refresh.
Future<OidcUser?> _refreshAlone(TestManager manager) =>
    manager.refreshToken(extraBodyFields: {'tenant': 'a'});

void main() {
  for (final refreshOnlyAtExpiry in [true, false]) {
    test('both stay signed in when they refresh at the same moment, only at '
        'the expiry: $refreshOnlyAtExpiry', () async {
      await inFakeTime(seconds: 9000, () async {
        final (a, b) = await _twoTabs(
          () => Scenario(
            storedKeys: true,
            userInfo: UserInfo.ok,
            refreshOnlyAtExpiry: refreshOnlyAtExpiry,
          ),
          OidcInitMode.cacheFirst,
        );
        await a.manager.init();
        await b.manager.init();
        await a.settle();
        a.users.clear();
        b.users.clear();
        await Future<void>.delayed(const Duration(minutes: 61));

        for (final tab in [a, b]) {
          expect(tab.manager.currentUser?.token.refreshToken, 'rt-a');
          expect(tab.users, isNot(contains(isNull)));
        }
        expect(await a.storedRefreshToken(), 'rt-a');
        expect([...a.sentRefreshTokens, ...b.sentRefreshTokens], ['rt', 'rt']);
        await a.manager.dispose();
        await b.manager.dispose();
      });
    });
  }

  for (final mode in OidcInitMode.values) {
    for (final gap in [0, 1, 3, 5]) {
      test('both are signed in when the second opens $gap seconds after the '
          'first, ${mode.name}', () async {
        await inFakeTime(() async {
          final (a, b) = await _twoTabs(
            () => Scenario(
              accessTokenExpired: true,
              storedKeys: true,
              userInfo: UserInfo.ok,
            ),
            mode,
          );
          final first = a.manager.init();
          await Future<void>.delayed(Duration(seconds: gap));
          await Future.wait([first, b.manager.init()]);
          await a.settle();

          // After three seconds the first tab has saved its new refresh token,
          // but not its session yet. So the second one sends that token.
          final newest = gap < 3 ? 'rt-a' : 'rt-b';
          expect(a.manager.currentUser?.token.refreshToken, newest);
          expect(b.manager.currentUser?.token.refreshToken, newest);
          expect(await a.storedRefreshToken(), newest);
          await a.manager.dispose();
          await b.manager.dispose();
        });
      });
    }
  }

  group('before a refresh is sent:', () {
    Future<void> run(
      Future<void> Function(Harness h) check, {
      bool offlineAuth = false,
      _Store? store,
      OidcUserManagerHooks? hooks,
      bool web = true,
    }) => inFakeTime(seconds: 9000, () async {
      final h = Harness(
        Scenario(storedKeys: true, offlineAuth: offlineAuth, hooks: hooks),
        store: store,
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      h.manager.web = web;
      h
        ..users.clear()
        ..events.clear();
      await check(h);
      await h.manager.dispose();
    });

    void expectTabUser(Harness h) {
      expect(h.manager.currentUser?.token.accessToken, 'at-tab');
      expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
      expect(h.sentRefreshTokens, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
    }

    test('the session of the other tab is used by the timer', () async {
      await run((h) async {
        await Future<void>.delayed(const Duration(minutes: 30));
        await h.saveInAnotherTab();
        await Future<void>.delayed(const Duration(minutes: 31));
        expectTabUser(h);
        expect(h.users.single, same(h.manager.currentUser));

        // Its own refresh follows as usual.
        await Future<void>.delayed(const Duration(minutes: 30));
        expect(h.sentRefreshTokens, ['rt-tab']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
      });
    });

    test('and by calls of the app', () async {
      await run((h) async {
        await h.saveInAnotherTab();
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
        expectTabUser(h);
      });
      await run((h) async {
        await h.saveInAnotherTab();
        final user = await h.manager.refreshToken();
        expect(user?.token.accessToken, 'at-tab');
        expectTabUser(h);
      });
    });

    test('also when the provider keeps its refresh tokens', () async {
      Future<void> save(Harness h, String accessToken, Duration age) =>
          h.saveInAnotherTab(
            token: OidcToken(
              creationTime: clock.now().toUtc().subtract(age),
              idToken: h.idToken(signingKey),
              accessToken: accessToken,
              refreshToken: 'rt',
              tokenType: 'Bearer',
              expiresIn: const Duration(hours: 1),
            ),
          );
      await run((h) async {
        await save(h, 'at-tab', Duration.zero);
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
        expect(h.sentRefreshTokens, isEmpty);
      });
      // One from before this tab's own is no news.
      await run((h) async {
        await save(h, 'at-old', const Duration(minutes: 5));
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
        expect(h.sentRefreshTokens, ['rt']);
      });
    });

    test('and ends offline mode', () async {
      await run(offlineAuth: true, (h) async {
        h.scenario.refresh = Refresh.connectionError;
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at');
        expect(h.manager.isInOfflineMode, isTrue);
        await h.saveInAnotherTab();
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
        expect(h.manager.isInOfflineMode, isFalse);
        expect(h.sentRefreshTokens, ['rt']);
        await Future<void>.delayed(Duration.zero);
        final exits = h.events.whereType<OidcOfflineModeExitedEvent>();
        expect(exits.single.newToken?.accessToken, 'at-tab');
      });
    });

    test('nor does a session that cannot be used now end it', () async {
      await run(offlineAuth: true, (h) async {
        h.scenario.refresh = Refresh.connectionError;
        await h.manager.getAccessToken(forceRefresh: true);
        await h.saveInAnotherTab(accessTokenExpired: true);
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at');
        expect(h.manager.isInOfflineMode, isTrue);
      });
    });

    test('not when the app asks for a token that stays valid for '
        'longer', () async {
      await run((h) async {
        await h.saveInAnotherTab();
        expect(
          await h.manager.getAccessToken(minValidity: const Duration(hours: 2)),
          'at-2',
        );
        expect(h.sentRefreshTokens, ['rt-tab']);
      });
    });

    test('not when the app sends fields of its own', () async {
      await run((h) async {
        await h.saveInAnotherTab();
        final user = await h.manager.refreshToken(
          extraBodyFields: {'audience': 'api'},
        );
        expect(user?.token.accessToken, 'at-2');
        expect(h.sentRefreshTokens, ['rt-tab']);
      });
    });

    test('nor then, when a hook takes its time', () async {
      final hooks = OidcUserManagerHooks(
        token: OidcHook(
          modifyRequest: (request) async {
            await Future<void>.delayed(const Duration(seconds: 3));
            return request;
          },
        ),
      );
      await run(hooks: hooks, (h) async {
        await h.saveInAnotherTab();
        final user = await h.manager.refreshToken(
          extraBodyFields: {'audience': 'api'},
        );
        expect(user?.token.accessToken, 'at-2');
        expect(h.sentRefreshTokens, ['rt-tab']);
      });
    });

    test('its refresh token is sent when its access token has '
        'expired', () async {
      await run((h) async {
        await h.saveInAnotherTab(accessTokenExpired: true);
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
        expect(h.sentRefreshTokens, ['rt-tab']);
        expect(await h.storedRefreshToken(), 'rt-2');
      });
    });

    for (final offlineAuth in [false, true]) {
      test('the user stays when that fails for now, offline auth '
          '$offlineAuth', () async {
        await run(offlineAuth: offlineAuth, (h) async {
          await h.saveInAnotherTab(accessTokenExpired: true);
          h.scenario.refresh = Refresh.connectionError;
          final call = h.manager.getAccessToken(forceRefresh: true);
          if (offlineAuth) {
            expect(await call, 'at');
          } else {
            await expectLater(call, throwsA(isA<OidcException>()));
          }
          expect(h.manager.currentUser?.token.accessToken, 'at');
          expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
          expect(await h.storedRefreshToken(), 'rt-tab');

          h.scenario.refresh = Refresh.ok;
          expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
          expect(h.sentRefreshTokens, ['rt-tab', 'rt-tab']);
        });
      });
    }

    test('the user stays when the other session cannot be checked '
        'now', () async {
      await run((h) async {
        final token = OidcToken(
          creationTime: DateTime.now().toUtc().add(const Duration(days: 1)),
          idToken: h.idToken(rotatedKey),
          accessToken: 'at-tab',
          refreshToken: 'rt-tab',
          tokenType: 'Bearer',
          expiresIn: const Duration(days: 9),
        );
        await h.saveInAnotherTab(token: token);
        h.scenario
          ..keys = Keys.connectionError
          ..refresh = Refresh.connectionError;
        await expectLater(
          h.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcException>()),
        );
        expect(h.manager.currentUser?.token.accessToken, 'at');
        expect(h.manager.keptSession, isNull);
        expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
        expect(h.sentRefreshTokens, ['rt-tab']);
      });
    });

    for (final MapEntry(key: name, value: call) in _calls.entries) {
      test('$name switches to somebody else who signed in, and tells the '
          'caller nothing about them', () async {
        await run((h) async {
          await h.saveInAnotherTab(subject: 'user-9');
          expect(await call(h.manager), isNull);
          await Future<void>.delayed(Duration.zero);
          expect(h.sentRefreshTokens, isEmpty);
          expect(h.manager.currentUser?.uid, 'user-9');
          expect(h.manager.currentUser?.token.accessToken, 'at-tab');
          expect(h.users.last?.uid, 'user-9');
          expect(await h.storedRefreshToken(), 'rt-tab');
          expect(h.revoked, isEmpty);
        });
      });

      test('$name signs out when somebody signed out', () async {
        await run((h) async {
          await h.store.removeMany(
            OidcStoreNamespace.secureTokens,
            keys: {OidcConstants_Store.currentToken},
          );
          expect(await call(h.manager), isNull);
          await Future<void>.delayed(Duration.zero);
          expect(h.sentRefreshTokens, isEmpty);
          expect(h.signedIn, isFalse);
          expect(h.users.last, isNull);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
          expect(h.revoked, isEmpty);
        });
      });
    }

    test('an empty store is no sign-out in an app without tabs', () async {
      await run(web: false, (h) async {
        await h.store.removeMany(
          OidcStoreNamespace.secureTokens,
          keys: {OidcConstants_Store.currentToken},
        );
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
        expect(h.sentRefreshTokens, ['rt']);
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.users, isNot(contains(isNull)));
      });
    });

    test('nobody stays signed in when the session of somebody else cannot be '
        'checked for now', () async {
      await run((h) async {
        await h.saveInAnotherTab(
          subject: 'user-9',
          accessTokenExpired: true,
        );
        h.scenario.refresh = Refresh.connectionError;
        expect(await h.manager.getAccessToken(forceRefresh: true), isNull);
        expect(h.sentRefreshTokens, ['rt-tab']);
        expect(h.signedIn, isFalse);
        expect(h.manager.keptSession?.retryMayHelp, isTrue);
        expect(await h.storedRefreshToken(), 'rt-tab');
      });
    });

    test('an answer that comes after somebody signed out in another tab signs '
        'nobody in', () async {
      await run((h) async {
        final gate = Completer<void>();
        h.onRequest = (request) async {
          h.onRequest = null;
          await gate.future;
        };
        final late = h.manager.refreshToken(overrideRefreshToken: 'mine');
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.store.removeMany(
          OidcStoreNamespace.secureTokens,
          keys: {OidcConstants_Store.currentToken},
        );
        expect(await h.manager.getAccessToken(forceRefresh: true), isNull);
        gate.complete();
        expect(await late, isNull);
        await h.settle();
        expect(h.sentRefreshTokens, ['mine']);
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
      });
    });

    for (final works in [0, 1]) {
      test('a store that lost the session in a failed write is no sign-out, '
          'after $works that worked', () async {
        final store = _Store();
        await run(store: store, (h) async {
          store.writesLeft = works;
          await expectLater(
            h.manager.getAccessToken(forceRefresh: true),
            throwsA(anything),
          );
          expect(h.signedIn, isTrue);
          expect(await h.sessionKept, isFalse);
          store.writesLeft = null;
          h.nextRefreshToken = 'rt-3';
          expect(await h.manager.getAccessToken(forceRefresh: true), isNotNull);
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          expect(await h.storedRefreshToken(), 'rt-3');
        });
      });
    }

    test('locks that fail are like a request that fails', () async {
      await run((h) async {
        h.manager.locks = _BrokenLocks();
        await expectLater(
          h.manager.getAccessToken(forceRefresh: true),
          throwsA(
            isA<OidcException>().having(
              (e) => e.kind,
              'kind',
              OidcTokenRefreshFailureKind.transient,
            ),
          ),
        );
        expect(h.sentRefreshTokens, isEmpty);
        expect(h.signedIn, isTrue);
        h.manager.locks = FakeLocks();
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
      });
    });

    test('a token of the app is sent as it is', () async {
      await run((h) async {
        await h.saveInAnotherTab();
        await h.manager.refreshToken(overrideRefreshToken: 'mine');
        expect(h.sentRefreshTokens, ['mine']);
      });
    });

    test('a store that cannot be read does not stop the refresh', () async {
      final store = _Store();
      await run(offlineAuth: true, store: store, (h) async {
        store.failsToRead = true;
        await h.manager.getAccessToken(forceRefresh: true);
        store.failsToRead = false;
        expect(h.sentRefreshTokens, ['rt']);
      });
    });
  });

  test('a refresh that fails after another one has renewed the session leaves '
      'the new timers alone', () async {
    await inFakeTime(seconds: 9000, () async {
      final h = Harness(Scenario(storedKeys: true, httpTimeout: null));
      await h.start(OidcInitMode.blockingValidate);
      final gate = Completer<void>();
      h.onRequest = (request) async {
        h.onRequest = null;
        await gate.future;
        h.scenario.refresh = Refresh.connectionError;
      };
      final failing = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      // It waits for the first one for a while, and then goes on without it.
      final renewed = await _refreshAlone(h.manager);
      expect(renewed?.token.accessToken, 'at-2');
      gate.complete();
      await expectLater(failing, throwsA(isA<OidcException>()));

      h.scenario.refresh = Refresh.ok;
      await Future<void>.delayed(const Duration(minutes: 61));
      expect(h.sentRefreshTokens, hasLength(3));
      await h.manager.dispose();
    });
  });

  for (final MapEntry(key: name, value: call) in _calls.entries) {
    test(
      '$name during the check after the start returns nothing about somebody '
      'else who signed in in another tab',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedKeys: true, accessTokenExpired: true),
          );
          final gate = Completer<void>();
          h.onRequest = (request) async {
            if (request.url.path == '/token') await gate.future;
          };
          await h.prepare(OidcInitMode.cacheFirst);
          await h.manager.init();
          expect(h.manager.currentUser?.uid, 'user-1');
          final answer = call(h.manager);
          await Future<void>.delayed(const Duration(seconds: 1));
          await h.saveInAnotherTab(subject: 'user-9');
          gate.complete();
          expect(await answer, isNull);
          expect(h.manager.currentUser?.uid, 'user-9');
          expect(h.sentRefreshTokens, ['rt']);
          expect(await h.storedRefreshToken(), 'rt-tab');
          await h.manager.dispose();
        });
      },
    );
  }

  test('a session that is gone when the check after the start begins is a '
      'sign-out', () async {
    await inFakeTime(() async {
      final store = _Store();
      final h = Harness(Scenario(storedKeys: true), store: store);
      await h.prepare(OidcInitMode.cacheFirst);
      h.manager.web = true;
      store.onRead = () async {
        if (h.signedIn) {
          store.onRead = null;
          await store.removeMany(
            OidcStoreNamespace.secureTokens,
            keys: {OidcConstants_Store.currentToken},
          );
        }
      };
      await h.manager.init();
      await h.settle();
      expect(store.onRead, isNull);
      expect(h.signedIn, isFalse);
      expect(h.sentRefreshTokens, isEmpty);
      expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
      await h.manager.dispose();
    });
  });

  test('locks that fail at start-up keep the stored session', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, accessTokenExpired: true));
      await h.prepare(OidcInitMode.blockingValidate);
      h.manager.locks = _BrokenLocks();
      await h.manager.init();
      expect(h.signedIn, isFalse);
      expect(h.manager.keptSession?.retryMayHelp, isTrue);
      expect(await h.storedRefreshToken(), 'rt');
      h.manager.locks = FakeLocks();
      expect((await h.manager.restoreSession())?.token.accessToken, 'at-2');
      await h.manager.dispose();
    });
  });

  for (final atStart in [true, false]) {
    test('an app that is alone does not wait after a refusal, '
        '${atStart ? 'at start-up' : 'in a call'}', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: atStart,
            refresh: Refresh.invalidGrant,
          ),
        );
        await h.prepare(OidcInitMode.blockingValidate);
        final start = clock.now();
        await h.manager.init();
        if (!atStart) {
          await expectLater(
            h.manager.getAccessToken(forceRefresh: true),
            throwsA(isA<OidcInteractionRequiredException>()),
          );
        }
        expect(since(start), lessThan(const Duration(seconds: 1)));
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });
  }

  group('when another tab saves its session during a refresh that is then '
      'refused,', () {
    /// [call] sends `rt`, which the other tab has used. Its session needs a
    /// refresh of its own, for which [then] prepares the provider.
    Future<void> run(
      Future<void> Function(Harness h, Object? thrown) check, {
      required FutureOr<void> Function(Harness h) then,
      bool offlineAuth = false,
      bool accessTokenExpired = true,
      bool refreshOnlyAtExpiry = false,
      String subject = 'user-1',
      JsonWebKey? signer,
      bool? removes,
      OidcMemoryStore? store,
      Future<Object?> Function(Harness h)? call,
    }) => inFakeTime(seconds: 9000, () async {
      final h = Harness(
        store: store,
        Scenario(
          storedKeys: true,
          offlineAuth: offlineAuth,
          refreshOnlyAtExpiry: refreshOnlyAtExpiry,
          shouldRemoveInvalidToken: (_, _) => removes,
        ),
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      h
        ..users.clear()
        ..events.clear();
      h.onRequest = (request) async {
        if (request.url.path != '/token') return;
        if (request.bodyFields['refresh_token'] != 'rt') return then(h);
        h.spend('rt');
        final now = clock.now().toUtc();
        await h.saveInAnotherTab(
          token: OidcToken(
            creationTime: accessTokenExpired
                ? now.subtract(const Duration(hours: 2))
                : now,
            idToken: h.idToken(signer ?? signingKey, claims: {'sub': subject}),
            accessToken: 'at-tab',
            refreshToken: 'rt-tab',
            tokenType: 'Bearer',
            expiresIn: const Duration(hours: 1),
          ),
        );
      };
      Object? thrown;
      try {
        await (call?.call(h) ?? h.manager.getAccessToken(forceRefresh: true));
      } on Object catch (e) {
        thrown = e;
      }
      await Future<void>.delayed(Duration.zero);
      await check(h, thrown);
      await h.manager.dispose();
    });

    for (final MapEntry(key: failure, value: stored) in {
      Refresh.connectionError: 'rt-tab',
      Refresh.status503: 'rt-tab',
      Refresh.invalidClient: 'rt-tab',
      Refresh.forgedSigner: 'rt-2',
    }.entries) {
      test('the user stays when that one meets ${failure.name}', () async {
        await run(then: (h) => h.scenario.refresh = failure, (h, thrown) async {
          expect(
            thrown,
            isA<OidcException>().having(
              (e) => e.kind,
              'kind',
              OidcTokenRefreshFailureKind.transient,
            ),
          );
          expect(h.manager.currentUser?.token.accessToken, 'at');
          expect(h.manager.currentUser?.token.refreshToken, stored);
          expect(await h.storedRefreshToken(), stored);
          expect(h.users, isEmpty);
          expect(h.manager.keptSession, isNull);
          expect(h.sentRefreshTokens, ['rt', 'rt-tab']);

          // The usual tries go on.
          h
            ..onRequest = null
            ..nextRefreshToken = 'rt-3'
            ..scenario.refresh = Refresh.ok;
          await Future<void>.delayed(const Duration(minutes: 61));
          expect(h.sentRefreshTokens, ['rt', 'rt-tab', stored]);
          expect(h.manager.currentUser?.token.refreshToken, 'rt-3');
        });
      });
    }

    for (final MapEntry(key: name, value: call) in {
      ..._calls,
      'the refresh at the expiry': (OidcUserManagerBase m) =>
          Future<String?>.delayed(const Duration(minutes: 61), () => 'at'),
    }.entries) {
      test('and in offline mode when its ID token cannot be checked now: the '
          'next tries come by themselves, $name', () async {
        String? got;
        await run(
          offlineAuth: true,
          accessTokenExpired: false,
          refreshOnlyAtExpiry: true,
          signer: rotatedKey,
          then: (h) => fail('nothing has to be refreshed'),
          call: (h) async {
            h.scenario.keys = Keys.connectionError;
            return got = await call(h.manager);
          },
          (h, thrown) async {
            expect(thrown, isNull);
            expect(got, 'at');
            expect(h.manager.currentUser?.token.accessToken, 'at');
            expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
            expect(h.users, isEmpty);
            expect(h.manager.isInOfflineMode, isTrue);

            h
              ..onRequest = null
              ..scenario.keys = Keys.rotated
              ..scenario.refresh = Refresh.rotatedSigner;
            await Future<void>.delayed(const Duration(minutes: 61));
            final token = h.manager.currentUser!.token;
            expect(token.isAccessTokenExpired(), isFalse);
            expect(token.refreshToken, await h.storedRefreshToken());
            expect(h.manager.isInOfflineMode, isFalse);
            expect(h.users, isNot(contains(isNull)));
          },
        );
      });
    }

    test('the user also stays when the app keeps every session', () async {
      await run(
        removes: false,
        then: (h) => h.scenario.refresh = Refresh.connectionError,
        (h, thrown) async {
          expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
          expect(h.users, isEmpty);
          expect(h.manager.keptSession, isNull);
        },
      );
    });

    test('but not when that one is refused as well', () async {
      await run(removes: false, then: (h) => h.spend('rt-tab'), (h, _) async {
        expect(h.signedIn, isFalse);
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.sessionRejected,
        );
        expect(await h.storedRefreshToken(), 'rt-tab');
      });
    });

    test('the user stays when a third tab renewed it, and that one cannot be '
        'refreshed now', () async {
      await run(
        then: (h) async {
          h
            ..spend('rt-tab')
            ..onRequest = (_) async {
              h.scenario.refresh = Refresh.connectionError;
            };
          await h.saveInAnotherTab(
            token: OidcToken(
              creationTime: clock.now().toUtc().subtract(
                const Duration(hours: 2),
              ),
              idToken: h.idToken(signingKey),
              accessToken: 'at-third',
              refreshToken: 'rt-third',
              tokenType: 'Bearer',
              expiresIn: const Duration(hours: 1),
            ),
          );
        },
        (h, thrown) async {
          expect(h.sentRefreshTokens, ['rt', 'rt-tab', 'rt-third']);
          expect(h.manager.currentUser?.token.refreshToken, 'rt-third');
          expect(h.users, isEmpty);
          expect(h.manager.keptSession, isNull);
        },
      );
    });

    test('the user stays when the store cannot be read for a moment', () async {
      final store = _FlakyStore();
      await run(
        store: store,
        accessTokenExpired: false,
        then: (h) => fail('nothing is refreshed yet'),
        call: (h) {
          store.failsToLoad = true;
          return h.manager.getAccessToken(forceRefresh: true);
        },
        (h, thrown) async {
          expect(thrown, isA<OidcException>());
          expect(h.manager.currentUser?.token.accessToken, 'at');
          expect(h.users, isEmpty);

          store.failsToLoad = false;
          expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
          expect(h.sentRefreshTokens, ['rt']);
        },
      );
    });

    for (final offlineAuth in [false, true]) {
      test('the user is signed out when that one is refused as well, offline '
          'auth $offlineAuth', () async {
        await run(
          offlineAuth: offlineAuth,
          then: (h) => h.spend('rt-tab'),
          (h, thrown) async {
            expect(thrown, isA<OidcInteractionRequiredException>());
            expect(h.signedIn, isFalse);
            expect(h.users, [isNull]);
            expect(await h.sessionKept, isFalse);
            expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
          },
        );
      });

      test('and when the signature of its ID token is wrong, offline auth '
          '$offlineAuth', () async {
        await run(
          offlineAuth: offlineAuth,
          accessTokenExpired: false,
          signer: forgedKey,
          then: (h) => fail('nothing is refreshed'),
          (h, thrown) async {
            expect(thrown, isA<OidcInteractionRequiredException>());
            expect(h.signedIn, isFalse);
            expect(h.users, [isNull]);
            expect(await h.sessionKept, offlineAuth);
            expect(
              h.manager.keptSession?.reason,
              offlineAuth ? OidcStoredSessionKeptReason.sessionRejected : null,
            );
          },
        );
      });
    }

    test('the user is signed out when it is somebody else, who cannot be '
        'signed in now', () async {
      await run(
        subject: 'user-9',
        then: (h) => h.scenario.refresh = Refresh.connectionError,
        (h, thrown) async {
          expect(h.signedIn, isFalse);
          expect(h.manager.keptSession?.retryMayHelp, isTrue);
          expect(await h.storedRefreshToken(), 'rt-tab');
        },
      );
    });

    for (final isRefused in [false, true]) {
      test('when it was refreshed, but its new access token is refused, the '
          'user ${isRefused ? 'is signed out once' : 'stays while'} the next '
          'refresh ${isRefused ? 'is refused' : 'fails for now'}', () async {
        await inFakeTime(seconds: 9000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              userInfo: UserInfo.rejectsEveryToken,
              shouldRemoveInvalidToken: (_, _) => false,
            ),
          )..rotating = true;
          await h.start(OidcInitMode.blockingValidate);
          final user = h.manager.currentUser;
          expect(user?.token.refreshToken, 'rt-2');
          h
            ..users.clear()
            ..sentRefreshTokens.clear();
          h.onRequest = (request) async {
            if (request.url.path != '/token') return;
            final sent = request.bodyFields['refresh_token'];
            if (sent == 'rt-2') {
              h.spend('rt-2');
              await h.saveInAnotherTab(accessTokenExpired: true);
            } else if (sent == 'rt-3') {
              h.scenario.refresh = isRefused
                  ? Refresh.invalidGrant
                  : Refresh.connectionError;
            }
          };
          await expectLater(
            h.manager.getAccessToken(forceRefresh: true),
            throwsA(isA<OidcException>()),
          );
          await h.settle();
          expect(h.sentRefreshTokens, ['rt-2', 'rt-tab', 'rt-3']);
          expect(await h.storedRefreshToken(), 'rt-3');
          expect(h.users, hasLength(2));
          expect(h.users.first?.token.refreshToken, 'rt-3');
          expect(h.users.last, isRefused ? isNull : same(user));
          expect(user?.token.refreshToken, isRefused ? 'rt-2' : 'rt-3');
          expect(
            h.manager.keptSession?.reason,
            isRefused ? OidcStoredSessionKeptReason.sessionRejected : null,
          );
          await h.manager.dispose();
        });
      });
    }

    test('at start-up nobody is signed in then, not even the user that was '
        'restored', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: true,
            userInfo: UserInfo.rejectsEveryToken,
          ),
        )..rotating = true;
        h.onRequest = (request) async {
          if (request.url.path == '/token' &&
              request.bodyFields['refresh_token'] == 'rt-2') {
            h.scenario.refresh = Refresh.connectionError;
          }
        };
        await h.start(OidcInitMode.cacheFirst);
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(
          [for (final user in h.users) user?.token.accessToken],
          [null, 'at', 'at-2', null],
        );
        expect(h.manager.keptSession?.retryMayHelp, isTrue);
        await h.manager.dispose();
      });
    });

    test('the user stays, however many calls wait', () async {
      await run(
        then: (h) => h.scenario.refresh = Refresh.connectionError,
        call: (h) => Future.wait([
          for (final call in _calls.values)
            call(h.manager).onError((_, _) => 'threw'),
        ]),
        (h, thrown) async {
          expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
          expect(h.users, isEmpty);
        },
      );
    });
  });

  test('a call that wants a newer token than the one of another tab gets it, '
      'also while that session is still being loaded', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, userInfo: UserInfo.ok))
        ..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      final loading = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/userinfo') {
          if (h.manager.currentUser?.token.refreshToken == 'rt-2') {
            await loading.future;
          }
          return;
        }
        final sent = request.bodyFields['refresh_token'];
        h.refreshAnswer = {'access_token': 'at-for-$sent'};
        if (sent == 'rt') {
          h.spend('rt');
          await h.saveInAnotherTab(accessTokenExpired: true);
        }
      };
      final first = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(h.manager.currentUser?.token.accessToken, 'at-for-rt-tab');

      final second = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      loading.complete();
      expect(await second, 'at-for-rt-2');
      await first;
      expect(h.sentRefreshTokens, ['rt', 'rt-tab', 'rt-2']);
      expect(h.manager.currentUser?.token.accessToken, 'at-for-rt-2');
      expect(await h.storedRefreshToken(), 'rt-3');
      await h.manager.dispose();
    });
  });

  for (final hasLocks in [false, true]) {
    test('calls that load the session of another tab at the same time do not '
        'end it, with locks $hasLocks', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true))..rotating = true;
        await h.start(OidcInitMode.blockingValidate);
        h.manager.locks = FakeLocks()..exist = hasLocks;
        h
          ..users.clear()
          ..events.clear();
        await h.saveInAnotherTab(
          token: OidcToken(
            creationTime: clock.now().toUtc(),
            idToken: h.idToken(signingKey, expired: true),
            accessToken: 'at-tab',
            refreshToken: 'rt-tab',
            tokenType: 'Bearer',
            expiresIn: const Duration(hours: 1),
          ),
        );
        h.onRequest = (_) => Future<void>.delayed(const Duration(seconds: 1));
        final got = [
          for (final call in _calls.values) call(h.manager),
          h.manager.refreshToken().then((user) => user?.token.accessToken),
        ];
        expect(await Future.wait(got), everyElement('at-2'));
        await Future<void>.delayed(const Duration(seconds: 30));

        expect(h.sentRefreshTokens, ['rt-tab']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.users, isNot(contains(isNull)));
        expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
        await h.manager.dispose();
      });
    });
  }

  test('calls share a refresh until its user is there, also once the new '
      'refresh token is saved', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, userInfo: UserInfo.ok))
        ..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      final gate = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/userinfo') await gate.future;
      };
      final first = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await h.storedRefreshToken(), 'rt-2');
      final second = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      gate.complete();
      expect(await Future.wait([first, second]), ['at-2', 'at-2']);
      expect(h.sentRefreshTokens, ['rt']);
      await h.manager.dispose();
    });
  });

  test('a refused call waits until every other one is answered, and no '
      'longer', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, httpTimeout: null));
      await h.start(OidcInitMode.blockingValidate);
      h.users.clear();
      // The second is sent after 30 seconds without an answer to the first, and
      // the third one second later.
      final answers = [
        (const Duration(seconds: 32), Refresh.status503),
        (const Duration(seconds: 4), Refresh.ok),
        (Duration.zero, Refresh.invalidGrant),
      ];
      h.onRequest = (_) async {
        final (after, answer) = answers.removeAt(0);
        await Future<void>.delayed(after);
        h.scenario.refresh = answer;
      };
      final start = clock.now();
      final fails = expectLater(_refreshAlone(h.manager), throwsA(anything));
      final brings = _refreshAlone(h.manager);
      await Future<void>.delayed(const Duration(seconds: 1));
      final refused = await _refreshAlone(h.manager);
      expect(refused?.token.accessToken, 'at-2');
      expect(since(start), const Duration(seconds: 34));
      await (brings, fails).wait;
      expect(h.users, isNot(contains(isNull)));
      expect(h.sentRefreshTokens, ['rt', 'rt', 'rt']);
      await h.manager.dispose();
    });
  });

  test('a refused call waits at most 30 seconds for another one that is never '
      'answered', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, httpTimeout: null));
      await h.start(OidcInitMode.blockingValidate);
      final never = Completer<void>();
      late DateTime refused;
      h.onRequest = (request) async {
        h
          ..onRequest = ((_) async => refused = clock.now())
          ..scenario.refresh = Refresh.invalidGrant;
        await never.future;
      };
      h.manager.getAccessToken(forceRefresh: true).ignore();
      await Future<void>.delayed(const Duration(seconds: 1));
      final start = clock.now();
      await expectLater(_refreshAlone(h.manager), throwsA(anything));
      // It waited as long before it was sent.
      expect(refused.difference(start).inSeconds, inInclusiveRange(30, 31));
      expect(since(refused).inSeconds, inInclusiveRange(30, 31));
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  group('without locks, after a refusal, the user stays for ten seconds '
      'at most,', () {
    var answered = false;
    Future<void> run(Future<void> Function(Harness h) check) =>
        inFakeTime(() async {
          answered = false;
          final h = Harness(
            Scenario(storedKeys: true, refresh: Refresh.invalidGrant),
          )..rotating = true;
          await h.start(OidcInitMode.blockingValidate);
          h.manager.locks = FakeLocks()..exist = false;
          final call = h.manager.getAccessToken(forceRefresh: true);
          unawaited(
            call
                .then((_) {}, onError: (_) {})
                .whenComplete(() => answered = true),
          );
          // Between two looks at the store.
          await Future<void>.delayed(const Duration(milliseconds: 8200));
          expect(h.signedIn, isTrue);
          expect(answered, isFalse);
          h.onRequest = null;
          await check(h);
          await h.manager.dispose();
        });

    /// The call that waits is answered as soon as the session has ended.
    Future<void> expectAnswered() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(answered, isTrue);
    }

    test('but not when another tab signed out', () async {
      await run((h) async {
        await h.store.removeMany(
          OidcStoreNamespace.secureTokens,
          keys: {OidcConstants_Store.currentToken},
        );
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(h.signedIn, isFalse);
      });
    });

    test('and is signed out then', () async {
      await run((h) async {
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(h.sentRefreshTokens, ['rt']);
      });
    });

    test('and a session saved meanwhile is used', () async {
      await run((h) async {
        await h.saveInAnotherTab();
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(h.manager.currentUser?.token.accessToken, 'at-tab');
      });
    });

    test('and the new refresh token of a tab that was closed before it saved '
        'the rest is used', () async {
      await run((h) async {
        await h.saveInAnotherTab(accessToken: 'at');
        await Future<void>.delayed(const Duration(milliseconds: 800));
        expect(h.manager.currentUser?.token.refreshToken, 'rt');
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
        expect(await h.storedRefreshToken(), 'rt-tab');
      });
    });

    test('and a sign-in meanwhile stays', () async {
      await run((h) async {
        h.signInSubject = 'user-1';
        await h.signInAsOther();
        await expectAnswered();
        await h.settle();
        expect(h.manager.currentUser?.token.accessToken, 'at-pw');
        expect(await h.storedRefreshToken(), 'rt-pw');
      });
    });

    test('and a sign-out meanwhile ends the session once', () async {
      await run((h) async {
        await h.manager.forgetUser();
        await h.saveInAnotherTab();
        await expectAnswered();
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(h.manager.forgets, 1);
        expect(await h.storedRefreshToken(), 'rt-tab');
      });
    });

    for (final MapEntry(key: name, value: call) in _calls.entries) {
      test('and $name waits with it, sends nothing and gets the session of '
          'the other tab', () async {
        await run((h) async {
          final calls = [call(h.manager), call(h.manager)];
          await Future<void>.delayed(const Duration(milliseconds: 600));
          expect(h.sentRefreshTokens, ['rt']);
          expect(h.signedIn, isTrue);
          await h.saveInAnotherTab();
          expect(await Future.wait(calls), ['at-tab', 'at-tab']);
          expect(h.sentRefreshTokens, ['rt']);
          final users = h.users.skipWhile((user) => user == null);
          expect(users, isNot(contains(isNull)));
        });
      });
    }

    test('and dispose() leaves the stored session alone', () async {
      await run((h) async {
        final disposed = h.manager.dispose();
        await expectAnswered();
        await disposed;
        await h.settle();
        expect(await h.storedRefreshToken(), 'rt');
        expect(h.manager.forgets, 0);
      });
    });
  });
}
