// At start-up UserInfo refuses the stored access token. The refresh that follows
// ends as it does when the access token has expired.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// What the refresh brings.
typedef _Answer = ({
  Refresh refresh,
  Map<String, dynamic> claims,
  String? idToken,
  bool keysFail,
});

_Answer _answer(
  Refresh refresh, {
  Map<String, dynamic> claims = const {},
  String? idToken,
  bool keysFail = false,
}) => (refresh: refresh, claims: claims, idToken: idToken, keysFail: keysFail);

final Map<String, _Answer> _answers = {
  'works': _answer(Refresh.ok),
  'works without a new ID token': _answer(Refresh.noIdToken),
  'has an ID token with a wrong signature': _answer(Refresh.forgedSigner),
  'has an ID token with a wrong aud': _answer(
    Refresh.ok,
    claims: {'aud': 'someone-else'},
  ),
  'has an ID token of somebody else': _answer(
    Refresh.ok,
    claims: {'sub': 'user-2'},
  ),
  'has an ID token that is no JWT': _answer(Refresh.ok, idToken: 'no-jwt'),
  'has an ID token that has expired': _answer(Refresh.ok, claims: {'exp': 1}),
  "has an ID token that can't be checked": _answer(
    Refresh.rotatedSigner,
    keysFail: true,
  ),
  'is refused with invalid_grant': _answer(Refresh.invalidGrant),
  'is refused with invalid_client': _answer(Refresh.invalidClient),
  'is refused without an error code': _answer(Refresh.bare400),
  'is no token response': _answer(Refresh.notATokenResponse),
  'is a 503': _answer(Refresh.status503),
  'never comes: connection error': _answer(Refresh.connectionError),
  'never comes: timeout': _answer(Refresh.timeout),
};

/// Why the refresh is made.
enum _Because { expired, userInfo401, both }

/// Starts with [answer] and hands the harness to [check].
Future<void> _start(
  _Answer answer,
  _Because because,
  OidcInitMode mode,
  Future<void> Function(Harness h) check, {
  required bool offlineAuth,
  OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
}) async {
  final h = Harness(
    Scenario(
      storedKeys: true,
      offlineAuth: offlineAuth,
      accessTokenExpired: because != _Because.userInfo401,
      userInfo: because == _Because.expired
          ? UserInfo.off
          : UserInfo.rejectsStoredToken,
      refresh: answer.refresh,
      refreshClaims: answer.claims,
      refreshIdToken: answer.idToken,
      shouldRemoveInvalidToken: shouldRemoveInvalidToken,
    ),
  );
  h.onRequest = (request) async {
    if (answer.keysFail && request.url.path == '/token') {
      h.scenario.keys = Keys.connectionError;
    }
  };
  await h.prepare(mode);
  await h.manager.init();
  // The first retry of offline mode comes after 30 seconds.
  await Future<void>.delayed(const Duration(seconds: 29));
  await check(h);
  await h.manager.dispose();
}

/// How the start ended, as far as an app can tell.
Future<Map<String, Object?>> _outcome(Harness h) async => {
  'signed in': h.signedIn,
  'access token': h.manager.currentUser?.token.accessToken,
  'stored': await h.storedRefreshToken(),
  'kept': h.manager.keptSession?.reason,
  'kept events': [
    for (final e in h.events.whereType<OidcStoredSessionKeptEvent>())
      (e.reason, e.oauthErrorCode, e.httpStatusCode),
  ],
  'failed refreshes': {
    for (final e in h.events.whereType<OidcTokenRefreshFailedEvent>())
      // Once the user is signed in, offline mode retries.
      if (e.source != OidcTokenRefreshSource.autoExpiry)
        (e.kind, e.source, e.willRetry, e.oauthErrorCode),
  },
  'pre-logout events': h.events.whereType<OidcPreLogoutEvent>().length,
  'offline mode': h.manager.isInOfflineMode,
  'UserInfo events': h.events.whereType<OidcUserInfoFailedEvent>().length,
};

/// What was reported about offline mode.
Map<String, Object?> _offlineEvents(Harness h) => {
  'entered': [
    for (final e in h.events.whereType<OidcOfflineModeEnteredEvent>()) e.reason,
  ],
  'left': h.events.whereType<OidcOfflineModeExitedEvent>().length,
  'warnings': {
    for (final e in h.events.whereType<OidcOfflineAuthWarningEvent>())
      e.warningType,
  },
  'retries': {
    for (final e in h.events.whereType<OidcTokenRefreshFailedEvent>())
      if (e.source == OidcTokenRefreshSource.autoExpiry)
        (e.kind, e.willRetry, e.oauthErrorCode),
  },
};

