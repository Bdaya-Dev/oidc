// signInSilent() waits for the start-up check. A sign-out made during that wait
// is newer, so the call must not sign in again with the provider's own session.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  /// Starts on the web over a session without a refresh token, and calls
  /// signInSilent() while the check waits for the provider's keys. Then [act]
  /// runs, and after it the check ends. [whileOpen] runs before the call ends.
  Future<void> duringCheck(
    Future<void> Function(Harness h) act,
    Future<void> Function(Harness h, OidcUser? result) check, {
    Future<void> Function(Harness h)? whileOpen,
  }) => inFakeTime(() async {
    final h = Harness(Scenario(refreshToken: null))..signInSubject = 'user-1';
    final asked = Completer<void>();
    final keys = Completer<void>();
    h.onRequest = (request) async {
      if (request.url.path == '/jwks' && !asked.isCompleted) {
        asked.complete();
        await keys.future;
      }
    };
    await h.prepare(OidcInitMode.cacheFirst);
    h.manager
      ..web = true
      ..authorizationGate = (Completer<void>()..complete());
    await h.manager.init();
    await asked.future;

    final silent = h.manager.signInSilent();
    await act(h);
    keys.complete();
    await whileOpen?.call(h);
    await check(h, await silent);
    await h.manager.dispose();
  });

  for (final MapEntry(key: name, value: signOut)
      in <String, Future<void> Function(Harness h)>{
        'forgetUser()': (h) => h.manager.forgetUser(),
        'logout()': (h) => h.manager.logout(),
      }.entries) {
    test('$name during the wait', () async {
      await duringCheck(signOut, (h, result) async {
        await h.settle();
        expect(result, isNull);
        expect(h.manager.authorizations, 0);
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
      });
    });
  }

  test('a logout() that is still open when the wait ends', () async {
    late Future<void> logout;
    await duringCheck((h) async => logout = h.manager.logout(), (
      h,
      result,
    ) async {
      expect(result, isNull);
      expect(h.manager.authorizations, 0);
      await logout;
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
    });
  });

  for (final fails in [false, true]) {
    test('a revokeAccessToken() during the wait that '
        '${fails ? 'fails' : 'succeeds'} while the page is open', () async {
      late Future<void> revoking;
      final page = Completer<void>();
      final answer = Completer<void>();
      Future<void> second() => Future.delayed(const Duration(seconds: 1));
      await duringCheck(
        (h) async {
          h
            ..revocationGate = answer
            ..revocationFails = fails
            ..manager.authorizationGate = page;
          revoking = h.manager.revokeAccessToken()..ignore();
        },
        whileOpen: (h) async {
          await second();
          expect(h.manager.authorizations, 1);
          answer.complete();
          await second();
          page.complete();
        },
        (h, result) async {
          await h.settle();
          expect(result, fails ? isNotNull : isNull);
          expect(h.signedIn, fails);
          expect(await h.sessionKept, fails);
          await (fails ? expectLater(revoking, throwsA(anything)) : revoking);
        },
      );
    });
  }

  test('without a sign-out it signs in', () async {
    await duringCheck((h) async {}, (h, result) async {
      expect(result, isNotNull);
      expect(h.manager.authorizations, 1);
    });
  });
}
