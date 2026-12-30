// The person's last action wins: whoever signs in while the browser of an
// earlier logout() is still open stays signed in.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _second = Duration(seconds: 1);

Future<void> _wait([Duration time = _second]) => Future<void>.delayed(time);

/// Signed in as `user-1` with the tokens `at` and `rt`, and the browser of a
/// `logout()` is open. A sign-in brings the same person `at-pw` and `rt-pw`.
Future<(Harness, Future<void>)> _loggingOut({
  OidcMemoryStore? store,
  bool answers = false,
  Future<void> Function(Harness h)? before,
}) async {
  final h = Harness(Scenario(storedKeys: true), store: store)
    ..signInSubject = 'user-1';
  await h.start(OidcInitMode.blockingValidate);
  h.manager.endSessionGate = Completer();
  if (answers) {
    h.manager.onEndSession = (request) =>
        OidcEndSessionResponse.fromJson({'state': request.state});
  }
  await before?.call(h);
  final loggedOut = h.manager.logout(
    postLogoutRedirectUriOverride: Uri.parse('app://out'),
  );
  await _wait();
  expect(h.endSessions, hasLength(1));
  return (h, loggedOut);
}

Future<void> _expectNewSession(Harness h) async {
  expect(h.manager.currentUser?.token.accessToken, 'at-pw');
  expect(await h.storedRefreshToken(), 'rt-pw');
  expect(h.revoked, isNot(anyOf(contains('rt-pw'), contains('at-pw'))));
}

