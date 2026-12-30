// A store may never end the removal of a session. That keeps nobody signed in,
// and whoever signs in next can use the app as usual.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;
const String _token = OidcConstants_Store.currentToken;

/// The session of the harness is of `user-1`, whoever signs in is `user-2`.
const _first = 'user-1';
const _second = 'user-2';

/// How long the manager waits for a removal.
const _limit = Duration(seconds: 5);
const _moment = Duration(seconds: 1);

class _Store extends OidcMemoryStore {
  /// While set, no removal from the secure store ends. Each has its effect at
  /// the end.
  Completer<void>? removing;

  /// Whether nothing can be removed.
  bool failsToRemove = false;

  /// How long each read of the secure store takes. It has the result of its end.
  Duration readTime = Duration.zero;

  /// How long each read from the rest of the store takes.
  Duration otherReadTime = Duration.zero;

  /// How long each write of a session takes.
  Duration writeTime = Duration.zero;

  /// Deletes the session at once, as another tab does, or a removal that says
  /// nothing when it is done.
  Future<void> deleteSession() =>
      super.removeMany(_secure, keys: const {_token});

  Future<void> _take(OidcStoreNamespace namespace, Duration time) async {
    if (namespace == _secure && time > Duration.zero) await wait(time);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await _take(namespace, readTime);
    if (namespace != _secure && otherReadTime > Duration.zero) {
      await wait(otherReadTime);
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (values.containsKey(_token)) await _take(namespace, writeTime);
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      await removing?.future;
      if (failsToRemove) throw StateError('remove');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A way in which the session of the first user ends.
class _End {
  const _End(
    this.begin, {
    this.scenario = Scenario.new,
    this.mode = OidcInitMode.blockingValidate,
    this.isAtStart = false,
    this.hasRefreshToken = true,
  });

  /// Returns when the session is about to end.
  final Future<void> Function(Harness h) begin;
  final Scenario Function() scenario;
  final OidcInitMode mode;

  /// Whether [begin] starts the manager.
  final bool isAtStart;
  final bool hasRefreshToken;
}

void _ignore(Future<void> call) =>
    unawaited(call.then((_) {}, onError: (_) {}));

final _refused = _End(
  (h) async {
    h.scenario.refresh = Refresh.invalidGrant;
    _ignore(h.manager.refreshToken());
  },
  scenario: () => Scenario(refresh: Refresh.invalidGrant),
);
final _expired = _End(
  (h) => wait(const Duration(seconds: 60)),
  scenario: () => Scenario(httpTimeout: null),
  hasRefreshToken: false,
);
final _rejected = _End(
  (h) => h.manager.init(),
  scenario: () => Scenario(storedClaims: {'aud': 'someone-else'}),
  isAtStart: true,
);
final _byMonitor = _End((h) async {
  h.manager.onAuthorize = (request) => throw OidcException.serverError(
    errorResponse: OidcErrorResponse.fromJson({
      'error': 'login_required',
      'state': request.state,
    }),
  );
  h.sessionMonitor!.add(const OidcValidMonitorSessionResult(changed: true));
});

/// By the manager itself, which must not wait for ever.
final Map<String, _End> _endsByManager = {
  'a refused refresh': _refused,
  'a session that expires without a refresh token': _expired,
  'a session that the start rejects': _rejected,
  'a session that the check after the start rejects': _End(
    (h) => h.manager.init(),
    scenario: () => Scenario(storedClaims: {'aud': 'someone-else'}),
    mode: OidcInitMode.cacheFirst,
    isAtStart: true,
  ),
  'the session monitor': _byMonitor,
  'a front-channel logout': _End(
    (h) async => _ignore(
      // ignore: invalid_use_of_protected_member
      h.manager.handleFrontChannelLogoutRequest(
        OidcFrontChannelLogoutIncomingRequest.fromJson({'iss': h.issuer}),
      ),
    ),
  ),
};

final Map<String, _End> _ends = {
  ..._endsByManager,
  'forgetUser()': _End((h) async => _ignore(h.manager.forgetUser())),
  'logout()': _End((h) async => _ignore(h.manager.logout())),
};

/// Those that end the session of a user who is signed in.
final Map<String, _End> _endsWhileRunning = {
  for (final MapEntry(:key, :value) in _ends.entries)
    if (!value.isAtStart) key: value,
};

/// Which of two removals end, and in which order.
enum _Order {
  firstToLast('the removals end in this order'),
  lastToFirst('the removals end the other way round'),
  onlyLast('only the last removal ends');

  const _Order(this.text);

  final String text;

  List<Completer<void>> of(Completer<void> first, Completer<void> last) =>
      switch (this) {
        firstToLast => [first, last],
        lastToFirst => [last, first],
        onlyLast => [last],
      };
}

extension on Harness {
  _Store get slow => store as _Store;

  /// Signs the second user in while the removal of the first one's session
  /// hangs. The session of the second user can end by [end].
  Future<void> signInSecondDuring(_End end) async {
    signInAnswer = {
      'session_state': 'state',
      if (!end.hasRefreshToken) ...{'refresh_token': null, 'expires_in': 65},
    };
    await signInSecond();
    signInAnswer = const {};
    // The session monitor starts a moment after the sign-in.
    await wait(_moment);
  }

  /// A sign-out has come back by redirect, for the next start to finish.
  Future<void> storeReturnedSignOut() async {
    final state = OidcEndSessionState(
      postLogoutRedirectUri: Uri.parse('app://logout'),
      originalUri: null,
      options: null,
    );
    await store.setStateData(
      state: state.id,
      stateData: state.toStorageString(),
    );
    await store.setStateResponseData(
      state: state.id,
      stateData: 'app://logout?state=${state.id}',
    );
  }

  /// Nobody is signed in, and nothing brings anybody back.
  Future<void> expectNobody() async {
    slow.removing = null;
    expect(signedIn, isFalse);
    expect(await storedSubject, isNull);
    expect(await manager.restoreSession(), isNull);
    await restart(OidcInitMode.blockingValidate);
    expect(signedIn, isFalse);
  }

  /// Whom each pre-logout event was about.
  List<String?> get left => [
    for (final event in events.whereType<OidcPreLogoutEvent>())
      event.currentUser?.uid ?? event.unverifiedSubject,
  ];

  Future<String?> get storedSubject async =>
      switch (await store.get(_secure, key: _token)) {
        final token? => _subjectOf(token),
        null => null,
      };

  /// The provider answers refreshes, with tokens of the second user.
  void refreshesSecond() {
    rotating = true;
    scenario.refresh = Refresh.ok;
    scenario.refreshClaims['sub'] = _second;
  }

  /// Signs the second user in, who mustn't have to wait for long.
  Future<void> signInSecond() async {
    final user = await signInAsOther().timeout(const Duration(seconds: 20));
    expect(user?.uid, _second);
    expect(manager.currentUser?.uid, _second);
  }

  /// The second user is signed in and stored with the refresh token [stored],
  /// and none of their tokens was revoked.
  Future<void> expectSecond({required String stored}) async {
    expect(manager.currentUser?.uid, _second);
    expect(users.last?.uid, _second);
    expect(await storedSubject, _second);
    expect(await storedRefreshToken(), stored);
    expect(
      jsonDecode((await store.get(_secure, key: _token))!),
      containsPair('access_token', manager.currentUser?.token.accessToken),
    );
    for (final token in ['at-pw', 'rt-pw', 'at-2', 'rt-2', 'at-3', 'rt-3']) {
      expect(revoked, isNot(contains(token)));
    }
  }
}

String? _subjectOf(String rawToken) {
  final token = jsonDecode(rawToken) as Map<String, dynamic>;
  final payload = (token['id_token'] as String).split('.')[1];
  final claims =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(payload))))
          as Map<String, dynamic>;
  return claims['sub'] as String?;
}

