// The provider asks for a logout by loading a page of the app. The page passes
// the request to the running app, and stores it for the next start. Both ways
// follow the same rule: a request about the session deletes it from the store,
// whether or not somebody is signed in, and one about another session doesn't.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;

/// A store whose secure values can't be read or removed for a while.
class _Store extends OidcMemoryStore {
  bool readFails = false;
  bool removeFails = false;

  /// Whether the logout request can't be read.
  bool requestFails = false;

  /// Whether the logout request can't be removed.
  bool requestStays = false;

  /// What reading or removing secure values waits for.
  Completer<void>? readGate;
  Completer<void>? removeGate;

  /// What removing the logout request waits for.
  Completer<void>? requestGate;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) await readGate?.future;
    if (namespace == _secure && readFails) throw StateError('read');
    if (namespace == OidcStoreNamespace.request && requestFails) {
      throw StateError('read');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) await removeGate?.future;
    if (namespace == OidcStoreNamespace.request) await requestGate?.future;
    if (namespace == _secure && removeFails) throw StateError('remove');
    if (namespace == OidcStoreNamespace.request && requestStays) {
      throw StateError('remove $_marker');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Part of every request that no manager can use, and of a store's error.
const _marker = 'secretmarker7f3a';

final Uri _logoutUri = Uri.parse('app://fcl?requestType=front-channel-logout');

class _Setup {
  _Setup(
    this.mode, {
    String? id,
    Uri? logoutUri,
    bool hasLogoutUri = true,
    Scenario? scenario,
  }) : h = Harness(
         scenario ?? Scenario(storedClaims: {'sid': 'sid-1'}),
         store: _Store(),
         managerId: id,
         frontChannelLogoutUri: hasLogoutUri ? logoutUri ?? _logoutUri : null,
       );

  final OidcInitMode mode;
  final Harness h;

  _Store get store => h.store as _Store;
  TestManager get manager => h.manager;

  /// The parameters of a request that names the stored session.
  Map<String, String> get named => {'iss': h.issuer, 'sid': 'sid-1'};

  /// Stores a request to [address], as the redirect page does.
  Future<void> storeRequest(Map<String, String> parameters, {Uri? address}) {
    final uri = address ?? _logoutUri;
    return store.setCurrentFrontChannelLogoutRequest(
      '${uri.replace(
        queryParameters: {...uri.queryParameters, ...parameters},
      )}',
    );
  }

  /// Starts a sign-in in the same tab and stores its answer, as the redirect
  /// page does. Its ID token will have [claims]. Returns its state.
  Future<String> comeBack(Map<String, dynamic> claims) async {
    late OidcAuthorizeRequest sent;
    manager.onAuthorize = (request) {
      sent = request;
      throw const OidcException('the page is gone');
    };
    await expectLater(
      manager.loginAuthorizationCodeFlow(),
      throwsA(isA<OidcException>()),
    );
    h
      ..codeNonce = sent.nonce
      ..codeClaims = claims;
    await store.setStateResponseData(
      state: sent.state!,
      stateData: 'app://cb?state=${sent.state}&code=code',
    );
    return sent.state!;
  }

  /// The browser of a sign-in answers with a JWT, for the session [sid]. The
  /// provider has changed its key since the manager last asked for it.
  void answerWithJwt({required String sid}) {
    h
      ..signInSigner = rotatedKey
      ..signInClaims = {'sid': sid}
      ..scenario.keys = Keys.rotated;
    manager.onRedirect = (request) {
      manager.nonce = request.nonce;
      final jwt = h.idToken(
        rotatedKey,
        claims: {'code': 'code', 'state': request.state},
      );
      return Uri.parse('app://cb').replace(queryParameters: {'response': jwt});
    };
  }

  /// Passes a request to the running app, as the redirect page does.
  void send(Map<String, String> parameters) => manager.logoutRequests.add(
    OidcFrontChannelLogoutIncomingRequest.fromJson({
      ..._logoutUri.queryParameters,
      ...parameters,
    }),
  );

  Future<bool> get requestWaits async =>
      await store.getCurrentFrontChannelLogoutRequest() != null;

  /// Starts the app again and forgets what happened before.
  Future<void> restart({bool settle = true}) {
    h.events.clear();
    h.users.clear();
    h.requests.clear();
    return h.restart(mode, settle: settle);
  }

  /// The same user signs in once more.
  Future<void> signInAgain() async {
    h.signInSubject = 'user-1';
    expect(await h.signInAsOther(), isNotNull);
  }

  List<OidcPreLogoutEvent> get logouts =>
      h.events.whereType<OidcPreLogoutEvent>().toList();
}

