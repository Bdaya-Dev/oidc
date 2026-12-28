// revokeRefreshToken() and revokeAccessToken() sign the user out once the
// provider has answered. That ends every sign-in that began before the call,
// and whoever signs in after the call stays. One that fails changes nothing.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _revocations = <String, Future<void> Function(OidcUserManagerBase)>{
  'revokeRefreshToken()': (m) => m.revokeRefreshToken(),
  'revokeAccessToken()': (m) => m.revokeAccessToken(),
};

Future<void> _second() => Future<void>.delayed(const Duration(seconds: 1));

void main() {
  /// The same person signs in again. The provider answers with [answer].
  Future<OidcUser?> signInAgain(Harness h, Completer<void> answer) {
    h
      ..signInSubject = 'user-1'
      ..signInGate = answer;
    return h.signInAsOther();
  }

  for (final MapEntry(key: name, value: revoke) in _revocations.entries) {
    /// Runs [before] and calls the revocation. Then runs [meanwhile] while the
    /// provider hasn't answered it yet, and [after] once the call has returned.
    Future<void> whileRevoking(
      Future<void> Function(Harness h) meanwhile,
      Future<void> Function(Harness h) after, {
      Future<void> Function(Harness h)? before,
    }) => withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
      await before?.call(h);
      final gate = h.revocationGate = Completer();
      final revoking = revoke(h.manager);
      await _second();
      expect(h.revoked, hasLength(1));
      await meanwhile(h);
      gate.complete();
      h.revocationGate = null;
      await revoking;
      await after(h);
    });

    test('$name signs the user out', () async {
      await whileRevoking(
        (h) async => expect(h.signedIn, isTrue),
        (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
        },
      );
    });

    test('$name leaves a user alone who signed in after a sign-out', () async {
      await whileRevoking(
        (h) async {
          await h.manager.forgetUser();
          await h.signInAsOther();
        },
        (h) async {
          expect(h.manager.currentUser?.uid, 'user-2');
          expect(await h.storedRefreshToken(), 'rt-pw');
        },
      );
    });

    test('$name leaves a user alone who signed in again', () async {
      await whileRevoking(
        (h) async {
          h.signInSubject = 'user-1';
          await h.signInAsOther();
        },
        (h) async {
          expect(h.manager.currentUser?.token.accessToken, 'at-pw');
          expect(await h.storedRefreshToken(), 'rt-pw');
        },
      );
    });

    test('$name leaves a sign-in alone that is being saved', () async {
      late Future<OidcUser?> signIn;
      await whileRevoking(
        (h) async {
          await h.manager.forgetUser();
          h.manager.inOverride = () =>
              Future<void>.delayed(const Duration(seconds: 5));
          signIn = h.signInAsOther();
          await _second();
          expect(h.signedIn, isFalse);
        },
        (h) async {
          expect((await signIn)?.uid, 'user-2');
          expect(h.manager.currentUser?.uid, 'user-2');
          expect(await h.storedRefreshToken(), 'rt-pw');
        },
      );
    });

    test('$name leaves a sign-in alone that began after it', () async {
      final answer = Completer<void>();
      late Future<OidcUser?> signIn;
      await whileRevoking(
        (h) async {
          h
            ..signInSubject = 'user-1'
            ..signInGate = answer;
          signIn = h.signInAsOther();
          await _second();
        },
        (h) async {
          expect(h.signedIn, isFalse);
          answer.complete();
          expect((await signIn)?.uid, 'user-1');
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt-pw');
        },
      );
    });

    test('$name ends a sign-in that began before it', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final answer = h.signInGate = Completer();
        h.signInSubject = 'user-1';
        final signIn = h.signInAsOther();
        await _second();
        await revoke(h.manager);
        expect(h.signedIn, isFalse);
        answer.complete();

        expect(await signIn, isNull);
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
      });
    });

    test('$name signs out who began to sign in before it', () async {
      final answer = Completer<void>();
      late Future<OidcUser?> signIn;
      await whileRevoking(
        before: (h) async {
          signIn = signInAgain(h, answer);
          await _second();
        },
        (h) async {
          answer.complete();
          expect(await signIn, isNotNull);
          expect(h.manager.currentUser?.token.accessToken, 'at-pw');
        },
        (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
        },
      );
    });

    test('$name ends a sign-in that began before it and is being '
        'saved', () async {
      final answer = Completer<void>();
      late Future<OidcUser?> signIn;
      await whileRevoking(
        before: (h) async {
          signIn = signInAgain(h, answer);
          await _second();
        },
        (h) async {
          h.manager.inOverride = () =>
              Future<void>.delayed(const Duration(seconds: 5));
          answer.complete();
          await _second();
          expect(h.manager.currentUser?.token.accessToken, 'at');
        },
        (h) async {
          expect(await signIn, isNull);
          expect(h.signedIn, isFalse);
          expect(h.users.nonNulls.last.token.accessToken, 'at');
          expect(await h.sessionKept, isFalse);
        },
      );
    });

    test('$name ends an earlier sign-in, and whoever signed in after it '
        'stays', () async {
      final answer = Completer<void>();
      late Future<OidcUser?> earlier;
      OidcUser? later;
      await whileRevoking(
        before: (h) async {
          earlier = signInAgain(h, answer);
          await _second();
        },
        (h) async {
          h.signInGate = null;
          later = await h.signInAsOther();
          expect(later, isNotNull);
        },
        (h) async {
          answer.complete();
          expect(await earlier, isNull);
          expect(h.manager.currentUser, same(later));
          expect(await h.storedRefreshToken(), 'rt-pw');
        },
      );
    });

    final isRefresh = name == 'revokeRefreshToken()';
    final [old, newer] = isRefresh ? ['rt', 'rt-2'] : ['at', 'at-2'];

    test('$name also revokes the newer token that a refresh has brought '
        'meanwhile', () async {
      await whileRevoking(
        (h) async => expect(await h.manager.refreshToken(), isNotNull),
        (h) async {
          expect(h.signedIn, isFalse);
          expect(h.revoked, [old, newer]);
        },
      );
    });

    test('$name also revokes the newer token when somebody has signed in '
        'since', () async {
      await whileRevoking(
        (h) async {
          await h.manager.refreshToken();
          h.signInSubject = 'user-1';
          await h.signInAsOther();
        },
        (h) async {
          expect(h.manager.currentUser?.token.accessToken, 'at-pw');
          expect(h.revoked, [old, newer]);
        },
      );
    });

    test('$name returns when the newer token can not be revoked', () async {
      await whileRevoking(
        (h) async {
          await h.manager.refreshToken();
          h.onRequest = (request) async {
            if (request.bodyFields['token'] == newer) {
              h.revocationFails = true;
            }
          };
        },
        (h) async {
          expect(h.revoked, [old, newer]);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
        },
      );
    });

    test('$name that fails revokes nothing else', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final gate = h.revocationGate = Completer();
        h.revocationFails = true;
        final revoking = revoke(h.manager)..ignore();
        await _second();
        await h.manager.refreshToken();
        gate.complete();
        await expectLater(revoking, throwsA(anything));

        expect(h.signedIn, isTrue);
        expect(h.revoked, [old]);
      });
    });

    test(
      '$name of a token of the app leaves those of the user alone',
      () async {
        await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
          await (isRefresh
              ? h.manager.revokeRefreshToken(overrideRefreshToken: 'other')
              : h.manager.revokeAccessToken(overrideAccessToken: 'other'));

          expect(h.signedIn, isFalse);
          expect(h.revoked, ['other']);
        });
      },
    );

    test('$name that fails signs nobody out', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        h.revocationFails = true;
        await expectLater(revoke(h.manager), throwsA(anything));

        expect(h.signedIn, isTrue);
        expect(await h.storedRefreshToken(), 'rt');
      });
    });
  }

  final without = <String, Future<void> Function(Harness h)>{
    for (final MapEntry(key: name, value: revoke) in _revocations.entries)
      '$name that fails': (h) async {
        h.revocationFails = true;
        await expectLater(revoke(h.manager), throwsA(anything));
      },
    'revokeRefreshToken(forgetUser: false)': (h) =>
        h.manager.revokeRefreshToken(forgetUser: false),
    'revokeAccessToken(forgetUser: false)': (h) =>
        h.manager.revokeAccessToken(forgetUser: false),
  };
  for (final MapEntry(key: name, value: revoke) in without.entries) {
    test('$name leaves a sign-in under way alone', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        final answer = Completer<void>();
        final signIn = signInAgain(h, answer);
        await _second();
        await revoke(h);
        expect(h.signedIn, isTrue);
        answer.complete();

        expect((await signIn)?.token.accessToken, 'at-pw');
        expect(await h.storedRefreshToken(), 'rt-pw');
      });
    });

    test('$name leaves a refresh under way alone', () async {
      Completer<void>? hook;
      await withStarted(
        Scenario(
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                await hook?.future;
                return request;
              },
            ),
          ),
        ),
        OidcInitMode.blockingValidate,
        (h) async {
          // Its access token has run out, so only a refresh brings a new one.
          h.manager.currentUser!.token.expiresIn = Duration.zero;
          hook = Completer();
          final token = h.manager.getAccessToken();
          await _second();
          await revoke(h);
          hook!.complete();

          expect(await token, 'at-2');
          expect(h.signedIn, isTrue);
        },
      );
    });
  }
}
