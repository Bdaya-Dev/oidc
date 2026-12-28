// A stored session with a valid ID token, an expired access token and no
// refresh token.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  for (final mode in OidcInitMode.values) {
    group('${mode.name}:', () {
      Scenario expired({
        UserInfo userInfo = UserInfo.off,
        OidcIsLoadedTokenAcceptableCallback? isLoadedTokenAcceptable,
      }) => Scenario(
        accessTokenExpired: true,
        refreshToken: null,
        userInfo: userInfo,
        isLoadedTokenAcceptable: isLoadedTokenAcceptable,
      );

      Future<void> expectSignedIn(Harness h) async {
        expect(h.manager.currentUser?.uid, 'user-1');
        expect(h.manager.currentUser?.keystore, isNotNull);
        expect(await h.sessionKept, isTrue);
        expect(h.manager.keptSession, isNull);
        expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
      }

      test('start-up signs the user in', () async {
        await withStarted(expired(), mode, (h) async {
          await expectSignedIn(h);
          // The app still learns that it needs a new access token.
          expect(h.events.whereType<OidcTokenExpiredEvent>(), isNotEmpty);
          await expectLater(
            h.manager.getAccessToken(),
            throwsA(isA<OidcInteractionRequiredException>()),
          );
          await expectSignedIn(h);
        });
      });

      test('so does every start after it', () async {
        await withStarted(expired(), mode, (h) async {
          await h.restart(mode);
          await expectSignedIn(h);
        });
      });

      test('also when UserInfo refuses the access token', () async {
        await withStarted(
          expired(userInfo: UserInfo.rejectsEveryToken),
          mode,
          (h) async {
            await expectSignedIn(h);
            expect(h.events.whereType<OidcUserInfoFailedEvent>(), hasLength(1));
          },
        );
      });

      test('also when isLoadedTokenAcceptable accepts it', () async {
        await withStarted(
          expired(isLoadedTokenAcceptable: (_, _) => true),
          mode,
          expectSignedIn,
        );
      });

      test(
        'an access token that expires later still ends the session',
        () async {
          await inFakeTime(seconds: 5000, () async {
            final h = Harness(Scenario(refreshToken: null));
            await h.start(mode);
            await expectSignedIn(h);

            await Future<void>.delayed(const Duration(minutes: 70));

            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
            await h.manager.dispose();
          });
        },
      );
    });
  }
}
