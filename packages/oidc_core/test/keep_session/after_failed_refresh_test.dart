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

typedef RefreshCall = Future<Object?> Function(OidcUserManagerBase manager);
