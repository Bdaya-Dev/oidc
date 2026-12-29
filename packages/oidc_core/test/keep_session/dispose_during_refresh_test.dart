// dispose() is not a sign-out: a refresh that answers after it leaves the
// session usable for the next start.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Disposes the manager of [h] while [work] waits for the refresh it sent.
Future<void> _disposeDuring(Harness h, Future<Object?> work) async {
  final ended = work.then<void>((_) {}, onError: (Object _) {});
  await Future<void>.delayed(const Duration(seconds: 1));
  expect(h.sentRefreshTokens, ['rt']);
  await h.manager.dispose();
  h.refreshGate!.complete();
  h.refreshGate = null;
  await ended;
  await h.settle();
}

/// The new refresh token is stored, and the next start signs in with it.
Future<void> _expectUsable(Harness h, OidcInitMode mode) async {
  expect(await h.storedRefreshToken(), 'rt-2');
  expect(h.revoked, isEmpty);
  h.scenario.keys = Keys.ok;

  await h.restart(mode);
  expect(h.manager.currentUser?.uid, 'user-1');
  expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
  await h.manager.dispose();
}

void main() {
  for (final mode in OidcInitMode.values) {
    test('the refresh of a start (${mode.name})', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(accessTokenExpired: true))
          ..rotating = true
          ..refreshGate = Completer();
        await h.prepare(mode);
        await _disposeDuring(h, h.manager.init());
        await _expectUsable(h, mode);
      });
    });

    test('the refresh of restoreSession() (${mode.name})', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(accessTokenExpired: true, keys: Keys.connectionError),
        )..rotating = true;
        await h.start(mode);
        expect(h.manager.keptSession, isNotNull);
        h
          ..scenario.keys = Keys.ok
          ..refreshGate = Completer();
        await _disposeDuring(h, h.manager.restoreSession());
        await _expectUsable(h, mode);
      });
    });

    test('when the new ID token cannot be checked (${mode.name})', () async {
      await inFakeTime(() async {
        final h =
            Harness(
                Scenario(
                  accessTokenExpired: true,
                  storedKeys: true,
                  keys: Keys.connectionError,
                  refresh: Refresh.rotatedSigner,
                ),
              )
              ..rotating = true
              ..refreshGate = Completer();
        await h.prepare(mode);
        await _disposeDuring(h, h.manager.init());
        h.scenario.refresh = Refresh.ok;
        await _expectUsable(h, mode);
      });
    });

    test('a refresh that is refused deletes nothing (${mode.name})', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(accessTokenExpired: true, refresh: Refresh.invalidGrant),
        )..refreshGate = Completer();
        await h.prepare(mode);
        await _disposeDuring(h, h.manager.init());

        // The next start gets the same answer, and decides.
        expect(await h.storedRefreshToken(), 'rt');
        await h.restart(mode);
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });

    test('a sign-out before it still wins (${mode.name})', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(accessTokenExpired: true))
          ..rotating = true
          ..refreshGate = Completer();
        await h.prepare(mode);
        final started = h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.forgetUser();
        await _disposeDuring(h, started);

        expect(await h.sessionKept, isFalse);
        expect(h.revoked, ['rt-2', 'at-2']);
      });
    });
  }

  test('a session that a later manager saved is left alone', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(accessTokenExpired: true))
        ..rotating = true
        ..refreshGate = Completer();
      await h.prepare(OidcInitMode.cacheFirst);
      final asked = clock.now();
      final started = h.manager.init();
      await Future<void>.delayed(const Duration(seconds: 1));
      final gate = h.refreshGate!;
      h.refreshGate = null;
      // The next manager over the same store, before the answer arrives and
      // before the first request times out.
      await h.restart(OidcInitMode.blockingValidate, settle: false);
      await h.signInAsOther();
      expect(
        clock.now().difference(asked),
        lessThan(const Duration(seconds: 5)),
        reason: 'the first refresh has to be under way still',
      );
      gate.complete();
      await started;
      await h.settle();

      expect(await h.storedRefreshToken(), 'rt-pw');
      expect(h.manager.currentUser?.uid, 'user-2');
      await h.manager.dispose();
    });
  });
}
