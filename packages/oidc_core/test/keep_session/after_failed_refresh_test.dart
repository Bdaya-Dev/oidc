// What a failed refresh leaves behind: the session, offline mode, and the
// automatic refresh that comes next.

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  for (final rotating in [true, false]) {
    test('an outage goes on when refreshToken() gets an answer but no keys: '
        'the retries go on too, new refresh token $rotating', () async {
      await inFakeTime(seconds: 40000, () async {
        final h = Harness(Scenario(offlineAuth: true))..rotating = rotating;
        if (!rotating) h.nextRefreshToken = 'rt';
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.connectionError;
        await Future<void>.delayed(const Duration(hours: 1, minutes: 5));
        expect(h.manager.isInOfflineMode, isTrue);

        h.scenario
          ..refresh = Refresh.rotatedSigner
          ..keys = Keys.connectionError;
        await h.manager.refreshToken();
        expect(h.signedIn, isTrue);
        expect(h.manager.isInOfflineMode, isTrue);
        expect(h.events.whereType<OidcOfflineModeExitedEvent>(), isEmpty);

        h.scenario
          ..refresh = Refresh.ok
          ..keys = Keys.ok;
        await Future<void>.delayed(const Duration(minutes: 6));
        expect(h.manager.currentUser!.token.isAccessTokenExpired(), isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        await h.manager.dispose();
      });
    });
  }

  test('a refresh that brings a new user ends offline mode once', () async {
    await withStarted(
      Scenario(storedKeys: true, offlineAuth: true),
      OidcInitMode.blockingValidate,
      (h) async {
        h.scenario.refresh = Refresh.status503;
        await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isTrue);
        h.scenario.refresh = Refresh.ok;
        final user = await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isFalse);
        final ended = h.events.whereType<OidcOfflineModeExitedEvent>().single;
        expect(ended.newToken?.accessToken, user!.token.accessToken);
      },
    );
  });

  for (final (name, call, accessToken) in <(String, RefreshCall, String)>[
    ('refreshToken()', (m) => m.refreshToken(), 'at-2'),
    ('getAccessToken()', (m) => m.getAccessToken(forceRefresh: true), 'at-2'),
    (
      'a sign-in',
      (m) => m.loginPassword(username: 'other', password: 'pw'),
      'at-pw',
    ),
  ]) {
    for (final last in [false, true]) {
      test('$name: offline mode goes on until the new user is saved and signed '
          "in, the app's saveUser() is slow ${last ? 'after' : 'before'} the "
          "manager's", () async {
        await _runOffline((h) async {
          final m = h.manager;
          final heard = <(String?, bool)>[];
          m.events().listen((event) {
            if (event is OidcOfflineModeExitedEvent) {
              expect(event.newToken, same(m.currentUser?.token));
              heard.add((event.newToken?.accessToken, m.isInOfflineMode));
            }
          });
          final seen = <(String?, bool)>[];
          m.userChanges().listen(
            (user) => seen.add((user?.token.accessToken, m.isInOfflineMode)),
          );
          m
            ..overrideRunsLast = last
            ..inOverride = () => Future<void>.delayed(
              const Duration(seconds: 2),
            );
          h.scenario.refresh = Refresh.ok;
          final done = call(m);
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(m.currentUser?.token.accessToken, 'at');
          expect(m.isInOfflineMode, isTrue);
          expect(heard, isEmpty);

          await done;
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(m.isInOfflineMode, isFalse);
          expect(heard, [(accessToken, false)]);
          expect(seen, [('at', true), (accessToken, false)]);
        });
      });
    }
  }

  for (final (what, error) in <(String, Exception)>[
    ('an exception', const FormatException('the disk is full')),
    (
      "an answer of the app's own server",
      OidcException.raw(
        message: 'from a request of the app',
        errorResponse: OidcErrorResponse.fromJson(const {
          'error': 'invalid_request',
        }),
      ),
    ),
  ]) {
    for (final (name, call) in <(String, RefreshCall?)>[
      ('the automatic retry', null),
      ('refreshToken()', (m) => m.refreshToken()),
      ('getAccessToken()', (m) => m.getAccessToken(forceRefresh: true)),
    ]) {
      test('$name: offline mode and its retries go on when saving the new user '
          'fails with $what', () async {
        await _runOffline((h) async {
          final m = h.manager;
          var fails = 0;
          Future<void> fail() async {
            fails++;
            throw error;
          }

          m.inOverride = fail;
          h.scenario.refresh = Refresh.ok;
          await call?.call(m);
          while (fails == 0) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(m.currentUser?.token.accessToken, 'at');
          expect(m.isInOfflineMode, isTrue);
          expect(h.events.whereType<OidcOfflineModeExitedEvent>(), isEmpty);
          expect(h.events.whereType<OidcOfflineModeEnteredEvent>(), isEmpty);

          await Future<void>.delayed(const Duration(minutes: 6));
          expect(m.currentUser?.token.accessToken, 'at-2');
          expect(m.isInOfflineMode, isFalse);
          final ended = h.events.whereType<OidcOfflineModeExitedEvent>();
          expect(ended.single.newToken, same(m.currentUser?.token));
          expect(fails, 1);
        });
      });
    }
  }

  test('a sign-out while the new user is saved ends offline mode with no new '
      'token', () async {
    await _runOffline((h) async {
      h.scenario.refresh = Refresh.ok;
      h.manager.inOverride = () => Future<void>.delayed(
        const Duration(seconds: 2),
      );
      final call = h.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.manager.forgetUser();
      expect(await call, isNull);
      expect(h.signedIn, isFalse);
      expect([
        for (final event in h.events.whereType<OidcOfflineModeExitedEvent>())
          event.newToken,
      ], everyElement(isNull));
    });
  });

  test('refreshToken() ends offline mode when the provider refuses', () async {
    await withStarted(
      Scenario(storedKeys: true, offlineAuth: true),
      OidcInitMode.blockingValidate,
      (h) async {
        h.scenario.refresh = Refresh.status503;
        await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isTrue);
        h.scenario.refresh = Refresh.invalidClient;
        await expectLater(h.manager.refreshToken(), throwsA(anything));
        expect(h.manager.isInOfflineMode, isFalse);
        expect(h.signedIn, isTrue);
      },
    );
  });

  for (final (name, call) in <(String, RefreshCall)>[
    ('refreshToken()', (m) => m.refreshToken()),
    ('getAccessToken()', (m) => m.getAccessToken(forceRefresh: true)),
  ]) {
    test('$name ends offline mode when the answer is rejected, and the event '
        'has no new token', () async {
      await _runOffline((h) async {
        h.scenario
          ..refresh = Refresh.ok
          ..refreshClaims['aud'] = 'another client';
        await call(h.manager).then<void>((_) {}, onError: (_) {});
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.manager.isInOfflineMode, isFalse);
        final ended = h.events.whereType<OidcOfflineModeExitedEvent>();
        expect(ended.single.newToken, isNull);
        expect(h.manager.currentUser?.token.accessToken, 'at');
      });
    });
  }

  test("refreshToken() ends offline mode when the app's own "
      'validateAndSaveUser() turns the answer away', () async {
    await withStarted(
      Scenario(storedKeys: true, offlineAuth: true),
      OidcInitMode.blockingValidate,
      (h) async {
        h.scenario.refresh = Refresh.status503;
        await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isTrue);
        h.scenario.refresh = Refresh.ok;
        h.manager.turnsRefreshedAway = true;
        expect(await h.manager.refreshToken(), isNull);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(h.signedIn, isTrue);
      },
    );
  });

  test('a 408 is a temporary failure, whatever its body says', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, accessTokenExpired: true))
        ..refreshResponse = () =>
            http.Response('{"error":"invalid_grant"}', 408);
      await h.start(OidcInitMode.blockingValidate);
      expect(await h.storedRefreshToken(), 'rt');
      expect(
        h.manager.keptSession?.reason,
        OidcStoredSessionKeptReason.refreshUnavailable,
      );
      await h.manager.dispose();
    });
  });

  for (final (name, refresh) in <(String, RefreshCall)>[
    ('refreshToken()', (m) => m.refreshToken()),
    ('getAccessToken()', (m) => m.getAccessToken(forceRefresh: true)),
  ]) {
    test("$name: an invalid_grant from the app's own callback signs nobody "
        'out', () async {
      await withStarted(
        Scenario(
          storedKeys: true,
          getExpiresIn: (_) => throw OidcException.raw(
            message: 'from a request of the app',
            errorResponse: OidcErrorResponse.fromJson(const {
              'error': 'invalid_grant',
            }),
          ),
        ),
        OidcInitMode.blockingValidate,
        (h) async {
          // A provider that keeps its refresh token.
          h.nextRefreshToken = 'rt';
          await expectLater(refresh(h.manager), throwsA(anything));
          await h.settle();
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt');
        },
      );
    });
  }
}

/// Runs [check] during an outage that began when the access token expired.
Future<void> _runOffline(Future<void> Function(Harness h) check) =>
    inFakeTime(seconds: 12000, () async {
      final h = Harness(Scenario(storedKeys: true, offlineAuth: true));
      await h.start(OidcInitMode.blockingValidate);
      h.scenario.refresh = Refresh.status503;
      await Future<void>.delayed(const Duration(hours: 1, minutes: 5));
      expect(h.manager.isInOfflineMode, isTrue);
      expect(h.manager.currentUser?.token.isAccessTokenExpired(), isTrue);
      h
        ..events.clear()
        ..signInSubject = 'user-1';
      await check(h);
      await h.manager.dispose();
    });

typedef RefreshCall = Future<Object?> Function(OidcUserManagerBase manager);
