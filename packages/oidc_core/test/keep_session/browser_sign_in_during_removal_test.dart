// A sign-in in the browser stores a secret (the PKCE code verifier) that it
// needs when the browser comes back. A sign-out deletes those of the sign-ins
// it ends, not the one of a sign-in that began later.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _second = Duration(seconds: 1);

Future<void> _wait([Duration time = _second]) => Future<void>.delayed(time);

/// Takes its time for every call on the secure store, before and after its
/// effect.
class _SlowStore extends OidcMemoryStore {
  Duration time = Duration.zero;
  bool statesUnreadable = false;

  Future<T> _take<T>(
    OidcStoreNamespace namespace,
    Future<T> Function() access,
  ) async {
    if (namespace != OidcStoreNamespace.secureTokens || time == Duration.zero) {
      return access();
    }
    await Future<void>.delayed(time);
    final result = await access();
    await Future<void>.delayed(time);
    return result;
  }

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) => _take(namespace, () => super.getAllKeys(namespace));

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _take(namespace, () {
    if (statesUnreadable && namespace == OidcStoreNamespace.state) {
      throw StateError('the store cannot be read');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  });

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) => _take(
    namespace,
    () => super.setMany(namespace, values: values, managerId: managerId),
  );

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _take(
    namespace,
    () => super.removeMany(namespace, keys: keys, managerId: managerId),
  );
}

/// The code verifiers sent to the provider.
final List<String?> _sent = [];

/// Signed in as `user-1`. A sign-in in the browser brings the same person the
/// tokens `at-code` and `rt-code`.
Future<Harness> _signedIn({
  _SlowStore? store,
  Scenario? scenario,
}) async {
  _sent.clear();
  final h = Harness(scenario ?? Scenario(storedKeys: true), store: store);
  await h.start(OidcInitMode.blockingValidate);
  h
    ..onRequest = (request) async {
      if (request.url.path == '/token' &&
          request.bodyFields['grant_type'] == 'authorization_code') {
        _sent.add(request.bodyFields['code_verifier']);
      }
    }
    ..manager.onAuthorize = (request) {
      h.codeNonce = request.nonce;
      return OidcAuthorizeResponse.fromJson({
        'code': 'c',
        'state': request.state,
      });
    };
  return h;
}

Future<Set<String>> _storedVerifiers(Harness h) async => {
  for (final key in await h.store.getAllKeys(OidcStoreNamespace.secureTokens))
    if (key.startsWith('code_verifier.')) key,
};

Future<void> _expectSignedInAgain(Harness h) async {
  expect(_sent, [isNotNull]);
  expect(h.manager.currentUser?.token.accessToken, 'at-code');
  expect(await h.storedRefreshToken(), 'rt-code');
  expect(await _storedVerifiers(h), isEmpty);
}

void main() {
  for (final MapEntry(key: name, value: signOut)
      in <String, Future<void> Function(OidcUserManagerBase m)>{
        'forgetUser()': (m) => m.forgetUser(),
        'logout()': (m) => m.logout(),
      }.entries) {
    for (final ms in [0, 1, 20]) {
      test('$name is still deleting, the store takes $ms ms: a sign-in in the '
          'browser goes on', () async {
        await inFakeTime(() async {
          final store = _SlowStore();
          final h = await _signedIn(store: store);
          store.time = Duration(milliseconds: ms);
          final signedOut = signOut(h.manager);
          await h.manager.loginAuthorizationCodeFlow();
          await signedOut;
          await h.settle();

          await _expectSignedInAgain(h);
          await h.manager.dispose();
        });
      });
    }

    for (final time in const [_second, Duration(milliseconds: 1)]) {
      test('$name deletes the secret of a sign-in that began '
          '${time.inMilliseconds} ms before', () async {
        await inFakeTime(() async {
          final h = await _signedIn();
          h.manager.authorizeGate = Completer();
          final signingIn = h.manager.loginAuthorizationCodeFlow();
          await _wait(time);
          expect(await _storedVerifiers(h), hasLength(1));
          await signOut(h.manager);
          expect(await _storedVerifiers(h), isEmpty);

          h.manager.authorizeGate!.complete();
          await signingIn.then((_) {}, onError: (_) {});
          await h.settle();
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          await h.manager.dispose();
        });
      });
    }
  }

  for (final answers in [false, true]) {
    test('a sign-in that began while the browser of logout() was open goes on '
        'when that ${answers ? 'brings an answer' : 'is closed'}', () async {
      await inFakeTime(() async {
        final h = await _signedIn();
        h.manager
          ..endSessionGate = Completer()
          ..authorizeGate = Completer();
        if (answers) {
          h.manager.onEndSession = (request) =>
              OidcEndSessionResponse.fromJson({'state': request.state});
        }
        final loggedOut = h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        );
        await _wait();
        final signingIn = h.manager.loginAuthorizationCodeFlow();
        await _wait(const Duration(seconds: 5));
        h.manager.endSessionGate!.complete();
        await loggedOut;
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);

        h.manager.authorizeGate!.complete();
        expect(await signingIn, isNotNull);
        await h.settle();
        await _expectSignedInAgain(h);
        await h.manager.dispose();
      });
    });
  }

  test('a sign-in in the browser goes on when the provider refuses the old '
      'session meanwhile', () async {
    await inFakeTime(() async {
      final h = await _signedIn(
        scenario: Scenario(storedKeys: true, refresh: Refresh.invalidGrant),
      );
      h.manager.authorizeGate = Completer();
      final signingIn = h.manager.loginAuthorizationCodeFlow();
      await _wait(const Duration(seconds: 5));
      await expectLater(h.manager.refreshToken(), throwsA(anything));
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);

      h.manager.authorizeGate!.complete();
      expect(await signingIn, isNotNull);
      await h.settle();
      await _expectSignedInAgain(h);
      await h.manager.dispose();
    });
  });

  group('a sign-out deletes a secret', () {
    test('that belongs to no sign-in', () async {
      await inFakeTime(() async {
        final h = await _signedIn();
        await h.store.setStateCodeVerifier(state: 's', codeVerifier: 'v');
        await h.manager.forgetUser();
        expect(await _storedVerifiers(h), isEmpty);
        await h.manager.dispose();
      });
    });

    test('and the session when it cannot tell whose it is', () async {
      await inFakeTime(() async {
        final store = _SlowStore();
        final h = await _signedIn(store: store);
        h.manager
          ..endSessionGate = Completer()
          ..authorizeGate = Completer();
        final loggedOut = h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        );
        await _wait();
        final signingIn = h.manager.loginAuthorizationCodeFlow();
        await _wait();
        expect(await _storedVerifiers(h), hasLength(1));
        store.statesUnreadable = true;
        h.manager.endSessionGate!.complete();
        await loggedOut;
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(await _storedVerifiers(h), isEmpty);

        store.statesUnreadable = false;
        h.manager.authorizeGate!.complete();
        await signingIn.then((_) {}, onError: (_) {});
        await h.manager.dispose();
      });
    });
  });

  test("an app's own cleanUpStore() deletes every secret", () async {
    await inFakeTime(() async {
      final h = await _signedIn();
      h.manager.authorizeGate = Completer();
      final signingIn = h.manager.loginAuthorizationCodeFlow();
      await _wait();
      await h.manager.cleanUpStore(
        toDelete: {OidcStoreNamespace.secureTokens},
      );
      expect(await _storedVerifiers(h), isEmpty);
      h.manager.authorizeGate!.complete();
      await signingIn.then((_) {}, onError: (_) {});
      await h.manager.dispose();
    });
  });
}
