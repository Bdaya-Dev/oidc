// A provider may accept each refresh token once. So the one it answers with is
// saved, whatever becomes of the rest of the answer.

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// New ID tokens that aren't accepted.
typedef _IdToken = ({
  Refresh refresh,
  Map<String, dynamic> claims,
  String? idToken,
});

final Map<String, _IdToken> _idTokens = {
  'that has expired': (refresh: Refresh.ok, claims: {'exp': 1}, idToken: null),
  'for another app': (
    refresh: Refresh.ok,
    claims: {'aud': 'another-client'},
    idToken: null,
  ),
  'of somebody else': (
    refresh: Refresh.ok,
    claims: {'sub': 'user-9'},
    idToken: null,
  ),
  'with a wrong signature': (
    refresh: Refresh.forgedSigner,
    claims: {},
    idToken: null,
  ),
  'that is no JWT': (refresh: Refresh.ok, claims: {}, idToken: 'no-jwt'),
};

/// From now on a refresh brings [idToken], or a good one again.
void _bring(Harness h, _IdToken? idToken) {
  h.scenario
    ..refresh = idToken?.refresh ?? Refresh.ok
    ..refreshIdToken = idToken?.idToken
    ..refreshClaims.clear()
    ..refreshClaims.addAll(idToken?.claims ?? const {});
}

String? _held(Harness h) => h.manager.currentUser?.token.refreshToken;

/// Opens the app again once the access token has expired.
Future<void> _reopen(Harness h, OidcInitMode mode) async {
  await h.manager.dispose();
  await Future<void>.delayed(const Duration(hours: 2));
  await h.restart(mode);
}

void _expectEachSentOnce(Harness h) => expect(
  h.sentRefreshTokens.toSet(),
  hasLength(h.sentRefreshTokens.length),
  reason: '${h.sentRefreshTokens}',
);

