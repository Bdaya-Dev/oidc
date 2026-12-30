// A secure store that can be read but not written: the start-up check deletes
// no session because of it, and no refresh token is lost.

import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;

/// Refuses secure writes when told to.
class _Store extends OidcMemoryStore {
  /// How many secure writes still work, or null while all of them do.
  int? _left;
  bool _always = false;

  /// Whether secure reads fail while writes do.
  bool readsFailToo = false;

  /// What a refused call throws.
  Object error = StateError('stored-text');

  /// While set, a secure write waits for it.
  Completer<void>? gate;

  /// Holds the answer of the third secure read, which is the first one of the
  /// cache-first check.
  Completer<void>? thirdReadGate;
  int _reads = 0;

  /// Refuses the secure write after the next [works] ones, and with [always]
  /// every later one.
  void fail({required bool always, int works = 0}) {
    _left = works;
    _always = always;
  }

  void work() => _left = null;

  // The error is the app's store's own, whatever its type.
  // ignore: only_throw_errors
  Never _refuse() => throw error;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure && readsFailToo && _left == 0) _refuse();
    final result = await super.getMany(
      namespace,
      keys: keys,
      managerId: managerId,
    );
    if (namespace == _secure && ++_reads == 3) await thirdReadGate?.future;
    return result;
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      await gate?.future;
      final left = _left;
      if (left == 0) {
        if (!_always) work();
        _refuse();
      }
      if (left != null) _left = left - 1;
    }
    return super.setMany(namespace, values: values, managerId: managerId);
  }
}

/// What the start-up check does with the stored session.
enum _Check {
  noRefresh,
  refresh,
  refreshAfterUserInfo401;

  Scenario scenario({
    bool offlineAuth = false,
    OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
  }) => Scenario(
    storedKeys: true,
    accessTokenExpired: this == refresh,
    userInfo: this == refreshAfterUserInfo401
        ? UserInfo.rejectsStoredToken
        : UserInfo.off,
    offlineAuth: offlineAuth,
    shouldRemoveInvalidToken: shouldRemoveInvalidToken,
  );
}

/// Which write of the check is the first to fail.
enum _FailsAt {
  first,
  firstAfterRefresh;

  bool appliesTo(_Check check) => switch (this) {
    first => true,
    firstAfterRefresh => check != _Check.noRefresh,
  };
}

/// A provider whose refresh tokens work once. It answers a used one with
/// `invalid_grant`, which deletes the session.
Harness _harness(Scenario scenario) =>
    Harness(scenario, store: _Store())..rotating = true;

extension on Harness {
  _Store get writes => store as _Store;

  Future<void> startFailing(
    OidcInitMode mode, {
    required bool always,
    _FailsAt at = _FailsAt.first,
  }) async {
    await prepare(mode);
    if (at == _FailsAt.first) {
      writes.fail(always: always);
    } else {
      onRequest = (request) async {
        if (request.url.path == '/token') {
          onRequest = null;
          writes.fail(
            // The new refresh token is saved first, on its own.
            works: always ? 0 : 1,
            always: always,
          );
        }
      };
    }
    await manager.init();
    await settle();
  }

  /// Nobody is signed in, the session is stored, and one event said why.
  Future<void> expectKept({int times = 1}) async {
    expect(signedIn, isFalse);
    expect(users.lastOrNull, isNull);
    expect(
      kept,
      List.filled(times, OidcStoredSessionKeptReason.storeWriteFailed),
    );
    final last = events.whereType<OidcStoredSessionKeptEvent>().last;
    expect(last.retryMayHelp, isTrue);
    expect(manager.keptSession, same(last));
    await expectNotDeleted();
  }

  Future<void> expectNotDeleted() async {
    expect(events.whereType<OidcPreLogoutEvent>(), isEmpty);
    expect(await sessionKept, isTrue);
  }

  Future<void> storeRefreshToken(String token) async {
    final raw = await store.get(
      _secure,
      key: OidcConstants_Store.currentToken,
    );
    await store.set(
      _secure,
      key: OidcConstants_Store.currentToken,
      value: jsonEncode({
        ...jsonDecode(raw!) as Map<String, dynamic>,
        'refresh_token': token,
      }),
    );
  }

