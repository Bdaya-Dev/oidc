// logout() signs the user out once it goes through. Until then, and when it
// fails, the user is signed in, and a refresh under way works as usual.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _noBrowser = Exception('no browser');

String? _accessToken(Harness h) => h.manager.currentUser?.token.accessToken;

/// The tokens that logout() revokes before it opens the browser.
List<String> _first({required bool revokes}) => revokes ? ['rt', 'at'] : [];

void main() {
  for (final MapEntry(key: name, value: refresh)
      in <String, Future<Object?> Function(OidcUserManagerBase m)>{
        'getAccessToken(forceRefresh: true)': (m) =>
            m.getAccessToken(forceRefresh: true),
        'refreshToken()': (m) => m.refreshToken(),
      }.entries) {
    for (final revokes in [false, true]) {
      group('$name, revokeTokensOnLogout ${revokes ? 'on' : 'off'}:', () {
        Future<Harness> start() async {
          final h = Harness(
            Scenario(storedKeys: true, revokeTokensOnLogout: revokes),
          );
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          return h;
        }

        for (final endsFirst in [false, true]) {
          test('no browser can be opened, the refresh ends '
              '${endsFirst ? 'before' : 'after'} that', () async {
            await inFakeTime(seconds: 12000, () async {
              final h = await start();
              h.manager
                ..endSessionGate = Completer()
                ..endSessionError = _noBrowser;
              final refreshed = refresh(h.manager);
              await Future<void>.delayed(const Duration(seconds: 1));
              final loggedOut = expectLater(
                h.manager.logout(
                  postLogoutRedirectUriOverride: Uri.parse('app://out'),
                ),
                throwsA(same(_noBrowser)),
              );
              await Future<void>.delayed(const Duration(seconds: 1));
              if (endsFirst) {
                h.refreshGate!.complete();
                await refreshed;
                h.manager.endSessionGate!.complete();
                await loggedOut;
              } else {
                h.manager.endSessionGate!.complete();
                await loggedOut;
                h.refreshGate!.complete();
              }

              expect(await refreshed, isNotNull);
              await h.settle();
              expect(_accessToken(h), 'at-2');
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.revoked, _first(revokes: revokes));
              expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);

              // The session goes on.
              await Future<void>.delayed(const Duration(minutes: 61));
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              expect(h.signedIn, isTrue);
              await h.manager.dispose();
            });
          });
        }

        test('the refresh ends while the browser is open', () async {
          await inFakeTime(() async {
            final h = await start();
            h.manager.endSessionGate = Completer();
            final refreshed = refresh(h.manager);
            await Future<void>.delayed(const Duration(seconds: 1));
            final loggedOut = h.manager.logout(
              postLogoutRedirectUriOverride: Uri.parse('app://out'),
            );
            await Future<void>.delayed(const Duration(seconds: 1));
            h.refreshGate!.complete();
            await refreshed;
            expect(_accessToken(h), 'at-2');

            h.manager.endSessionGate!.complete();
            await loggedOut;
            await h.settle();
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
            expect(h.revoked, revokes ? ['rt', 'at', 'rt-2', 'at-2'] : isEmpty);
            await h.manager.dispose();
          });
        });

        for (final fails in [false, true]) {
          test('the browser brings an answer'
              '${fails ? ', the store fails' : ''}', () async {
            await inFakeTime(() async {
              final h = await start();
              h.manager
                ..endSessionGate = Completer()
                ..onEndSession = (request) =>
                    OidcEndSessionResponse.fromJson({'state': request.state});
              final refreshed = refresh(h.manager);
              await Future<void>.delayed(const Duration(seconds: 1));
              final loggedOut = h.manager
                  .logout(postLogoutRedirectUriOverride: Uri.parse('app://out'))
                  .then<Object?>((_) => null, onError: (Object e) => e);
              await Future<void>.delayed(const Duration(seconds: 1));
              h.refreshGate!.complete();
              await refreshed;

              if (fails) {
                h.manager.inOverride = () async => throw StateError('store');
              }
              h.manager.endSessionGate!.complete();
              expect(await loggedOut, fails ? isStateError : isNull);
              expect(h.signedIn, isFalse);
              expect(
                h.revoked,
                revokes ? ['rt', 'at', 'rt-2', 'at-2'] : isEmpty,
              );
              await h.manager.dispose();
            });
          });
        }

        test('the provider refuses the refresh after a logout() that '
            'failed', () async {
          await inFakeTime(() async {
            final h = await start();
            h.scenario.refresh = Refresh.status503;
            final refreshed = refresh(h.manager).then<Object?>(
              (value) => value,
              onError: (Object e) => e,
            );
            await Future<void>.delayed(const Duration(seconds: 1));
            h.manager.endSessionError = _noBrowser;
            await expectLater(
              h.manager.logout(
                postLogoutRedirectUriOverride: Uri.parse('app://out'),
              ),
              throwsA(same(_noBrowser)),
            );
            h.refreshGate!.complete();

            expect(await refreshed, isA<OidcException>());
            await h.settle();
            expect(
              h.events.whereType<OidcTokenRefreshFailedEvent>(),
              hasLength(1),
            );
            expect(h.signedIn, isTrue);
            await h.manager.dispose();
          });
        });
      });
    }
  }

  test('the refresh ends while logout() revokes the tokens', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      h.revocationGate = Completer();
      final loggedOut = h.manager.logout();
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(h.revoked, ['rt']);
      await h.manager.refreshToken();
      h.revocationGate!.complete();
      await loggedOut;

      // Also the access token that the app had when it signed out.
      expect(h.revoked, ['rt', 'at', 'rt-2', 'at-2']);
      await h.manager.dispose();
    });
  });

  for (final sent in [false, true]) {
    test('no browser can be opened during the start-up check, its refresh '
        '${sent ? 'is out' : 'waits for the token hook'}', () async {
      await inFakeTime(() async {
        final gate = Completer<void>();
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: true,
            idTokenExpired: true,
            revokeTokensOnLogout: false,
            hooks: OidcUserManagerHooks(
              token: OidcHook(
                modifyRequest: (request) async {
                  if (!sent) await gate.future;
                  return request;
                },
              ),
            ),
          ),
        );
        if (sent) h.refreshGate = gate;
        await h.prepare(OidcInitMode.cacheFirst);
        await h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(_accessToken(h), 'at');
        expect(h.sentRefreshTokens, sent ? ['rt'] : isEmpty);

        h.manager.endSessionError = _noBrowser;
        await expectLater(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://out'),
          ),
          throwsA(same(_noBrowser)),
        );
        gate.complete();
        await h.settle();

        expect(_accessToken(h), 'at-2');
        expect(h.manager.currentUser?.keystore, isNotNull);
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.manager.keptSession, isNull);
        await h.manager.dispose();
      });
    });
  }

  test('a refresh that was not sent yet is not sent any more', () async {
    await inFakeTime(() async {
      final gate = Completer<void>();
      var held = true;
      final h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (held) await gate.future;
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      final manual = h.manager.refreshToken();
      final automatic = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      h.manager.endSessionError = _noBrowser;
      await expectLater(
        h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        ),
        throwsA(same(_noBrowser)),
      );
      held = false;
      gate.complete();

      expect((await manual)?.token.accessToken, 'at');
      expect(await automatic, 'at');
      expect(h.sentRefreshTokens, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);

      // The next one is.
      expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
      await h.manager.dispose();
    });
  });

  test('logout() ends a sign-in under way, also when it fails', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      h.signInGate = Completer();
      final signingIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      h.manager.endSessionError = _noBrowser;
      await expectLater(
        h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        ),
        throwsA(same(_noBrowser)),
      );
      h.signInGate!.complete();

      expect(await signingIn, isNull);
      expect(_accessToken(h), 'at');
      expect(await h.storedRefreshToken(), 'rt');
      await h.settle();
      expect(h.revoked, ['rt', 'at', 'rt-pw', 'at-pw']);
      await h.manager.dispose();
    });
  });
}
