// The person's last action wins: whoever signs in while an earlier sign-out is
// still deleting the old session stays signed in.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Takes its time for the calls on the secure store. Each has its effect at the
/// end.
class _SlowStore extends OidcMemoryStore {
  Duration read = Duration.zero;
  Duration write = Duration.zero;
  Duration removal = Duration.zero;

  /// While set, no removal ends.
  Completer<void>? hang;
  bool refusesRemovals = false;
  bool refusesWrites = false;

  /// The keys of every write that ended.
  final List<Set<String>> writes = [];

  Future<void> _take(OidcStoreNamespace namespace, Duration time) async {
    if (namespace == OidcStoreNamespace.secureTokens && time > Duration.zero) {
      await Future<void>.delayed(time);
    }
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await _take(namespace, read);
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    await _take(namespace, write);
    if (refusesWrites && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('the store takes no write');
    }
    writes.add(values.keys.toSet());
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      await hang?.future;
      await _take(namespace, removal);
      if (refusesRemovals) throw StateError('the store removes nothing');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

const _short = Duration(milliseconds: 100);
const _long = Duration(seconds: 3);

Future<void> _wait(Duration time) => Future<void>.delayed(time);

/// Signed in as `user-1` with the tokens `at` and `rt`. A sign-in brings the
/// same person the tokens `at-pw` and `rt-pw`.
Future<(Harness, _SlowStore)> _signedIn({
  Scenario? scenario,
  OidcInitMode mode = OidcInitMode.blockingValidate,
}) async {
  final store = _SlowStore();
  final h = Harness(scenario ?? Scenario(storedKeys: true), store: store)
    ..signInSubject = 'user-1';
  await h.start(mode);
  return (h, store);
}

/// The values of the stored session, by key.
Future<Set<String>> _storedKeys(Harness h) async =>
    (await h.store.getAllKeys(OidcStoreNamespace.secureTokens)).intersection({
      OidcConstants_Store.currentToken,
      OidcConstants_Store.currentUserInfo,
      OidcConstants_Store.currentUserAttributes,
    });

Future<void> _expectNewSession(Harness h) async {
  expect(h.manager.currentUser?.token.accessToken, 'at-pw');
  expect(h.users.last?.token.accessToken, 'at-pw');
  expect(await h.storedRefreshToken(), 'rt-pw');
  expect(await _storedKeys(h), hasLength(3));
  expect(h.revoked, isNot(anyOf(contains('rt-pw'), contains('at-pw'))));
}

Future<void> _expectNobody(Harness h) async {
  expect(h.signedIn, isFalse);
  expect(h.users.last, isNull);
  expect(await _storedKeys(h), isEmpty);
}

void main() {
  for (final MapEntry(key: name, value: signOut)
      in <String, Future<void> Function(OidcUserManagerBase m)>{
        'forgetUser()': (m) => m.forgetUser(),
        'logout()': (m) => m.logout(),
      }.entries) {
    group('$name is still deleting:', () {
      for (final fails in [false, true]) {
        test('a sign-in stays${fails ? ', the removal fails' : ''}', () async {
          await inFakeTime(() async {
            final (h, store) = await _signedIn();
            store
              ..removal = _long
              ..refusesRemovals = fails;
            final signedOut = signOut(h.manager).then<Object?>(
              (_) => null,
              onError: (Object e) => e,
            );
            await _wait(_short);

            final user = await h.signInAsOther();
            expect(user?.token.accessToken, 'at-pw');
            expect(h.manager.currentUser, same(user));

            expect(await signedOut, fails ? isStateError : isNull);
            await h.settle();
            await _expectNewSession(h);
            final event = h.events.whereType<OidcPreLogoutEvent>().single;
            expect(event.currentUser?.token.accessToken, 'at');

            // The new session is refreshed as usual.
            store
              ..refusesRemovals = false
              ..removal = Duration.zero;
            expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
            expect(await h.storedRefreshToken(), 'rt-2');
            await h.manager.dispose();
          });
        });
      }

      test('a sign-in stays that is saved after the removal ends', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store
            ..removal = _long
            ..write = _long;
          final signedOut = signOut(h.manager);
          await _wait(_short);
          final signingIn = h.signInAsOther();
          await signedOut;
          expect(h.signedIn, isFalse);

          await signingIn;
          await h.settle();
          await _expectNewSession(h);
          await h.manager.dispose();
        });
      });

      test('a second sign-out wins over the sign-in before it', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store.removal = _long;
          final first = signOut(h.manager);
          await _wait(_short);
          await h.signInAsOther();
          final second = signOut(h.manager);
          await _wait(_short);
          store.writes.clear();
          await first;
          await second;
          await h.settle();

          await _expectNobody(h);
          expect(store.writes, isEmpty);
          await h.manager.dispose();
        });
      });

      test('a sign-in after the second sign-out stays', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store.removal = _long;
          final first = signOut(h.manager);
          await _wait(_short);
          final second = signOut(h.manager);
          await _wait(_short);
          await h.signInAsOther();
          await first;
          await second;
          await h.settle();

          await _expectNewSession(h);
          await h.manager.dispose();
        });
      });

      test('nobody is signed in when the sign-in cannot be saved', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store
            ..removal = _long
            ..refusesWrites = true;
          final signedOut = signOut(h.manager);
          await _wait(_short);
          await expectLater(h.signInAsOther(), throwsA(anything));
          store.refusesWrites = false;
          await signedOut;
          await h.settle();

          await _expectNobody(h);
          await h.manager.dispose();
        });
      });

      test('the sign-in is stored although dispose() was called', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store.removal = _long;
          final signedOut = signOut(h.manager);
          await _wait(_short);
          await h.signInAsOther();
          await h.manager.dispose();
          await signedOut;
          await h.settle();

          expect(await h.storedRefreshToken(), 'rt-pw');
        });
      });

      test('a removal that never ends does not hold up a sign-in', () async {
        await inFakeTime(() async {
          final (h, store) = await _signedIn();
          store.hang = Completer();
          unawaited(signOut(h.manager));
          await _wait(_short);
          await h.signInAsOther();
          await _wait(_short);
          await _expectNewSession(h);
          await h.manager.dispose();
        });
      });
    });
  }

  test('a sign-out during the second write of a sign-in wins', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      store.removal = _long;
      final first = h.manager.forgetUser();
      await _wait(_short);
      await h.signInAsOther();
      store.write = _long;
      await first;
      await _wait(_short);
      store.removal = Duration.zero;
      await h.manager.forgetUser();
      await h.settle();

      await _expectNobody(h);
      await h.manager.dispose();
    });
  });

  test('a session that another tab saved meanwhile is left alone', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      store.removal = _long;
      final signedOut = h.manager.forgetUser();
      await _wait(_short);
      await h.signInAsOther();
      store.read = _short;
      await signedOut;
      await h.saveInAnotherTab();
      await h.settle();

      expect(await h.storedRefreshToken(), 'rt-tab');
      await h.manager.dispose();
    });
  });

  group('nobody is signed in and logout() is still reading:', () {
    test('it ends the old session, not the one of the sign-in', () async {
      await inFakeTime(() async {
        final (h, store) = await _signedIn(
          scenario: Scenario(keys: Keys.connectionError),
        );
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isTrue);
        h.scenario.keys = Keys.ok;
        store.read = _long;
        final signedOut = h.manager.logout();
        await _wait(_short);
        await h.signInAsOther();
        store.read = Duration.zero;
        await signedOut;
        await h.settle();

        await _expectNewSession(h);
        await h.manager.dispose();
      });
    });
  });

  test('nobody stays signed in when the app fails the sign-in', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      store.removal = _long;
      final signedOut = h.manager.forgetUser();
      await _wait(_short);
      // In the app's own saveUser(), after the manager's.
      h.manager
        ..overrideRunsLast = true
        ..inOverride = () async {
          await _wait(_long);
          throw StateError('the app cannot save the user');
        };
      await expectLater(h.signInAsOther(), throwsStateError);
      await signedOut;
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(h.users.last, isNull);
      await h.manager.dispose();
    });
  });

  test('a user the app publishes during a sign-out does not stay', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      store.removal = _long;
      final signedOut = h.manager.forgetUser();
      await _wait(_short);
      final user = h.manager.currentUser!;
      // ignore: invalid_use_of_protected_member
      h.manager.userSubject.add(user.withUserInfo({'name': 'New name'}));
      await signedOut;
      await h.settle();

      await _expectNobody(h);
      await h.manager.dispose();
    });
  });

  test('the session monitor signs nobody in during a sign-out', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      final monitor = StreamController<OidcMonitorSessionResult>();
      var reports = 0;
      // What a report of a changed session starts is a sign-in too.
      // ignore: invalid_use_of_protected_member
      h.manager.sessionSub = monitor.stream.listen((_) => reports++);
      store.removal = _long;
      final signedOut = h.manager.forgetUser();
      await _wait(_short);
      monitor.add(const OidcValidMonitorSessionResult(changed: true));
      await signedOut;
      await h.settle();

      expect(reports, 0);
      await _expectNobody(h);
      await h.manager.dispose();
    });
  });

  test('after a sign-out whose removal failed, a new session is '
      'refreshed', () async {
    await inFakeTime(() async {
      final (h, store) = await _signedIn();
      store.refusesRemovals = true;
      await expectLater(h.manager.forgetUser(), throwsStateError);
      store.refusesRemovals = false;

      await h.signInAsOther();
      expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
      expect(await h.storedRefreshToken(), 'rt-2');
      await h.manager.dispose();
    });
  });

  for (final saving in [false, true]) {
    test('a sign-in that is being ${saving ? 'saved' : 'made'} while dispose() '
        'is called is stored', () async {
      await inFakeTime(() async {
        final (h, store) = await _signedIn();
        if (saving) {
          store.write = _long;
        } else {
          h.signInGate = Completer();
        }
        final signedIn = h.signInAsOther();
        await _wait(_short);
        await h.manager.dispose();
        h.signInGate?.complete();
        await signedIn;
        await h.settle();

        expect(await h.storedRefreshToken(), 'rt-pw');
        expect(h.revoked, isEmpty);
      });
    });
  }
}