void main() {
  for (final mode in OidcInitMode.values) {
    for (final offlineAuth in [false, true]) {
      group('${mode.name}, offline auth ${offlineAuth ? 'on' : 'off'}:', () {
        for (final MapEntry(key: name, value: answer) in _answers.entries) {
          test('the refresh $name', () async {
            await inFakeTime(() async {
              final outcomes = <_Because, Map<String, Object?>>{};
              final offline = <_Because, Map<String, Object?>>{};
              for (final because in _Because.values) {
                await _start(answer, because, mode, offlineAuth: offlineAuth, (
                  h,
                ) async {
                  expect(h.sentRefreshTokens, isNotEmpty);
                  outcomes[because] = await _outcome(h);
                  offline[because] = _offlineEvents(h);
                });
              }
              expect(offline[_Because.expired]!['left'], 0);
              // An answer whose keys can't be loaded makes it refresh twice.
              if (!answer.keysFail) {
                expect(offline[_Because.userInfo401], offline[_Because.both]);
                expect(
                  offline[_Because.userInfo401],
                  offline[_Because.expired],
                );
              }
              final expired = outcomes[_Because.expired]!;
              expect(expired['UserInfo events'], 0);
              expect(outcomes[_Because.userInfo401], expired);
              expect(outcomes[_Because.both], expired);
            });
          });
        }

        for (final remove in [false, true]) {
          test('shouldRemoveInvalidToken returns $remove', () async {
            await inFakeTime(() async {
              await _start(
                _answer(Refresh.invalidGrant),
                _Because.userInfo401,
                mode,
                offlineAuth: offlineAuth,
                shouldRemoveInvalidToken: (user, errors) => remove,
                (h) async {
                  expect(h.signedIn, isFalse);
                  expect(await h.sessionKept, !remove);
                  expect(
                    h.manager.keptSession?.reason,
                    remove
                        ? isNull
                        : OidcStoredSessionKeptReason.sessionRejected,
                  );
                },
              );
            });
          });
        }
      });
    }

    // The rule above would also hold if both were wrong.
    for (final name in [
      'has an ID token with a wrong signature',
      'has an ID token with a wrong aud',
      'is refused with invalid_grant',
    ]) {
      test(
        '${mode.name}: nobody is signed in when the refresh $name',
        () async {
          await inFakeTime(() async {
            for (final offlineAuth in [false, true]) {
              final kept = name != 'is refused with invalid_grant';
              await _start(
                _answers[name]!,
                _Because.userInfo401,
                mode,
                offlineAuth: offlineAuth,
                (h) async {
                  expect(h.signedIn, isFalse);
                  expect(h.users.lastOrNull, isNull);
                  expect(await h.sessionKept, kept);
                  expect(
                    h.manager.keptSession?.reason,
                    kept
                        ? OidcStoredSessionKeptReason.newIdTokenRejected
                        : isNull,
                  );
                  expect(
                    h.events.whereType<OidcPreLogoutEvent>(),
                    hasLength(kept ? 0 : 1),
                  );
                },
              );
            }
          });
        },
      );
    }

    test('${mode.name}: offline auth stays signed in when the refresh fails '
        'for now', () async {
      await inFakeTime(() async {
        await _start(
          _answer(Refresh.status503),
          _Because.userInfo401,
          mode,
          offlineAuth: true,
          (h) async {
            expect(h.signedIn, isTrue);
            expect(h.manager.isInOfflineMode, isTrue);
            expect(h.manager.keptSession, isNull);
            expect(await h.storedRefreshToken(), 'rt');
          },
        );
      });
    });

    group('${mode.name}, signed in offline:', () {
      /// Fails the refresh at start-up, lets [then] go on and returns how that
      /// ended, for an expired access token and for a refused one.
      Future<void> both(Future<Object?> Function(Harness h) then) async {
        final ends = <_Because, Object?>{};
        for (final because in [_Because.expired, _Because.userInfo401]) {
          await _start(
            _answer(Refresh.status503),
            because,
            mode,
            offlineAuth: true,
            (h) async => ends[because] = await then(h),
          );
        }
        expect(ends[_Because.userInfo401], ends[_Because.expired]);
      }

      test('the retry brings the new token', () async {
        await inFakeTime(seconds: 3000, () async {
          await both((h) async {
            expect(h.manager.currentUser?.token.accessToken, 'at');
            h.scenario.refresh = Refresh.ok;
            await Future<void>.delayed(const Duration(minutes: 10));

            expect(h.manager.currentUser?.token.accessToken, 'at-2');
            expect(h.manager.isInOfflineMode, isFalse);
            expect(await h.storedRefreshToken(), 'rt-2');
            return h.sentRefreshTokens.length;
          });
        });
      });

      test('getAccessToken() asks for a new token', () async {
        await inFakeTime(seconds: 3000, () async {
          await both((h) async {
            // The first retry has failed too. The next one is a minute later.
            await Future<void>.delayed(const Duration(seconds: 3));
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            h.scenario.refresh = Refresh.ok;
            expect(await h.manager.getAccessToken(), 'at');
            await Future<void>.delayed(const Duration(seconds: 30));
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            expect(await h.manager.getAccessToken(), 'at-2');
            return h.manager.isInOfflineMode;
          });
        });
      });

      test('the retry is refused with invalid_grant', () async {
        await inFakeTime(seconds: 3000, () async {
          await both((h) async {
            h.scenario.refresh = Refresh.invalidGrant;
            await Future<void>.delayed(const Duration(minutes: 10));

            final sent = h.sentRefreshTokens.length;
            final failure = h.events
                .whereType<OidcTokenRefreshFailedEvent>()
                .last;
            expect(failure.oauthErrorCode, 'invalid_grant');
            expect(failure.willRetry, isFalse);
            expect(h.signedIn, isFalse);
            expect(h.manager.isInOfflineMode, isFalse);
            expect(await h.sessionKept, isFalse);
            return sent;
          });
        });
      });

      test('the next start refreshes before it uses the token', () async {
        await inFakeTime(seconds: 3000, () async {
          await both((h) async {
            h.scenario.refresh = Refresh.ok;
            h.requests.clear();
            await h.restart(mode);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
            return h.requests.firstWhere(
              (request) => !request.contains('jwks'),
            );
          });
        });
      });
    });
  }
}
