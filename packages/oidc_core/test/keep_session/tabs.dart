// Several tabs of one app over one store, whose requests take real time and so
// overlap, for the tests of what the tabs do to each other's session.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// The smallest step of [inFineTime].
const tick = Duration(milliseconds: 5);

/// How long the provider takes to answer.
const latency = Duration(milliseconds: 200);

Future<void> wait(Duration time) => Future<void>.delayed(time);

/// Like [inFakeTime], in steps of [tick]. That one lets real microtasks run once
/// per fake second, so nothing that takes less can overlap.
Future<void> inFineTime(
  Future<void> Function() body, {
  Duration limit = const Duration(minutes: 5),
}) async {
  final fake = FakeAsync();
  var done = false;
  Object? error;
  StackTrace? stack;
  fake.run(
    (_) => unawaited(
      body().then(
        (_) => done = true,
        onError: (Object e, StackTrace st) {
          error = e;
          stack = st;
          done = true;
        },
      ),
    ),
  );
  final end = limit.inMicroseconds ~/ tick.inMicroseconds;
  for (var i = 0; i < end && !done; i++) {
    for (var k = 0; k < 20 && !done; k++) {
      fake.flushMicrotasks();
      await null;
    }
    fake.elapse(tick);
  }
  if (error case final e?) Error.throwWithStackTrace(e, stack!);
  expect(done, isTrue, reason: 'It took longer than $limit.');
}

/// A store that takes a [tick] for everything, as one in a browser does.
class SlowStore extends OidcMemoryStore {
  /// How long everything takes.
  Duration takes = tick;

  /// How often the session was written.
  int writes = 0;

  /// Runs when the session was read, before the reader gets it.
  Future<void> Function()? afterRead;

  /// Runs before a write or a removal of the session.
  Future<void> Function({required bool isWrite})? beforeChange;

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    await wait(takes);
    return super.getAllKeys(namespace, managerId: managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await wait(takes);
    final values = await super.getMany(
      namespace,
      keys: keys,
      managerId: managerId,
    );
    if (keys.contains(OidcConstants_Store.currentToken)) {
      await afterRead?.call();
    }
    return values;
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (values.containsKey(OidcConstants_Store.currentToken)) {
      writes++;
      await beforeChange?.call(isWrite: true);
    }
    await wait(takes);
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (keys.contains(OidcConstants_Store.currentToken)) {
      await beforeChange?.call(isWrite: false);
    }
    await wait(takes);
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

class _Turn {
  final ended = Completer<void>();
  bool isExclusive = true;
}

/// What the browser's locks do for the tabs, see `OidcWebLock` in
/// `oidc_web_core`, whose tests check the same rules in a real browser.
class FakeLocks {
  /// Whether the browser has any.
  bool exist = true;

  final _turns = <String, _Turn>{};

  /// How long the browser takes to answer.
  Duration? answerAfter;

  /// What the browser throws instead of answering.
  Exception? error;

  /// The names that were used, with the time until a take-over.
  final Map<String, Duration> names = {};

  /// The lock of a refresh, and the one of the stored session.
  String get refreshName => names.keys.singleWhere(_isOf('refresh'));
  String get storeName => names.keys.singleWhere(_isOf('store'));

  static bool Function(String) _isOf(String purpose) =>
      (name) => name.startsWith('oidc.$purpose.');

  /// How often a tab took over from one that hung.
  int takeOvers = 0;

  /// The locks asked for by somebody who had the one of the stored session.
  final List<String> askedInStore = [];

  /// Whether somebody has the lock of the stored session.
  bool get isStoreLocked => _turns.keys.any(_isOf('store'));

  /// The browser gives all locks back, because the tab that has them is closed.
  void closeHolder() {
    for (final name in [..._turns.keys]) {
      _turns.remove(name)!.ended.complete();
    }
  }

  Future<T> run<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) async {
    names[name] = takeOverAfter;
    final outer = Zone.current[this] as List<String>? ?? const [];
    if (outer.any(_isOf('store'))) askedInStore.add(name);
    if (error case final error?) throw error;
    if (answerAfter case final time?) await wait(time);
    if (!exist) return action(() => false);
    final turn = _Turn();
    for (var current = _turns[name]; current != null; current = _turns[name]) {
      final ended = await current.ended.future
          .then((_) => true)
          .timeout(takeOverAfter, onTimeout: () => false);
      if (!ended && identical(_turns[name], current)) {
        takeOvers++;
        current.isExclusive = false;
        turn.isExclusive = false;
        break;
      }
    }
    _turns[name] = turn;
    try {
      return await runZoned(
        () => action(() => turn.isExclusive),
        zoneValues: {
          this: [...outer, name],
        },
      );
    } finally {
      if (identical(_turns[name], turn)) _turns.remove(name);
      if (!turn.ended.isCompleted) turn.ended.complete();
    }
  }

  /// Whether nobody holds a lock.
  bool get isIdle => _turns.isEmpty;
}

/// The tabs, the store they share, and a provider that accepts each refresh
/// token once.
class Tabs {
  Tabs(this._scenario, {this.expiresIn = const Duration(seconds: 90)});

