// A timer that a hook started calls the manager after the check or the sign-in
// that ran the hook has ended. The call counts like any other call of the app.

import 'dart:async';
import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// The work whose hook starts the timer.
enum _Work { check, signIn }

/// Lets [work] end and signs its user out, and somebody else in if [signedIn].
/// After that, a timer from the hook of [work] runs [call].
Future<void> _late(
  _Work work,
  OidcInitMode mode, {
  required bool signedIn,
  required Future<void> Function(Harness h) call,
  required Future<void> Function(Harness h) check,
}) => inFakeTime(() async {
  late Harness h;
  Future<void>? called;
  h = Harness(
    Scenario(
      accessTokenExpired: work == _Work.check,
      hooks: OidcUserManagerHooks(
        token: OidcHook(
          modifyRequest: (request) async {
            called ??= Future.delayed(
              const Duration(minutes: 3),
              () => call(h),
            );
            return request;
          },
        ),
      ),
    ),
  );
  await h.start(mode);
  expect(called, work == _Work.check ? isNotNull : isNull);
  if (work == _Work.signIn) {
    await h.manager.forgetUser();
    await h.signInAsOther();
  }
  await h.manager.forgetUser();
  if (signedIn) {
    await h.signInAsOther();
  }
  expect(h.signedIn, signedIn);

  await called;
  await h.settle();
  await check(h);
  await h.manager.dispose();
});

