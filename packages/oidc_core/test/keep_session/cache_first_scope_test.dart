// Managers can share a store. A cache-first start takes the way that needs the
// network only for the answer of a redirect that its own manager can use.

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _response = 'app://cb?state=state-1';

String _stateOf(String? managerId, {Duration age = Duration.zero}) =>
    OidcEndSessionState(
      id: 'state-1',
      createdAt: clock.now().toUtc().subtract(age),
      managerId: managerId,
      postLogoutRedirectUri: Uri.parse('app://cb'),
      originalUri: null,
      options: null,
    ).toStorageString();

void main() {
  /// Starts the app of [id] with a stored answer, and hands it to [check] as
  /// soon as `init()` has ended.
  void answer(
    String name, {
    required String? id,
    required String Function() state,
    required Future<void> Function(Harness h) check,
    String response = _response,
  }) => test(
    name,
    () => inFakeTime(() async {
      final h = Harness(Scenario(), managerId: id);
      await h.start(OidcInitMode.cacheFirst);
      await h.store.setStateData(state: 'state-1', stateData: state());
      await h.store.setStateResponseData(state: 'state-1', stateData: response);
      h.requests.clear();
      await h.restart(OidcInitMode.cacheFirst, settle: false);
      await check(h);
      await h.manager.dispose();
    }),
  );

  Future<void> expectOfflineRestore(Harness h) async {
    expect(h.manager.currentUser?.uid, 'user-1');
    expect(h.requests, isEmpty);
  }

  for (final (id, owner) in [('b', 'a'), ('b', null), (null, 'a')]) {
    answer(
      'manager $id restores offline with an answer for manager $owner',
      id: id,
      state: () => _stateOf(owner),
      check: (h) async {
        await expectOfflineRestore(h);
        expect(await h.store.getStateResponseData('state-1'), _response);
      },
    );
  }

  for (final id in [null, 'b']) {
    answer(
      'manager $id uses its own answer',
      id: id,
      state: () => _stateOf(id),
      check: (h) async {
        // It is the answer to a sign-out.
        expect(h.manager.currentUser, isNull);
        expect(await h.store.getStateData('state-1'), isNull);
      },
    );
  }

  for (final (id, other) in [('b', null), (null, 'b')]) {
    test('manager $id removes only its own unreadable discovery document', () {
      return inFakeTime(() async {
        final h = Harness(Scenario(), managerId: id);
        await h.start(OidcInitMode.cacheFirst);
        for (final owner in [id, other]) {
          await h.store.set(
            OidcStoreNamespace.discoveryDocument,
            key: '${h.wellKnown}',
            value: 'not json',
            managerId: owner,
          );
        }
        await expectLater(
          h.restart(OidcInitMode.cacheFirst),
          throwsA(anything),
        );
        Future<String?> stored(String? owner) => h.store.get(
          OidcStoreNamespace.discoveryDocument,
          key: '${h.wellKnown}',
          managerId: owner,
        );
        expect(await stored(id), isNull);
        expect(await stored(other), 'not json');
      });
    });
  }

  answer(
    'an answer that is no URI is no answer',
    id: null,
    state: () => _stateOf(null),
    response: 'http://[',
    check: expectOfflineRestore,
  );

  for (final (name, state) in [
    ('an unreadable state', () => 'not json'),
    ('a stale state', () => _stateOf(null, age: const Duration(days: 2))),
  ]) {
    answer(
      'an answer to $name is removed',
      id: null,
      state: state,
      check: (h) async {
        await expectOfflineRestore(h);
        await h.settle();
        expect(await h.store.getStateResponseData('state-1'), isNull);
      },
    );
  }
}