/// Takes its time to write the session.
class _SlowStore extends OidcMemoryStore {
  Duration write = Duration.zero;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      await Future<void>.delayed(write);
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

void main() {
  for (final answers in [false, true]) {
    group('the browser ${answers ? 'brings an answer' : 'is closed'}:', () {
      test('a sign-in before that stays', () async {
        await inFakeTime(() async {
          final (h, loggedOut) = await _loggingOut(answers: answers);
          final user = await h.signInAsOther();
          h.manager.endSessionGate!.complete();
          await loggedOut;
          await h.settle();

          await _expectNewSession(h);
          expect(h.manager.currentUser, same(user));
          expect(h.users.last, same(user));
          expect(h.manager.forgets, 0);
          expect(h.manager.confirmations, 0);
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          expect(h.revoked, ['rt', 'at']);
          if (answers) {
            expect(
              await h.store.getAllKeys(OidcStoreNamespace.state),
              isEmpty,
            );
          }

          // The next one signs out as usual.
          h.manager.endSessionGate = null;
          await h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://out'),
          );
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, ['rt', 'at', 'rt-pw', 'at-pw']);
          await h.manager.dispose();
        });
      });

      test('a sign-in stays that ends after that', () async {
        await inFakeTime(() async {
          final (h, loggedOut) = await _loggingOut(answers: answers);
          h.signInGate = Completer();
          final signingIn = h.signInAsOther();
          await _wait();
          h.manager.endSessionGate!.complete();
          await loggedOut;
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.manager.confirmations, answers ? 1 : 0);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));

          h.signInGate!.complete();
          expect(await signingIn, isNotNull);
          await h.settle();
          await _expectNewSession(h);
          await h.manager.dispose();
        });
      });

      test('a sign-in stays that is being saved', () async {
        await inFakeTime(() async {
          final store = _SlowStore();
          final (h, loggedOut) = await _loggingOut(
            answers: answers,
            store: store,
          );
          store.write = const Duration(seconds: 3);
          final signingIn = h.signInAsOther();
          await _wait();
          h.manager.endSessionGate!.complete();
          await loggedOut;
          expect(await signingIn, isNotNull);
          await h.settle();

          await _expectNewSession(h);
          expect(h.manager.forgets, 0);
          await h.manager.dispose();
        });
      });

      test(
        'a sign-in stays that ends while the app forgets the user',
        () async {
          await inFakeTime(() async {
            final (h, loggedOut) = await _loggingOut(answers: answers);
            h.manager.onForget = () async {
              h.manager.onForget = null;
              await h.signInAsOther();
            };
            h.manager.endSessionGate!.complete();
            await loggedOut;
            await h.settle();

            expect(h.manager.forgets, 1);
            await _expectNewSession(h);
            await h.manager.dispose();
          });
        },
      );

      test('a sign-in stays that is still being saved when the app has got '
          'round to forgetting the user', () async {
        await inFakeTime(() async {
          final store = _SlowStore();
          final (h, loggedOut) = await _loggingOut(
            answers: answers,
            store: store,
          );
          late Future<OidcUser?> signingIn;
          h.manager.onForget = () async {
            h.manager.onForget = null;
            store.write = const Duration(seconds: 3);
            signingIn = h.signInAsOther();
            await _wait();
          };
          h.manager.endSessionGate!.complete();
          await loggedOut;
          expect(await signingIn, isNotNull);
          await h.settle();

          await _expectNewSession(h);
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          await h.manager.dispose();
        });
      });

      test('nobody is signed in when the app fails the sign-in', () async {
        await inFakeTime(() async {
          final (h, loggedOut) = await _loggingOut(answers: answers);
          h.manager
            ..overrideRunsLast = true
            ..inOverride = () async => throw StateError('the app failed');
          await expectLater(h.signInAsOther(), throwsStateError);
          // The logout ends the earlier session, which is back.
          expect(await h.storedRefreshToken(), 'rt');
          h.manager.endSessionGate!.complete();
          await loggedOut;
          await h.settle();

          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          await h.manager.dispose();
        });
      });
    });
  }

  test('the tokens of a refresh before the sign-in are revoked', () async {
    await inFakeTime(() async {
      late Future<String?> refreshed;
      final (h, loggedOut) = await _loggingOut(
        before: (h) async {
          h.refreshGate = Completer();
          refreshed = h.manager.getAccessToken(forceRefresh: true);
          await _wait();
        },
      );
      h.refreshGate!.complete();
      expect(await refreshed, 'at-2');
      await h.signInAsOther();
      h.manager.endSessionGate!.complete();
      await loggedOut;
      await h.settle();

      await _expectNewSession(h);
      expect(h.revoked, ['rt', 'at', 'rt-2', 'at-2']);
      await h.manager.dispose();
    });
  });

  test('a sign-in that began before logout() ends at once', () async {
    await inFakeTime(() async {
      late Future<OidcUser?> signingIn;
      final (h, loggedOut) = await _loggingOut(
        before: (h) async {
          h.signInGate = Completer();
          signingIn = h.signInAsOther();
          await _wait();
        },
      );
      h.manager.endSessionGate!.complete();
      await loggedOut;
      h.signInGate!.complete();
      expect(await signingIn, isNull);
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test('forgetUser() ends a sign-in that began while the browser was '
      'open', () async {
    await inFakeTime(() async {
      final (h, loggedOut) = await _loggingOut();
      h.signInGate = Completer();
      final signingIn = h.signInAsOther();
      await _wait();
      await h.manager.forgetUser();
      h.manager.endSessionGate!.complete();
      await loggedOut;
      h.signInGate!.complete();

      expect(await signingIn, isNull);
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test('forgetUser() that the end of a logout() left running ends the next '
      'session', () async {
    await inFakeTime(() async {
      final (h, loggedOut) = await _loggingOut();
      final gate = Completer<void>();
      late Future<void> later;
      h.manager.onForget = () {
        h.manager.onForget = null;
        later = gate.future.then((_) => h.manager.forgetUser());
      };
      h.manager.endSessionGate!.complete();
      await loggedOut;
      await h.signInAsOther();
      expect(h.signedIn, isTrue);

      gate.complete();
      await later;
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test('a session that logout() deletes first: a sign-in while the browser '
      'is open stays', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(keys: Keys.connectionError))
        ..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isTrue);
      h.scenario.keys = Keys.ok;
      h.manager.endSessionGate = Completer();
      final loggedOut = h.manager.logout(
        postLogoutRedirectUriOverride: Uri.parse('app://out'),
      );
      await _wait();
      await h.signInAsOther();
      h.manager.endSessionGate!.complete();
      await loggedOut;
      await h.settle();

      await _expectNewSession(h);
      await h.manager.dispose();
    });
  });
}
