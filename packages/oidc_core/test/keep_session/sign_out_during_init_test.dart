// A sign-out or a sign-in made while init() runs stays in effect, whatever
// init() is doing at that moment.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Whether the current code belongs to the app's call under test.
bool get _inCall => Zone.current[#call] == true;

/// Tells [onStep] before and after each access that is not made by the app's
/// call. The call's own accesses take a while.
class _StepStore extends OidcMemoryStore {
  Future<void> Function(String step)? onStep;

  Future<T> _access<T>(String name, Future<T> Function() access) async {
    final onStep = this.onStep;
    if (onStep == null) {
      return access();
    }
    if (_inCall) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return access();
    }
    await onStep('before $name');
    final result = await access();
    await onStep('after $name');
    return result;
  }

  @override
  Future<void> init() => _access('init', super.init);

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) => _access(
    'list ${namespace.name}',
    () => super.getAllKeys(namespace, managerId: managerId),
  );

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _access(
    'read ${namespace.name}',
    () => super.getMany(namespace, keys: keys, managerId: managerId),
  );

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) => _access(
    'write ${namespace.name}',
    () => super.setMany(namespace, values: values, managerId: managerId),
  );

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _access(
    'remove ${namespace.name}',
    () => super.removeMany(namespace, keys: keys, managerId: managerId),
  );
}

/// What init() finds.
enum _Found { session, expiredToken, unreachableProvider, badKeys, redirect }

enum _Call { forgetUser, logout, signIn }

/// Whether init() is held up until the call is over, or goes on while it runs.
enum _Timing { waits, goesOn }

/// The store holds [found]. The app makes [call] at step [at] of init().
class _Run {
  _Run(this.mode, this.found, this.call, this.timing, this.at);

  final OidcInitMode mode;
  final _Found found;
  final _Call call;
  final _Timing timing;
  final int at;

  final store = _StepStore();
  late final h = Harness(
    Scenario(
      storedKeys: found != _Found.badKeys,
      keys: found == _Found.badKeys ? Keys.connectionError : Keys.ok,
      accessTokenExpired:
          found == _Found.expiredToken || found == _Found.unreachableProvider,
      refresh: found == _Found.unreachableProvider
          ? Refresh.status503
          : Refresh.ok,
      offlineAuth: found == _Found.unreachableProvider,
    ),
    store: store,
  )..rotating = true;

  /// The steps so far, the last one being where the call was made.
  final List<String> steps = [];

  /// Whether the step under way was reached and the call went through. It is
  /// refused before the discovery document is loaded, except for forgetUser().
  bool made = false;

  /// Whether init() was still running.
  bool duringInit = false;

  /// How many user changes there were when the call was over.
  int changesBefore = 0;

  Future<void>? _running;

  Future<void> _makeCall() async {
    try {
      switch (call) {
        case _Call.forgetUser:
          await h.manager.forgetUser();
        case _Call.logout:
          await h.manager.logout();
        case _Call.signIn:
          // The same person, because another one may be refused.
          await (h..signInSubject = 'user-1').signInAsOther();
      }
      made = true;
    } on OidcException catch (e) {
      expect(call, isNot(_Call.forgetUser));
      expect(e.message, contains('init()'));
    }
    changesBefore = h.users.length;
  }