/// Runs [check] with the session of the first user, up to the moment before
/// [end] begins. The next session ends by [next].
Future<void> _run(
  _End end,
  Future<void> Function(Harness h) check, {
  _End? next,
}) => inFakeTime(() async {
  final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
  final h = Harness(end.scenario(), store: _Store());
  if ([end, next].contains(_byMonitor)) h.sessionMonitor = monitor;
  await h.prepare(end.mode);
  final token =
      jsonDecode((await h.store.get(_secure, key: _token))!)
          as Map<String, dynamic>;
  await h.store.setMany(
    _secure,
    values: {
      _token: jsonEncode({
        ...token,
        'session_state': 'state',
        if (!end.hasRefreshToken) ...{'refresh_token': null, 'expires_in': 65},
      }),
    },
  );
  if (!end.isAtStart) {
    await h.manager.init();
    await wait(const Duration(seconds: 2));
    expect(h.manager.currentUser?.uid, _first);
    h.events.clear();
    h.users.clear();
  }
  await check(h);
  await h.manager.dispose();
  await monitor.close();
}, seconds: 1200);

void main() {
  for (final MapEntry(key: name, value: end) in _ends.entries) {
    group('$name, and the removal does not end:', () {
      test('the user is signed out, and the next one is as usual', () async {
        await _run(end, (h) async {
          final removing = h.slow.removing = Completer();
          await end.begin(h);
          await wait(_limit * 2 + _moment);
          expect(h.signedIn, isFalse);
          expect(h.users.last, isNull);
          expect(h.left, [_first]);

          h.refreshesSecond();
          await h.signInSecond();
          expect((await h.manager.refreshToken())?.uid, _second);
          await h.expectSecond(stored: 'rt-2');
          expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
          await h.expectSecond(stored: 'rt-3');

          // What it deletes of the new session is written again.
          removing.complete();
          await h.settle();
          await h.expectSecond(stored: 'rt-3');
          expect((await h.manager.refreshToken())?.uid, _second);
          expect(h.left, [_first]);
        });
      });

      test('nothing brings the user back', () async {
        await _run(end, (h) async {
          final removing = h.slow.removing = Completer();
          await end.begin(h);
          await wait(_limit * 2 + _moment);
          h.scenario.refresh = Refresh.ok;
          expect(await h.storedRefreshToken(), isNotNull);
          expect(await h.manager.restoreSession(), isNull);
          expect(await h.manager.getAccessToken(), isNull);
          expect(h.signedIn, isFalse);

          removing.complete();
          await h.settle();
          expect(await h.storedRefreshToken(), isNull);
          expect(await h.manager.restoreSession(), isNull);
          expect(h.left, [_first]);
          if (!end.isAtStart) {
            expect(h.users, [null]);
          }
        });
      });

      test('the next sign-in fails in the app, and the one after that '
          'works', () async {
        await _run(end, (h) async {
          final removing = h.slow.removing = Completer();
          await end.begin(h);
          await wait(_limit * 2 + _moment);
          h.manager
            ..overrideRunsLast = true
            ..inOverride = () async => throw StateError('app');
          await expectLater(
            h.signInAsOther().timeout(const Duration(seconds: 20)),
            throwsStateError,
          );
          h.manager.inOverride = null;
          expect(await h.manager.restoreSession(), isNull);

          h.refreshesSecond();
          await h.signInSecond();
          expect((await h.manager.refreshToken())?.uid, _second);
          removing.complete();
          await h.settle();
          await h.expectSecond(stored: 'rt-2');
          expect(h.left, [_first]);
        });
      });

      for (final endsMeanwhile in [false, true]) {
        test(
          'a sign-in that fails keeps whoever has signed in since'
          '${endsMeanwhile ? ', and the removal ends meanwhile' : ''}',
          () async {
            await _run(end, (h) async {
              final removing = h.slow.removing = Completer();
              await end.begin(h);
              await wait(_limit * 2 + _moment);
              h.refreshesSecond();
              await h.signInSecond();
              expect((await h.manager.refreshToken())?.uid, _second);

              h.signInSubject = 'user-3';
              h.manager
                ..overrideRunsLast = true
                ..inOverride = () async {
                  if (endsMeanwhile) removing.complete();
                  await wait(_moment);
                  throw StateError('app');
                };
              await expectLater(h.signInAsOther(), throwsStateError);
              h.manager.inOverride = null;
              await wait(_moment);
              await h.expectSecond(stored: 'rt-2');
              if (!endsMeanwhile) removing.complete();
              await h.settle();
              await h.expectSecond(stored: 'rt-2');
              expect((await h.manager.refreshToken())?.uid, _second);
              expect(h.left, [_first]);
            });
          },
        );
      }
    });
  }

  for (final MapEntry(key: name, value: end) in _endsByManager.entries) {
    test('$name, and the next sign-in is under way when the removal '
        'hangs', () async {
      await _run(end, (h) async {
        h.slow.removing = Completer();
        if (end.isAtStart) {
          _ignore(end.begin(h));
        } else {
          await end.begin(h);
        }
        await wait(_moment * 3);
        if (!end.isAtStart || h.manager.didInit) {
          await wait(_limit);
        }
        await h.signInSecond();
        expect(h.left, [_first]);
      });
    });
  }

  for (final MapEntry(key: name, value: end) in _ends.entries.where(
    (it) => !it.value.isAtStart,
  )) {
    test('$name, and the store takes its time to read the session', () async {
      await _run(end, (h) async {
        final atEvent = <String?>[];
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent) {
            atEvent.add(h.manager.currentUser?.uid);
          }
        });
        h.manager.onForget = () {
          h.slow.readTime = const Duration(seconds: 20);
        };
        await end.begin(h);
        await wait(_moment * 12);
        expect(h.signedIn, isFalse);
        expect(atEvent, [_first]);
        expect(h.left, [_first]);
        h.slow.readTime = Duration.zero;
        final revoked = [...h.revoked];
        await h.signInSecond();
        await h.settle();
        await h.expectSecond(stored: 'rt-pw');
        expect(h.left, [_first]);
        expect(h.revoked, revoked);
      });
    });
  }

  group('a refused refresh, and the app cleans up for a long time:', () {
    for (final end in [_refused, _byMonitor]) {
      final name = identical(end, _refused) ? '' : ' (session monitor)';
      for (final subject in [_first, _second]) {
        test('it signs $subject in meanwhile, who stays$name', () async {
          await _run(end, (h) async {
            h.signInSubject = subject;
            h.manager.inOverride = () async {
              h.manager.inOverride = null;
              expect((await h.signInAsOther())?.uid, subject);
              await wait(const Duration(seconds: 20));
            };
            await end.begin(h);
            await h.settle();
            expect(h.manager.currentUser?.uid, subject);
            expect(h.users.map((user) => user?.uid), [subject]);
            expect(await h.storedRefreshToken(), 'rt-pw');
          });
        });
      }
    }

    test('a session stays that another tab saves after the limit', () async {
      await _run(_refused, (h) async {
        h.manager.inOverride = () => wait(const Duration(seconds: 20));
        await _refused.begin(h);
        await wait(_limit * 2);
        expect(h.signedIn, isFalse);
        await h.saveInAnotherTab(subject: _second);
        await h.settle();
        expect(await h.storedRefreshToken(), 'rt-tab');
        h.refreshesSecond();
        expect((await h.manager.restoreSession())?.uid, _second);
      });
    });

    test('a session that is being loaded does not come back', () async {
      await _run(_refused, (h) async {
        final removing = h.slow.removing = Completer();
        await _refused.begin(h);
        await wait(_moment);
        // By the app, before the manager does it.
        h.manager.dropUser();
        final restored = h.manager.restoreSession();
        await wait(_limit * 2);
        // Also not when the removal ends before that does.
        removing.complete();
        expect(await restored, isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), isNull);
      });
    });
  });

  test('a session stays that another tab saves while the start still looks at '
      'the rejected one', () async {
    await _run(_rejected, (h) async {
      h.slow.readTime = const Duration(seconds: 7);
      await h.manager.init();
      await h.saveInAnotherTab(subject: _second);
      await h.settle();
      expect(await h.storedRefreshToken(), 'rt-tab');
    });
  });

  for (final MapEntry(key: name, value: end) in _ends.entries.where(
    (it) => it.value.isAtStart,
  )) {
    test('$name goes also when each read takes longer than a removal '
        'may', () async {
      await _run(end, (h) async {
        h.slow.readTime = const Duration(seconds: 7);
        await h.manager.init();
        await wait(const Duration(seconds: 60));
        h.slow.readTime = Duration.zero;
        expect(await h.storedRefreshToken(), isNull);
        expect(h.signedIn, isFalse);
        expect(h.left, [_first]);
      });
    });
  }

  test('the check after the start rejects the session, and the app takes its '
      'time after that', () async {
    final end = _ends['a session that the check after the start rejects']!;
    await _run(end, (h) async {
      h.slow.removing = Completer();
      await h.manager.init();
      expect(h.manager.currentUser?.uid, _first);
      h.manager.afterLoad = () => wait(const Duration(seconds: 30));
      // The nonce of the last sign-in can't be removed either.
      await wait(_limit * 2 + _moment);
      expect(h.signedIn, isFalse);
      expect(h.left, [_first]);
      await h.settle();
    });
  });

  test('the start refreshes the session although nothing can be '
      'removed', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(accessTokenExpired: true), store: _Store());
      await h.prepare(OidcInitMode.blockingValidate);
      h.slow.removing = Completer();
      await h.manager.init().timeout(const Duration(seconds: 20));
      expect(h.manager.currentUser?.token.accessToken, 'at-2');
      await h.manager.dispose();
    });
  });

  for (final hangs in [false, true]) {
    test(
      'a session expires while the app gets new tokens for it, which stay'
      '${hangs ? ' although the removal does not end in time' : ''}',
      () async {
        await _run(_expired, (h) async {
          final removing = h.slow.removing = Completer();
          if (!hangs) removing.complete();
          h
            ..rotating = true
            ..refreshGate = Completer();
          await wait(const Duration(seconds: 50));
          final refreshed = h.manager.refreshToken(
            overrideRefreshToken: 'rt-app',
          );
          await _expired.begin(h);
          expect(h.signedIn, isFalse);
          h.refreshGate!.complete();
          h.refreshGate = null;
          expect((await refreshed)?.token.accessToken, 'at-2');
          expect((await h.manager.refreshToken())?.uid, _first);
          if (hangs) removing.complete();
          await h.settle();
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          expect(await h.storedRefreshToken(), 'rt-3');
          expect((await h.manager.refreshToken())?.uid, _first);
        });
      },
    );
  }

  test('a session expires, the app gets new tokens for it and signs out, and '
      'then the first removal fails', () async {
    await _run(_expired, (h) async {
      final removing = h.slow.removing = Completer();
      h
        ..rotating = true
        ..refreshGate = Completer();
      await wait(const Duration(seconds: 50));
      final refreshed = h.manager.refreshToken(overrideRefreshToken: 'rt-app');
      await _expired.begin(h);
      h.refreshGate!.complete();
      h.refreshGate = null;
      expect((await refreshed)?.uid, _first);

      final signingOut = h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      await wait(_limit * 2);
      expect(h.signedIn, isFalse);
      removing.completeError(StateError('remove'));
      await wait(_moment);
      expect(await h.storedSubject, _first);
      expect(await h.manager.restoreSession(), isNull);
      expect(h.signedIn, isFalse);
      signingOut.complete();
      await h.settle();
      await h.expectNobody();
    });
  });

  for (final isDisposed in [false, true]) {
    test('a refresh of the next user brings only a new refresh token, which is '
        'saved again${isDisposed ? ' after dispose()' : ''}', () async {
      await _run(_ends['forgetUser()']!, (h) async {
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        h
          ..rotating = true
          ..scenario.refresh = Refresh.forgedSigner;
        _ignore(h.manager.refreshToken());
        await h.settle();
        final rotated = await h.storedRefreshToken();
        expect(rotated, isNot('rt-pw'));
        if (isDisposed) await h.manager.dispose();
        removing.complete();
        await h.settle();
        expect(await h.storedSubject, _second);
        expect(await h.storedRefreshToken(), rotated);
      });
    });
  }

  test('after a refused refresh, the app saves the user again', () async {
    await _run(_refused, (h) async {
      final user = h.manager.currentUser!;
      h.slow.removing = Completer();
      await _refused.begin(h);
      await wait(_limit * 2);
      expect(h.signedIn, isFalse);
      expect(
        await h.manager.validateAndSaveUser(
          user: user,
          metadata: h.manager.discoveryDocument,
        ),
        isNull,
      );
      expect(h.signedIn, isFalse);
    });
  });

  test('a user whom the app itself saves during a sign-out does not stay '
      'stored', () async {
    await _run(_refused, (h) async {
      final removing = h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      await wait(_moment);
      await h.manager.saveUser(
        await OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: clock.now().toUtc(),
            idToken: h.idToken(signingKey, claims: {'sub': _second}),
            accessToken: 'at-app',
          ),
        ),
      );
      expect(await h.storedSubject, _second);
      removing.complete();
      await h.settle();
      expect(await h.storedRefreshToken(), isNull);
    });
  });

  test('a refresh that a sign-out ends returns the same person, who has signed '
      'in again', () async {
    await _run(_expired, (h) async {
      h
        ..refreshGate = Completer()
        ..signInSubject = _first;
      final refreshed = h.manager.refreshToken(overrideRefreshToken: 'rt-app');
      await wait(_moment);
      h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      await wait(_moment);
      await h.signInAsOther();
      h.refreshGate!.complete();
      expect((await refreshed)?.token.accessToken, 'at-pw');
    });
  });

  for (final hangs in [false, true]) {
    test('a refused refresh finds a session of another tab that the app does '
        'not accept${hangs ? ', whose removal does not end' : ''}', () async {
      final end = _End(
        _refused.begin,
        scenario: () => Scenario(
          refresh: Refresh.invalidGrant,
          isLoadedTokenAcceptable: (user, _) =>
              user.token.accessToken == 'at-tab' ? false : null,
        ),
      );
      await _run(end, (h) async {
        h.refreshGate = Completer();
        final refreshed = h.manager.refreshToken().then<Object?>(
          (user) => user,
          onError: (Object e) => e,
        );
        await wait(_moment);
        await h.saveInAnotherTab();
        if (hangs) h.slow.removing = Completer();
        h.refreshGate!.complete();
        expect(await refreshed, isA<OidcException>());
        expect(h.signedIn, isFalse);
        expect(h.left, [_first]);
        expect(
          h.events.whereType<OidcTokenRefreshFailedEvent>(),
          hasLength(1),
        );
      });
    });
  }

  test(
    'two removals do not end, and each deletes the newest session',
    () async {
      await _run(_refused, (h) async {
        final first = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        final second = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        h.signInSubject = 'user-3';
        expect((await h.signInAsOther())?.uid, 'user-3');
        for (final removing in [first, second]) {
          removing.complete();
          await h.settle();
          expect(await h.storedSubject, 'user-3');
        }
        expect(h.manager.currentUser?.uid, 'user-3');
        expect(h.left, [_first, _second]);
      });
    },
  );

  group('the session of the next user ends too, while the removal does not '
      'end:', () {
    for (final MapEntry(key: firstName, value: first)
        in _endsWhileRunning.entries) {
      for (final MapEntry(key: lastName, value: last)
          in _endsWhileRunning.entries) {
        for (final order in _Order.values) {
          test('$firstName, then $lastName, and ${order.text}', () async {
            await _run(first, next: last, (h) async {
              final removingFirst = h.slow.removing = Completer();
              await first.begin(h);
              await wait(_limit * 2 + _moment);
              await h.signInSecondDuring(last);
              final removingLast = h.slow.removing = Completer();
              await last.begin(h);
              await wait(_limit * 2 + _moment);
              expect(h.signedIn, isFalse);
              for (final it in order.of(removingFirst, removingLast)) {
                it.complete();
                await h.settle();
              }
              expect(h.left, [_first, _second]);
              await h.expectNobody();
            });
          });
        }
      }
    }

    for (final MapEntry(:key, value: end) in _endsWhileRunning.entries) {
      for (final order in _Order.values) {
        test('forgetUser(), then $key, and ${order.text}, but not the one of '
            'whoever signs in after that', () async {
          await _run(_ends['forgetUser()']!, next: end, (h) async {
            final removingFirst = h.slow.removing = Completer();
            _ignore(h.manager.forgetUser());
            await wait(_limit * 2);
            await h.signInSecondDuring(end);
            final removingLast = h.slow.removing = Completer();
            await end.begin(h);
            await wait(_limit * 2 + _moment);
            h.signInSubject = 'user-3';
            expect((await h.signInAsOther())?.uid, 'user-3');
            for (final it in order.of(removingFirst, removingLast)) {
              it.complete();
              await h.settle();
              expect(await h.storedSubject, 'user-3');
            }
            expect(h.manager.currentUser?.uid, 'user-3');
            h.slow.removing = null;
            await h.restart(OidcInitMode.blockingValidate);
            expect(h.manager.currentUser?.uid, 'user-3');
          });
        });
      }
    }

    test('a refused refresh, and the store still reads that session when the '
        'removal ends', () async {
      await _run(_refused, (h) async {
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        h.manager.onForget = () {
          h.slow.readTime = const Duration(seconds: 20);
        };
        await _refused.begin(h);
        await wait(_moment);
        h.slow.readTime = Duration.zero;
        await wait(_limit + _moment);
        expect(h.signedIn, isFalse);
        removing.complete();
        await wait(_moment);
        await h.expectNobody();
      });
    });

    test('a start-up check rejects it', () async {
      final end = _End(
        (_) async {},
        scenario: () => Scenario(
          isLoadedTokenAcceptable: (user, _) =>
              user.token.accessToken == 'at-pw' ? false : null,
        ),
      );
      await _run(end, (h) async {
        final removingFirst = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        h.manager.dropUser();
        h.slow.removing = null;
        expect(await h.manager.restoreSession(), isNull);
        expect(await h.storedSubject, isNull);
        removingFirst.complete();
        await h.settle();
        await h.expectNobody();
      });
    });
  });

  group('on the web, another tab saves a session instead of the new one, while '
      'the removal does not end, and this tab', () {
    for (final isRefused in [false, true]) {
      final name = isRefused ? ' (after a refused refresh)' : '';

      /// Another tab signs the third user in, and a refresh here finds that
      /// session. [check] runs once the removal has ended.
      Future<void> run(
        Scenario scenario,
        Future<void> Function(Harness h) check,
      ) => _run(_End((_) async {}, scenario: () => scenario), (h) async {
        h.manager.web = true;
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        Future<void> save() => h.saveInAnotherTab(subject: 'user-3');
        if (isRefused) {
          h.scenario.refresh = Refresh.invalidGrant;
          h.onRequest = (request) async {
            if (request.url.path == '/token') await save();
          };
        } else {
          await save();
        }
        _ignore(h.manager.refreshToken());
        await wait(_limit * 2);
        h.onRequest = null;
        expect(h.manager.currentUser?.uid, isNot(_second));
        removing.complete();
        await h.settle();
        await check(h);
      });

      bool? notThatOfTheTab(OidcUser user, List<Exception> _) =>
          user.token.accessToken == 'at-tab' ? false : null;

      test('goes on with it, and it stays$name', () async {
        await run(Scenario(), (h) async {
          expect(h.manager.currentUser?.uid, 'user-3');
          expect(await h.storedSubject, 'user-3');
          expect(await h.storedRefreshToken(), 'rt-tab');
        });
      });

      test('keeps it without using it, and it stays$name', () async {
        await run(
          Scenario(
            isLoadedTokenAcceptable: notThatOfTheTab,
            shouldRemoveInvalidToken: (_, _) => false,
          ),
          (h) async {
            expect(h.signedIn, isFalse);
            expect(await h.storedSubject, 'user-3');
          },
        );
      });

      test('does not accept it, and nobody comes back$name', () async {
        await run(
          Scenario(isLoadedTokenAcceptable: notThatOfTheTab),
          (h) => h.expectNobody(),
        );
      });
    }

    for (final (name, signOut, atProvider) in [
      ('forgetUser()', (Harness h) => h.manager.forgetUser(), false),
      ('logout()', (Harness h) => h.manager.logout(), true),
    ]) {
      test('keeps it without using it, until $name ends it', () async {
        final end = _End(
          (_) async {},
          scenario: () => Scenario(
            isLoadedTokenAcceptable: (user, _) =>
                user.token.accessToken == 'at-tab' ? false : null,
            shouldRemoveInvalidToken: (_, _) => false,
          ),
        );
        await _run(end, (h) async {
          h.manager.web = true;
          final removing = h.slow.removing = Completer();
          _ignore(h.manager.forgetUser());
          await wait(_limit * 2);
          await h.signInSecond();
          await h.saveInAnotherTab(subject: 'user-3');
          _ignore(h.manager.refreshToken());
          await wait(_limit * 2);
          expect(h.signedIn, isFalse);
          expect(await h.storedSubject, 'user-3');
          h.events.clear();
          h.revoked.clear();

          // Only the first removal still hangs.
          h.slow.removing = null;
          await signOut(h);
          expect(h.left, ['user-3']);
          expect(h.revoked, atProvider ? ['rt-tab', 'at-tab'] : isEmpty);
          expect(h.endSessions, hasLength(atProvider ? 1 : 0));
          removing.complete();
          await h.settle();
          await h.expectNobody();
        });
      });
    }
  });

  test(
    'restoreSession() still reads the store when the next user signs in, who '
    'stays',
    () async {
      await _run(_refused, (h) async {
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        h.slow.readTime = _moment * 3;
        _ignore(h.manager.restoreSession());
        await wait(_moment);
        h.slow.readTime = Duration.zero;
        await h.signInSecond();
        await wait(_moment * 5);
        removing.complete();
        await h.settle();
        await h.expectSecond(stored: 'rt-pw');
        expect(h.left, [_first]);
      });
    },
  );

  test(
    'a refused refresh, and the app loads the session of another tab while it '
    'cleans up, which stays',
    () async {
      await _run(_refused, (h) async {
        h.manager.web = true;
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        await h.signInSecond();
        h.manager.onForget = () async {
          h.manager.onForget = null;
          await h.saveInAnotherTab(subject: 'user-3');
          await h.manager.loadCachedTokens(forceRebuild: true);
        };
        await _refused.begin(h);
        await wait(_limit * 2);
        expect(h.manager.currentUser?.uid, 'user-3');
        removing.complete();
        await h.settle();
        expect(h.manager.currentUser?.uid, 'user-3');
        expect(await h.storedSubject, 'user-3');
      });
    },
  );

  for (final (name, signOut) in <(String, Future<void> Function(Harness h))>[
    ('forgetUser()', (h) => h.manager.forgetUser()),
    ('logout()', (h) => h.manager.logout()),
  ]) {
    test('$name returns once the store has answered', () async {
      await _run(_refused, (h) async {
        final removing = h.slow.removing = Completer();
        var hasReturned = false;
        final signedOut = signOut(h).then((_) => hasReturned = true);
        await wait(_limit * 4);
        expect(h.signedIn, isFalse);
        expect(hasReturned, isFalse);
        removing.complete();
        await signedOut;
        expect(await h.storedSubject, isNull);
      });
    });
  }

  for (final mode in OidcInitMode.values) {
    test('init() ends when a sign-out has come back by redirect and the '
        'removal does not end (${mode.name})', () async {
      final end = _End((_) async {}, mode: mode, isAtStart: true);
      await _run(end, (h) async {
        await h.storeReturnedSignOut();
        final removing = h.slow.removing = Completer();
        // What the sign-out has stored itself can't be removed either.
        await h.manager.init().timeout(_limit * 2 + _moment);
        expect(h.signedIn, isFalse);
        expect(h.left, [_first]);
        // Nothing of the sign-out is left for the next start.
        expect(await h.store.getStatesWithResponses(), isEmpty);

        h.refreshesSecond();
        await h.signInSecond();
        expect((await h.manager.refreshToken())?.uid, _second);
        removing.complete();
        await h.settle();
        await h.expectSecond(stored: 'rt-2');
        expect(h.left, [_first]);
      });
    });
  }

  test('a sign-out that has come back by redirect waits for the app, however '
      'long it takes to clean up', () async {
    final end = _End((_) async {}, isAtStart: true);
    await _run(end, (h) async {
      await h.storeReturnedSignOut();
      h.manager.onForget = () => wait(_limit * 3);
      await h.manager.init();
      await h.expectNobody();
    });
  });

  test('a removal that ends in time ends nothing later', () async {
    await _run(_refused, (h) async {
      await h.manager.forgetUser();
      // By the app itself, so nothing tells this session from the one before.
      final user = await OidcUser.fromIdToken(
        token: OidcToken(
          creationTime: clock.now().toUtc(),
          idToken: h.idToken(signingKey, claims: {'sub': _second}),
          accessToken: 'at-app',
          refreshToken: 'rt-app',
          tokenType: 'Bearer',
          expiresIn: const Duration(hours: 1),
        ),
      );
      await h.manager.validateAndSaveUser(
        user: user,
        metadata: h.manager.discoveryDocument,
      );
      await wait(_limit * 2);
      h.refreshesSecond();
      expect((await h.manager.refreshToken())?.uid, _second);
      await h.expectSecond(stored: 'rt-2');
    });
  });

  for (final hangs in [false, true]) {
    test(
      'on the web, a sign-out in another tab ends a session that was saved '
      '${hangs ? 'during a removal that is over' : 'after a removal'}',
      () async {
        await _run(_refused, (h) async {
          h.manager.web = true;
          final removing = Completer<void>();
          if (hangs) h.slow.removing = removing;
          _ignore(h.manager.forgetUser());
          await wait(_limit * 2);
          h.refreshesSecond();
          await h.signInSecond();
          removing.complete();
          await h.settle();
          await h.expectSecond(stored: 'rt-pw');
          await h.slow.deleteSession();
          expect(await h.manager.refreshToken(), isNull);
          await h.settle();
          expect(h.left, [_first, _second]);
          await h.expectNobody();
        });
      },
    );
  }

  test('the removal deletes the new session while its refresh waits for the '
      'user info', () async {
    await _run(_End((_) async {}, scenario: _withUserInfo), (h) async {
      final removing = h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      await wait(_limit * 2);
      // The user info for the new access token is of the first user.
      h.signInSubject = _first;
      expect((await h.signInAsOther())?.uid, _first);
      final gate = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/userinfo') await gate.future;
      };
      final refreshed = h.manager.refreshToken();
      await wait(_moment);
      expect(await h.storedRefreshToken(), 'rt-2');
      removing.complete();
      await wait(_moment);
      // The app may end now, and the refresh token before that is used up.
      expect(await h.storedRefreshToken(), 'rt-2');
      gate.complete();
      expect((await refreshed)?.token.accessToken, 'at-2');
      expect(await h.storedRefreshToken(), 'rt-2');
    });
  });

  test(
    'a removal ends while the next sign-in is written, which fails',
    () async {
      await _run(_refused, (h) async {
        final removing = h.slow.removing = Completer();
        _ignore(h.manager.forgetUser());
        await wait(_limit * 2);
        h.slow.writeTime = _moment * 3;
        h.manager
          ..overrideRunsLast = true
          ..inOverride = () async => throw StateError('app');
        final signingIn = expectLater(h.signInAsOther(), throwsStateError);
        await wait(_moment);
        removing.complete();
        await signingIn;
        await h.settle();
        expect(await h.storedRefreshToken(), isNull);
        expect(h.signedIn, isFalse);
      });
    },
  );

  test('a session is not loaded by what began before the limit', () async {
    await _run(_refused, (h) async {
      h.slow.removing = Completer();
      await _refused.begin(h);
      await wait(_moment);
      h.manager.dropUser();
      h.slow.otherReadTime = _limit * 2;
      expect(await h.manager.restoreSession(), isNull);
      expect(h.signedIn, isFalse);
    });
  });

  test('dispose() while the removal does not end', () async {
    await _run(_refused, (h) async {
      final removing = h.slow.removing = Completer();
      await _refused.begin(h);
      await wait(_moment);
      final manager = h.manager;
      await manager.dispose();
      await wait(_limit * 2);
      removing.complete();
      await h.settle();
      expect(await h.storedRefreshToken(), isNull);
    });
  });

  test('restoreSession() during a sign-out that has just begun', () async {
    await _run(_refused, (h) async {
      h.scenario.refresh = Refresh.ok;
      h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      await wait(_moment);
      h.manager.dropUser();
      expect(await h.manager.restoreSession(), isNull);
      expect(h.signedIn, isFalse);
    });
  });

  test('nobody is signed in, and the next one signs in while a sign-out still '
      'reads the store', () async {
    await _run(_refused, (h) async {
      h.manager.dropUser();
      h.slow.readTime = _moment * 3;
      _ignore(h.manager.forgetUser());
      await wait(_moment);
      h.slow.readTime = Duration.zero;
      h.refreshesSecond();
      await h.signInSecond();
      await h.settle();
      expect(h.left, isNot(contains(_second)));
      await h.expectSecond(stored: 'rt-pw');
    });
  });

  test('a sign-out during a sign-in can not delete anything, and the sign-in '
      'fails', () async {
    await _run(_refused, (h) async {
      h.manager
        ..overrideRunsLast = true
        ..inOverride = () async {
          h.slow.failsToRemove = true;
          _ignore(h.manager.forgetUser());
          await wait(_moment);
          h.slow.failsToRemove = false;
          throw StateError('app');
        };
      await expectLater(h.signInAsOther(), throwsStateError);
      await h.settle();
      expect(h.signedIn, isFalse);
      // The first user has signed out, and doesn't come back with the next
      // start.
      expect(await h.storedRefreshToken(), isNull);
    });
  });

  test('a sign-out during the write of a sign-in, and what that wrote can not '
      'be removed', () async {
    await _run(_refused, (h) async {
      h.slow.writeTime = const Duration(seconds: 3);
      final signingIn = h.signInAsOther();
      await wait(_moment);
      final removing = h.slow.removing = Completer();
      _ignore(h.manager.forgetUser());
      expect(await signingIn.timeout(const Duration(seconds: 20)), isNull);
      h.slow.writeTime = Duration.zero;
      expect(h.signedIn, isFalse);
      await wait(_moment);
      // The next sign-in brings the same tokens.
      expect(h.revoked, containsAll(<String>['rt-pw', 'at-pw']));
      h.revoked.clear();

      await h.signInSecond();
      removing.complete();
      await h.settle();
      await h.expectSecond(stored: 'rt-pw');
    });
  });

  test('on the web, a refresh during the removal is not taken for a sign-out '
      'in another tab', () async {
    await _run(_refused, (h) async {
      h.manager.web = true;
      final removing = h.slow.removing = Completer();
      await _refused.begin(h);
      await wait(_limit * 2);
      h.refreshesSecond();
      await h.signInSecond();
      h.slow.readTime = _moment;
      removing.complete();
      await Future<void>.value();
      expect((await h.manager.refreshToken())?.uid, _second);
      await h.settle();
      await h.expectSecond(stored: 'rt-2');
      expect(h.left, [_first]);
    });
  });

  test('on the web, the removal deletes the new session and says '
      'nothing', () async {
    await _run(_refused, (h) async {
      h.manager.web = true;
      h.slow.removing = Completer();
      await _refused.begin(h);
      await wait(_limit * 2);
      h.refreshesSecond();
      await h.signInSecond();
      await h.slow.deleteSession();
      expect((await h.manager.refreshToken())?.uid, _second);
      await h.expectSecond(stored: 'rt-2');
    });
  });

  test('on the web, a sign-out in another tab ends the new session after a '
      'sign-out that took its time to read the store', () async {
    await _run(_refused, (h) async {
      h.manager.web = true;
      h.slow.readTime = _limit * 2;
      _ignore(h.manager.forgetUser());
      await wait(_moment);
      h.slow.readTime = Duration.zero;
      h.refreshesSecond();
      await h.signInSecond();
      await h.settle();
      await h.expectSecond(stored: 'rt-pw');
      await h.slow.deleteSession();
      expect(await h.manager.refreshToken(), isNull);
      expect(h.signedIn, isFalse);
      expect(h.sentRefreshTokens, isNot(contains('rt-pw')));
    });
  });

  group('the app is asked to save a user', () {
    for (final (name, signOut) in <(String, Future<void> Function(Harness h))>[
      ('forgetUser()', (h) => h.manager.forgetUser()),
      ('logout()', (h) => h.manager.logout()),
    ]) {
      test('not after a $name while the sign-in was under way', () async {
        await _run(_End((_) async {}, scenario: _withUserInfo), (h) async {
          final gate = Completer<void>();
          h.onRequest = (request) async {
            if (request.url.path == '/userinfo') await gate.future;
          };
          h.manager.saves.clear();
          final signingIn = h.signInAsOther();
          await wait(_moment);
          await signOut(h);
          gate.complete();
          expect(await signingIn, isNull);
          await h.settle();
          expect(h.manager.saves, isEmpty);
          expect(h.revoked, containsAll(<String>['rt-pw', 'at-pw']));
        });
      });
    }

    test('also after dispose(), which ends no session', () async {
      await inFakeTime(() async {
        final h = Harness(_withUserInfo(), store: _Store());
        await h.start(OidcInitMode.blockingValidate);
        final gate = Completer<void>();
        h.onRequest = (request) async {
          if (request.url.path == '/userinfo') await gate.future;
        };
        h.manager.saves.clear();
        final manager = h.manager;
        _ignore(manager.refreshToken());
        await wait(_moment);
        final disposed = manager.dispose();
        gate.complete();
        await disposed;
        await h.settle();
        expect(manager.saves, [_first]);
      });
    });
  });

  for (final (what, accessToken, refreshToken) in [
    ('access token', 'at-tab', 'rt'),
    ('refresh token', 'at', 'rt-tab'),
  ]) {
    test('forgetUser() can not delete the session, and another tab saves one '
        'with a new $what, which ends later', () async {
      await _run(_refused, (h) async {
        h.slow.failsToRemove = true;
        await expectLater(h.manager.forgetUser(), throwsStateError);
        expect(h.left, [_first]);
        await h.saveInAnotherTab(
          token: OidcToken(
            creationTime: clock.now().toUtc(),
            idToken: await h.storedIdToken(),
            accessToken: accessToken,
            refreshToken: refreshToken,
            tokenType: 'Bearer',
            expiresIn: const Duration(hours: 1),
          ),
        );
        h.slow.failsToRemove = false;
        await h.signInSecond();
        expect(h.left, [_first, _first]);
      });
    });
  }
}

Scenario _withUserInfo() => Scenario(userInfo: UserInfo.ok, httpTimeout: null);
