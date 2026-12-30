// A stored session whose ID token was signed with a key that the provider has
// replaced since. The refresh token then decides.

import 'dart:async';
import 'dart:convert';

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// Such a session. By default its refresh brings an ID token signed with the
/// provider's new key.
Scenario _gone({
  Refresh refresh = Refresh.rotatedSigner,
  Map<String, dynamic> refreshClaims = const {},
  Set<String> refreshOmits = const {},
  String? refreshToken = 'rt',
  bool offlineAuth = false,
  UserInfo userInfo = UserInfo.off,
  Future<String?> Function(OidcToken token)? getIdToken,
  OidcIsLoadedTokenAcceptableCallback? isLoadedTokenAcceptable,
  OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
}) => Scenario(
  keys: Keys.rotated,
  refresh: refresh,
  refreshClaims: refreshClaims,
  refreshOmits: refreshOmits,
  refreshToken: refreshToken,
  offlineAuth: offlineAuth,
  userInfo: userInfo,
  getIdToken: getIdToken,
  isLoadedTokenAcceptable: isLoadedTokenAcceptable,
  shouldRemoveInvalidToken: shouldRemoveInvalidToken,
);

void main() {
  for (final mode in OidcInitMode.values) {
    group('${mode.name}:', () {
      Future<void> expectDeleted(Harness h) async {
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(h.manager.keptSession, isNull);
        expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
      }

      /// Nobody but the restored user of a cache-first start was signed in.
      void expectNobodyWasSignedIn(Harness h) {
        expect(h.users.nonNulls.map((user) => user.keystore), [
          if (mode == OidcInitMode.cacheFirst) null,
        ]);
      }

      for (final offlineAuth in [false, true]) {
        test('a new ID token signs the user in '
            '(supportOfflineAuth: $offlineAuth)', () async {
          await withStarted(_gone(offlineAuth: offlineAuth), mode, (h) async {
            final user = h.manager.currentUser;
            expect(user?.uid, 'user-1');
            expect(user?.keystore, isNotNull);
            expect(user?.token.accessToken, 'at-2');
            expect(h.sentRefreshTokens, ['rt']);
            expect(await h.storedRefreshToken(), 'rt-2');
            expect(await h.storedIdToken(), user?.idToken);
            expect(h.manager.keptSession, isNull);
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
          });
        });
      }

      for (final (accessToken, idToken) in [
        (true, false),
        (false, true),
        (true, true),
      ]) {
        test('the refresh token is sent once (expired: access token '
            '$accessToken, ID token $idToken)', () async {
          await inFakeTime(() async {
            final h = Harness(
              Scenario(
                keys: Keys.rotated,
                refresh: Refresh.rotatedSigner,
                accessTokenExpired: accessToken,
                idTokenExpired: idToken,
              ),
            )..rotating = true;
            await h.start(mode);

            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.sentRefreshTokens, ['rt']);
            expect(await h.storedRefreshToken(), 'rt-2');
            await h.manager.dispose();
          });
        });
      }

      test('the next start finds a session it can check', () async {
        await withStarted(_gone(), mode, (h) async {
          await h.restart(mode);

          expect(h.manager.currentUser?.uid, 'user-1');
          expect(h.sentRefreshTokens, ['rt']);
        });
      });

      test('an answer without a refresh token leaves the stored one', () async {
        await withStarted(
          _gone(refreshOmits: {'refresh_token'}),
          mode,
          (h) async {
            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.manager.currentUser?.token.refreshToken, 'rt');
            expect(await h.storedRefreshToken(), 'rt');
          },
        );
      });

      test('the stored attributes and UserInfo stay', () async {
        await inFakeTime(() async {
          final h = Harness(_gone());
          await h.prepare(mode);
          await h.store.setMany(
            OidcStoreNamespace.secureTokens,
            values: {
              OidcConstants_Store.currentUserAttributes: jsonEncode({'a': 1}),
              OidcConstants_Store.currentUserInfo: jsonEncode({'name': 'N'}),
            },
          );
          await h.manager.init();
          await h.settle();

          expect(h.manager.currentUser?.attributes, {'a': 1});
          expect(h.manager.currentUser?.userInfo, {'name': 'N'});
          await h.manager.dispose();
        });
      });

      final refused = <String, Scenario Function()>{
        'has no ID token': () => _gone(refreshOmits: {'id_token'}),
        'is invalid_grant': () => _gone(refresh: Refresh.invalidGrant),
      };
      for (final offlineAuth in [false, true]) {
        for (final MapEntry(key: name, value: claims) in {
          'of somebody else': {'sub': 'user-2'},
          'of another issuer': {'iss': 'https://other.example.com'},
          'for another client': {'aud': 'someone-else'},
        }.entries) {
          test('kept with the new refresh token when the answer has an ID '
              'token $name (supportOfflineAuth: $offlineAuth)', () async {
            await withStarted(
              _gone(refreshClaims: claims, offlineAuth: offlineAuth),
              mode,
              (h) async {
                expect(h.signedIn, isFalse);
                expectNobodyWasSignedIn(h);
                expect(h.sentRefreshTokens, ['rt']);
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(h.kept, [
                  OidcStoredSessionKeptReason.newIdTokenRejected,
                ]);
                expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
              },
            );
          });
        }
      }
      for (final MapEntry(key: name, value: scenario) in refused.entries) {
        test('deleted when the answer $name', () async {
          await withStarted(scenario(), mode, (h) async {
            await expectDeleted(h);
            expectNobodyWasSignedIn(h);
            expect(h.sentRefreshTokens, ['rt']);
          });
        });
      }

      test('deleted on invalid_grant with other tabs around, when none of them '
          'has saved a newer session', () async {
        await inFakeTime(() async {
          final store = SlowStore();
          var reads = 0;
          // The store stops answering after 200 reads, so that the test fails
          // instead of running on when the manager keeps asking it.
          store.afterRead = () async {
            if (++reads == 200) await Completer<void>().future;
          };
          final h = Harness(
            _gone(refresh: Refresh.invalidGrant),
            store: store,
          );
          await h.prepare(mode);
          h.manager
            ..web = true
            ..locks = (FakeLocks()..exist = false);
          await h.manager.init();
          await h.settle();

          await expectDeleted(h);
          expectNobodyWasSignedIn(h);
          expect(h.sentRefreshTokens, ['rt']);
          await h.manager.dispose();
        });
      });

      test('deleted when getIdToken returns the same ID token again', () async {
        String? stored;
        await inFakeTime(() async {
          final h = Harness(_gone(getIdToken: (_) async => stored));
          await h.prepare(mode);
          stored = await h.storedIdToken();
          await h.manager.init();
          await h.settle();

          await expectDeleted(h);
          expectNobodyWasSignedIn(h);
          expect(h.sentRefreshTokens, ['rt']);
          await h.manager.dispose();
        });
      });

      test(
        'deleted without a request when there is no refresh token',
        () async {
          await withStarted(_gone(refreshToken: null), mode, (h) async {
            await expectDeleted(h);
            expect(h.sentRefreshTokens, isEmpty);
          });
        },
      );

      test('deleted without a request when the key is published and the '
          'signature is wrong', () async {
        await withStarted(Scenario(storedSigner: forgedKey), mode, (h) async {
          await expectDeleted(h);
          expect(h.sentRefreshTokens, isEmpty);
        });
      });

      test('kept when the provider refuses the client', () async {
        await withStarted(_gone(refresh: Refresh.invalidClient), mode, (
          h,
        ) async {
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt');
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.refreshRefused,
          );
        });
      });

      for (final offlineAuth in [false, true]) {
        test('kept when the refresh fails for now, and restoreSession() works '
            'at once (supportOfflineAuth: $offlineAuth)', () async {
          await withStarted(
            _gone(refresh: Refresh.connectionError, offlineAuth: offlineAuth),
            mode,
            (h) async {
              expect(h.signedIn, isFalse);
              expectNobodyWasSignedIn(h);
              expect(await h.storedRefreshToken(), 'rt');
              expect(
                h.manager.keptSession?.reason,
                OidcStoredSessionKeptReason.refreshUnavailable,
              );
              expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
              // Nobody is signed in, so nobody is offline.
              expect(h.manager.isInOfflineMode, isFalse);

              h.scenario.refresh = Refresh.rotatedSigner;
              expect((await h.manager.restoreSession())?.uid, 'user-1');
              expect(h.manager.keptSession, isNull);
              expect(await h.storedRefreshToken(), 'rt-2');
            },
          );
        });
      }

      test('deleted when a later try brings no ID token either', () async {
        await withStarted(
          _gone(
            refresh: Refresh.connectionError,
            refreshOmits: {'id_token'},
          ),
          mode,
          (h) async {
            h.scenario.refresh = Refresh.rotatedSigner;
            expect(await h.manager.restoreSession(), isNull);
            await expectDeleted(h);
          },
        );
      });

      test('deleted on invalid_grant with supportOfflineAuth on too', () async {
        await withStarted(
          _gone(refresh: Refresh.invalidGrant, offlineAuth: true),
          mode,
          expectDeleted,
        );
      });

      test('with supportOfflineAuth on, an answer without an ID token keeps '
          'the session with the new refresh token', () async {
        await inFakeTime(() async {
          final h = Harness(
            _gone(refreshOmits: {'id_token'}, offlineAuth: true),
          )..rotating = true;
          await h.start(mode);

          expect(h.signedIn, isFalse);
          expectNobodyWasSignedIn(h);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.sessionRejected,
          );

          h.scenario.refreshOmits = {};
          expect((await h.manager.restoreSession())?.uid, 'user-1');
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          await h.manager.dispose();
        });
      });

      test(
        'isLoadedTokenAcceptable is asked about the refreshed user',
        () async {
          final asked = <OidcUser>[];
          await withStarted(
            _gone(
              isLoadedTokenAcceptable: (user, errors) {
                asked.add(user);
                expect(errors, isEmpty);
                return false;
              },
            ),
            mode,
            (h) async {
              expect(asked.map((user) => user.token.accessToken), ['at-2']);
              await expectDeleted(h);
              expectNobodyWasSignedIn(h);
            },
          );
        },
      );

      test(
        'kept with the new refresh token when shouldRemoveInvalidToken keeps '
        'what isLoadedTokenAcceptable turned away',
        () async {
          final asked = <OidcUser>[];
          await withStarted(
            _gone(
              isLoadedTokenAcceptable: (_, _) => false,
              shouldRemoveInvalidToken: (user, errors) {
                asked.add(user);
                return false;
              },
            ),
            mode,
            (h) async {
              // It is about the user of the answer, as the first question was.
              expect(asked.map((user) => user.token.accessToken), ['at-2']);
              expect(h.signedIn, isFalse);
              expectNobodyWasSignedIn(h);
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.sentRefreshTokens, ['rt']);
              expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            },
          );
        },
      );

      for (final answer in [true, null]) {
        test('isLoadedTokenAcceptable is asked once, and $answer signs the '
            'user in', () async {
          var asked = 0;
          await withStarted(
            _gone(
              isLoadedTokenAcceptable: (user, errors) {
                asked++;
                return answer;
              },
            ),
            mode,
            (h) async {
              expect(asked, 1);
              expect(h.manager.currentUser?.token.accessToken, 'at-2');
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.kept, isEmpty);
            },
          );
        });
      }

      for (final answer in [true, false, null]) {
        test('the new tokens are revoked when isLoadedTokenAcceptable signs '
            'out without waiting, and answers $answer', () async {
          late Harness h;
          await inFakeTime(() async {
            h = Harness(
              _gone(
                isLoadedTokenAcceptable: (_, _) {
                  unawaited(h.manager.forgetUser());
                  return answer;
                },
              ),
            );
            await h.start(mode);

            expect(h.signedIn, isFalse);
            expect(await h.storedRefreshToken(), isNull);
            expect(h.revoked, unorderedEquals(['rt-2', 'at-2']));
            await h.manager.dispose();
          });
        });
      }

      for (final asks in [false, true]) {
        final how = asks ? ', also when isLoadedTokenAcceptable is set' : '';

        test("the app's validateAndSaveUser() gets the new access "
            'token$how', () async {
          await withStarted(
            _gone(isLoadedTokenAcceptable: asks ? (_, _) => null : null),
            mode,
            (h) async {
              expect(
                h.manager.contexts
                    .where((it) => it.source == OidcIdTokenSource.refresh)
                    .map((it) => it.accessToken),
                ['at-2'],
              );
            },
          );
        });

        test('an ID token for another access token is rejected$how', () async {
          await withStarted(
            _gone(
              refreshClaims: {'at_hash': 'b3RoZXIgYWNjZXNzIHRva2Vu'},
              isLoadedTokenAcceptable: asks ? (_, _) => fail('asked') : null,
            ),
            mode,
            (h) async {
              expect(h.signedIn, isFalse);
              expect(h.kept, [OidcStoredSessionKeptReason.newIdTokenRejected]);
            },
          );
        });
      }

      test('nobody is signed in when isLoadedTokenAcceptable throws', () async {
        await withStarted(
          _gone(isLoadedTokenAcceptable: (_, _) => throw StateError('app')),
          mode,
          (h) async {
            expect(h.signedIn, isFalse);
            expectNobodyWasSignedIn(h);
            expect(await h.storedRefreshToken(), 'rt-2');
            expect(h.kept, [OidcStoredSessionKeptReason.checkFailed]);
            // The refresh itself worked.
            expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
          },
        );
      });

      test("isLoadedTokenAcceptable isn't asked about an answer that is "
          'rejected anyway', () async {
        await withStarted(
          _gone(
            refreshClaims: {'aud': 'someone-else'},
            isLoadedTokenAcceptable: (_, _) => fail('asked'),
          ),
          mode,
          (h) async {
            expect(h.signedIn, isFalse);
            expect(h.kept, [OidcStoredSessionKeptReason.newIdTokenRejected]);
          },
        );
      });

      for (final idTokenExpired in [false, true]) {
        test("deleted when the app's own validateAndSaveUser() turns the "
            "refreshed user away and the stored ID token can't be used "
            '(${idTokenExpired ? 'expired' : 'its key is gone'})', () async {
          await inFakeTime(() async {
            final h = Harness(
              idTokenExpired ? Scenario(idTokenExpired: true) : _gone(),
            );
            await h.prepare(mode);
            h.manager.turnsRefreshedAway = true;
            await h.manager.init();
            await h.settle();
            await expectDeleted(h);
            expectNobodyWasSignedIn(h);
            expect(h.sentRefreshTokens, ['rt']);
            await h.manager.dispose();
          });
        });
      }

      test('a sign-out during the refresh wins', () async {
        await inFakeTime(() async {
          final h = Harness(_gone())..refreshGate = Completer<void>();
          await h.prepare(mode);
          final started = h.manager.init();
          while (h.sentRefreshTokens.isEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }

          await h.manager.forgetUser();
          h.refreshGate!.complete();
          await started;
          await h.settle();

          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, ['rt-2', 'at-2']);
          await h.manager.dispose();
        });
      });

      test('a sign-in during the refresh wins', () async {
        await inFakeTime(() async {
          final h = Harness(_gone())
            ..refreshGate = Completer<void>()
            ..signInSigner = rotatedKey;
          await h.prepare(OidcInitMode.cacheFirst);
          await h.manager.init();
          while (h.sentRefreshTokens.isEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }

          expect((await h.signInAsOther())?.uid, 'user-2');
          h.refreshGate!.complete();
          await h.settle();

          expect(h.manager.currentUser?.uid, 'user-2');
          expect(await h.storedRefreshToken(), 'rt-pw');
          expect(h.revoked, unorderedEquals(['rt', 'at', 'rt-2', 'at-2']));
          await h.manager.dispose();
        });
      });

      test(
        'dispose() during the refresh saves the new refresh token',
        () async {
          await inFakeTime(() async {
            final h = Harness(_gone())..refreshGate = Completer<void>();
            await h.prepare(mode);
            final started = h.manager.init();
            while (h.sentRefreshTokens.isEmpty) {
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }

            final disposed = h.manager.dispose();
            h.refreshGate!.complete();
            await started.then((_) {}, onError: (Object _) {});
            await disposed;
            await h.settle();

            expect(await h.storedRefreshToken(), 'rt-2');
          });
        },
      );

      test("an app's own keys count as keys", () async {
        await withStarted(
          Scenario(
            keys: Keys.noUrl,
            keyStore: JsonWebKeyStore()..addKey(rotatedKey),
            refresh: Refresh.rotatedSigner,
          ),
          mode,
          (h) async {
            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.sentRefreshTokens, ['rt']);
          },
        );
      });
    });
  }

  group('while no forced refetch of the keys is allowed', () {
    /// Starts a manager for each of the two sessions at one issuer. The first
    /// uses up the refetch.
    Future<void> second(
      Scenario scenario,
      Future<void> Function(Harness h) check,
    ) => inFakeTime(() async {
      final first = Harness(_gone());
      await first.start(OidcInitMode.blockingValidate);
      expect(first.signedIn, isTrue);
      final h = Harness(scenario, issuer: first.issuer);
      await h.start(OidcInitMode.blockingValidate);
      await check(h);
      await first.manager.dispose();
      await h.manager.dispose();
    });

    test('a new ID token still signs the user in', () async {
      await second(_gone(), (h) async {
        expect(h.manager.currentUser?.uid, 'user-1');
        expect(await h.storedRefreshToken(), 'rt-2');
      });
    });

    test('an answer without one keeps the session, with the new refresh '
        'token', () async {
      await second(_gone(refreshOmits: {'id_token'}), (h) async {
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.keysNotCurrent,
        );
      });
    });
  });

  test('another refresh of the manager uses the refresh token first: its user '
      'stays', () async {
    await inFakeTime(() async {
      final h = Harness(
        Scenario(
          keys: Keys.rotated,
          refresh: Refresh.rotatedSigner,
          httpTimeout: null,
        ),
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      expect(await h.storedRefreshToken(), 'rt-2');

      // The provider replaces its key again.
      h.scenario
        ..keys = Keys.ok
        ..refresh = Refresh.ok;
      final gate = h.refreshGate = Completer<void>();
      final other = h.manager.refreshToken();
      await wait(const Duration(seconds: 1));
      expect(h.sentRefreshTokens, ['rt', 'rt-2']);
      h.refreshGate = null;
      final loaded = h.manager.loadCachedTokens(forceRebuild: true);
      // The provider takes its time for the first answer. After 30 seconds the
      // session is loaded without waiting for it any longer.
      await wait(const Duration(seconds: 32));
      expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-2']);
      expect(await h.storedRefreshToken(), 'rt-2');
      gate.complete();
      await loaded;

      expect((await other)?.token.refreshToken, 'rt-3');
      expect(h.manager.currentUser?.token.refreshToken, 'rt-3');
      expect(await h.storedRefreshToken(), 'rt-3');
      expect(h.manager.forgets, 0);
      await h.manager.dispose();
    });
  });

  test('once the key is published again, a refresh needs no new ID '
      'token', () async {
    await withStarted(
      _gone(refresh: Refresh.status503),
      OidcInitMode.blockingValidate,
      (h) async {
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.refreshUnavailable,
        );

        h.scenario
          ..keys = Keys.ok
          ..refresh = Refresh.noIdToken;
        // The keys are fetched again only after a while.
        await Future<void>.delayed(const Duration(minutes: 6));
        final user = await h.manager.restoreSession();
        expect(user?.keystore, isNotNull);
        expect(user?.token.accessToken, 'at');

        await h.manager.refreshToken();
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(await h.storedRefreshToken(), 'rt-2');
      },
    );
  });

  test('no refresh is sent when the keys come from a stored copy', () async {
    await withStarted(
      Scenario(
        keys: Keys.connectionError,
        storedKeys: true,
        storedSigner: rotatedKey,
      ),
      OidcInitMode.blockingValidate,
      (h) async {
        expect(h.sentRefreshTokens, isEmpty);
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.keysNotCurrent,
        );
      },
    );
  });
}
