// When a refresh answer can't be checked, the refresh token that was sent is
// used up. The current user then holds the new one, and nothing else changes.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Fails to read or write the session while told to, and holds a write of it
/// while [gate] is set.
class _Store extends OidcMemoryStore {
  bool failsToRead = false;
  bool failsToWrite = false;
  Completer<void>? gate;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (failsToRead && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('read');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      if (failsToWrite) throw StateError('write');
      await gate?.future;
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

/// From now on the keys can't be fetched and a refresh needs a new one.
void _loseKeys(Harness h) => h.scenario
  ..keys = Keys.connectionError
  ..refresh = Refresh.rotatedSigner;

void _recoverKeys(Harness h) => h.scenario
  ..keys = Keys.ok
  ..refresh = Refresh.ok;

/// Refreshes while the keys can't be fetched. Offline auth hides the error.
Future<void> _refreshUnchecked(Harness h) =>
    h.manager.refreshToken().then((_) {}, onError: (Object _) {});

String? _held(Harness h) => h.manager.currentUser?.token.refreshToken;

/// What the current user holds, apart from the refresh token.
Map<String, Object?> _rest(OidcUser user) => {
  ...user.token.toJson()..remove(OidcConstants_AuthParameters.refreshToken),
  'user.idToken': user.idToken,
  'user.claims': user.claims.toJson(),
  'user.userInfo': user.userInfo,
  'user.attributes': user.attributes,
  'user.keystore': user.keystore,
};

void main() {
  for (final offlineAuth in [false, true]) {
    for (final MapEntry(key: name, value: refresh)
        in <String, Future<void> Function(Harness h)>{
          'refreshToken()': _refreshUnchecked,
          'getAccessToken(forceRefresh)': (h) => h.manager
              .getAccessToken(forceRefresh: true)
              .then((_) {}, onError: (Object _) {}),
          'the refresh when the token expires': (_) =>
              Future<void>.delayed(const Duration(minutes: 59, seconds: 1)),
        }.entries) {
      test('$name, offline auth $offlineAuth: the user holds the new refresh '
          'token and nobody is told', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedKeys: true, offlineAuth: offlineAuth),
          );
          await h.start(OidcInitMode.blockingValidate);
          final before = _rest(h.manager.currentUser!);
          final changes = h.users.length;
          _loseKeys(h);

          await refresh(h);
          await Future<void>.delayed(const Duration(seconds: 6));

          expect(_held(h), 'rt-2');
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(_rest(h.manager.currentUser!), before);
          expect(h.users, hasLength(changes));
          expect(
            h.events.where(
              (e) =>
                  e is! OidcTokenExpiringEvent &&
                  e is! OidcTokenRefreshFailedEvent &&
                  e is! OidcOfflineModeEnteredEvent &&
                  e is! OidcOfflineModeExitedEvent &&
                  e is! OidcOfflineAuthWarningEvent,
            ),
            isEmpty,
          );
          // Who listens from now on gets the same user.
          expect(
            (await h.manager.userChanges().first)?.token.refreshToken,
            'rt-2',
          );
          await h.manager.dispose();
        }, seconds: 4000);
      });
    }
  }

  for (final mode in OidcInitMode.values) {
    test('${mode.name}: after a refresh at start-up that offline auth '
        'outlasts', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            accessTokenExpired: true,
            storedKeys: true,
            keys: Keys.connectionError,
            refresh: Refresh.rotatedSigner,
            offlineAuth: true,
          ),
        );
        await h.prepare(mode);
        await h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 6));

        expect(h.sentRefreshTokens.where((t) => t == 'rt'), hasLength(1));
        expect(_held(h), 'rt-2');
        await h.manager.dispose();
      });
    });
  }

  test('the refresh token of the current user can be sent', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true))..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      _loseKeys(h);
      await _refreshUnchecked(h);
      await _refreshUnchecked(h);
      expect(_held(h), 'rt-3');
      _recoverKeys(h);

      final user = await h.manager.refreshToken(
        overrideRefreshToken: h.manager.currentUser!.token.refreshToken,
      );

      expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-3']);
      expect(user?.token.accessToken, 'at-2');
      expect(_held(h), 'rt-4');
      await h.manager.dispose();
    });
  });

  for (final MapEntry(key: name, value: fail)
      in <String, void Function(_Store store)>{
        'written': (store) => store.failsToWrite = true,
        'read': (store) => store.failsToRead = true,
      }.entries) {
    test('when the stored session cannot be $name', () async {
      await inFakeTime(() async {
        final store = _Store();
        final h = Harness(Scenario(storedKeys: true))..rotating = true;
        await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
        await h.manager.init();
        _loseKeys(h);
        fail(store);

        await _refreshUnchecked(h);

        expect(_held(h), 'rt-2');
        store
          ..failsToWrite = false
          ..failsToRead = false;
        _recoverKeys(h);
        await h.manager.refreshToken();
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(_held(h), 'rt-3');
        await h.manager.dispose();
      });
    });
  }

  group('while the new refresh token is being saved', () {
    Future<void> run(Future<void> Function(Harness h, _Store store) body) =>
        inFakeTime(() async {
          final store = _Store();
          final h = Harness(Scenario(storedKeys: true));
          await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
          await h.manager.init();
          _loseKeys(h);
          store.gate = Completer();
          final refreshed = _refreshUnchecked(h);
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(h.sentRefreshTokens, ['rt']);

          await body(h, store);
          if (!store.gate!.isCompleted) store.gate!.complete();
          await refreshed;
          await h.settle();
        });

    test('a sign-out stays in effect', () async {
      await run((h, store) async {
        await h.manager.forgetUser();
        store.gate!.complete();
        await h.settle();

        expect(h.manager.currentUser, isNull);
        await h.manager.dispose();
      });
    });

    test('a sign-in keeps its own refresh token', () async {
      await run((h, store) async {
        _recoverKeys(h);
        h.signInSubject = 'user-1';
        final signingIn = h.signInAsOther();
        await Future<void>.delayed(const Duration(seconds: 1));
        store.gate!.complete();
        await signingIn;
        await h.settle();

        expect(h.manager.currentUser?.token.accessToken, 'at-pw');
        expect(_held(h), 'rt-pw');
        await h.manager.dispose();
      });
    });
  });

  test("the answer to another refresh token doesn't change the user", () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      _loseKeys(h);
      await expectLater(
        h.manager.refreshToken(overrideRefreshToken: 'mine'),
        throwsA(anything),
      );

      expect(_held(h), 'rt');
      await h.manager.dispose();
    });
  });

  // The app's own HTTP client runs as part of the start-up check.
  for (final (mode, name, fail)
      in <(OidcInitMode, String, void Function(_Store))>[
        (OidcInitMode.cacheFirst, 'saved', (_) {}),
        (
          OidcInitMode.cacheFirst,
          'not read',
          (store) => store.failsToRead = true,
        ),
        (OidcInitMode.blockingValidate, 'saved', (_) {}),
        (
          OidcInitMode.blockingValidate,
          'not written',
          (store) => store.failsToWrite = true,
        ),
      ]) {
    test('${mode.name}: a replaced refresh token is not sent during the check, '
        'the new one is $name', () async {
      await inFakeTime(() async {
        final store = _Store();
        final h = Harness(
          Scenario(
            accessTokenExpired: true,
            storedKeys: true,
            keys: Keys.connectionError,
            refresh: Refresh.rotatedSigner,
            userInfo: UserInfo.ok,
            offlineAuth: true,
          ),
        );
        final answers = <OidcUser?>[];
        final held = <String?>[];
        h.onRequest = (request) async {
          switch (request.url.path) {
            case '/token' when answers.isEmpty:
              fail(store);
            case '/userinfo':
              held.add(_held(h));
              answers.add(
                await h.manager.refreshToken(overrideRefreshToken: 'rt'),
              );
              store
                ..failsToRead = false
                ..failsToWrite = false;
          }
        };
        await h.prepare(mode, secureStore: store);
        await h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 6));

        expect(answers, isNotEmpty);
        expect(answers, everyElement(isNull));
        expect(held.first, mode == OidcInitMode.cacheFirst ? 'rt-2' : null);
        expect(h.sentRefreshTokens.where((t) => t == 'rt'), hasLength(1));
        await h.manager.dispose();
      });
    });
  }
}