void main() {
  for (final mode in OidcInitMode.values) {
    for (final work in _Work.values) {
      group('${mode.name}, a timer from a hook of ${work.name}:', () {
        for (final MapEntry(key: name, value: signOut)
            in <String, Future<void> Function(Harness h)>{
              'forgetUser()': (h) => h.manager.forgetUser(),
              'logout()': (h) => h.manager.logout(),
            }.entries) {
          test('$name signs out who signed in since', () async {
            await _late(
              work,
              mode,
              signedIn: true,
              call: signOut,
              check: (h) async {
                expect(h.signedIn, isFalse);
                expect(await h.storedRefreshToken(), isNull);
              },
            );
          });
        }

        test('a sign-in after a sign-out goes through', () async {
          await _late(
            work,
            mode,
            signedIn: false,
            call: (h) async => expect(await h.signInAsOther(), isNotNull),
            check: (h) async {
              expect(h.manager.currentUser?.uid, 'user-2');
              expect(await h.storedRefreshToken(), 'rt-pw');
            },
          );
        });

        // A subclass can call this from the callback of a platform plugin.
        test('saveUser() saves', () async {
          await _late(
            work,
            mode,
            signedIn: true,
            call: (h) => h.manager.saveUser(
              h.manager.currentUser!.setAttributes({'a': 1}),
            ),
            check: (h) async {
              final stored = await h.store.get(
                OidcStoreNamespace.secureTokens,
                key: OidcConstants_Store.currentUserAttributes,
              );
              expect(jsonDecode(stored!), {'a': 1});
            },
          );
        });
      });
    }
  }

  // The hook keeps the user it saw, and the session of that user ends.
  for (final work in _Work.values) {
    for (final MapEntry(key: how, value: end)
        in <String, Future<void> Function(Harness h)>{
          'a forgetUser()': (h) => h.manager.forgetUser(),
          'a logout()': (h) => h.manager.logout(),
          'a revokeRefreshToken()': (h) => h.manager.revokeRefreshToken(),
          'an invalid_grant': (h) async {
            h.scenario.refresh = Refresh.invalidGrant;
            await expectLater(h.manager.refreshToken(), throwsA(anything));
          },
          'a sign-in': (h) async {
            await h.manager.forgetUser();
            h.signInSubject = 'user-3';
            await h.signInAsOther();
          },
          'a sign-out in another tab': (h) async {
            await h.store.removeMany(
              OidcStoreNamespace.secureTokens,
              keys: {OidcConstants_Store.currentToken},
            );
            await h.manager.refreshToken();
          },
          'a sign-in of somebody else in another tab': (h) async {
            await h.saveInAnotherTab(subject: 'user-9');
            await h.manager.refreshToken();
          },
        }.entries) {
      for (final MapEntry(key: name, value: save)
          in <String, Future<void> Function(Harness h, OidcUser user)>{
            'saveUser()': (h, user) =>
                h.manager.saveUser(user.setAttributes({'a': 1})),
            'validateAndSaveUser()': (h, user) => h.manager.validateAndSaveUser(
              user: user,
              metadata: h.manager.discoveryDocument,
            ),
          }.entries) {
        test('after $how, a late $name from a hook of ${work.name} does not '
            'bring the session back', () async {
          await inFakeTime(() async {
            late Harness h;
            late OidcUser kept;
            final after = Completer<void>();
            Future<void>? called;
            h = Harness(
              Scenario(
                storedKeys: true,
                hooks: OidcUserManagerHooks(
                  token: OidcHook(
                    modifyRequest: (request) async {
                      called ??= after.future.then((_) => save(h, kept));
                      return request;
                    },
                  ),
                ),
              ),
            );
            await h.start(OidcInitMode.blockingValidate);
            h.manager.web = true;
            if (work == _Work.check) {
              await h.manager.refreshToken();
            } else {
              h.signInSubject = 'user-1';
              await h.signInAsOther();
            }
            kept = h.manager.currentUser!;
            await end(h);
            final user = h.manager.currentUser;
            expect(user, isNot(same(kept)));
            final stored = await h.storedRefreshToken();

            after.complete();
            await called;
            expect(await h.storedRefreshToken(), stored);
            expect(h.manager.currentUser, same(user));
            await h.restart(OidcInitMode.blockingValidate);
            expect(h.manager.currentUser?.uid, user?.uid);
            await h.manager.dispose();
          });
        });
      }
    }
  }

  // Only the session that ended doesn't come back.
  test('after a sign-out, a hook can still sign in with tokens of its '
      'own', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<OidcUser?>? called;
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                called ??= Future.delayed(
                  const Duration(minutes: 3),
                  // ignore: invalid_use_of_protected_member
                  () => h.manager.createUserFromToken(
                    token: OidcToken(
                      creationTime: DateTime.now(),
                      accessToken: 'at-own',
                      refreshToken: 'rt-own',
                      idToken: h.idToken(signingKey, claims: {'sub': 'user-3'}),
                    ),
                    nonce: null,
                    userInfo: null,
                    attributes: null,
                    metadata: h.manager.discoveryDocument,
                  ),
                );
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      await h.manager.refreshToken();
      await h.manager.forgetUser();

      expect((await called)?.uid, 'user-3');
      expect(h.manager.currentUser?.uid, 'user-3');
      expect(await h.storedRefreshToken(), 'rt-own');
      await h.manager.dispose();
    });
  });

  test('after a sign-out, a late saveUser() of the restored user stores '
      'nothing', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<void>? called;
      final after = Completer<void>();
      h = Harness(
        Scenario(
          storedKeys: true,
          accessTokenExpired: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                final user = h.manager.currentUser!;
                called ??= after.future.then((_) => h.manager.saveUser(user));
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.cacheFirst);
      expect(called, isNotNull);
      await h.manager.forgetUser();
      after.complete();
      await called;
      expect(await h.storedRefreshToken(), isNull);
      await h.manager.dispose();
    });
  });

  test('a late saveUser() still saves when the session was refreshed twice '
      'since', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<void>? called;
      final after = Completer<void>();
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                final user = h.manager.currentUser!;
                called ??= after.future.then(
                  (_) => h.manager.saveUser(user.setAttributes({'a': 1})),
                );
                return request;
              },
            ),
          ),
        ),
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      await h.manager.refreshToken();
      await h.manager.refreshToken();
      after.complete();
      await called;
      final attributes = await h.store.get(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentUserAttributes,
      );
      expect(jsonDecode(attributes!), {'a': 1});
      expect(await h.storedRefreshToken(), 'rt-3');
      await h.manager.dispose();
    });
  });

  test('a late saveUser() of a session without a refresh token stores nothing '
      'when the same person has signed in again', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<void>? called;
      final after = Completer<void>();
      h = Harness(
        Scenario(
          storedKeys: true,
          refreshToken: null,
          isLoadedTokenAcceptable: (user, _) {
            called ??= after.future.then((_) => h.manager.saveUser(user));
            return null;
          },
        ),
      )..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      expect(called, isNotNull);
      await h.signInAsOther();
      after.complete();
      await called;
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  test(
    'a call of saveUser() that no hook started saves what it gets',
    () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final user = h.manager.currentUser!;
        await h.manager.forgetUser();
        await h.manager.saveUser(user);
        expect(await h.storedRefreshToken(), 'rt');
      });
    },
  );

  test('saveUser() saves, from a timer of a refresh during which another tab '
      'saved its session', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<void>? called;
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                called ??= Future.delayed(
                  const Duration(minutes: 3),
                  () => h.manager.saveUser(
                    h.manager.currentUser!.setAttributes({'a': 1}),
                  ),
                );
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      h.onRequest = (request) async {
        if (request.url.path == '/token') {
          h.onRequest = null;
          await h.saveInAnotherTab(subject: 'user-2');
        }
      };
      expect(await h.manager.refreshToken(), isNull);
      expect(h.manager.currentUser?.uid, 'user-2');

      await called;
      final stored = await h.store.get(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentUserAttributes,
      );
      expect(jsonDecode(stored!), {'a': 1});
      await h.manager.dispose();
    });
  });
}
