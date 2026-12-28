// A refresh answer may leave out how long its access token lives. The lifetime of
// the access token it replaces says nothing about the new one.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  for (final mode in OidcInitMode.values) {
    for (final refused in [false, true]) {
      test('${mode.name}: signed in offline, the access token '
          '${refused ? 'was refused by UserInfo' : 'has expired'}', () async {
        await inFakeTime(seconds: 12000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: !refused,
              userInfo: refused ? UserInfo.rejectsStoredToken : UserInfo.off,
              refresh: Refresh.status503,
            ),
          )..refreshAnswer = {'expires_in': null};
          await h.start(mode);
          expect(h.manager.isInOfflineMode, isTrue);

          // The retry works.
          h.scenario.refresh = Refresh.ok;
          h.rotating = true;
          await Future<void>.delayed(const Duration(hours: 3));

          expect(h.sentRefreshTokens.where((token) => token != 'rt'), isEmpty);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          expect(h.manager.currentUser?.token.expiresIn, isNull);
          expect(await h.manager.getAccessToken(), 'at-2');
          await h.manager.dispose();
        });
      });
    }

    test('${mode.name}: the lifetime from getExpiresIn is used', () async {
      await inFakeTime(seconds: 12000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: true,
            getExpiresIn: (response) => const Duration(minutes: 10),
          ),
        )..refreshAnswer = {'expires_in': null};
        await h.start(mode);

        expect(
          h.manager.currentUser?.token.expiresIn,
          const Duration(minutes: 10),
        );
        await h.manager.dispose();
      });
    });
  }
}