  /// The scenario of each tab.
  final Scenario Function() _scenario;

  /// How long a new access token lasts. The tabs refresh after half of that,
  /// unless they only do at the expiry.
  final Duration expiresIn;

  final SlowStore store = SlowStore();
  final FakeLocks locks = FakeLocks();
  final List<Harness> all = [];

  /// The refresh tokens that reached the provider, in this order.
  final List<String> sent = [];

  /// Those it had seen before. It ends the session of all tabs then (RFC 9700,
  /// section 4.14.2), unless it [toleratesReuse].
  final List<String> reused = [];
  bool toleratesReuse = false;

  /// Runs before a request of a tab reaches the provider.
  Future<void> Function(Harness tab, http.Request request)? beforeRequest;

  /// Runs after the provider has handled a request, before the tab gets the
  /// answer.
  Future<void> Function(Harness tab, http.Request request)? beforeAnswer;

  var _issued = 1;

  /// Opens another tab, without starting the app in it.
  Future<Harness> open({
    OidcInitMode mode = OidcInitMode.blockingValidate,
  }) async {
    final tab = Harness(
      _scenario(),
      issuer: all.firstOrNull?.issuer,
      store: store,
    )..rotating = true;
    tab.onRequest = (request) async {
      await beforeRequest?.call(tab, request);
      if (request.bodyFields['refresh_token'] case final token?
          when request.url.path == '/token') {
        if (sent.contains(token) || (reused.isNotEmpty && !toleratesReuse)) {
          reused.add(token);
          tab.spend(token);
        } else {
          final n = ++_issued;
          tab
            ..nextRefreshToken = 'rt-$n'
            ..refreshAnswer = {
              'access_token': 'at-$n',
              'expires_in': expiresIn.inSeconds,
            };
        }
        sent.add(token);
      }
      await wait(latency);
      await beforeAnswer?.call(tab, request);
    };
    // Every tab finds the session as the first one stored it.
    final stored = await store.getMany(
      OidcStoreNamespace.secureTokens,
      keys: {OidcConstants_Store.currentToken},
    );
    await tab.prepare(mode);
    if (all.isNotEmpty) {
      await store.setMany(OidcStoreNamespace.secureTokens, values: stored);
    }
    tab.manager
      ..web = true
      ..locks = locks;
    all.add(tab);
    return tab;
  }

  /// The access token of each tab, or `nobody`.
  List<String?> get accessTokens => [
    for (final tab in all)
      switch (tab.manager.currentUser) {
        final user? => user.token.accessToken,
        null => 'nobody',
      },
  ];

  /// Whether nobody was signed out in any tab, not even for a moment.
  bool get nobodyLeft =>
      all.every((tab) => tab.signedIn) &&
      all.every(
        (tab) => !tab.users.skipWhile((user) => user == null).contains(null),
      );

  Future<void> close() async {
    for (final tab in all) {
      await tab.manager.dispose();
    }
    expect(locks.askedInStore, isEmpty);
  }

  /// Lets the next refresh wait before it reaches the provider, or, once it is
  /// [answered], before the tab gets the answer.
  Held holdNextRefresh({required bool answered}) {
    final held = Held._();
    Future<void> hold(Harness tab, http.Request request) async {
      if (request.url.path != '/token' || held.tab != null) return;
      held._tab = tab;
      held._arrived.complete(tab);
      await held._letGo.future;
    }

    if (answered) {
      beforeAnswer = hold;
    } else {
      beforeRequest = hold;
    }
    return held;
  }
}

/// A refresh that waits, see [Tabs.holdNextRefresh].
class Held {
  Held._();

  final _arrived = Completer<Harness>();
  final _letGo = Completer<void>();
  Harness? _tab;

  /// The tab whose refresh waits.
  Harness? get tab => _tab;
  Future<Harness> get arrived => _arrived.future;

  void letGo() => _letGo.complete();

  /// The connection of the refresh breaks.
  void breakOff() => _letGo.completeError(http.ClientException('Broken off'));
}

/// Opens two tabs of [scenario] and hands them to [check].
Future<void> withTwoTabs(
  Scenario Function() scenario,
  Future<void> Function(Tabs tabs, Harness a, Harness b) check, {
  OidcInitMode mode = OidcInitMode.blockingValidate,
  Duration expiresIn = const Duration(seconds: 90),
}) => inFineTime(() async {
  final tabs = Tabs(scenario, expiresIn: expiresIn);
  final a = await tabs.open(mode: mode);
  final b = await tabs.open(mode: mode);
  await check(tabs, a, b);
  await tabs.close();
});

/// The time since [start], in fake time.
Duration since(DateTime start) => clock.now().difference(start);
