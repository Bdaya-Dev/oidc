// What a revokeRefreshToken() or revokeAccessToken() does to sessions and tokens
// that come and go before the provider has answered.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const _second = Duration(seconds: 1);

/// Another tab saves the session with a new access token and [changes].
Future<void> _renewInAnotherTab(
  Harness h,
  Map<String, Object> changes,
) async {
  final stored = await h.store.get(
    OidcStoreNamespace.secureTokens,
    key: OidcConstants_Store.currentToken,
  );
  final now = clock.now().toUtc().toIso8601String();
  await h.saveInAnotherTab(
    token: OidcToken.fromJson({
      ...jsonDecode(stored!) as Map<String, dynamic>,
      'access_token': 'at-tab',
      'issued_at': now,
      'expiresInReferenceDate': now,
      ...changes,
    }),
  );
}

/// What this tab does with a session that another one has saved.
enum _Follows { not, takesTheSession, refreshesIt, failsToRefreshIt }

final _revocations = <String, Future<void> Function(OidcUserManagerBase m)>{
  'revokeRefreshToken()': (m) => m.revokeRefreshToken(),
  'revokeAccessToken()': (m) => m.revokeAccessToken(),
};

void main() {
  for (final MapEntry(key: name, value: revoke) in _revocations.entries) {
    group('$name:', () {
      final newer = name == 'revokeAccessToken()' ? 'at-2' : 'rt-2';

      for (final takesOver in [false, true]) {
        for (final expired in [if (takesOver) true, false]) {
          test('somebody else who signs in in another tab after the call '
              'stays (this tab follows: $takesOver, with a refresh: '
              '$expired)', () async {
            await withStarted(Scenario(), OidcInitMode.blockingValidate, (
              h,
            ) async {
              h.manager.web = true;
              h.scenario.refreshClaims['sub'] = 'user-9';
              final gate = h.revocationGate = Completer();
              final done = revoke(h.manager);
              await wait(_second);
              await h.saveInAnotherTab(
                subject: 'user-9',
                accessTokenExpired: expired,
              );
              if (takesOver) {
                await h.manager.refreshToken();
                expect(h.manager.currentUser?.uid, 'user-9');
              }
              gate.complete();
              await done;
              await h.settle();
              expect(h.manager.currentUser?.uid, takesOver ? 'user-9' : isNull);
              expect(
                await h.storedRefreshToken(),
                expired ? 'rt-2' : 'rt-tab',
              );
              expect(h.revoked, hasLength(1));
              final events = h.events.whereType<OidcPreLogoutEvent>();
              expect(
                events.map((it) => it.currentUser?.uid),
                takesOver ? isNot(contains('user-9')) : ['user-1'],
              );
            });
          });
        }
      }

      test('somebody else whose sign-in here began before the call is signed '
          'out', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedKeys: true, accessTokenExpired: true),
          );
          await h.prepare(OidcInitMode.cacheFirst);
          // The user from the store is still being checked.
          h.refreshGate = Completer();
          await h.manager.init();
          expect(h.manager.currentUser?.uid, 'user-1');
          final signInAnswer = h.signInGate = Completer();
          final signIn = h.signInAsOther();
          await wait(_second);
          final gate = h.revocationGate = Completer();
          final done = revoke(h.manager);
          await wait(_second);
          signInAnswer.complete();
          expect((await signIn)?.uid, 'user-2');
          gate.complete();
          await done;
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          await h.manager.dispose();
        });
      });

      // The other tab may have refreshed the session, or the same person may
      // have signed in there again.
      for (final follows in _Follows.values) {
        test('the same person gets a new session in another tab after the '
            'call: it ends (this tab: ${follows.name})', () async {
          await withStarted(Scenario(), OidcInitMode.blockingValidate, (
            h,
          ) async {
            h.manager.web = true;
            final gate = h.revocationGate = Completer();
            final done = revoke(h.manager);
            await wait(_second);
            await _renewInAnotherTab(h, {
              'refresh_token': 'rt-tab',
              if (follows != _Follows.takesTheSession) 'expires_in': 1,
            });
            await wait(_second * 2);
            switch (follows) {
              case _Follows.not:
                break;
              case _Follows.takesTheSession:
                await h.manager.getAccessToken(forceRefresh: true);
                expect(h.manager.currentUser?.token.accessToken, 'at-tab');
              case _Follows.refreshesIt:
                await h.manager.refreshToken();
                expect(h.manager.currentUser?.token.accessToken, 'at-2');
              case _Follows.failsToRefreshIt:
                h.scenario.refresh = Refresh.status503;
                await expectLater(h.manager.refreshToken(), throwsA(anything));
                expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
            }
            gate.complete();
            await done;
            await h.settle();
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
            expect(h.revoked, hasLength(2));
          });
        });
      }

      test('another tab saves a session after the call and nothing tells whose '
          'it is: it ends', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          final gate = h.revocationGate = Completer();
          final done = revoke(h.manager);
          await wait(_second);
          await h.saveInAnotherTab(subject: null);
          gate.complete();
          await done;
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, hasLength(2));
        });
      });

      test('a session that another tab renewed before the call ends', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          await h.saveInAnotherTab();
          await wait(_second);
          await revoke(h.manager);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, hasLength(2));
        });
      });

      test('another tab renews it after the call and the provider keeps the '
          'refresh token: it ends', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          final gate = h.revocationGate = Completer();
          final done = revoke(h.manager);
          await wait(_second);
          await _renewInAnotherTab(h, const {});
          gate.complete();
          await done;
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
        });
      });

      test('a sign-out during it ends a sign-in that began between '
          'them', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          final answer = h.revocationGate = Completer();
          final revoking = revoke(h.manager);
          await wait(_second);
          final signInAnswer = h.signInGate = Completer();
          final signIn = h.signInAsOther();
          await wait(_second);
          await h.manager.forgetUser();
          answer.complete();
          await revoking;
          signInAnswer.complete();
          expect(await signIn, isNull);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
        });
      });

      test('nothing is revoked for somebody who signed in after it and signed '
          'in again', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          final answer = h.revocationGate = Completer();
          h.signInSubject = 'user-1';
          final revoking = revoke(h.manager);
          await wait(_second);
          await h.signInAsOther();
          await h.manager.refreshToken();
          await h.signInAsOther();
          answer.complete();
          await revoking;
          expect(h.signedIn, isTrue);
          expect(h.revoked, hasLength(1));
        });
      });

      test('it returns when the provider never answers about the newer '
          'token', () async {
        await withStarted(
          Scenario(httpTimeout: null),
          OidcInitMode.blockingValidate,
          (h) async {
            final answer = h.revocationGate = Completer();
            final revoking = revoke(h.manager);
            await wait(_second);
            await h.manager.refreshToken();
            answer.complete();
            h.revocationGate = Completer();
            await revoking.timeout(const Duration(seconds: 20));
            expect(h.signedIn, isFalse);
            expect(h.revoked, hasLength(2));
          },
        );
      });

      test('a forgetUser() during it: the newer token is still '
          'revoked', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          final answer = h.revocationGate = Completer();
          final revoking = revoke(h.manager);
          await wait(_second);
          await h.manager.refreshToken();
          await h.manager.forgetUser();
          answer.complete();
          await revoking;
          expect(h.revoked, hasLength(2));
          expect(h.revoked, contains(newer));
        });
      });

      test('somebody can sign in while the newer token is being '
          'revoked', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.signInSubject = 'user-1';
          final signInAnswer = h.signInGate = Completer();
          final signIn = h.signInAsOther();
          await wait(_second);
          final answer = h.revocationGate = Completer();
          // The app's override fails, so whoever signed in meanwhile stays.
          h.manager.onForget = () => throw StateError('app');
          final revoking = expectLater(revoke(h.manager), throwsStateError);
          await wait(_second);
          await h.manager.refreshToken();
          signInAnswer.complete();
          expect(await signIn, isNotNull);

          final second = h.revocationGate = Completer();
          answer.complete();
          await wait(_second);
          expect(h.revoked, hasLength(2));
          h.signInGate = null;
          expect(await h.signInAsOther(), isNotNull);
          second.complete();
          await revoking;
          expect(h.signedIn, isTrue);
          expect(h.revoked, hasLength(2));
        });
      });

      test('a forgetUser() during it revokes nothing of somebody whose session '
          'came from another tab', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          final answer = h.revocationGate = Completer();
          final revoking = revoke(h.manager);
          await wait(_second);
          await h.saveInAnotherTab(subject: 'user-9');
          await h.manager.refreshToken();
          expect(h.manager.currentUser?.uid, 'user-9');
          await h.manager.forgetUser();
          answer.complete();
          await revoking;
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, hasLength(1));
        });
      });

      test('somebody else who signed in in another tab before the call '
          'stays', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          await h.saveInAnotherTab(subject: 'user-9');
          await wait(_second);
          await revoke(h.manager);
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt-tab');
          expect(h.revoked, hasLength(1));
        });
      });

      test('a forgetUser() during it, and then somebody else signs in in '
          'another tab: they stay', () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          h.manager.web = true;
          final answer = h.revocationGate = Completer();
          final revoking = revoke(h.manager);
          await wait(_second);
          await h.manager.forgetUser();
          await h.saveInAnotherTab(subject: 'user-9');
          answer.complete();
          await revoking;
          expect(await h.storedRefreshToken(), 'rt-tab');
          expect(h.revoked, hasLength(1));
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
        });
      });

      test('it signs nobody out when the hook brings no answer', () async {
        await withStarted(
          Scenario(
            hooks: OidcUserManagerHooks()
              ..revocation =
                  OidcHook<OidcRevocationHookRequest, OidcRevocationResponse?>(
                    modifyExecution: (request, defaultExecution) async => null,
                  ),
          ),
          OidcInitMode.blockingValidate,
          (h) async {
            await revoke(h.manager);
            expect(h.signedIn, isTrue);
            expect(await h.storedRefreshToken(), 'rt');
          },
        );
      });
    });
  }

  for (final [first, second, newer] in [
    ['rt', 'at', 'at-2'],
    ['at', 'rt', 'rt-2'],
  ]) {
    test('both at once, $first is answered first: $newer is revoked '
        'too', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final gates = {'rt': Completer<void>(), 'at': Completer<void>()};
        h.onRequest = (request) async {
          if (request.url.path == '/revoke') {
            await gates[request.bodyFields['token']]?.future;
          }
        };
        final both = [
          h.manager.revokeRefreshToken(),
          h.manager.revokeAccessToken(),
        ];
        await wait(_second);
        await h.manager.refreshToken();
        gates[first]!.complete();
        await wait(_second);
        gates[second]!.complete();
        await Future.wait(both);
        expect(h.signedIn, isFalse);
        expect(h.revoked, contains(newer));
      });
    });
  }

  test('a refresh token that the provider gave out again at the next sign-in '
      'is not revoked', () async {
    await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
      final answer = h.revocationGate = Completer();
      h
        ..nextRefreshToken = 'rt-pw'
        ..signInSubject = 'user-1';
      final revoking = h.manager.revokeRefreshToken();
      await wait(_second);
      await h.manager.refreshToken();
      await h.signInAsOther();
      answer.complete();
      await revoking;
      expect(h.manager.currentUser?.token.refreshToken, 'rt-pw');
      expect(h.revoked, ['rt']);
    });
  });

  for (final MapEntry(key: name, value: signOut)
      in <String, Future<void> Function(OidcUserManagerBase m)>{
        'forgetUser()': (m) => m.forgetUser(),
        'logout()': (m) => m.logout(),
        ..._revocations,
      }.entries) {
    test('a browser sign-in in the very moment after $name goes through and '
        'keeps its secret', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final page = h.manager.authorizationGate = Completer();
        h.signInSubject = 'user-1';
        h.manager.inOverride = () => wait(_second);
        final signingOut = signOut(h.manager);
        final signIn = h.manager.loginAuthorizationCodeFlow();
        await signingOut;
        final keys = await h.store.getAllKeys(OidcStoreNamespace.secureTokens);
        expect(
          keys.where(
            (it) => it.startsWith(OidcConstants_AuthParameters.codeVerifier),
          ),
          hasLength(1),
        );
        page.complete();
        expect((await signIn)?.token.accessToken, 'at-pw');
        expect(h.signedIn, isTrue);
      });
    });
  }
}