  void expectSignedIn() {
    expect(manager.currentUser?.uid, 'user-1');
    expect(manager.currentUser?.keystore, isNotNull);
    expect(manager.keptSession, isNull);
    // None was sent twice.
    expect(sentRefreshTokens.toSet(), hasLength(sentRefreshTokens.length));
  }
}

void _test(String name, Future<void> Function(OidcInitMode mode) body) {
  for (final mode in OidcInitMode.values) {
    test('$name, ${mode.name}', () => inFakeTime(() => body(mode)));
  }
}

void main() {
  for (final check in _Check.values) {
    for (final at in _FailsAt.values.where((at) => at.appliesTo(check))) {
      for (final always in [false, true]) {
        final name =
            '${check.name}: the ${at.name} write fails'
            '${always ? ' and all later ones' : ''}';

        group(name, () {
          _test('restoreSession() signs in', (mode) async {
            final h = _harness(check.scenario());
            await h.startFailing(mode, at: at, always: always);
            await h.expectKept();

            if (always) {
              final sent = h.sentRefreshTokens.length;
              expect(await h.manager.restoreSession(), isNull);
              await h.settle();
              await h.expectKept(times: 2);
              // The provider wasn't asked for a token that can't be stored.
              expect(h.sentRefreshTokens, hasLength(sent));
            }
            h.writes.work();
            expect((await h.manager.restoreSession())?.uid, 'user-1');
            h.expectSignedIn();

            await h.restart(mode);
            h.expectSignedIn();
            await h.manager.dispose();
          });

          // The new token exists nowhere but in the memory of this run.
          final lostWithTheApp = always && at == _FailsAt.firstAfterRefresh;
          if (!lostWithTheApp) {
            _test('the next start signs in', (mode) async {
              final h = _harness(check.scenario());
              await h.startFailing(mode, at: at, always: always);
              await h.expectKept();

              h.writes.work();
              await h.restart(mode);
              h.expectSignedIn();
              await h.manager.dispose();
            });
          }

          _test('with offline auth on', (mode) async {
            final h = _harness(check.scenario(offlineAuth: true));
            await h.startFailing(mode, at: at, always: always);

            await h.expectNotDeleted();
            // As after any other refresh that fails for now.
            final staysSignedIn = check != _Check.noRefresh && !always;
            expect(h.signedIn, staysSignedIn);
            if (!staysSignedIn) await h.expectKept();

            h.writes.work();
            if (always) {
              expect((await h.manager.restoreSession())?.uid, 'user-1');
            }
            await h.restart(mode);
            h.expectSignedIn();
            await h.manager.dispose();
          });
        });
      }
    }
  }

  _test('a check that skips validation keeps the session too', (mode) async {
    final h = _harness(
      Scenario(
        storedKeys: true,
        isLoadedTokenAcceptable: (user, errors) => true,
      ),
    );
    await h.startFailing(mode, always: false);
    await h.expectKept();

    expect((await h.manager.restoreSession())?.uid, 'user-1');
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  for (final check in _Check.values) {
    _test('${check.name}: shouldRemoveInvalidToken is not asked', (mode) async {
      final h = _harness(
        check.scenario(shouldRemoveInvalidToken: (user, errors) => true),
      );
      await h.startFailing(mode, always: true);
      await h.expectKept();
      await h.manager.dispose();
    });
  }

  _test('a store that also cannot be read after the refresh', (mode) async {
    final h = _harness(_Check.refresh.scenario());
    h.writes.readsFailToo = true;
    await h.startFailing(mode, at: _FailsAt.firstAfterRefresh, always: true);
    h.writes.work();
    await h.expectKept();

    expect((await h.manager.restoreSession())?.uid, 'user-1');
    h.expectSignedIn();
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  _test('a store that throws a string', (mode) async {
    final h = _harness(_Check.noRefresh.scenario());
    h.writes.error = 'stored-text';
    await h.startFailing(mode, always: false);
    await h.expectKept();
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  _test('the log names the error type only', (mode) async {
    final records = <LogRecord>[];
    final logs = Logger.root.onRecord.listen(records.add);
    addTearDown(logs.cancel);
    final h = _harness(_Check.noRefresh.scenario());
    await h.startFailing(mode, always: false);
    await h.manager.dispose();

    final text = records.map((r) => '${r.message} ${r.error}').join();
    expect(text, contains('StateError'));
    expect(text, isNot(contains('stored-text')));
  });

  test('a sign-out during a write leaves nothing stored', () async {
    await inFakeTime(() async {
      final h = _harness(_Check.refresh.scenario());
      await h.prepare(OidcInitMode.cacheFirst);
      final gate = h.writes.gate = Completer();
      await h.manager.init();
      await Future<void>.delayed(const Duration(seconds: 1));
      // The check is at its first write.
      expect(h.sentRefreshTokens, isEmpty);
      await h.manager.forgetUser();
      h.writes.gate = null;
      gate.complete();
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(h.kept, isEmpty);
      expect(await h.store.getAllKeys(_secure), isEmpty);
      await h.manager.dispose();
    });
  });

  test('a sign-in during the check keeps what it stored', () async {
    await inFakeTime(() async {
      final h = _harness(_Check.refresh.scenario());
      await h.prepare(OidcInitMode.cacheFirst);
      Future<String?> attributes() => h.store.get(
        _secure,
        key: OidcConstants_Store.currentUserAttributes,
      );
      await h.store.set(
        _secure,
        key: OidcConstants_Store.currentUserAttributes,
        value: '{"of":"user-1"}',
      );
      final gate = h.writes.thirdReadGate = Completer();
      await h.manager.init();
      await h.signInAsOther();
      expect(await attributes(), '{}');
      gate.complete();
      await h.settle();

      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await attributes(), '{}');
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  _test('a second answer that cannot be saved', (mode) async {
    final h = _harness(_Check.refresh.scenario());
    await h.startFailing(mode, at: _FailsAt.firstAfterRefresh, always: true);
    expect(await h.storedRefreshToken(), 'rt');

    // Now only the write of the whole session fails.
    h.writes.fail(works: 2, always: false);
    expect(await h.manager.restoreSession(), isNull);
    await h.settle();
    await h.expectKept(times: 2);
    expect(await h.storedRefreshToken(), 'rt-3');
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  _test('a refresh token that another tab stored meanwhile stays', (
    mode,
  ) async {
    final h = _harness(_Check.refresh.scenario());
    h.scenario.refresh = Refresh.status503;
    await h.prepare(mode);
    final gate = h.writes.gate = Completer();
    final started = h.manager.init();
    await Future<void>.delayed(const Duration(seconds: 1));
    // The check is at its first write.
    expect(h.sentRefreshTokens, isEmpty);
    h.writes.gate = null;
    await h.storeRefreshToken('rt-tab');
    gate.complete();
    await started;
    await h.settle();

    expect(h.sentRefreshTokens, ['rt-tab']);
    expect(await h.storedRefreshToken(), 'rt-tab');
    await h.manager.dispose();
  });

  _test('a sign-in that cannot be saved leaves the kept session', (mode) async {
    final h = _harness(_Check.noRefresh.scenario());
    await h.startFailing(mode, always: true);
    await expectLater(h.signInAsOther(), throwsA(anything));
    await h.expectKept();

    h.writes.work();
    expect((await h.manager.restoreSession())?.uid, 'user-1');
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  for (final MapEntry(key: call, value: refresh)
      in <String, Future<Object?> Function(Harness h)>{
        'refreshToken()': (h) => h.manager.refreshToken(),
        'getAccessToken()': (h) => h.manager.getAccessToken(forceRefresh: true),
      }.entries) {
    for (final always in [false, true]) {
      _test('signed in, $call cannot save${always ? ' at all' : ''}: the next '
          'one sends the new token', (mode) async {
        final h = _harness(_Check.noRefresh.scenario());
        await h.start(mode);
        h.writes.fail(always: always, works: always ? 0 : 1);
        await expectLater(refresh(h), throwsA(anything));
        h.writes.work();

        expect(await h.storedRefreshToken(), always ? 'rt' : 'rt-2');
        await refresh(h);
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(await h.storedRefreshToken(), 'rt-3');
        await h.restart(mode);
        h.expectSignedIn();
        await h.manager.dispose();
      });
    }
  }
}
