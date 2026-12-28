// The provider answers a refresh with an ID token that isn't accepted, for
// example because the clock of the device is wrong. That is no reason to end the
// session: it keeps its new refresh token, and a later try can work.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

typedef _Answer = ({Refresh refresh, Map<String, dynamic> claims, String? raw});

const Map<String, _Answer> _answers = {
  'a wrong signature': (refresh: Refresh.forgedSigner, claims: {}, raw: null),
  'a wrong aud': (
    refresh: Refresh.ok,
    claims: {'aud': 'someone-else'},
    raw: null,
  ),
  'another sub': (refresh: Refresh.ok, claims: {'sub': 'user-2'}, raw: null),
  'an exp in the past': (refresh: Refresh.ok, claims: {'exp': 1}, raw: null),
  'no valid form': (refresh: Refresh.ok, claims: {}, raw: 'no-jwt'),
};

Scenario _scenario(
  _Answer answer, {
  required bool offlineAuth,
  bool accessTokenExpired = false,
  UserInfo userInfo = UserInfo.off,
  OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
}) => Scenario(
  storedKeys: true,
  offlineAuth: offlineAuth,
  accessTokenExpired: accessTokenExpired,
  userInfo: userInfo,
  refresh: answer.refresh,
  refreshClaims: answer.claims,
  refreshIdToken: answer.raw,
  shouldRemoveInvalidToken: shouldRemoveInvalidToken,
);

/// Lets the next refresh bring an ID token that is accepted.
void _repair(Harness h) {
  h.scenario
    ..refresh = Refresh.ok
    ..refreshIdToken = null
    ..refreshClaims.clear();
}

void main() {
  for (final offlineAuth in [false, true]) {
    for (final MapEntry(key: name, value: answer) in _answers.entries) {
      // Offline auth accepts an expired ID token.
      if (offlineAuth && name == 'an exp in the past') continue;

      group('$name, offline auth $offlineAuth:', () {
        for (final mode in OidcInitMode.values) {
          for (final userInfo in [UserInfo.off, UserInfo.rejectsStoredToken]) {
            test('${mode.name}, UserInfo ${userInfo.name}: the stored session '
                'is kept', () async {
              final scenario = _scenario(
                answer,
                offlineAuth: offlineAuth,
                accessTokenExpired: userInfo == UserInfo.off,
                userInfo: userInfo,
              );
              await withStarted(scenario, mode, (h) async {
                expect(h.signedIn, isFalse);
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(h.sentRefreshTokens, ['rt']);
                final kept = h.events.whereType<OidcStoredSessionKeptEvent>();
                expect(
                  kept.single.reason,
                  OidcStoredSessionKeptReason.newIdTokenRejected,
                );
                expect(kept.single.retryMayHelp, isTrue);
                expect(h.manager.keptSession, same(kept.single));
                expect(
                  h.events.whereType<OidcTokenRefreshFailedEvent>().single.kind,
                  OidcTokenRefreshFailureKind.transient,
                );
                expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
                expect(h.manager.isInOfflineMode, isFalse);

                _repair(h);
                final user = await h.manager.restoreSession();
                expect(user?.token.accessToken, 'at-2');
                expect(h.sentRefreshTokens, ['rt', 'rt-2']);
                expect(h.manager.keptSession, isNull);
              });
            });
          }
        }

        test('the user of a running app stays signed in', () async {
          await withStarted(
            _scenario(answer, offlineAuth: offlineAuth),
            OidcInitMode.blockingValidate,
            (h) async {
              await expectLater(
                h.manager.getAccessToken(forceRefresh: true),
                throwsA(
                  isA<OidcException>()
                      .having(
                        (e) => e.kind,
                        'kind',
                        OidcTokenRefreshFailureKind.transient,
                      )
                      .having(
                        (e) => e is OidcInteractionRequiredException,
                        'asks for a sign-in',
                        isFalse,
                      ),
                ),
              );
              expect(h.manager.currentUser?.token.accessToken, 'at');
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.manager.isInOfflineMode, isFalse);

              _repair(h);
              expect(
                await h.manager.getAccessToken(forceRefresh: true),
                'at-2',
              );
            },
          );
        });
      });
    }

    for (final remove in [false, true]) {
      test('shouldRemoveInvalidToken returns $remove, offline auth '
          '$offlineAuth', () async {
        await withStarted(
          _scenario(
            _answers['a wrong aud']!,
            offlineAuth: offlineAuth,
            accessTokenExpired: true,
            shouldRemoveInvalidToken: (user, errors) => remove,
          ),
          OidcInitMode.blockingValidate,
          (h) async {
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, !remove);
          },
        );
      });
    }

    test('a stored session that fails its own checks is no such case, offline '
        'auth $offlineAuth', () async {
      await withStarted(
        Scenario(
          storedKeys: true,
          offlineAuth: offlineAuth,
          storedClaims: {'aud': 'someone-else'},
        ),
        OidcInitMode.blockingValidate,
        (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, offlineAuth);
          expect(
            h.manager.keptSession?.reason,
            offlineAuth ? OidcStoredSessionKeptReason.sessionRejected : isNull,
          );
        },
      );
    });
  }
}
