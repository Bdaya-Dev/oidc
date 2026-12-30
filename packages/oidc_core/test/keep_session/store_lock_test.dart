// What a tab saves or deletes while another one changes the stored session: the
// last sign-out or sign-in stays.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart' hide inFakeTime;
import 'harness.dart' as harness show inFakeTime;
import 'tabs.dart';

/// Runs [body] once for each of the moments that a refresh or a start consists
/// of, with two new tabs.
Future<void> atEveryMoment(
  Future<void> Function(Tabs tabs, Harness a, Harness b, Duration moment)
  body, {
  Scenario Function()? scenario,
  bool locks = true,
  OidcInitMode mode = OidcInitMode.blockingValidate,
}) async {
  for (var ms = 2; ms <= 500; ms += 5) {
    await withTwoTabs(scenario ?? () => Scenario(storedKeys: true), (
      tabs,
      a,
      b,
    ) async {
      tabs.locks.exist = locks;
      await body(tabs, a, b, Duration(milliseconds: ms));
    }, mode: mode);
  }
}

Future<void> start(Iterable<Harness> tabs) async {
  for (final tab in tabs) {
    await tab.manager.init();
  }
}

void main() {
  for (final logout in [false, true]) {
    final signOut = logout ? 'logout()' : 'forgetUser()';
    test('$signOut stays, whenever another tab saves its refresh', () async {
      final lost = <Duration>[];
      await atEveryMoment((tabs, a, b, moment) async {
        await start([a, b]);
        final refresh = b.manager
            .getAccessToken(forceRefresh: true)
            .then((_) {}, onError: (_) {});
        await wait(moment);
        await (logout ? a.manager.logout() : a.manager.forgetUser());
        await refresh;
        await wait(const Duration(seconds: 2));
        if (await b.sessionKept) lost.add(moment);
      });
      expect(lost, isEmpty);
    });
  }

  test('a sign-in as somebody else stays, whenever another tab saves its '
      'refresh', () async {
    final lost = <Duration>[];
    await atEveryMoment((tabs, a, b, moment) async {
      await a.manager.init();
      a.manager.dropUser();
      await b.manager.init();
      final signIn = a.signInAsOther();
      await wait(moment);
      await b.manager
          .getAccessToken(forceRefresh: true)
          .then((_) {}, onError: (_) {});
      final user = await signIn;
      await wait(const Duration(seconds: 2));
      if (await a.storedRefreshToken() != user!.token.refreshToken) {
        lost.add(moment);
      }
    });
    expect(lost, isEmpty);
  });

  test('a sign-in as somebody else stays, whenever another tab deletes the '
      'session that the provider refused', () async {
    final lost = <Duration>[];
    await atEveryMoment((tabs, a, b, moment) async {
      await start([a, b]);
      b.manager.dropUser();
      a.scenario.refresh = Refresh.invalidGrant;
      final refused = a.manager
          .getAccessToken(forceRefresh: true)
          .then((_) {}, onError: (_) {});
      await wait(moment);
      final user = await b.signInAsOther();
      await refused;
      await wait(const Duration(seconds: 2));
      if (await b.storedRefreshToken() != user!.token.refreshToken) {
        lost.add(moment);
      }
    });
    expect(lost, isEmpty);
  });

  for (final locks in [true, false]) {
    test('a sign-in as somebody else stays, whenever another tab loads the '
        'stored session, ${locks ? 'with' : 'without'} locks', () async {
      final lost = <Duration>[];
      await atEveryMoment(locks: locks, (tabs, a, b, moment) async {
        await a.manager.init();
        a.manager.dropUser();
        final signIn = a.signInAsOther();
        await wait(moment);
        await b.manager.init();
        final user = await signIn;
        await wait(const Duration(seconds: 2));
        if (await a.storedRefreshToken() != user!.token.refreshToken) {
          lost.add(moment);
        }
      });
      expect(lost, isEmpty);
    });
  }

  test('a sign-in as somebody else stays, whenever another tab turns the '
      'stored session away at its start', () async {
    final lost = <Duration>[];
    var refuses = false;
    await atEveryMoment(
      scenario: () => Scenario(
        storedKeys: true,
        isLoadedTokenAcceptable: (user, _) =>
            refuses && user.uid == 'user-1' ? false : null,
      ),
      (tabs, a, b, moment) async {
        refuses = false;
        await a.manager.init();
        a.manager.dropUser();
        refuses = true;
        final signIn = a.signInAsOther();
        await wait(moment);
        await b.manager.init();
        final user = await signIn;
        await wait(const Duration(seconds: 2));
        if (await a.storedRefreshToken() != user!.token.refreshToken) {
          lost.add(moment);
        }
      },
    );
    expect(lost, isEmpty);
  });

  for (final refreshes in [true, false]) {
    test('a start that turns the session away leaves the newer one of another '
        'tab alone and reports nothing about it, '
        '${refreshes ? 'with' : 'without'} refresh tokens', () async {
      await withTwoTabs(
        () => Scenario(
          storedKeys: true,
          refreshToken: refreshes ? 'rt' : null,
          isLoadedTokenAcceptable: (user, _) =>
              user.token.accessToken == 'at' ? false : null,
        ),
        (tabs, a, b) async {
          final events = <OidcEvent>[];
          b.manager.events().listen(events.add);
          tabs.store.afterRead = () async {
            tabs.store.afterRead = null;
            await b.saveInAnotherTab(
              token: OidcToken(
                // Whoever it belongs to decides, not which one is newer.
                creationTime: clock.now().subtract(const Duration(hours: 1)),
                accessToken: 'at-tab',
                expiresIn: const Duration(hours: 2),
                refreshToken: refreshes ? 'rt-tab' : null,
                idToken: b.idToken(signingKey, claims: {'sub': 'user-9'}),
              ),
            );
          };
          await b.manager.init();
          expect(b.manager.currentUser?.uid, 'user-9');
          expect(b.manager.currentUser?.token.accessToken, 'at-tab');
          expect(await b.sessionKept || !refreshes, isTrue);
          expect(events.whereType<OidcPreLogoutEvent>(), isEmpty);
        },
      );
    });
  }

  for (final web in [true, false]) {
    test('a slow store is read ${web ? 'again' : 'once'} before a write '
        '${web ? 'on the web' : 'without tabs'}', () async {
      await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
        await a.manager.init();
        a.manager
          ..web = web
          ..locks = null;
        var reads = 0;
        tabs.store
          ..takes = const Duration(seconds: 2)
          ..afterRead = () async {
            reads++;
          };
        await a.manager.getAccessToken(forceRefresh: true);
        // Once before the refresh, and before each of the two writes.
        expect(reads, web ? 5 : 3);
      });
    });
  }

  test('managers with another id have a lock of their own', () async {
    final locks = FakeLocks();
    for (final id in ['first', 'second']) {
      final manager = TestManager.lazy(
        id: id,
        discoveryDocumentUri: Uri.parse('https://op.example.com'),
        clientCredentials: const OidcClientAuthentication.none(clientId: 'c'),
        store: OidcMemoryStore(),
        settings: OidcUserManagerSettings(redirectUri: Uri()),
      )..locks = locks;
      await manager.forgetUser();
      await manager.dispose();
    }
    expect(locks.names, hasLength(2));
  });

  group("while the app's forgetUser() cleans up after a refusal", () {
    /// Refuses the refresh of a tab. Before its app has cleaned up, [meanwhile]
    /// runs. The app may start with publishing nobody ([dropsUser]).
    Future<void> refuse(
      Future<void> Function(Harness tab) meanwhile, {
      required String? leaves,
      bool web = true,
      bool dropsUser = false,
      SlowStore? store,
    }) => harness.inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true), store: store);
      await h.start(OidcInitMode.blockingValidate);
      final refused = h.manager.currentUser;
      h.manager
        ..web = web
        ..onForget = () async {
          if (dropsUser) h.manager.dropUser();
          await wait(const Duration(seconds: 2));
          await meanwhile(h);
        };
      h.scenario.refresh = Refresh.invalidGrant;
      await expectLater(
        h.manager.getAccessToken(forceRefresh: true),
        throwsA(isA<OidcInteractionRequiredException>()),
      );
      expect(h.manager.forgets, 1);
      expect(h.manager.currentUser, isNull);
      expect(await h.storedRefreshToken(), leaves);
      final event = h.events.whereType<OidcPreLogoutEvent>().single;
      expect(event.currentUser, same(refused));
      expect(event.unverifiedSubject, isNull);
      await h.manager.dispose();
    });

    for (final dropsUser in [false, true]) {
      final when = dropsUser ? ' (the app publishes nobody first)' : '';

      test(
        'nothing happens in another tab: the session is deleted$when',
        () async {
          for (final web in [true, false]) {
            await refuse(
              (_) async {},
              leaves: null,
              web: web,
              dropsUser: dropsUser,
            );
          }
        },
      );

      test('somebody else signs in in another tab: they stay$when', () async {
        await refuse(
          (h) => h.saveInAnotherTab(subject: 'user-9'),
          leaves: 'rt-tab',
          dropsUser: dropsUser,
        );
      });

      test('another tab renews the session: it stays$when', () async {
        await refuse(
          (h) => h.saveInAnotherTab(),
          leaves: 'rt-tab',
          dropsUser: dropsUser,
        );
      });

      test('another tab renews it and the provider keeps the refresh token: it '
          'stays$when', () async {
        await refuse(
          (h) async {
            final now = clock.now().toUtc().toIso8601String();
            final stored = await h.store.get(
              OidcStoreNamespace.secureTokens,
              key: OidcConstants_Store.currentToken,
            );
            await h.saveInAnotherTab(
              token: OidcToken.fromJson({
                ...jsonDecode(stored!) as Map<String, dynamic>,
                'access_token': 'at-tab',
                'issued_at': now,
                'expiresInReferenceDate': now,
              }),
            );
          },
          leaves: 'rt',
          dropsUser: dropsUser,
        );
      });

      test('nothing tells whose the session of another tab is: it '
          'stays$when', () async {
        await refuse(
          (h) => h.saveInAnotherTab(subject: null),
          leaves: 'rt-tab',
          dropsUser: dropsUser,
        );
      });
    }

    for (final dropsUser in [false, true]) {
      for (final subject in ['user-9', 'user-1']) {
        for (final expired in [false, true]) {
          test('a refreshToken() takes over the session of $subject from '
              'another tab: it stays (with a refresh: $expired, the app '
              'publishes nobody then: $dropsUser)', () async {
            await harness.inFakeTime(() async {
              final h = Harness(Scenario(storedKeys: true));
              await h.start(OidcInitMode.blockingValidate);
              h.manager
                ..web = true
                ..onForget = () async {
                  await wait(const Duration(seconds: 10));
                  if (dropsUser) h.manager.dropUser();
                };
              h.scenario.refresh = Refresh.invalidGrant;
              final refused = h.manager
                  .getAccessToken(forceRefresh: true)
                  .then((_) {}, onError: (_) {});
              await wait(const Duration(seconds: 5));
              expect(h.manager.forgets, 1);
              h.scenario
                ..refresh = Refresh.ok
                ..refreshClaims['sub'] = subject;
              await h.saveInAnotherTab(
                subject: subject,
                accessTokenExpired: expired,
              );
              await h.manager.refreshToken();
              final user = h.manager.currentUser;
              expect(user?.token.accessToken, expired ? 'at-2' : 'at-tab');
              expect(user?.uid, subject);

              await refused;
              await h.settle();
              expect(
                await h.storedRefreshToken(),
                expired ? 'rt-2' : 'rt-tab',
              );
              expect(h.manager.currentUser, dropsUser ? isNull : same(user));
              await h.manager.dispose();
            });
          });
        }
      }
    }

    test('the session that another tab saves can not be used now: the refused '
        'user is signed out', () async {
      await harness.inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true));
        await h.start(OidcInitMode.blockingValidate);
        h.manager
          ..web = true
          ..onForget = () => wait(const Duration(seconds: 10));
        h.scenario.refresh = Refresh.invalidGrant;
        final refused = h.manager
            .getAccessToken(forceRefresh: true)
            .then((_) {}, onError: (_) {});
        await wait(const Duration(seconds: 5));
        // Another user object of the same session.
        h.manager.publish(h.manager.currentUser!.setAttributes({'a': 1}));
        h.scenario.refresh = Refresh.status503;
        await h.saveInAnotherTab(accessTokenExpired: true);
        await h.manager.refreshToken().then((_) {}, onError: (_) {});
        await refused;
        await h.settle();
        expect(await h.storedRefreshToken(), 'rt-tab');
        expect(h.signedIn, isFalse);
        await h.manager.dispose();
      });
    });

    test('the app publishes nobody itself: the session is deleted', () async {
      await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
        await a.manager.init();
        // This one finds everything stored and writes nothing.
        await b.manager.init();
        b.manager.onForget = b.manager.dropUser;
        b.scenario.refresh = Refresh.invalidGrant;
        await expectLater(
          b.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcInteractionRequiredException>()),
        );
        expect(await b.sessionKept, isFalse);
      });
    });

    test('the store is behind, because a write failed: the session is '
        'deleted', () async {
      await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
        await a.manager.init();
        // This one finds everything stored and writes nothing.
        await b.manager.init();
        b.scenario.refresh = Refresh.forgedSigner;
        tabs.store.beforeChange = ({required isWrite}) async =>
            throw Exception('full');
        await expectLater(b.manager.refreshToken(), throwsA(anything));
        tabs.store.beforeChange = null;
        expect(await b.storedRefreshToken(), 'rt');
        expect(b.manager.currentUser?.token.refreshToken, 'rt-2');

        b.scenario.refresh = Refresh.invalidGrant;
        await expectLater(
          b.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcInteractionRequiredException>()),
        );
        expect(b.signedIn, isFalse);
        expect(await b.sessionKept, isFalse);
      });
    });

    test(
      'the store can not be read any more: the session is deleted',
      () async {
        final store = SlowStore();
        await refuse(store: store, leaves: null, (h) async {
          var left = 2;
          store.afterRead = () async {
            if (--left == 0) store.afterRead = null;
            throw Exception('unreadable');
          };
        });
      },
    );
  });

  for (final reusable in [false, true]) {
    test('a start that removes the session does it at once, also when the '
        'store is behind, refresh tokens reusable: $reusable', () async {
      await harness.inFakeTime(() async {
        final store = SlowStore();
        final h = Harness(
          Scenario(
            storedKeys: true,
            accessTokenExpired: true,
            refresh: Refresh.forgedSigner,
            shouldRemoveInvalidToken: (_, _) => true,
          ),
          store: store,
        );
        if (reusable) {
          h.refreshAnswer = {'refresh_token': 'rt-2'};
        } else {
          h.rotating = true;
        }
        await h.prepare(OidcInitMode.blockingValidate);
        store.beforeChange = ({required isWrite}) async {
          if (isWrite) throw Exception('full');
        };
        await h.manager.init();
        expect(h.sentRefreshTokens, ['rt']);
        expect(await h.sessionKept, isFalse);
        expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
        await h.manager.dispose();
      });
    });
  }

  test('a sign-out by the app deletes whatever is stored', () async {
    await harness.inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      h.manager.web = true;
      await h.saveInAnotherTab(subject: 'user-9');
      await h.manager.forgetUser();
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test('a start that changes nothing writes nothing', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await a.manager.init();
      // The first one may bring what is stored into the form of today.
      tabs.store.writes = 0;
      await b.manager.init();
      expect(b.signedIn, isTrue);
      expect(tabs.store.writes, 0);
      await b.manager.getAccessToken(forceRefresh: true);
      expect(tabs.store.writes, greaterThan(0));
    });
  });

  // A tab has the store to itself for three seconds. A sign-in of somebody else
  // reads once and writes the token, and with user info on both sides that is
  // blanked before and written after it. So the store may take less time then:
  // the order is what keeps two people's values apart if the app ends meanwhile.
  for (final (userInfo, takes) in [(UserInfo.off, 1000), (UserInfo.ok, 700)]) {
    test('a store that takes $takes ms for everything, '
        'user info: ${userInfo.name}', () async {
      for (final signsOut in [true, false]) {
        for (var ms = 0; ms <= 6000; ms += 250) {
          await withTwoTabs(
            () => Scenario(storedKeys: true, userInfo: userInfo),
            (
              tabs,
              a,
              b,
            ) async {
              await start([a, b]);
              final info = await tabs.store.get(
                OidcStoreNamespace.secureTokens,
                key: OidcConstants_Store.currentUserInfo,
              );
              final hasInfo = userInfo == UserInfo.ok;
              expect((info ?? '{}') != '{}', hasInfo);
              if (!signsOut) a.manager.dropUser();
              tabs.store.takes = Duration(milliseconds: takes);
              final refresh = b.manager
                  .getAccessToken(forceRefresh: true)
                  .then((_) {}, onError: (_) {});
              await wait(Duration(milliseconds: ms));
              if (signsOut) {
                await a.manager.forgetUser();
              } else {
                final user = await a.signInAsOther();
                expect(user!.userInfo.isNotEmpty, hasInfo);
              }
              await refresh;
              await wait(const Duration(seconds: 10));
              expect(
                await b.storedRefreshToken(),
                signsOut ? null : a.manager.currentUser!.token.refreshToken,
                reason: 'signsOut=$signsOut after $ms ms',
              );
              expect(tabs.locks.takeOvers, 0);
            },
          );
        }
      }
    });
  }

  for (final (mode, stalls) in [
    for (final mode in OidcInitMode.values) ...[(mode, false), (mode, true)],
  ]) {
    test('a sign-out that comes back stays, whenever another tab starts, '
        '${mode.name}${stalls ? ', and the first one stalls' : ''}', () async {
      final lost = <Duration>[];
      await atEveryMoment(mode: mode, (tabs, a, b, moment) async {
        final signOut = OidcEndSessionState(
          postLogoutRedirectUri: Uri.parse('app://cb'),
          originalUri: null,
          options: null,
          managerId: a.manager.id,
        );
        await tabs.store.setStateData(
          state: signOut.id,
          stateData: signOut.toStorageString(),
        );
        await tabs.store.setStateResponseData(
          state: signOut.id,
          stateData: 'app://cb?state=${signOut.id}',
        );
        if (stalls) {
          // Longer than it may keep the session to itself.
          tabs.store.beforeChange = ({required isWrite}) async {
            if (isWrite) return;
            tabs.store.beforeChange = null;
            await wait(const Duration(seconds: 4));
          };
        }
        final first = a.manager.init();
        await wait(moment);
        await b.manager.init();
        await first;
        await wait(const Duration(seconds: 2));
        if (a.signedIn || b.signedIn || await a.sessionKept) lost.add(moment);
        expect(await tabs.store.getAllKeys(OidcStoreNamespace.state), isEmpty);
      });
      expect(lost, isEmpty);
    });
  }

  group('the others go on at once when a tab', () {
    /// Lets [b] fail with its first write as [fail] says, and signs out in [a].
    Future<void> check(
      Future<void> Function(Tabs tabs) fail, {
      required bool ends,
    }) => withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      final failed = Completer<void>();
      tabs.store.beforeChange = ({required isWrite}) async {
        tabs.store.beforeChange = null;
        expect(tabs.locks.isStoreLocked, isTrue);
        failed.complete();
        await fail(tabs);
      };
      final refresh = b.manager
          .getAccessToken(forceRefresh: true)
          .then((_) {}, onError: (_) {});
      await failed.future;
      if (ends) await refresh;
      final began = clock.now();
      await a.manager.forgetUser();
      expect(since(began), lessThan(const Duration(milliseconds: 100)));
      expect(await a.sessionKept, isFalse);
      expect(tabs.locks.takeOvers, 0);
      expect(tabs.locks.isIdle, isTrue);
    });

    test('is closed while it saves', () async {
      await check(ends: false, (tabs) {
        tabs.locks.closeHolder();
        return Completer<void>().future;
      });
    });

    test('has a store that throws', () async {
      await check(ends: true, (_) async => throw Exception('full'));
    });
  });

  test('a sign-out whose store throws gives the lock back', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      final error = Exception('broken');
      tabs.store.beforeChange = ({required isWrite}) async => throw error;
      await expectLater(a.manager.forgetUser(), throwsA(same(error)));
      expect(a.manager.currentUser, isNull);
      expect(tabs.locks.isIdle, isTrue);
    });
  });

  test('a tab that hangs before it saves holds up a sign-out for three '
      'seconds, and leaves it alone after that', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      final hangs = Completer<void>();
      final wakes = Completer<void>();
      tabs.store.afterRead = () async {
        if (!tabs.locks.isStoreLocked || hangs.isCompleted) return;
        hangs.complete();
        await wakes.future;
      };
      final refresh = b.manager
          .getAccessToken(forceRefresh: true)
          .then((_) {}, onError: (_) {});
      await hangs.future;
      final began = clock.now();
      await a.manager.forgetUser();
      expect(since(began).inMilliseconds, inInclusiveRange(3000, 3100));
      expect(await a.sessionKept, isFalse);
      expect(tabs.locks.takeOvers, 1);
      wakes.complete();
      await refresh;
      expect(await a.sessionKept, isFalse);
      expect(b.manager.currentUser, isNull);
    });
  });

  test('a browser that never answers holds up a sign-out and a sign-in for six '
      'seconds', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      tabs.locks.answerAfter = const Duration(days: 1);
      var began = clock.now();
      await a.manager.forgetUser();
      expect(since(began).inMilliseconds, inInclusiveRange(6000, 6100));
      expect(await a.sessionKept, isFalse);
      began = clock.now();
      final user = await a.signInAsOther();
      expect(since(began).inMilliseconds, inInclusiveRange(6000, 7000));
      expect(await a.storedRefreshToken(), user!.token.refreshToken);
    });
  });

  test('a lock that comes after that is not used', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      tabs.locks.answerAfter = const Duration(seconds: 8);
      await a.manager.forgetUser();
      tabs.locks.answerAfter = null;
      final user = await a.signInAsOther();
      await wait(const Duration(seconds: 10));
      expect(await a.storedRefreshToken(), user!.token.refreshToken);
    });
  });

  test('a sign-in during a sign-out that hangs is saved again under the '
      'lock', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await a.manager.init();
      final writes = <({bool isLocked, bool hasSession})>[];
      tabs.store.beforeChange = ({required isWrite}) async {
        if (!isWrite) return wait(const Duration(seconds: 4));
        writes.add((
          isLocked: tabs.locks.isStoreLocked,
          hasSession: await a.sessionKept,
        ));
      };
      final signOut = a.manager.forgetUser();
      a.manager.dropUser();
      final user = await a.signInAsOther();
      expect(await a.sessionKept, isTrue);
      await signOut;
      await wait(const Duration(seconds: 1));
      expect(await a.storedRefreshToken(), user!.token.refreshToken);
      expect(writes, [
        (isLocked: true, hasSession: true),
        // The sign-out has deleted the new session as well.
        (isLocked: true, hasSession: false),
      ]);
    });
  });

  test('a session that was refreshed at the start and then refused is deleted '
      'at once', () async {
    await harness.inFakeTime(() async {
      final h = Harness(
        Scenario(
          storedKeys: true,
          accessTokenExpired: true,
          userInfo: UserInfo.rejectsEveryToken,
        ),
      )..rotating = true;
      h.onRequest = (request) async {
        if (request.url.path == '/token' && h.sentRefreshTokens.isNotEmpty) {
          h.scenario.refresh = Refresh.invalidGrant;
        }
      };
      await h.start(OidcInitMode.blockingValidate);
      expect(await h.sessionKept, isFalse);
      expect(h.sentRefreshTokens, ['rt', 'rt-2']);
      await h.manager.dispose();
    });
  });

  test('a browser that throws instead of giving a lock changes nothing for a '
      'sign-out and a sign-in', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await start([a, b]);
      tabs.locks.error = Exception('No lock');
      final began = clock.now();
      await a.manager.forgetUser();
      expect(await a.sessionKept, isFalse);
      final user = await a.signInAsOther();
      expect(await a.storedRefreshToken(), user!.token.refreshToken);
      expect(since(began), lessThan(const Duration(seconds: 1)));
    });
  });

  test('without tabs nothing waits', () async {
    await harness.inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      final timers = <(Duration, Timer)>[];
      final began = clock.now();
      await runZoned(
        h.manager.forgetUser,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            timers.add((duration, timer));
            return timer;
          },
        ),
      );
      expect(since(began), Duration.zero);
      expect(await h.sessionKept, isFalse);
      // Only the limit for the store, which has ended in time.
      final (limit, timer) = timers.single;
      expect(limit, const Duration(seconds: 5));
      expect(timer.isActive, isFalse);
      await h.manager.dispose();
    });
  });
}