void _test(
  String name,
  Future<void> Function(_Setup s) body, {
  _Setup Function(OidcInitMode mode) setup = _Setup.new,
}) {
  for (final mode in OidcInitMode.values) {
    test(
      '$name, ${mode.name}',
      () => inFakeTime(() async {
        final s = setup(mode);
        await s.h.start(mode);
        await body(s);
        await s.manager.dispose();
      }, seconds: 2000),
    );
  }
}

void main() {
  /// What a request about the stored session may name.
  final matching = <String, Map<String, String> Function(_Setup s)>{
    'the issuer and the session': (s) => s.named,
    'only the issuer': (s) => {'iss': s.h.issuer},
    'only the session': (s) => {'sid': 'sid-1'},
    'neither': (s) => {},
  };
  final others = <String, Map<String, String> Function(_Setup s)>{
    'another issuer': (s) => {...s.named, 'iss': 'https://other.example.com'},
    'another session': (s) => {...s.named, 'sid': 'sid-2'},
  };

  group('a request that arrived while the app was closed', () {
    for (final MapEntry(key: name, value: parameters) in matching.entries) {
      _test('deletes the stored session when it names $name', (s) async {
        await s.storeRequest(parameters(s));
        await s.restart();

        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        expect(await s.requestWaits, isFalse);
        final event = s.logouts.single;
        expect(event.currentUser, isNull);
        expect(event.unverifiedSubject, 'user-1');
        expect('${event.unverifiedIssuer}', s.h.issuer);
        // Nobody was signed in for a moment, and nothing was sent.
        expect(s.h.users.nonNulls, isEmpty);
        expect(s.h.revoked, isEmpty);
        expect(s.h.requests, isEmpty);

        await s.restart();
        expect(s.h.signedIn, isFalse);
      });
    }

    for (final MapEntry(key: name, value: parameters) in others.entries) {
      _test('is dropped when it names $name', (s) async {
        await s.storeRequest(parameters(s));
        await s.restart();

        expect(s.manager.currentUser?.uid, 'user-1');
        expect(await s.requestWaits, isFalse);
        expect(s.logouts, isEmpty);
        expect(s.manager.forgets, 0);
      });
    }

    _test('is dropped when nothing is stored', (s) async {
      await s.manager.forgetUser();
      await s.storeRequest(s.named);
      await s.restart();

      expect(await s.requestWaits, isFalse);
      expect(s.logouts, isEmpty);
      expect(s.manager.forgets, 0);
    });

    _test(
      'is ignored by an app without a front-channel logout address',
      setup: (mode) => _Setup(mode, hasLogoutUri: false),
      (s) async {
        for (final parameters in [s.named, <String, String>{}]) {
          await s.storeRequest(parameters);
          await s.restart();
          expect(s.manager.currentUser?.uid, 'user-1');
          // Another manager may have the address.
          expect(await s.requestWaits, isTrue);
        }
      },
    );

    _test("doesn't hold the start up when a removal never ends", (s) async {
      for (final parameters in [s.named, <String, String>{}]) {
        await s.storeRequest(parameters);
        s.store.removeGate = Completer();
        final watch = clock.stopwatch()..start();
        await s.restart(settle: false);
        expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
        expect(s.h.signedIn, isFalse);
        // Nor is it taken for done by whoever tries again meanwhile.
        expect(await s.manager.restoreSession(), isNull);
        expect(await s.requestWaits, isTrue);
        s.store.removeGate = null;
      }

      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('leaves a sign-in alone when its removal ends late', (s) async {
      await s.storeRequest({});
      final gate = s.store.removeGate = Completer();
      await s.restart();
      expect(s.h.signedIn, isFalse);

      s.store.removeGate = null;
      await s.signInAgain();
      gate.complete();
      await s.h.settle();
      expect(s.h.signedIn, isTrue);
      expect(await s.h.storedRefreshToken(), 'rt-pw');
    });

    _test("doesn't hold the start up when it is never removed", (s) async {
      await s.storeRequest({'iss': 'https://other.example.com'});
      s.store.requestGate = Completer();
      await s.restart();
      expect(s.manager.currentUser?.uid, 'user-1');
    });

    _test("isn't mixed up with a newer one", (s) async {
      await s.storeRequest({'iss': 'https://other.example.com'});
      final gate = s.store.readGate = Completer();
      final started = s.restart();
      await Future<void>.delayed(const Duration(seconds: 1));
      s.store
        ..readGate = null
        ..removeFails = true;
      await s.storeRequest({});
      s.send({});
      await Future<void>.delayed(const Duration(seconds: 1));
      gate.complete();
      await started;
      expect(s.h.signedIn, isFalse);
      expect(await s.requestWaits, isTrue);

      s.store.removeFails = false;
      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test("doesn't stop a sign-in that has come back since", (s) async {
      await s.storeRequest(s.named);
      await s.comeBack({'sub': 'user-2', 'sid': 'sid-2'});
      await s.restart();

      expect(s.manager.currentUser?.uid, 'user-2');
      expect(await s.h.storedRefreshToken(), 'rt-code');
      expect(await s.requestWaits, isFalse);
    });

    _test('waits when the stored session cannot be read', (s) async {
      await s.storeRequest(s.named);
      s.store.readFails = true;
      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.requestWaits, isTrue);
      expect(s.h.kept, [OidcStoredSessionKeptReason.storeUnavailable]);

      s.store.readFails = false;
      expect(await s.manager.restoreSession(), isNull);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
      expect(s.manager.keptSession, isNull);
    });

    _test('deletes a session it need not read', (s) async {
      await s.storeRequest({});
      s.store.readFails = true;
      await s.restart();
      s.store.readFails = false;
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('waits when the stored session cannot be deleted', (s) async {
      await s.storeRequest(s.named);
      s.store.removeFails = true;
      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(s.h.users.nonNulls, isEmpty);
      expect(await s.requestWaits, isTrue);

      expect(await s.manager.restoreSession(), isNull);
      expect(await s.requestWaits, isTrue);

      s.store.removeFails = false;
      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('waits when the manager is disposed meanwhile', (s) async {
      await s.storeRequest(s.named);
      final gate = Completer<void>();
      final started = s.h.restart(
        s.mode,
        beforeInit: () => s.manager.onForget = () => gate.future,
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      await s.manager.dispose();
      gate.complete();
      await started;
      expect(await s.requestWaits, isTrue);

      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('leaves a session that another tab saves meanwhile', (s) async {
      await s.storeRequest(s.named);
      await s.h.restart(
        s.mode,
        beforeInit: () =>
            s.manager.onForget = () => s.h.saveInAnotherTab(subject: 'user-3'),
      );
      expect(s.manager.currentUser?.uid, 'user-3');
      expect(await s.requestWaits, isFalse);
    });

    _test("doesn't stop the start when it cannot be read", (s) async {
      await s.storeRequest({});
      s.store.requestFails = true;
      await s.restart();
      expect(s.manager.currentUser?.uid, 'user-1');
    });

    _test('is dropped by a sign-in', (s) async {
      await s.storeRequest({});
      await s.signInAgain();
      await s.h.settle();
      expect(await s.requestWaits, isFalse);

      await s.restart();
      expect(s.manager.currentUser?.uid, 'user-1');
    });
  });

  group('a stored request that no manager can use', () {
    const link = 'app://fcl?requestType=front-channel-logout';
    const unusable = {
      'a query that cannot be decoded': '$link&x=$_marker&sid=%FF',
      'an issuer that is no URI': '$link&iss=http://[$_marker',
      'no URI': 'http://[$_marker',
      'two request types': '$link&x=$_marker&requestType=other',
      'another request type': 'app://fcl?requestType=other&x=$_marker',
    };
    for (final MapEntry(key: name, value: request) in unusable.entries) {
      for (final stays in [false, true]) {
        _test('with $name is ignored and ${stays ? 'stays' : 'removed'}', (
          s,
        ) async {
          final logs = <LogRecord>[];
          final level = Logger.root.level;
          Logger.root.level = Level.ALL;
          final subscription = Logger.root.onRecord.listen(logs.add);
          addTearDown(() async {
            await subscription.cancel();
            Logger.root.level = level;
          });
          await s.store.setCurrentFrontChannelLogoutRequest(request);
          s.store.requestStays = stays;

          for (var start = 0; start < 2; start++) {
            await s.restart(settle: false);
            expect(s.manager.currentUser?.uid, 'user-1');
            if (s.mode == OidcInitMode.cacheFirst) {
              expect(s.h.requests, isEmpty);
            }
            await s.h.settle();
          }
          expect(await s.requestWaits, stays);
          expect(
            logs.map((it) => it.message),
            contains(contains('unusable stored')),
          );
          for (final it in logs) {
            expect(
              '${it.message} ${it.error} ${it.stackTrace}',
              isNot(contains(_marker)),
            );
          }
        });
      }
    }
  });

  group('a request while the app runs', () {
    for (final MapEntry(key: name, value: parameters) in matching.entries) {
      _test('signs the user out when it names $name', (s) async {
        await s.storeRequest(parameters(s));
        s.send(parameters(s));
        await s.h.settle();

        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        expect(await s.requestWaits, isFalse);
        expect(s.logouts.single.currentUser?.uid, 'user-1');
        expect(s.manager.forgets, 1);
        expect(s.h.revoked, isEmpty);
      });

      _test(
        'deletes a session that is kept when it names $name',
        setup: (mode) => _Setup(
          mode,
          scenario: Scenario(
            keys: Keys.connectionError,
            storedClaims: {'sid': 'sid-1'},
          ),
        ),
        (s) async {
          expect(s.h.signedIn, isFalse);
          expect(s.manager.keptSession, isNotNull);

          s.send(parameters(s));
          await s.h.settle();

          expect(await s.h.sessionKept, isFalse);
          expect(s.manager.keptSession, isNull);
          expect(s.logouts.single.unverifiedSubject, 'user-1');
        },
      );
    }

    for (final MapEntry(key: name, value: parameters) in others.entries) {
      _test('leaves the user signed in when it names $name', (s) async {
        s.send(parameters(s));
        await s.h.settle();

        expect(s.manager.currentUser?.uid, 'user-1');
        expect(await s.h.sessionKept, isTrue);
        expect(s.manager.forgets, 0);
      });
    }

    _test('does nothing without a session', (s) async {
      await s.manager.forgetUser();
      s.h.events.clear();
      await s.storeRequest(s.named);
      s.send(s.named);
      await s.h.settle();

      expect(s.logouts, isEmpty);
      expect(s.manager.forgets, 1);
      expect(await s.requestWaits, isFalse);
    });

    _test('ends a refresh of the session', (s) async {
      s.h.refreshGate = Completer();
      final refreshed = s.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(s.h.sentRefreshTokens, isNotEmpty);
      s.send(s.named);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(s.h.signedIn, isFalse);

      s.h.refreshGate!.complete();
      expect(await refreshed, isNull);
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
    });

    _test('ends a session that is refreshed meanwhile', (s) async {
      final gate = Completer<void>();
      s.manager.onForget = () => gate.future;
      s.send(s.named);
      await Future<void>.delayed(const Duration(seconds: 1));
      s.h.scenario.refreshClaims['sid'] = 'sid-1';
      expect(await s.manager.refreshToken(), isNotNull);
      expect(await s.h.storedRefreshToken(), 'rt-2');

      gate.complete();
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
    });

    _test('leaves a sign-in alone that is open in the browser', (s) async {
      s.manager.authorizationGate = Completer();
      final signIn = s.manager.loginAuthorizationCodeFlow();
      await s.h.settle();
      s.send(s.named);
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);

      s.manager.authorizationGate!.complete();
      expect((await signIn)?.uid, 'user-2');
      await s.h.settle();
      expect(s.manager.currentUser?.uid, 'user-2');
      expect(await s.h.storedRefreshToken(), 'rt-pw');
    });

    for (final (name, sid, isSignedIn, works) in [
      ('ends the session', 'sid-1', true, false),
      ('ends the session, whatever that would bring', 'sid-2', true, false),
      ('is about the session that would bring', 'sid-1', false, false),
      ('is about another session', 'sid-2', false, true),
    ]) {
      _test(
        '${works ? 'leaves a signInSilent() alone' : 'ends a signInSilent()'} '
        'under way when it $name',
        setup: (mode) => _Setup(
          mode,
          scenario: Scenario(
            refreshToken: null,
            storedClaims: {'sid': 'sid-1'},
          ),
        ),
        (s) async {
          if (!isSignedIn) await s.manager.forgetUser();
          expect(s.h.signedIn, isSignedIn);
          final gate = Completer<void>();
          s.manager
            ..web = true
            ..authorizeGate = gate
            ..onAuthorize = (request) {
              s.h
                ..codeNonce = request.nonce
                ..codeClaims = {'sid': sid};
              return OidcAuthorizeResponse.fromJson({
                'code': 'code',
                'state': request.state,
              });
            };
          final silent = s.manager.signInSilent();
          await s.h.settle();
          s.send(s.named);
          await s.h.settle();
          expect(s.h.signedIn, isFalse);

          gate.complete();
          expect(await silent, works ? isNotNull : isNull);
          await s.h.settle();
          expect(s.h.signedIn, works);
          expect(await s.h.sessionKept, works);
        },
      );
    }

    // The same request, naming no session, before and during a signInSilent().
    for (final isUnderWay in [false, true]) {
      _test(
        isUnderWay
            ? 'wins over a signInSilent() under way when it arrives'
            : 'is dropped by a signInSilent() that begins later and works',
        setup: (mode) => _Setup(
          mode,
          scenario: Scenario(
            refreshToken: null,
            storedClaims: {'sid': 'sid-1'},
          ),
        ),
        (s) async {
          final gate = Completer<void>();
          s.manager
            ..web = true
            ..authorizeGate = gate
            ..onAuthorize = (request) {
              s.h
                ..codeNonce = request.nonce
                ..codeClaims = {'sid': 'sid-2'};
              return OidcAuthorizeResponse.fromJson({
                'code': 'code',
                'state': request.state,
              });
            };
          if (!isUnderWay) await s.storeRequest({});
          final silent = s.manager.signInSilent();
          await s.h.settle();
          if (isUnderWay) {
            await s.storeRequest({});
            s.send({});
            await s.h.settle();
          }

          gate.complete();
          expect(await silent, isUnderWay ? isNull : isNotNull);
          await s.h.settle();
          expect(await s.requestWaits, isFalse);

          await s.restart();
          expect(s.h.signedIn, !isUnderWay);
          expect(await s.h.sessionKept, !isUnderWay);
        },
      );
    }

    for (final (name, asks, signIn) in [
      ('a password', 0, (Harness h) => h.signInAsOther()),
      ('a device code', 5, (Harness h) => h.manager.loginDeviceCodeFlow()),
    ]) {
      _test('leaves a sign-in alone that waits for its tokens, with $name', (
        s,
      ) async {
        final gate = s.h.signInGate = Completer();
        s.h.signInSubject = 'user-1';
        final signedIn = signIn(s.h);
        await Future<void>.delayed(Duration(seconds: asks + 2));
        s.send({});
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(s.h.signedIn, isFalse);

        gate.complete();
        expect(await signedIn, isNotNull);
        await s.h.settle();
        expect(s.h.signedIn, isTrue);
        expect(await s.h.storedRefreshToken(), 'rt-pw');
      });
    }

    // The answer is a JWT, signed with a key that the manager doesn't have yet.
    for (final (name, sid, works) in [
      ('ends a sign-in whose answer', 'sid-1', false),
      (
        'about another session leaves a sign-in alone whose answer',
        'sid-2',
        true,
      ),
    ]) {
      _test('$name waits for the keys', (s) async {
        s.answerWithJwt(sid: sid);
        final keys = s.h.keysGate = Completer();
        s.h.requests.clear();
        final signIn = s.manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(s.h.requests, ['GET /jwks']);
        s.send(s.named);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(s.h.signedIn, isFalse);

        keys.complete();
        expect(await signIn, works ? isNotNull : isNull);
        await s.h.settle();
        expect(s.h.signedIn, works);
        expect(await s.h.storedRefreshToken(), works ? 'rt-pw' : isNull);
      });
    }

    _test(
      'leaves a sign-in alone that is open in the browser again, after an '
      'answer that a hook could not use',
      setup: (mode) => _Setup(
        mode,
        scenario: Scenario(
          storedClaims: {'sid': 'sid-1'},
          hooks: OidcUserManagerHooks(
            authorization: OidcHook(
              modifyExecution: (request, ask) async {
                try {
                  return await ask(request);
                } on OidcException {
                  return ask(request);
                }
              },
            ),
          ),
        ),
      ),
      (s) async {
        s.answerWithJwt(sid: 'sid-1');
        final answer = s.manager.onRedirect!;
        final browser = Completer<void>();
        var asked = 0;
        s.manager.onRedirect = (request) async {
          if (asked++ == 0) return Uri.parse('app://cb?response=unreadable');
          await browser.future;
          return answer(request);
        };
        final signIn = s.manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(asked, 2);
        s.send(s.named);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(s.h.signedIn, isFalse);

        browser.complete();
        expect(await signIn, isNotNull);
        await s.h.settle();
        expect(s.h.signedIn, isTrue);
        expect(await s.h.storedRefreshToken(), 'rt-pw');
      },
    );

    // As above, but the request comes while that first answer waits for the keys.
    for (final (name, isSilent) in [
      ('leaves a sign-in alone', false),
      ('ends a signInSilent()', true),
    ]) {
      _test(
        '$name whose browser opens again after it, because a hook could not '
        'use the first answer',
        setup: (mode) => _Setup(
          mode,
          scenario: Scenario(
            refreshToken: null,
            storedClaims: {'sid': 'sid-1'},
            hooks: OidcUserManagerHooks(
              authorization: OidcHook(
                modifyExecution: (request, ask) async {
                  try {
                    return await ask(request);
                  } on Object {
                    return ask(request);
                  }
                },
              ),
            ),
          ),
        ),
        (s) async {
          // Else the request ends the signInSilent() with the user's session.
          await s.manager.forgetUser();
          s.answerWithJwt(sid: 'sid-1');
          final answer = s.manager.onRedirect!;
          final browser = Completer<void>();
          var asked = 0;
          s.manager
            ..web = isSilent
            ..onRedirect = (request) async {
              if (asked++ == 0) {
                final jwt = s.h.idToken(
                  forgedKey,
                  claims: {'code': 'code', 'state': request.state},
                );
                return Uri.parse(
                  'app://cb',
                ).replace(queryParameters: {'response': jwt});
              }
              await browser.future;
              return answer(request);
            };
          final keys = s.h.keysGate = Completer();
          final signIn = isSilent
              ? s.manager.signInSilent()
              : s.manager.loginAuthorizationCodeFlow();
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(asked, 1);
          s.send({'iss': s.h.issuer});
          await Future<void>.delayed(const Duration(seconds: 1));
          keys.complete();
          await Future<void>.delayed(const Duration(seconds: 2));
          expect(asked, 2);

          browser.complete();
          expect(await signIn, isSilent ? isNull : isNotNull);
          await s.h.settle();
          expect(s.h.signedIn, !isSilent);
          expect(await s.h.storedRefreshToken(), isSilent ? isNull : 'rt-pw');
        },
      );
    }

    for (final MapEntry(key: name, value: parameters) in matching.entries) {
      _test('ends a sign-in that waits for the store when it names $name', (
        s,
      ) async {
        final state = await s.comeBack({'sid': 'sid-1'});
        s.store.readFails = true;
        await s.restart();
        expect(s.h.signedIn, isFalse);
        expect(await s.store.getStateResponseData(state), isNotNull);

        s.store.readFails = false;
        s.send(parameters(s));
        await s.h.settle();
        expect(await s.store.getStateResponseData(state), isNull);
        expect(await s.manager.restoreSession(), isNull);
        // Nor is it reported as one that has waited for too long.
        sleepDevice(const Duration(days: 2));
        expect(await s.manager.restoreSession(), isNull);
        expect(s.manager.failedRedirectSignIn, isNull);
        await s.restart();
        expect(s.h.signedIn, isFalse);
        expect(s.h.requests, isNot(contains('POST /token')));
      });
    }

    _test('leaves a waiting sign-in alone that comes back later', (s) async {
      s.send(s.named);
      await s.h.settle();
      await s.comeBack({'sid': 'sid-2'});
      s.store.readFails = true;
      await s.restart();
      expect(s.h.signedIn, isFalse);

      s.store.readFails = false;
      expect(
        (await s.manager.restoreSession())?.token.refreshToken,
        'rt-code',
      );
    });

    _test("doesn't end a session that a sign-in saves meanwhile", (s) async {
      final gate = Completer<void>();
      s.manager.onForget = () => gate.future;
      s.send(s.named);
      await s.h.settle();
      expect(s.manager.forgets, 1);

      await s.signInAgain();
      gate.complete();
      await s.h.settle();
      expect(s.h.signedIn, isTrue);
      expect(await s.h.storedRefreshToken(), 'rt-pw');
    });

    for (final late in [false, true]) {
      _test("doesn't hold up a sign-in when a removal "
          '${late ? 'ends late' : 'never ends'}', (s) async {
        await s.storeRequest(s.named);
        final gate = s.store.removeGate = Completer();
        s.send(s.named);
        await s.h.settle();
        expect(s.h.signedIn, isFalse);
        expect(await s.requestWaits, isTrue);

        s.store.removeGate = null;
        await s.signInAgain();
        if (late) gate.complete();
        await s.h.settle();
        expect(s.h.signedIn, isTrue);
        expect(await s.h.storedRefreshToken(), 'rt-pw');
        expect(await s.requestWaits, isFalse);
      });
    }

    _test("doesn't end another session that is being saved", (s) async {
      final gate = Completer<void>();
      s.manager.inOverride = () => gate.future;
      final signedIn = s.signInAgain();
      await Future<void>.delayed(const Duration(seconds: 1));
      s.send(s.named);
      await Future<void>.delayed(const Duration(seconds: 1));
      gate.complete();
      await signedIn;
      await s.h.settle();
      expect(s.h.signedIn, isTrue);
      expect(await s.h.storedRefreshToken(), 'rt-pw');
    });

    _test('deletes the session that another tab has renewed', (s) async {
      await s.h.saveInAnotherTab(
        token: OidcToken(
          creationTime: DateTime.utc(2026),
          accessToken: 'at-tab',
          refreshToken: 'rt-tab',
          idToken: s.h.idToken(signingKey, claims: {'sid': 'sid-1'}),
          tokenType: 'Bearer',
        ),
      );
      s.send(s.named);
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
    });

    _test('leaves the session of another user in another tab', (s) async {
      await s.h.saveInAnotherTab(subject: 'user-3');
      s.send(s.named);
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.storedRefreshToken(), 'rt-tab');
    });

    _test('about the session of another tab waits for the next start', (
      s,
    ) async {
      await s.h.saveInAnotherTab(
        token: OidcToken(
          creationTime: DateTime.utc(2026),
          accessToken: 'at-tab',
          refreshToken: 'rt-tab',
          idToken: s.h.idToken(
            signingKey,
            claims: {'sub': 'user-3', 'sid': 'sid-3'},
          ),
          tokenType: 'Bearer',
        ),
      );
      final request = {...s.named, 'sid': 'sid-3'};
      await s.storeRequest(request);
      s.send(request);
      await s.h.settle();
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(await s.requestWaits, isTrue);

      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('leaves a newer one about the session of another tab', (s) async {
      final gate = Completer<void>();
      s.manager.onForget = () => gate.future;
      await s.storeRequest(s.named);
      s.send(s.named);
      await s.h.settle();
      await s.h.saveInAnotherTab(
        token: OidcToken(
          creationTime: DateTime.utc(2026),
          accessToken: 'at-tab',
          refreshToken: 'rt-tab',
          idToken: s.h.idToken(
            signingKey,
            claims: {'sub': 'user-3', 'sid': 'sid-3'},
          ),
          tokenType: 'Bearer',
        ),
      );
      final request = {...s.named, 'sid': 'sid-3'};
      await s.storeRequest(request);
      s.send(request);
      await s.h.settle();
      gate.complete();
      await s.h.settle();
      expect(await s.h.storedRefreshToken(), 'rt-tab');
      expect(await s.requestWaits, isTrue);

      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
      expect(await s.requestWaits, isFalse);
    });

    _test('is made up for at the next start when the store fails', (s) async {
      await s.storeRequest(s.named);
      s.store.removeFails = true;
      s.send(s.named);
      await s.h.settle();
      expect(s.h.signedIn, isFalse);
      expect(await s.requestWaits, isTrue);

      s.store.removeFails = false;
      await s.restart();
      expect(s.h.signedIn, isFalse);
      expect(await s.h.sessionKept, isFalse);
    });
  });

  for (final isStored in [true, false]) {
    test('a request ends a session whose ID token comes from the app, '
        '${isStored ? 'after a restart' : 'while the app runs'}', () async {
      await inFakeTime(() async {
        late _Setup s;
        s = _Setup(
          OidcInitMode.cacheFirst,
          scenario: Scenario(
            storesIdToken: false,
            getIdToken: (_) async =>
                s.h.idToken(signingKey, claims: {'sid': 'sid-1'}),
          ),
        );
        await s.h.start(s.mode);
        expect(s.h.signedIn, isTrue);
        if (isStored) {
          await s.storeRequest(s.named);
          await s.restart();
        } else {
          s.send(s.named);
          await s.h.settle();
        }
        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        await s.manager.dispose();
      });
    });
  }

  for (final parameters in [
    <String, String>{},
    {'sid': 'sid-1'},
  ]) {
    test('a request with $parameters that arrives during a start is not '
        'missed', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate);
        await s.h.prepare(s.mode);
        s.h.keysGate = Completer();
        var isStarted = false;
        final started = s.manager.init().whenComplete(() => isStarted = true);
        // Shorter than the timeout of the keys request: the start still waits.
        await Future<void>.delayed(const Duration(seconds: 1));
        s.send(parameters);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(isStarted, isFalse);
        s.h.keysGate!.complete();
        await started;
        await s.h.settle();

        expect(s.h.signedIn, isFalse);
        expect(s.h.users.nonNulls, isEmpty);
        expect(await s.h.sessionKept, isFalse);
        await s.manager.dispose();
      });
    });
  }

  for (final MapEntry(key: name, value: parameters) in matching.entries) {
    test('a request that names $name ends the session of a sign-in that was '
        'made during the start', () async {
      await inFakeTime(() async {
        final s = _Setup(
          OidcInitMode.blockingValidate,
          scenario: Scenario(accessTokenExpired: true, idTokenExpired: true),
        );
        await s.h.prepare(s.mode);
        s.h
          ..refreshGate = Completer()
          ..signInClaims = {'sid': 'sid-1'};
        final started = s.manager.init();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect((await s.h.signInAsOther())?.uid, 'user-2');

        await s.storeRequest(parameters(s));
        s.send(parameters(s));
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(s.manager.didInit, isTrue);
        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        expect(await s.requestWaits, isFalse);

        s.h.refreshGate!.complete();
        await started;
        await s.h.settle();
        expect(s.h.signedIn, isFalse);
        await s.manager.dispose();
      });
    });
  }

  group('several managers:', () {
    Uri logoutUriOf(String id) => _logoutUri.replace(
      queryParameters: {..._logoutUri.queryParameters, 'managerId': id},
    );

    _test(
      'a request for another one is left to it',
      setup: (mode) => _Setup(mode, id: 'b', logoutUri: logoutUriOf('b')),
      (s) async {
        await s.storeRequest({'managerId': 'a'});
        s.send({'managerId': 'a'});
        await s.h.settle();
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(await s.requestWaits, isTrue);

        await s.restart(settle: false);
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(await s.requestWaits, isTrue);
        if (s.mode == OidcInitMode.cacheFirst) {
          // Restored from the store alone, as without the request.
          expect(s.h.requests, isEmpty);
        }

        await s.signInAgain();
        await s.h.settle();
        expect(await s.requestWaits, isTrue);
      },
    );

    _test(
      'a request for this one is carried out',
      setup: (mode) => _Setup(mode, id: 'b', logoutUri: logoutUriOf('b')),
      (s) async {
        await s.storeRequest({'managerId': 'b'});
        await s.restart();
        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        expect(await s.requestWaits, isFalse);
      },
    );

    _test('a request for another one is left to it by one whose address names '
        'none', (s) async {
      await s.storeRequest({'managerId': 'a'});
      s.send({'managerId': 'a'});
      await s.h.settle();
      expect(s.manager.currentUser?.uid, 'user-1');
      await s.restart();
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(await s.requestWaits, isTrue);
    });

    for (final MapEntry(key: name, value: (own, other)) in {
      'path': ('https://a.example.com/b.html', 'https://a.example.com/a.html'),
      'parameter': ('app://fcl?for=b', 'app://fcl?for=a'),
    }.entries) {
      Uri addressOf(String address) => Uri.parse(address).replace(
        queryParameters: {
          ...Uri.parse(address).queryParameters,
          ..._logoutUri.queryParameters,
        },
      );

      _test(
        'a request to an address with another $name is left to its manager',
        setup: (mode) => _Setup(mode, id: 'b', logoutUri: addressOf(own)),
        (s) async {
          for (final parameters in [s.named, <String, String>{}]) {
            await s.storeRequest(parameters, address: addressOf(other));
            await s.restart();
            expect(s.manager.currentUser?.uid, 'user-1');
            expect(await s.requestWaits, isTrue);
          }
          await s.signInAgain();
          await s.h.settle();
          expect(await s.requestWaits, isTrue);

          await s.storeRequest({}, address: addressOf(own));
          await s.restart();
          expect(s.h.signedIn, isFalse);
          expect(await s.h.sessionKept, isFalse);
          expect(await s.requestWaits, isFalse);
        },
      );
    }

    _test(
      'a request for another one that comes in meanwhile is left to it',
      setup: (mode) => _Setup(mode, id: 'b', logoutUri: logoutUriOf('b')),
      (s) async {
        final gate = Completer<void>();
        s.manager.onForget = () => gate.future;
        await s.storeRequest({'managerId': 'b'});
        s.send({'managerId': 'b'});
        await s.h.settle();
        await s.storeRequest({'managerId': 'a'});
        gate.complete();
        await s.h.settle();
        expect(s.h.signedIn, isFalse);
        expect(await s.requestWaits, isTrue);
      },
    );

    _test(
      'one whose address names no manager gets the requests that name none',
      setup: (mode) => _Setup(mode, id: 'b'),
      (s) async {
        await s.storeRequest(s.named);
        await s.restart();
        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
        expect(await s.requestWaits, isFalse);

        await s.h.signInAsOther();
        s.send({});
        await s.h.settle();
        expect(s.h.signedIn, isFalse);
        expect(await s.h.sessionKept, isFalse);
      },
    );
  });
}
