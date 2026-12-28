// logout() without a post-logout redirect address. The browser brings nothing
// back, so logout() only waits to see whether it opens.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final Exception _noBrowser = Exception('no browser');

Future<Harness> _signedIn({bool endSessionEndpoint = true}) async {
  final h = Harness(
    Scenario(storedKeys: true),
    endSessionEndpoint: endSessionEndpoint,
  );
  await h.start(OidcInitMode.blockingValidate);
  return h;
}

Future<void> _expectSignedIn(Harness h) async {
  expect(h.signedIn, isTrue);
  expect(await h.storedRefreshToken(), 'rt');
  expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
}

Future<void> _expectNobody(Harness h) async {
  expect(h.signedIn, isFalse);
  expect(await h.sessionKept, isFalse);
}

/// Runs [body] in fake time, and expects that no error is left uncaught.
Future<void> _run(Future<void> Function() body) async {
  final uncaught = <Object>[];
  await inFakeTime(
    () => runZonedGuarded(body, (error, _) => uncaught.add(error))!,
  );
  expect(uncaught, isEmpty);
}

void main() {
  test('no browser can be opened: an error, and the user stays', () async {
    await inFakeTime(() async {
      final h = await _signedIn();
      h.manager.endSessionError = _noBrowser;
      await expectLater(h.manager.logout(), throwsA(same(_noBrowser)));
      await h.settle();
      await _expectSignedIn(h);

      h.manager.endSessionError = null;
      await h.manager.logout();
      await _expectNobody(h);
      await h.manager.dispose();
    });
  });

  test('the browser stays open: the user is signed out all the same', () async {
    await inFakeTime(() async {
      final h = await _signedIn();
      h.manager.endSessionGate = Completer();
      final loggedOut = h.manager.logout();
      await Future<void>.delayed(const Duration(seconds: 3));
      await _expectNobody(h);
      await loggedOut;
      expect(h.revoked, ['rt', 'at']);
      await h.manager.dispose();
    });
  });

  test('an error after that goes nowhere', () async {
    await _run(() async {
      final h = await _signedIn();
      h.manager
        ..endSessionGate = Completer()
        ..endSessionError = Exception('the window was closed');
      await h.manager.logout();
      h.manager.endSessionGate!.complete();
      await h.settle();
      await _expectNobody(h);
      await h.manager.dispose();
    });
  });

  test('a provider without an end session endpoint: the user is signed out of '
      'the app', () async {
    await _run(() async {
      final h = await _signedIn(endSessionEndpoint: false);
      h.manager.endSessionError = const OidcException('no endpoint');
      await h.manager.logout();
      await _expectNobody(h);
      expect(h.revoked, ['rt', 'at']);
      await h.manager.dispose();
    });
  });

  test('a refresh that ends before the browser fails is kept', () async {
    await inFakeTime(() async {
      final h = await _signedIn();
      h.refreshGate = Completer();
      final refreshed = h.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      h.manager.endSessionError = _noBrowser;
      await expectLater(h.manager.logout(), throwsA(same(_noBrowser)));
      h.refreshGate!.complete();
      await refreshed;
      expect(h.manager.currentUser?.token.accessToken, 'at-2');
      expect(await h.storedRefreshToken(), 'rt-2');
      await h.manager.dispose();
    });
  });
}
