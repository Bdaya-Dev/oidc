// An app that signs the user out, signs somebody in or disposes the manager from
// a hook. Its call wins over the check, refresh or sign-in that runs the hook.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Hooks whose token request runs [body] once, as soon as [armed] says so.
OidcUserManagerHooks _once(
  Future<void> Function() body, {
  bool Function()? armed,
}) {
  var done = false;
  return OidcUserManagerHooks(
    token: OidcHook(
      modifyRequest: (request) async {
        if (!done && (armed?.call() ?? true)) {
          done = true;
          await body();
        }
        return request;
      },
    ),
  );
}

/// The work whose token request runs the hook.
enum _Work { check, retry, refreshToken, automaticRefresh, signIn }

/// The refresh tokens that were sent before the hook of [work] made its call.
/// After that call the request it was asked about isn't sent.
List<String> _sentBefore(_Work work) => [if (work == _Work.retry) 'rt'];

final _signOuts = <String, Future<void> Function(OidcUserManagerBase m)>{
  'forgetUser()': (m) => m.forgetUser(),
  'logout()': (m) => m.logout(),
};

/// Needs a signed-in user.
final _revocations = <String, Future<void> Function(OidcUserManagerBase m)>{
  'revokeRefreshToken()': (m) => m.revokeRefreshToken(),
  'revokeAccessToken()': (m) => m.revokeAccessToken(),
};

/// Runs [work] with [call] in the hook of its token request.
Future<Harness> _calling(
  Future<void> Function(OidcUserManagerBase m) call,
  _Work work,
  OidcInitMode mode,
) async {
  late Harness h;
  var armed = work == _Work.check;
  var called = false;
  final startsKept = work == _Work.retry;
  h = Harness(
    Scenario(
      accessTokenExpired: work == _Work.check || startsKept,
      storedKeys: true,
      refresh: startsKept ? Refresh.status503 : Refresh.ok,
      hooks: _once(() async {
        await call(h.manager);
        // Tells a sign-in that runs the hook from one that the hook made.
        h.signInSubject = 'user-3';
        called = true;
      }, armed: () => armed),
    ),
  );
  await h.start(mode);
  if (work != _Work.check) {
    expect(h.signedIn, !startsKept);
    armed = true;
    h.scenario.refresh = Refresh.ok;
  }
  switch (work) {
    case _Work.check:
      break;
    case _Work.retry:
      await h.manager.restoreSession();
    case _Work.refreshToken:
      await h.manager.refreshToken();
    case _Work.automaticRefresh:
      await Future<void>.delayed(const Duration(hours: 1));
    case _Work.signIn:
      try {
        await h.signInAsOther();
      } on OidcException {
        // Its ID token is another user's than the one the hook signed in.
      }
  }
  await h.settle();
  expect(called, isTrue);
  return h;
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final work in _Work.values) {
      final calls = {
        ..._signOuts,
        // Nobody is signed in yet during these.
        if (work != _Work.retry &&
            !(work == _Work.check && mode == OidcInitMode.blockingValidate))
          ..._revocations,
      };
      for (final MapEntry(key: name, value: call) in calls.entries) {
        test(
          '${mode.name}: $name in a hook of ${work.name} ends the session',
          () async {
            await inFakeTime(seconds: 5000, () async {
              final h = await _calling(call, work, mode);

              expect(h.signedIn, isFalse);
              expect(await h.storedRefreshToken(), isNull);
              expect(h.manager.keptSession, isNull);
              expect(h.sentRefreshTokens, _sentBefore(work));
              await h.manager.dispose();
            });
          },
        );
      }

      test('${mode.name}: a sign-in in a hook of ${work.name} '
          'after forgetUser() stays', () async {
        await inFakeTime(seconds: 5000, () async {
          final h = await _calling(
            (m) async {
              await m.forgetUser();
              await m.loginPassword(username: 'other', password: 'pw');
            },
            work,
            mode,
          );

          expect(h.manager.currentUser?.uid, 'user-2');
          expect(await h.storedRefreshToken(), 'rt-pw');
          await h.manager.dispose();
        });
      });
    }

    test('${mode.name}: a sign-in in a hook of the check replaces the stored '
        'session', () async {
      await inFakeTime(() async {
        final h = await _calling(
          (m) => m.loginPassword(username: 'other', password: 'pw'),
          _Work.check,
          mode,
        );

        expect(h.manager.currentUser?.uid, 'user-2');
        expect(await h.storedRefreshToken(), 'rt-pw');
        expect(h.sentRefreshTokens, isEmpty);
        await h.manager.dispose();
      });
    });

    for (final work in [_Work.check, _Work.retry, _Work.refreshToken]) {
      test('${mode.name}: dispose() in a hook of ${work.name} leaves the next '
          'manager a session that works', () async {
        await inFakeTime(() async {
          final h = await _calling((m) => m.dispose(), work, mode);

          expect(h.sentRefreshTokens, _sentBefore(work));
          expect(await h.storedRefreshToken(), 'rt');
          await h.restart(mode);
          expect(h.signedIn, isTrue);
          await h.manager.dispose();
        });
      });
    }
  }

  for (final MapEntry(key: name, value: signOut) in _signOuts.entries) {
    test('$name in a hook of a sign-in that an override of forgetUser() makes '
        'after an expired token', () async {
      await inFakeTime(seconds: 5000, () async {
        late Harness h;
        var called = false;
        h = Harness(
          Scenario(
            refreshToken: null,
            hooks: _once(() async {
              await signOut(h.manager);
              called = true;
            }),
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        expect(h.signedIn, isTrue);
        h.manager.afterForgetUser = h.signInAsOther;
        await Future<void>.delayed(const Duration(hours: 1, minutes: 5));

        expect(called, isTrue);
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), isNull);
        await h.manager.dispose();
      });
    });
  }

  test('revokeAccessToken() leaves a user alone who signed in after a '
      'sign-out meanwhile', () async {
    await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
      final gate = h.revocationGate = Completer();
      final revoking = h.manager.revokeAccessToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(h.revoked, ['at']);
      h.revocationGate = null;
      await h.manager.forgetUser();
      await h.signInAsOther();
      gate.complete();
      await revoking;

      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');
    });
  });
}