void main() {
  for (final MapEntry(key: name, value: idToken) in _idTokens.entries) {
    for (final offlineAuth in [false, true]) {
      // Offline auth goes on with an ID token that has expired.
      final accepted = offlineAuth && idToken.claims.containsKey('exp');

      group(
        'offline auth ${offlineAuth ? 'on' : 'off'}, an ID token $name:',
        () {
          for (final MapEntry(key: how, value: refresh)
              in <String, Future<Object?> Function(Harness h)>{
                'getAccessToken()': (h) =>
                    h.manager.getAccessToken(forceRefresh: true),
                'signInSilent()': (h) => h.manager.signInSilent(),
                'refreshToken()': (h) => h.manager.refreshToken(),
                'the automatic refresh': (_) =>
                    Future<void>.delayed(const Duration(minutes: 59)),
              }.entries) {
            test('$how in a running app', () async {
              await inFakeTime(seconds: 12000, () async {
                final h = Harness(
                  Scenario(storedKeys: true, offlineAuth: offlineAuth),
                )..rotating = true;
                await h.start(OidcInitMode.blockingValidate);
                _bring(h, idToken);

                Object? answer;
                Object? error;
                try {
                  answer = await refresh(h);
                } on Object catch (e) {
                  error = e;
                }
                await Future<void>.delayed(const Duration(minutes: 1));

                expect(h.sentRefreshTokens, ['rt']);
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(_held(h), 'rt-2');
                expect(
                  h.manager.currentUser?.token.accessToken,
                  accepted ? 'at-2' : 'at',
                );
                switch (how) {
                  case 'getAccessToken()' || 'signInSilent()':
                    // Nobody signed out, so there is no answer without an error.
                    expect(answer, accepted ? isNotNull : isNull);
                    expect(error, accepted ? isNull : isA<OidcException>());
                  case 'refreshToken()':
                    expect(answer, accepted ? isNotNull : isNull);
                }
                expect(
                  h.events.whereType<OidcTokenRefreshFailedEvent>(),
                  hasLength(
                    accepted || how == 'refreshToken()' && error == null
                        ? 0
                        : 1,
                  ),
                );

                _bring(h, null);
                await _reopen(h, OidcInitMode.blockingValidate);
                expect(h.signedIn, isTrue);
                expect(await h.storedRefreshToken(), 'rt-3');
                _expectEachSentOnce(h);
                await h.manager.dispose();
              });
            });
          }

          for (final mode in OidcInitMode.values) {
            for (final refused in [false, true]) {
              Scenario scenario({bool? remove}) => Scenario(
                storedKeys: true,
                offlineAuth: offlineAuth,
                accessTokenExpired: !refused,
                userInfo: refused ? UserInfo.rejectsStoredToken : UserInfo.off,
                shouldRemoveInvalidToken: remove == null
                    ? null
                    : (user, errors) => remove,
              );
              final when =
                  '${mode.name}, the access token '
                  '${refused ? 'is refused by UserInfo' : 'has expired'}';

              test(when, () async {
                await inFakeTime(seconds: 12000, () async {
                  final h = Harness(scenario())..rotating = true;
                  _bring(h, idToken);
                  await h.start(mode);

                  expect(h.sentRefreshTokens, ['rt']);
                  expect(h.signedIn, accepted);
                  expect(await h.storedRefreshToken(), 'rt-2');
                  expect(
                    h.manager.keptSession?.reason,
                    accepted
                        ? isNull
                        : OidcStoredSessionKeptReason.newIdTokenRejected,
                  );
                  expect(
                    h.events.whereType<OidcUserInfoFailedEvent>(),
                    isEmpty,
                  );
                  await h.manager.dispose();
                });
              });

              if (accepted) continue;
              test(
                '$when, shouldRemoveInvalidToken keeps the session',
                () async {
                  await inFakeTime(seconds: 12000, () async {
                    final h = Harness(scenario(remove: false))..rotating = true;
                    _bring(h, idToken);
                    await h.start(mode);
                    expect(h.signedIn, isFalse);
                    expect(await h.storedRefreshToken(), 'rt-2');

                    _bring(h, null);
                    await _reopen(h, mode);
                    expect(h.signedIn, isTrue);
                    _expectEachSentOnce(h);
                    await h.manager.dispose();
                  });
                },
              );
            }
          }
        },
      );
    }
  }

  // validateAndSaveUser may be overridden, and answers null then.
  for (final MapEntry(key: how, value: refresh)
      in <String, Future<Object?> Function(Harness h)>{
        'getAccessToken()': (h) => h.manager.getAccessToken(forceRefresh: true),
        'refreshToken()': (h) => h.manager.refreshToken(),
      }.entries) {
    test('$how when the app turns the refreshed user away', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true));
        await h.start(OidcInitMode.blockingValidate);
        h.manager.turnsRefreshedAway = true;

        await refresh(h);

        expect(h.manager.currentUser?.token.accessToken, 'at');
        expect(_held(h), 'rt-2');
        expect(await h.storedRefreshToken(), 'rt-2');
        await h.manager.dispose();
      });
    });
  }

  group('the app supplies the ID token:', () {
    for (final providerSendsOne in [false, true]) {
      for (final atStart in [false, true]) {
        test(
          'the provider ${providerSendsOne ? 'sends another' : 'sends none'}'
          ', the callback fails ${atStart ? 'at start-up' : 'later'}',
          () async {
            await inFakeTime(seconds: 12000, () async {
              var fails = false;
              late String mine;
              final h = Harness(
                Scenario(
                  storedKeys: true,
                  storesIdToken: providerSendsOne,
                  // Not the ones of the ID token that the app supplies.
                  storedClaims: {'sub': 'internal-1'},
                  refreshClaims: {'sub': 'internal-1'},
                  accessTokenExpired: atStart,
                  refresh: providerSendsOne ? Refresh.ok : Refresh.noIdToken,
                  getIdToken: (token) async {
                    if (fails && token.accessToken != 'at') {
                      throw StateError('no connection');
                    }
                    return mine;
                  },
                ),
              )..rotating = true;
              mine = h.idToken(
                signingKey,
                claims: {
                  'exp': clock.now().millisecondsSinceEpoch ~/ 1000 + 90000,
                },
              );
              fails = atStart;
              await h.start(OidcInitMode.blockingValidate);
              expect(h.signedIn, !atStart);
              if (!atStart) {
                fails = true;
                await expectLater(
                  h.manager.getAccessToken(forceRefresh: true),
                  throwsA(isA<OidcException>()),
                );
                expect(_held(h), 'rt-2');
              }

              expect(h.sentRefreshTokens, ['rt']);
              expect(await h.storedRefreshToken(), 'rt-2');

              fails = false;
              await _reopen(h, OidcInitMode.blockingValidate);
              expect(h.signedIn, isTrue);
              _expectEachSentOnce(h);
              await h.manager.dispose();
            });
          },
        );
      }
    }
  });

  for (final (name, issuer) in [
    ('upper case', 'https://OP-upper.example.com'),
    ('its default port', 'https://op-port.example.com:443'),
  ]) {
    test('an issuer written with $name', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: true,
            refresh: Refresh.rotatedSigner,
          ),
          issuer: issuer,
        );
        h.onRequest = (request) async {
          if (request.url.path == '/token') {
            h.scenario.keys = Keys.connectionError;
          }
        };
        await h.start(OidcInitMode.blockingValidate);

        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.keysNotCurrent,
        );
        expect(await h.storedRefreshToken(), 'rt-2');
        await h.manager.dispose();
      });
    });
  }

  // Another tab, with a provider that gives everybody the same refresh token.
  for (final (whose, own, session)
      in <(String, bool, Scenario Function(String issuer))>[
        (
          "somebody else's stored session is left alone",
          false,
          (issuer) => Scenario(storedClaims: {'sub': 'user-9'}),
        ),
        (
          'a stored session of the same subject at another issuer is left alone',
          false,
          (issuer) => Scenario(storedClaims: {'iss': 'https://op.example.com'}),
        ),
        (
          'the stored session writes the issuer in another way',
          true,
          (issuer) => Scenario(storedClaims: {'iss': '$issuer:443'}),
        ),
        (
          'the stored session has no ID token',
          true,
          (issuer) => Scenario(storesIdToken: false),
        ),
      ]) {
    test(whose, () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true));
        await h.start(OidcInitMode.blockingValidate);
        final other = Harness(
          session(h.issuer),
          issuer: h.issuer,
          store: h.store,
        );
        await other.prepare(OidcInitMode.blockingValidate);
        _bring(h, _idTokens['for another app']);

        await h.manager.refreshToken();

        expect(_held(h), 'rt-2');
        expect(await h.storedRefreshToken(), own ? 'rt-2' : 'rt');
        await h.manager.dispose();
      });
    });
  }
}
