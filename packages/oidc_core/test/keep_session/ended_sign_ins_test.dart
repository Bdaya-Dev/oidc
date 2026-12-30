// A sign-out, and a sign-in that works, end every sign-in that began before and
// was never finished. A sign-in that works also ends the sign-outs that never got
// an answer. Their pages can still be open: the person goes back to one and
// finishes there, which must not undo what they did since.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _pause = Duration(seconds: 5);

/// Shorter than a request may take.
const _moment = Duration(seconds: 1);

void main() {
  for (final isWeb in [false, true]) {
    final where = isWeb ? ' on the web' : '';

    void check(
      String name,
      Future<void> Function(_Setup s) body, {
      String? refreshToken = 'rt',
      UserInfo userInfo = UserInfo.off,
    }) => test(
      '$name$where',
      () => inFakeTime(() async {
        final s = _Setup(
          isWeb: isWeb,
          refreshToken: refreshToken,
          userInfo: userInfo,
        );
        await s.start();
        await body(s);
        await s.h.manager.dispose();
      }),
    );

    final signIns = <String, Future<void> Function(_Setup s)>{
      'a sign-in in the browser': (s) => s.signIn(),
      'a sign-in without a browser': (s) async {
        s.h.manager.dropUser();
        await s.h.signInAsOther();
      },
      'a sign-in that comes back at the next start': (s) async {
        final (state, nonce) = await s.leavePage();
        await s.finish(state, nonce);
        await s.restart();
        expect(await s.h.storedRefreshToken(), 'rt-code');
      },
    };

    for (final MapEntry(key: name, value: act)
        in <String, Future<void> Function(_Setup s)>{
          'forgetUser()': (s) => s.h.manager.forgetUser(),
          'logout()': (s) => s.h.manager.logout(),
          ...signIns,
        }.entries) {
      check('an unfinished sign-in is ended by $name', (s) async {
        final (older, nonce) = await s.leavePage();
        await Future<void>.delayed(_pause);
        await act(s);
        await s.h.settle();
        await s.expectGone(older);
        final user = s.h.manager.currentUser?.uid;

        await s.finish(older, nonce, subject: 'user-9');
        s.h.requests.clear();
        await s.restart();
        expect(s.h.manager.currentUser?.uid, user);
        expect(s.h.requests, isNot(contains('POST /token')));
        expect(s.failures, isEmpty);
      });

      check('$name leaves a sign-in of another manager', (s) async {
        final others = await s.storeForAnotherManager();
        await Future<void>.delayed(_pause);
        await act(s);
        await s.h.settle();
        await s.expectStored(others);
      });
    }

    check('a sign-in leaves one that began after it', (s) async {
      final gate = s.h.manager.authorizeGate = Completer<void>();
      final signIn = s.signIn();
      await Future<void>.delayed(_pause);
      s.h.manager.authorizeGate = null;
      final (left, _) = await s.leavePage();
      final newerGate = s.h.manager.authorizeGate = Completer<void>();
      final newer = s.signIn();
      await Future<void>.delayed(_pause);
      gate.complete();
      expect(await signIn, isNotNull);
      await s.h.settle();
      await s.expectStored(left);
      newerGate.complete();
      expect(await newer, isNotNull);
    });

    check('a sign-in that comes back leaves one that began after it', (
      s,
    ) async {
      final (state, nonce) = await s.leavePage();
      await Future<void>.delayed(_pause);
      final (newer, _) = await s.leavePage();
      await Future<void>.delayed(_pause);
      await s.finish(state, nonce);
      await s.restart();
      expect(await s.h.storedRefreshToken(), 'rt-code');
      await s.expectStored(newer);
    });

    for (final isSetBack in [false, true]) {
      check('a sign-in that waited leaves a newer one that is open'
          '${isSetBack ? ', also after the clock was set back' : ''}', (
        s,
      ) async {
        final (state, nonce) = await s.leaveWaiting();
        final now = clock;
        final change = Duration(minutes: isSetBack ? 1 : 0);
        await withClock(Clock(() => now.now().subtract(change)), () async {
          final gate = s.h.manager.authorizeGate = Completer<void>();
          final newer = s.signIn();
          await Future<void>.delayed(_pause);
          s.h.codeNonce = nonce;
          expect(await s.h.manager.restoreSession(), isNotNull);
          expect(await s.h.storedRefreshToken(), 'rt-code');
          await s.h.settle();
          await s.expectGone(state);

          s.h.requests.clear();
          gate.complete();
          expect(await newer, isNotNull);
          expect(s.h.requests, contains('POST /token'));
        });
      }, refreshToken: null);
    }

    check('an open sign-in returns null when a newer one works after the clock '
        'was set back', (s) async {
      final gate = s.h.manager.authorizeGate = Completer<void>();
      final older = s.signIn();
      await Future<void>.delayed(_pause);
      s.h.manager.authorizeGate = null;
      final now = clock;
      await withClock(
        Clock(() => now.now().subtract(const Duration(minutes: 1))),
        s.signIn,
      );
      final user = s.h.manager.currentUser;
      s.h.requests.clear();
      gate.complete();
      expect(await older, isNull);
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(s.h.manager.currentUser, same(user));
    });

    // The browser has answered, or there is none.
    for (final (what, subject, userInfo, heldAt) in [
      ('waits for its tokens', 'user-2', UserInfo.off, '/token'),
      ('waits for its tokens', 'user-1', UserInfo.off, '/token'),
      ('waits for the user info', 'user-2', UserInfo.ok, '/userinfo'),
      ('waits for the user info', 'user-1', UserInfo.ok, '/userinfo'),
    ]) {
      check('an older sign-in of $subject that still $what changes nothing', (
        s,
      ) async {
        s.h.manager.dropUser();
        s.h.signInSubject = subject;
        final gate = s.holdNext(heldAt);
        final older = s.h.signInAsOther();
        await Future<void>.delayed(_moment);
        expect(await s.signIn(), isNotNull);
        final user = s.h.manager.currentUser;
        gate.complete();
        expect(await older, isNull);
        await s.h.settle();
        expect(s.h.manager.currentUser, same(user));
        expect(await s.h.storedRefreshToken(), 'rt-code');
        // For some providers, revoking those of the same person ends the newer
        // session too.
        expect(s.h.revoked, subject == 'user-1' ? isEmpty : ['rt-pw', 'at-pw']);
      }, userInfo: userInfo);
    }

    check('the tokens of an older sign-in are kept when nobody can tell whose '
        'the newer session is', (s) async {
      s.h.manager.dropUser();
      final gate = s.holdNext('/token');
      final older = s.h.signInAsOther();
      await Future<void>.delayed(_moment);
      expect(await s.signIn(), isNotNull);
      s.h.manager.dropUser();
      gate.complete();
      expect(await older, isNull);
      await s.h.settle();
      expect(s.h.revoked, isEmpty);
      expect(await s.h.storedRefreshToken(), 'rt-code');
    });

    check(
      'the tokens of an older sign-in are revoked when a sign-out came last',
      (s) async {
        s.h.manager.dropUser();
        s.h.signInSubject = 'user-1';
        final gate = s.holdNext('/token');
        final older = s.h.signInAsOther();
        await Future<void>.delayed(_moment);
        expect(await s.signIn(), isNotNull);
        await s.h.manager.forgetUser();
        gate.complete();
        expect(await older, isNull);
        await s.h.settle();
        expect(s.h.revoked, containsAll(['rt-pw', 'at-pw']));
      },
    );

    for (final subject in ['user-1', 'user-2']) {
      check('an older sign-in of $subject on another device changes nothing', (
        s,
      ) async {
        s.h.manager.dropUser();
        final older = s.h.manager.loginDeviceCodeFlow();
        await Future<void>.delayed(_moment);
        expect(await s.signIn(), isNotNull);
        final user = s.h.manager.currentUser;
        s.h.signInSubject = subject;
        expect(await older, isNull);
        await s.h.settle();
        expect(s.h.manager.currentUser, same(user));
        expect(await s.h.storedRefreshToken(), 'rt-code');
      });

      check(
        'a sign-in that came back and was replaced by one of $subject is no '
        'failure',
        (s) async {
          final (_, nonce) = await s.leaveWaiting();
          final gate = s.holdNext('/token');
          s.h.codeNonce = nonce;
          final restored = s.h.manager.restoreSession();
          await Future<void>.delayed(_moment);
          s.h.signInSubject = subject;
          expect(await s.h.signInAsOther(), isNotNull);
          final user = s.h.manager.currentUser;
          gate.complete();
          await restored;
          await s.h.settle();
          expect(s.failures, isEmpty);
          expect(s.h.manager.failedRedirectSignIn, isNull);
          expect(s.h.manager.currentUser, same(user));
          expect(await s.h.storedRefreshToken(), 'rt-pw');
        },
        refreshToken: null,
      );
    }

    check('a code whose answer is still being read is not used when a newer '
        'sign-in works', (s) async {
      final (state, nonce) = await s.leaveWaiting();
      // A signed answer, whose keys have to be loaded first.
      final response = s.h.idToken(
        signingKey,
        claims: {'state': state, 'code': 'code'},
      );
      await s.store.setStateResponseData(
        state: state,
        stateData: 'app://cb?state=$state&response=$response',
      );
      await s.store.removeMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'${s.h.issuer}/jwks'},
      );
      // Otherwise the newer one deletes the state, which stops this one too.
      s.store.keeps = {state};
      final gate = s.holdNext('/jwks');
      s.h.codeNonce = nonce;
      final restored = s.h.manager.restoreSession();
      await Future<void>.delayed(_moment);
      expect(s.h.requests, contains('GET /jwks'));
      expect(await s.h.signInAsOther(), isNotNull);
      s.h.requests.clear();
      gate.complete();
      await restored;
      await s.h.settle();
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(s.h.manager.currentUser?.uid, 'user-2');
      expect(s.failures, isEmpty);
    }, refreshToken: null);

    check('a sign-in that would go on waiting is over when a newer one has '
        'worked', (s) async {
      final (state, nonce) = await s.leaveWaiting();
      s.store.keeps = {state};
      final gate = Completer<void>();
      s.store.held = (key: state, gate: gate);
      final restored = s.h.manager.restoreSession();
      await Future<void>.delayed(_pause);
      expect(s.store.held, isNull);
      expect(await s.h.signInAsOther(), isNotNull);
      gate.completeError(StateError('read'));
      await restored;

      s.h.manager.dropUser();
      s.h
        ..codeNonce = nonce
        ..requests.clear();
      expect((await s.h.manager.restoreSession())?.uid, 'user-2');
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(s.failures, isEmpty);
    }, refreshToken: null);

    check('a sign-in that is still being prepared returns null when a newer '
        'one works', (s) async {
      final gate = s.store.stateGate = Completer<void>();
      s.answer();
      final older = s.h.manager.loginAuthorizationCodeFlow();
      await Future<void>.delayed(_pause);
      s.h.signInSubject = 'user-1';
      expect(await s.h.signInAsOther(), isNotNull);
      gate.complete();
      expect(await older, isNull);
      await s.h.settle();
      // On the web its window is open before it is prepared.
      expect(s.h.manager.authorizations, isWeb ? 1 : 0);
      expect(await s.store.getAllKeys(OidcStoreNamespace.state), isEmpty);
    });

    check('a sign-in that fails ends no other one', (s) async {
      final (older, nonce) = await s.leavePage();
      await Future<void>.delayed(_pause);
      s.h.manager.inOverride = () async => throw StateError('app');
      await expectLater(s.signIn(), throwsStateError);
      await s.h.settle();
      await s.finish(older, nonce, subject: 'user-9');
      await s.restart();
      expect(s.h.manager.currentUser?.uid, 'user-9');
    });

    for (final keeps in [false, true]) {
      check('an open sign-in returns null when a newer one works'
          '${keeps ? ', also when it cannot be deleted' : ''}', (s) async {
        final gate = s.h.manager.authorizeGate = Completer<void>();
        final older = s.signIn(subject: 'user-9');
        await Future<void>.delayed(_pause);
        s.h.manager.authorizeGate = null;
        if (keeps) {
          s.store.keeps = await s.store.getAllKeys(OidcStoreNamespace.state);
        }
        await s.signIn();
        final user = s.h.manager.currentUser;
        s.h.requests.clear();
        gate.complete();
        expect(await older, isNull);
        expect(s.h.requests, isNot(contains('POST /token')));
        expect(s.h.manager.currentUser, same(user));
        await s.h.settle();
        final states = await s.store.getAllKeys(OidcStoreNamespace.state);
        expect(states, keeps ? isNotEmpty : isEmpty);
      });
    }

    for (final (how, error) in [
      (
        'canceled',
        OidcException.serverError(
          errorResponse: OidcErrorResponse.fromJson(const {
            'error': 'access_denied',
          }),
        ),
      ),
      (
        'closed',
        const OidcException('closed', extra: {'reason': 'window_closed'}),
      ),
    ]) {
      for (final MapEntry(key: name, value: act)
          in <String, Future<void> Function(_Setup s)>{
            'a sign-out': (s) => s.h.manager.forgetUser(),
            'a newer sign-in that works': (s) => s.signIn(),
          }.entries) {
        check(
          'an open sign-in returns null when its page is $how after $name',
          (
            s,
          ) async {
            final gate = s.h.manager.authorizeGate = Completer<void>();
            final older = s.signIn(subject: 'user-9');
            await Future<void>.delayed(_pause);
            s.h.manager.authorizeGate = null;
            await act(s);
            final user = s.h.manager.currentUser;
            gate.completeError(error);
            expect(await older, isNull);
            await s.h.settle();
            expect(s.h.manager.currentUser, same(user));
            expect(await s.store.getAllKeys(OidcStoreNamespace.state), isEmpty);
          },
        );
      }
    }

    for (final MapEntry(key: name, value: act) in signIns.entries) {
      check('$name ends a sign-out that got no answer', (s) async {
        final signOut = await s.leaveSignOut();
        await Future<void>.delayed(_pause);
        await act(s);
        await s.h.settle();
        await s.expectGone(signOut);
        final user = s.h.manager.currentUser!.uid;
        await s.finishSignOut(signOut);
        await s.restart();
        expect(s.h.manager.currentUser?.uid, user);
      });

      check('$name leaves a sign-out of another manager', (s) async {
        final others = await s.storeSignOutForAnotherManager();
        await Future<void>.delayed(_pause);
        await act(s);
        await s.h.settle();
        expect(await s.store.getStateData(others), isNotNull);
      });
    }

    check('a sign-in that fails ends no sign-out', (s) async {
      final signOut = await s.leaveSignOut();
      await Future<void>.delayed(_pause);
      s.h.manager.inOverride = () async => throw StateError('app');
      await expectLater(s.signIn(), throwsStateError);
      await s.h.settle();
      await s.finishSignOut(signOut);
      await s.restart();
      expect(s.h.manager.currentUser, isNull);
    });

    for (final isSetBack in [false, true]) {
      final when = isSetBack ? ', also after the clock was set back' : '';

      check('a sign-in ends a sign-out before it$when', (s) async {
        final signOut = await s.leaveSignOut();
        await s.signInLater(isSetBack: isSetBack);
        await s.h.settle();
        await s.expectGone(signOut);
      });

      check('a sign-in leaves a sign-out that begins right after it$when', (
        s,
      ) async {
        // As if the sign-in took its time.
        await s.signInLater(isSetBack: !isSetBack);
        final signOut = await s.leaveSignOut();
        await s.h.settle();
        expect(await s.store.getStateData(signOut), isNotNull);
        await s.finishSignOut(signOut);
        await s.restart();
        expect(s.h.manager.currentUser, isNull);
      });
    }

    check('a sign-in ends a sign-out before it that opens its page later', (
      s,
    ) async {
      final revocation = s.holdNext('/revoke');
      final signOut = s.leaveSignOut();
      await Future<void>.delayed(_moment);
      final gate = s.h.manager.authorizeGate = Completer<void>();
      final signIn = s.signIn();
      await Future<void>.delayed(_moment);
      revocation.complete();
      final state = await signOut;
      expect(await s.store.getStateData(state), isNotNull);
      gate.complete();
      expect(await signIn, isNotNull);
      await s.h.settle();
      await s.expectGone(state);
    });

    check('a sign-out that is still being prepared keeps no request when '
        'somebody signs in', (s) async {
      final gate = s.store.stateGate = Completer<void>();
      final signOut = s.leaveSignOut();
      await Future<void>.delayed(_pause);
      s.h.signInSubject = 'user-1';
      expect(await s.h.signInAsOther(), isNotNull);
      await s.h.settle();
      final user = s.h.manager.currentUser;
      gate.complete();
      await s.expectGone(await signOut);
      expect(s.h.manager.currentUser, same(user));
    });

    for (final (what, isEarlier) in [
      ('its own answer', false),
      ('the answer to the one before', true),
    ]) {
      check('an open logout() ends with $what after a newer sign-in', (
        s,
      ) async {
        final earlier = isEarlier ? await s.leaveSignOut() : null;
        final gate = s.h.manager.endSessionGate = Completer<void>();
        s.h.manager.onEndSession = (request) => OidcEndSessionResponse.fromJson(
          {'state': earlier ?? request.state},
        );
        final logout = s.logout();
        await Future<void>.delayed(_pause);
        await s.signIn();
        await s.h.settle();
        final user = s.h.manager.currentUser;
        expect(await s.store.getAllKeys(OidcStoreNamespace.state), isEmpty);
        gate.complete();
        await logout;
        expect(s.h.manager.currentUser, same(user));
        expect(await s.h.storedRefreshToken(), 'rt-code');
      });
    }

    check('a canceled logout() ends although the store never removes its '
        'request', (s) async {
      s.store.neverRemovesRequests = true;
      await s.logout();
      expect(s.h.manager.currentUser, isNull);
      expect(await s.h.storedRefreshToken(), isNull);
    });
  }

  // Whoever finishes it at the provider wants to be signed out.
  test(
    'an open logout() signs out although another tab has signed in and ended '
    'its request',
    () async {
      await inFakeTime(() async {
        final s = _Setup(isWeb: true);
        await s.start();
        final gate = s.h.manager.endSessionGate = Completer<void>();
        s.h.manager.onEndSession = (request) =>
            OidcEndSessionResponse.fromJson({'state': request.state});
        final logout = s.logout();
        await Future<void>.delayed(_pause);

        final other = Harness(
          Scenario(storedKeys: true),
          issuer: s.h.issuer,
          store: s.store,
        );
        await other.prepare(OidcInitMode.blockingValidate);
        other.manager.web = true;
        await other.manager.init();
        other.manager.dropUser();
        expect(await other.signInAsOther(), isNotNull);
        await other.settle();
        expect(await s.h.storedRefreshToken(), 'rt-pw');
        final state = s.h.endSessions.single.state!;
        expect(await s.store.getStateData(state), isNull);

        gate.complete();
        await logout;
        expect(s.h.manager.currentUser, isNull);
        expect(await s.h.storedRefreshToken(), isNull);
        await other.manager.dispose();
        await s.h.manager.dispose();
      });
    },
  );

  // It is invisible only on the web.
  test('signInSilent() ends no sign-in of a person', () async {
    await inFakeTime(() async {
      final s = _Setup(isWeb: true, refreshToken: null);
      await s.start();
      final gate = s.h.manager.authorizeGate = Completer<void>();
      final open = s.signIn();
      await Future<void>.delayed(_pause);
      s.h.manager.authorizeGate = null;
      s.answer();
      expect(await s.h.manager.signInSilent(), isNotNull);
      expect(s.h.requests, contains('POST /token'));
      gate.complete();
      s.h.requests.clear();
      expect(await open, isNotNull);
      expect(s.h.requests, contains('POST /token'));
      await s.h.manager.dispose();
    });
  });

  test('signInSilent() ends no sign-out', () async {
    await inFakeTime(() async {
      final s = _Setup(isWeb: true, refreshToken: null);
      await s.start();
      final signOut = await s.leaveSignOut();
      await Future<void>.delayed(_pause);
      s.answer();
      expect(await s.h.manager.signInSilent(), isNotNull);
      expect(s.h.requests, contains('POST /token'));
      await s.h.settle();
      expect(await s.store.getStateData(signOut), isNotNull);
      await s.h.manager.dispose();
    });
  });

  for (final isStoring in [true, false]) {
    test('signInSilent() ends no sign-out that still '
        '${isStoring ? 'stores its request' : 'revokes the tokens'}', () async {
      await inFakeTime(() async {
        final s = _Setup(isWeb: true, refreshToken: null);
        await s.start();
        final gate = isStoring
            ? (s.store.stateGate = Completer<void>())
            : s.holdNext('/revoke');
        final signOut = s.leaveSignOut();
        await Future<void>.delayed(_moment);
        s.answer();
        expect(await s.h.manager.signInSilent(), isNotNull);
        gate.complete();
        final state = await signOut;
        await s.h.settle();
        expect(await s.store.getStateData(state), isNotNull);
        expect(s.h.manager.currentUser, isNotNull);

        await s.finishSignOut(state);
        await s.restart();
        expect(s.h.manager.currentUser, isNull);
        expect(await s.h.storedRefreshToken(), isNull);
        await s.h.manager.dispose();
      });
    });
  }

  // They began after the sign-out, but nobody has asked for them.
  for (final MapEntry(key: name, value: begin) in _openSignOuts.entries) {
    test('$name also ends the sessions of each signInSilent() that has worked '
        'meanwhile', () async {
      await inFakeTime(() async {
        final s = _Setup(isWeb: true, refreshToken: null);
        await s.start();
        final (signOut, finish) = begin(s);
        await Future<void>.delayed(_moment);
        s.answer();
        // Without a refresh token, which the second one would use.
        s.h.codeResponse = () => http.Response(
          jsonEncode({
            'access_token': 'at-first',
            'token_type': 'Bearer',
            'id_token': s.h.idToken(
              signingKey,
              claims: {'nonce': s.h.codeNonce},
            ),
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
        expect(await s.h.manager.signInSilent(), isNotNull);
        s.h.codeResponse = null;
        expect(await s.h.manager.signInSilent(), isNotNull);
        expect(await s.h.storedRefreshToken(), 'rt-code');
        finish.complete();
        await signOut;
        await s.h.settle();
        expect(s.h.manager.currentUser, isNull);
        expect(await s.h.storedRefreshToken(), isNull);
        expect(s.h.revoked, containsAll(['at-first', 'at-code']));
        await s.h.manager.dispose();
      });
    });

    test('$name also ends a signInSilent() that is still under way', () async {
      await inFakeTime(() async {
        final s = _Setup(isWeb: true, refreshToken: null);
        await s.start();
        final (signOut, finish) = begin(s);
        await Future<void>.delayed(_moment);
        s.answer();
        final tokens = s.holdNext('/token');
        final silent = s.h.manager.signInSilent();
        await Future<void>.delayed(_moment);
        finish.complete();
        await signOut;
        expect(s.h.manager.currentUser, isNull);
        tokens.complete();
        expect(await silent, isNull);
        await s.h.settle();
        expect(s.h.manager.currentUser, isNull);
        expect(await s.h.storedRefreshToken(), isNull);
        expect(s.h.revoked, contains('at-code'));
        await s.h.manager.dispose();
      });
    });
  }

  test('signInSilent() leaves a sign-in that waits', () async {
    await inFakeTime(() async {
      final s = _Setup(isWeb: true, refreshToken: null);
      await s.start();
      final (state, _) = await s.leaveWaiting();
      s.h.manager.dropUser();
      s.answer();
      expect(await s.h.manager.signInSilent(), isNotNull);
      await s.h.settle();
      await s.expectStored(state);
      await s.h.manager.dispose();
    });
  });

  // Signing in at the provider changes its session, so this check comes while
  // the person is still in the popup.
  test(
    'the check of the provider session ends no sign-in of a person',
    () async {
      await inFakeTime(() async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final s = _Setup(isWeb: true)..h.sessionMonitor = monitor;
        await s.start();
        s.answer(sessionState: 'state');
        expect(await s.h.manager.loginAuthorizationCodeFlow(), isNotNull);
        await s.h.settle();
        expect(monitor.hasListener, isTrue);

        final gate = s.h.manager.authorizeGate = Completer<void>();
        final popup = s.h.manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(_pause);
        s.h.manager.authorizeGate = null;
        s.h.requests.clear();
        monitor.add(const OidcValidMonitorSessionResult(changed: true));
        await Future<void>.delayed(_pause);
        expect(s.h.requests, contains('POST /token'));
        expect(await s.store.getAllKeys(OidcStoreNamespace.state), isNotEmpty);

        s.h.requests.clear();
        gate.complete();
        expect(await popup, isNotNull);
        expect(s.h.requests, contains('POST /token'));
        await s.h.manager.dispose();
        await monitor.close();
      });
    },
  );

  test('a sign-in ends none that may be newer when the stored ones cannot be '
      'read', () async {
    await inFakeTime(() async {
      final s = _Setup(isWeb: true);
      await s.start();
      final (state, _) = await s.leavePage();
      await Future<void>.delayed(_pause);
      s.store.statesFail = true;
      await s.signIn();
      await s.h.settle();
      s.store.statesFail = false;
      await s.expectStored(state);
      await s.h.manager.dispose();
    });
  });
}

/// Begins a sign-out that goes on once the completer is completed.
final _openSignOuts =
    <String, (Future<void>, Completer<void>) Function(_Setup s)>{
      'logout()': (s) {
        final gate = s.h.manager.endSessionGate = Completer<void>();
        s.h.manager.onEndSession = (request) =>
            OidcEndSessionResponse.fromJson({'state': request.state});
        return (s.logout(), gate);
      },
      'revokeAccessToken()': (s) {
        final gate = s.holdNext('/revoke');
        return (s.h.manager.revokeAccessToken(), gate);
      },
    };

class _Store extends OidcMemoryStore {
  /// Whether the names of the stored states can't be read.
  bool statesFail = false;

  /// The states that can't be removed, nor what is stored for them.
  Set<String> keeps = const {};

  /// Whether removing a state, or the answer to it, never ends.
  bool neverRemovesRequests = false;

  /// Holds the next read of what the secure store has for the state `key`.
  ({String key, Completer<void> gate})? held;

  /// Whether the session and the code verifiers can't be read.
  bool readFails = false;

  /// Holds the next state that is stored.
  Completer<void>? stateGate;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (readFails && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('read');
    }
    if (held case final it?
        when namespace == OidcStoreNamespace.secureTokens &&
            keys.any((key) => key.endsWith(it.key))) {
      held = null;
      await it.gate.future;
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.state) {
      final gate = stateGate;
      stateGate = null;
      await gate?.future;
    }
    return super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (keys.any((key) => keeps.any(key.endsWith))) {
      throw StateError('remove');
    }
    if (neverRemovesRequests &&
        (namespace == OidcStoreNamespace.state ||
            namespace == OidcStoreNamespace.stateResponse)) {
      return Completer<void>().future;
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (statesFail && namespace == OidcStoreNamespace.state) {
      throw StateError('read');
    }
    return super.getAllKeys(namespace, managerId: managerId);
  }
}

class _Setup {
  _Setup({
    required this.isWeb,
    String? refreshToken = 'rt',
    UserInfo userInfo = UserInfo.off,
  }) : h = Harness(
         Scenario(
           storedKeys: true,
           refreshToken: refreshToken,
           userInfo: userInfo,
         ),
         store: _Store(),
       );

  final bool isWeb;
  final Harness h;

  _Store get store => h.store as _Store;

  List<OidcRedirectSignInFailedEvent> get failures =>
      h.events.whereType<OidcRedirectSignInFailedEvent>().toList();

  Future<void> start() async {
    await h.prepare(OidcInitMode.blockingValidate);
    h.manager.web = isWeb;
    await h.manager.init();
    await h.settle();
  }

  Future<void> restart() async {
    h.events.clear();
    await h.restart(
      OidcInitMode.blockingValidate,
      beforeInit: () => h.manager.web = isWeb,
    );
  }

  /// The provider answers the next sign-in at once.
  void answer({String subject = 'user-1', String? sessionState}) =>
      h.manager.onAuthorize = (request) {
        h
          ..codeNonce = request.nonce
          ..codeClaims = {'sub': subject};
        return OidcAuthorizeResponse.fromJson({
          'code': 'code',
          'state': request.state,
          'session_state': ?sessionState,
        });
      };

  /// Holds the next request to [path] until the result is completed.
  Completer<void> holdNext(String path) {
    final gate = Completer<void>();
    h.onRequest = (request) async {
      if (request.url.path != path) return;
      h.onRequest = null;
      await gate.future;
    };
    return gate;
  }

  /// Starts the app when a sign-in has come back and the store can't be read, so
  /// that the sign-in waits. The store works again then.
  Future<(String, String?)> leaveWaiting() async {
    final (state, nonce) = await leavePage();
    await Future<void>.delayed(_pause);
    await finish(state, nonce);
    store.readFails = true;
    await restart();
    store.readFails = false;
    expect(failures, isEmpty);
    await expectStored(state);
    return (state, nonce);
  }

  Future<OidcUser?> signIn({String subject = 'user-1'}) {
    answer(subject: subject);
    return h.manager.loginAuthorizationCodeFlow();
  }

  /// Starts a sign-in whose page the person leaves. Returns its state and nonce.
  Future<(String, String?)> leavePage() async {
    late OidcAuthorizeRequest sent;
    h.manager.onAuthorize = (request) {
      sent = request;
      throw const OidcException('the page is gone');
    };
    await expectLater(
      h.manager.loginAuthorizationCodeFlow(),
      throwsA(isA<OidcException>()),
    );
    return (sent.state!, sent.nonce);
  }

  /// Signs in, with the clock a minute back or on.
  Future<void> signInLater({required bool isSetBack}) {
    final now = clock;
    final change = Duration(minutes: isSetBack ? -1 : 1);
    return withClock(Clock(() => now.now().add(change)), signIn);
  }

  /// Signs out at the provider, which returns to the app.
  Future<void> logout() => h.manager.logout(
    postLogoutRedirectUriOverride: Uri.parse('app://cb'),
  );

  /// Starts a sign-out whose page the person closes. They stay signed in.
  /// Returns its state.
  Future<String> leaveSignOut() async {
    h.manager.endSessionError = const OidcException(
      'closed',
      extra: {'reason': 'window_closed'},
    );
    await expectLater(logout(), throwsA(isA<OidcException>()));
    h.manager.endSessionError = null;
    return h.endSessions.last.state!;
  }

  /// The person finishes the sign-out [state] after all, see [finish].
  Future<void> finishSignOut(String state) async {
    if (await h.store.getStateData(state) != null) {
      await h.store.setStateResponseData(
        state: state,
        stateData: 'app://cb?state=$state',
      );
    }
  }

  /// The person finishes the sign-in [state] after all. The redirect page stores
  /// the answer only if it finds the state.
  Future<void> finish(
    String state,
    String? nonce, {
    String subject = 'user-1',
  }) async {
    h
      ..codeNonce = nonce
      ..codeClaims = {'sub': subject};
    if (await h.store.getStateData(state) != null) {
      await h.store.setStateResponseData(
        state: state,
        stateData: 'app://cb?state=$state&code=code',
      );
    }
  }

  Future<void> expectGone(String state) async {
    expect(await h.store.getStateData(state), isNull);
    expect(await h.store.getStateCodeVerifier(state), isNull);
    expect(await h.store.getStateResponseData(state), isNull);
  }

  Future<void> expectStored(String state) async {
    expect(await h.store.getStateData(state), isNotNull);
    expect(await h.store.getStateCodeVerifier(state), isNotNull);
  }

  /// Stores a sign-out that another manager began now. Returns its state.
  Future<String> storeSignOutForAnotherManager() async {
    final state = OidcEndSessionState(
      postLogoutRedirectUri: Uri.parse('app://cb'),
      originalUri: null,
      options: null,
      managerId: 'other',
    );
    await h.store.setStateData(
      state: state.id,
      stateData: state.toStorageString(),
    );
    return state.id;
  }

  /// Stores a sign-in that another manager began now. Returns its state.
  Future<String> storeForAnotherManager() async {
    final state = OidcAuthorizeState(
      redirectUri: Uri.parse('app://cb'),
      codeChallenge: null,
      nonce: 'nonce',
      clientId: 'client-1',
      extraTokenParams: null,
      extraTokenHeaders: null,
      options: null,
      originalUri: null,
      managerId: 'other',
    );
    await h.store.setStateData(
      state: state.id,
      stateData: state.toStorageString(),
    );
    await h.store.setStateCodeVerifier(state: state.id, codeVerifier: 'v');
    return state.id;
  }
}