  Future<void> run() async {
    await h.prepare(mode);
    if (found == _Found.redirect) {
      await _storeRedirect();
    }
    var initDone = false;
    // The app doesn't call from inside init().
    final app = Zone.current;
    Future<void> onStep(String step) async {
      if (_running != null) return;
      steps.add(step);
      if (steps.length != at) return;
      duringInit = !initDone;
      final running = app.fork(zoneValues: {#call: true}).run(_makeCall);
      _running = running;
      if (timing == _Timing.waits) {
        // Not for ever, because the call may have to wait for init() as well.
        await running.timeout(const Duration(seconds: 2), onTimeout: () {});
      }
    }

    store.onStep = onStep;
    h.onRequest = (request) async {
      if (_inCall) return;
      await onStep('request ${request.url.path}');
      // Longer than a call that needs no request.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    };
    await h.manager.init();
    initDone = true;
    await _running;
    if (made && duringInit) {
      expect(
        _session(h.manager.currentUser),
        _expected,
        reason: 'after init()',
      );
    }
    await h.settle();
    store.onStep = null;
    h.onRequest = null;
  }

  Future<void> _storeRedirect() async {
    h.codeNonce = 'n';
    final state = OidcAuthorizeState(
      redirectUri: Uri.parse('app://cb'),
      extraTokenHeaders: null,
      extraTokenParams: null,
      options: null,
      codeChallenge: 'challenge',
      originalUri: null,
      nonce: 'n',
      clientId: 'client-1',
      managerId: h.manager.id,
    );
    await store.setStateData(
      state: state.id,
      stateData: state.toStorageString(),
    );
    await store.setStateResponseData(
      state: state.id,
      stateData: 'app://cb?code=c&state=${state.id}',
    );
  }

  /// The session [user] belongs to: its refresh token.
  static String? _session(OidcUser? user) => user?.token.refreshToken;

  String? get _expected => call == _Call.signIn ? 'rt-pw' : null;

  Future<void> expectInEffect() async {
    expect(_session(h.manager.currentUser), _expected);
    expect(
      h.users.skip(changesBefore).map(_session),
      everyElement(_expected),
    );
    expect(h.manager.keptSession, isNull);
    if (call == _Call.signIn) {
      expect(await h.storedRefreshToken(), 'rt-pw');
      expect(h.revoked, isNot(contains('rt-pw')));
    } else {
      expect(await store.getAllKeys(OidcStoreNamespace.secureTokens), isEmpty);
    }
    await h.restart(mode);
    expect(_session(h.manager.currentUser), _expected);
  }
}

/// Makes [call] at every step of an init() that finds [found].
Future<void> _atEveryStep(
  OidcInitMode mode,
  _Found found,
  _Call call,
  _Timing timing,
) async {
  var made = 0;
  for (var at = 1; ; at++) {
    final run = _Run(mode, found, call, timing, at);
    await inFakeTime(() async {
      await run.run();
      if (run.made) {
        made++;
        try {
          await run.expectInEffect();
        } on TestFailure catch (e) {
          fail('step $at, ${run.steps.last}: ${e.message}');
        }
      }
      await run.h.manager.dispose();
    });
    if (run.steps.length < at) break;
  }
  expect(made, greaterThan(5));
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final found in _Found.values) {
      for (final timing in _Timing.values) {
        for (final call in _Call.values) {
          // Two sign-ins at once: the one that ends last stays.
          if (call == _Call.signIn && found == _Found.redirect) continue;
          // Nobody can sign in without keys.
          if (call == _Call.signIn && found == _Found.badKeys) continue;
          test('${mode.name}, ${found.name}: ${call.name}() at any step, '
              'init() ${timing.name}', () async {
            await _atEveryStep(mode, found, call, timing);
          });
        }
      }
    }

    test('${mode.name}: a sign-out that is still deleting when init() '
        'starts', () async {
      await inFakeTime(() async {
        final store = _StepStore();
        final h = Harness(
          Scenario(storedKeys: true, accessTokenExpired: true),
          store: store,
        );
        await h.prepare(mode);
        store.onStep = (_) async {};
        final signedOut = runZoned(
          h.manager.forgetUser,
          zoneValues: {#call: true},
        );
        h.onRequest = (_) =>
            Future<void>.delayed(const Duration(milliseconds: 50));
        await h.manager.init();
        await signedOut;
        await h.settle();
        expect(h.users, everyElement(isNull));
        expect(h.sentRefreshTokens, isEmpty);
        expect(await h.storedRefreshToken(), isNull);
        await h.manager.dispose();
      });
    });
  }

  test('a cache-first init() needs no network after a sign-out', () async {
    await inFakeTime(() async {
      final store = _StepStore();
      final h = Harness(
        Scenario(storedKeys: true, staleDiscovery: true),
        store: store,
      );
      await h.prepare(OidcInitMode.cacheFirst);
      var reads = 0;
      store.onStep = (step) async {
        // The one the user is restored from.
        if (step == 'after read secureTokens' && ++reads == 2) {
          store.onStep = null;
          await h.manager.forgetUser();
        }
      };
      await h.manager.init();
      expect(h.requests, isEmpty);
      await h.settle();
      expect(reads, 2);
      expect(h.users, everyElement(isNull));
      expect(await h.storedRefreshToken(), isNull);

      await h.signInAsOther();
      expect(h.manager.currentUser?.uid, 'user-2');
      await h.manager.dispose();
    });
  });

  test('a sign-in that ends after an unfinished sign-out stays', () async {
    await inFakeTime(() async {
      final store = _StepStore();
      final h = Harness(Scenario(storedKeys: true), store: store);
      await h.start(OidcInitMode.blockingValidate);

      final deleting = Completer<void>();
      store.onStep = (step) async {
        if (step == 'before remove secureTokens') await deleting.future;
      };
      h.signInGate = Completer();
      final signedOut = h.manager.forgetUser();
      final signedIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      deleting.complete();
      await signedOut;
      h.signInGate!.complete();
      expect((await signedIn)?.uid, 'user-2');
      await h.settle();
      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');

      // And is refreshed like any other.
      h.scenario.refresh = Refresh.noIdToken;
      await h.manager.refreshToken();
      expect(h.manager.currentUser?.token.accessToken, 'at-2');
      expect(await h.storedRefreshToken(), 'rt-2');
      await h.manager.dispose();
    });
  });

  test('a sign-in being saved when a cache-first init() has read the earlier '
      'session', () async {
    await inFakeTime(() async {
      final store = _StepStore();
      final h = Harness(Scenario(storedKeys: true), store: store);
      await h.prepare(OidcInitMode.cacheFirst);
      final app = Zone.current;
      Future<OidcUser?>? signedIn;
      var reads = 0;
      store.onStep = (step) async {
        // The one the user is restored from.
        if (step == 'after read secureTokens' && ++reads == 2) {
          signedIn = app.run(h.signInAsOther);
          // Its requests are over, its write isn't.
          await Future<void>.delayed(const Duration(milliseconds: 100));
        } else if (step == 'before write secureTokens') {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      };
      await h.manager.init();
      expect((await signedIn)?.uid, 'user-2');
      await h.settle();

      expect(h.users.nonNulls.map((user) => user.uid).toSet(), {'user-2'});
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  test('a sign-in while a new refresh token is still being saved', () async {
    await inFakeTime(() async {
      final store = _StepStore();
      final h = Harness(Scenario(storedKeys: true), store: store);
      await h.start(OidcInitMode.blockingValidate);
      expect(h.signedIn, isTrue);

      // The new ID token can't be checked, so only the refresh token is saved.
      h.scenario
        ..refresh = Refresh.rotatedSigner
        ..keys = Keys.connectionError;
      final saving = Completer<void>();
      final saved = Completer<void>();
      store.onStep = (step) async {
        if (step == 'before write secureTokens' && !saving.isCompleted) {
          saving.complete();
          await saved.future;
        }
      };
      final refreshed = h.manager.refreshToken().then<void>(
        (_) {},
        onError: (Object _) {},
      );
      await saving.future;
      h.scenario.keys = Keys.ok;
      final signedIn = (h..signInSubject = 'user-1').signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      saved.complete();
      await refreshed;
      expect((await signedIn)?.token.refreshToken, 'rt-pw');
      await h.settle();

      expect(h.manager.currentUser?.token.refreshToken, 'rt-pw');
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  const soon = Duration(seconds: 1);
  for (final (name, keys, wait, start)
      in <(String, Keys, Duration, Future<Object?> Function(Harness h))>[
        // A minute before the token expires, half a minute after the start.
        (
          'the automatic refresh',
          Keys.ok,
          const Duration(minutes: 58, seconds: 31),
          (h) async => null,
        ),
        (
          'getAccessToken()',
          Keys.ok,
          soon,
          (h) => h.manager.getAccessToken(forceRefresh: true),
        ),
        ('refreshToken()', Keys.ok, soon, (h) => h.manager.refreshToken()),
        // Of a session that was kept.
        (
          'restoreSession()',
          Keys.connectionError,
          soon,
          (h) => h.manager.restoreSession(),
        ),
      ]) {
    test('$name while a sign-out is still deleting', () async {
      await inFakeTime(() async {
        final store = _StepStore();
        final h = Harness(Scenario(keys: keys), store: store);
        await h.start(OidcInitMode.blockingValidate);
        expect(h.signedIn, keys == Keys.ok);
        h.scenario.keys = Keys.ok;

        final deleting = Completer<void>();
        store.onStep = (step) async {
          if (step == 'before remove secureTokens') await deleting.future;
        };
        final signedOut = h.manager.forgetUser();
        final started = start(h);
        await Future<void>.delayed(wait);
        deleting.complete();
        await signedOut;
        await started;
        await h.settle();

        expect(h.sentRefreshTokens, isEmpty);
        expect(h.signedIn, isFalse);
        expect(h.users.last, isNull);
        expect(h.manager.keptSession, isNull);
        expect(await h.storedRefreshToken(), isNull);
        await h.manager.dispose();
      }, seconds: 7200);
    });
  }
}
