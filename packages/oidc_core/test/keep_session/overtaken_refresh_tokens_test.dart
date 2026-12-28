// The tokens of a refresh that a sign-out overtakes. The app never gets them,
// so the manager revokes them, as logout() does with the ones it holds.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  final refreshes = <String, Future<Object?> Function(OidcUserManagerBase m)>{
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'refreshToken()': (m) => m.refreshToken(),
  };
  for (final MapEntry(key: name, value: refresh) in refreshes.entries) {
    group('$name:', () {
      /// Signs out while the refresh is out, and returns once both are over.
      Future<Harness> overtake(
        Scenario scenario, {
        void Function(Harness h)? prepare,
        Future<void> Function(Harness h)? signOut,
      }) async {
        final h = Harness(scenario);
        await h.start(OidcInitMode.blockingValidate);
        expect(h.signedIn, isTrue);
        prepare?.call(h);
        h.refreshGate = Completer();
        final refreshed = refresh(h.manager);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.sentRefreshTokens, ['rt']);
        await (signOut?.call(h) ?? h.manager.forgetUser());
        h.refreshGate!.complete();

        expect(await refreshed, isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        return h;
      }

      void overtakes(
        String description,
        List<String> revoked, {
        Scenario Function()? scenario,
        void Function(Harness h)? prepare,
        Future<void> Function(Harness h)? signOut,
      }) => test(description, () async {
        await inFakeTime(() async {
          final h = await overtake(
            scenario?.call() ?? Scenario(storedKeys: true),
            prepare: prepare,
            signOut: signOut,
          );
          expect(h.revoked, revoked);
          await h.manager.dispose();
        });
      });

      overtakes('forgetUser()', ['rt-2', 'at-2']);

      overtakes('logout()', [
        'rt',
        'at',
        'rt-2',
        'at-2',
      ], signOut: (h) => h.manager.logout());

      overtakes(
        'forgetUser(), then dispose()',
        ['rt-2', 'at-2'],
        signOut: (h) async {
          await h.manager.forgetUser();
          await h.manager.dispose();
        },
      );

      test('forgetUser(), then a sign-in', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(storedKeys: true));
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          final refreshed = refresh(h.manager);
          await Future<void>.delayed(const Duration(seconds: 1));
          await h.manager.forgetUser();
          final user = await h.signInAsOther();
          h.refreshGate!.complete();
          await refreshed;
          await h.settle();

          expect(h.revoked, ['rt-2', 'at-2']);
          expect(user?.token.accessToken, 'at-pw');
          expect(h.manager.currentUser, same(user));
          expect(await h.storedRefreshToken(), 'rt-pw');
          await h.manager.dispose();
        });
      });

      test('a sign-in that gets the same tokens keeps them', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyResponse: (response) async =>
                      OidcTokenResponse.fromJson({
                        ...response.src,
                        'access_token': 'same-at',
                        'refresh_token': 'same-rt',
                      }),
                ),
              ),
            ),
          )..signInSubject = 'user-1';
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          final refreshed = refresh(h.manager);
          await Future<void>.delayed(const Duration(seconds: 1));
          await h.manager.forgetUser();
          await h.signInAsOther();
          h.refreshGate!.complete();
          await refreshed;
          await h.settle();

          expect(h.manager.currentUser?.token.accessToken, 'same-at');
          expect(h.revoked, isEmpty);
          await h.manager.dispose();
        });
      });

      overtakes('the provider keeps the refresh token', [
        'at-2',
      ], prepare: (h) => h.nextRefreshToken = 'rt');

      overtakes(
        'the provider returns both tokens unchanged',
        [],
        scenario: () => Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyResponse: (response) async => OidcTokenResponse.fromJson({
                ...response.src,
                'access_token': 'at',
              }),
            ),
          ),
        ),
        prepare: (h) => h.nextRefreshToken = 'rt',
      );

      overtakes(
        'revokeTokensOnLogout off',
        ['rt-2'],
        scenario: () => Scenario(storedKeys: true, revokeTokensOnLogout: false),
      );

      overtakes(
        'revokeTokensOnLogout off, logout()',
        ['rt-2'],
        scenario: () => Scenario(storedKeys: true, revokeTokensOnLogout: false),
        signOut: (h) => h.manager.logout(),
      );

      // Both are tried, and nobody gets an error.
      overtakes('the revocation fails', [
        'rt-2',
        'at-2',
      ], prepare: (h) => h.revocationFails = true);

      for (final disposes in [false, true]) {
        test('the answer is not usable, dispose() $disposes', () async {
          await inFakeTime(() async {
            late Harness h;
            var armed = false;
            h = Harness(
              Scenario(
                storedKeys: true,
                getIdToken: (token) async {
                  if (armed) {
                    armed = false;
                    await h.manager.forgetUser();
                    if (disposes) await h.manager.dispose();
                    throw StateError('the callback failed');
                  }
                  return null;
                },
              ),
            );
            await h.start(OidcInitMode.blockingValidate);
            armed = true;

            expect(await refresh(h.manager), isNull);
            await h.settle();
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
            expect(h.revoked, ['rt-2', 'at-2']);
            await h.manager.dispose();
          });
        });
      }

      test('dispose() alone revokes nothing', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(storedKeys: true));
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          final refreshed = refresh(h.manager).then((_) {}, onError: (_) {});
          await Future<void>.delayed(const Duration(seconds: 1));
          await h.manager.dispose();
          h.refreshGate!.complete();
          await refreshed;
          await h.settle();

          expect(h.revoked, isEmpty);
          expect(await h.storedRefreshToken(), 'rt-2');
        });
      });
    });
  }

  group('at another provider:', () {
    const other = 'https://other.example.org';

    /// Returns the harness, its provider's document as the other provider has
    /// it, and the servers that a token was sent to for its revocation.
    Future<(Harness, OidcProviderMetadata, Map<String, String>)> start() async {
      final h = Harness(Scenario(storedKeys: true));
      final servers = <String, String>{};
      await h.start(OidcInitMode.blockingValidate);
      h.onRequest = (request) async {
        if (request.url.path == '/revoke') {
          servers[request.bodyFields['token']!] = request.url.origin;
        }
      };
      final document = OidcProviderMetadata.fromJson({
        ...h.manager.discoveryDocument.src,
        'token_endpoint': '$other/token',
        'revocation_endpoint': '$other/revoke',
      });
      return (h, document, servers);
    }

    test('the tokens of an overtaken refresh are revoked there', () async {
      await inFakeTime(() async {
        final (h, document, servers) = await start();
        h.refreshGate = Completer();
        final refreshed = h.manager.refreshToken(
          overrideRefreshToken: 'mine',
          discoveryDocumentOverride: document,
        );
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.forgetUser();
        h.refreshGate!.complete();
        await refreshed;
        await h.settle();

        expect(servers, {'rt-2': other, 'at-2': other});
        await h.manager.dispose();
      });
    });

    test('the tokens of an overtaken sign-in are revoked there', () async {
      await inFakeTime(() async {
        final (h, document, servers) = await start();
        h.signInGate = Completer();
        final signedIn = h.manager.loginPassword(
          username: 'other',
          password: 'pw',
          discoveryDocumentOverride: document,
        );
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.forgetUser();
        h.signInGate!.complete();
        expect(await signedIn, isNull);
        await h.settle();

        expect(servers, {'rt-pw': other, 'at-pw': other});
        await h.manager.dispose();
      });
    });

    test('a logout() there revokes its tokens there', () async {
      await inFakeTime(() async {
        final (h, document, servers) = await start();
        await h.manager.logout(discoveryDocumentOverride: document);
        await h.settle();

        expect(servers, {'rt': other, 'at': other});
        await h.manager.dispose();
      });
    });
  });
}
