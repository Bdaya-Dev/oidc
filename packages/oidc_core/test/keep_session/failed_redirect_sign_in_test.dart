// A sign-in in the same tab comes back to a new page. When it has failed, the
// app starts all the same: the earlier session is restored and the failure is
// reported. When the store can't be read, the sign-in waits.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;

/// A store whose secure values can't be read or written for a while.
class _Store extends OidcMemoryStore {
  bool readFails = false;
  bool writeFails = false;

  /// How many reads of a code verifier still fail.
  int verifierFailures = 0;

  /// Runs before a code verifier is read.
  Future<void> Function()? beforeVerifier;

  /// Runs before a single state is read.
  void Function()? beforeState;

  /// Run after the session is read, and before it is written.
  Future<void> Function()? afterRead;
  Future<void> Function()? beforeWrite;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.state && keys.length == 1) {
      beforeState?.call();
    }
    if (namespace == _secure) {
      if (readFails) throw StateError('read');
      if (keys.any((key) => key.startsWith('code_verifier'))) {
        await beforeVerifier?.call();
        if (verifierFailures > 0) {
          verifierFailures--;
          throw StateError('read');
        }
      }
    }
    final values = await super.getMany(
      namespace,
      keys: keys,
      managerId: managerId,
    );
    if (namespace == _secure && keys.containsAll(_sessionKeys)) {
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
    if (namespace != _secure) {
      return super.setMany(namespace, values: values, managerId: managerId);
    }
    if (writeFails) throw StateError('write');
    if (values.keys.any(_sessionKeys.contains)) await beforeWrite?.call();
    // As `localStorage` does: one key after the other.
    for (final MapEntry(:key, :value) in values.entries) {
      if (_sessionKeys.contains(key)) {
        if (roomFor case final room?) {
          roomFor = room == 0 ? null : room - 1;
          if (room == 0) {
            await whenFull?.call();
            throw StateError('write');
          }
        }
        if (endsAfter case final left?) {
          endsAfter = left == 0 ? null : left - 1;
          // The app has ended.
          if (left == 0) await Completer<void>().future;
        }
      }
      await super.setMany(
        namespace,
        values: {key: value},
        managerId: managerId,
      );
    }
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure && keys.any(_sessionKeys.contains)) {
      await removal?.future;
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }

  /// Until this completes, no session is removed.
  Completer<void>? removal;

  /// How many keys of a session are still stored before a write fails.
  int? roomFor;

  /// Runs before that write fails.
  FutureOr<void> Function()? whenFull;

  /// How many keys of a session are still stored before the app ends.
  int? endsAfter;

  static const Set<String> _sessionKeys = {
    OidcConstants_Store.currentToken,
    OidcConstants_Store.currentUserInfo,
    OidcConstants_Store.currentUserAttributes,
  };

  /// What is stored for the session: token, user info and attributes.
  Future<Map<String, String>> get session =>
      super.getMany(_secure, keys: _sessionKeys);
}

class _Setup {
  _Setup(this.mode, {bool registersClient = false, UserInfo? userInfo})
    : h = Harness(
        Scenario(userInfo: userInfo ?? UserInfo.off),
        store: _Store(),
        registersClient: registersClient,
      );

  final OidcInitMode mode;
  final Harness h;

  _Store get store => h.store as _Store;
  TestManager get manager => h.manager;

  List<OidcRedirectSignInFailedEvent> get failures =>
      h.events.whereType<OidcRedirectSignInFailedEvent>().toList();

  /// Starts a sign-in in the same tab and stores [answer], as the redirect page
  /// does. The page that started it is gone then. Returns its state.
  Future<String> redirect(
    Map<String, String> answer, {
    Duration? maxAge,
  }) async {
    late OidcAuthorizeRequest sent;
    manager.onAuthorize = (request) {
      sent = request;
      throw const OidcException('the page is gone');
    };
    await expectLater(
      manager.loginAuthorizationCodeFlow(maxAgeOverride: maxAge),
      throwsA(isA<OidcException>()),
    );
    h.codeNonce = sent.nonce;
    final state = sent.state!;
    await store.setStateResponseData(
      state: state,
      stateData: Uri.parse(
        'app://cb',
      ).replace(queryParameters: {'state': state, ...answer}).toString(),
    );
    return state;
  }

  /// Loads the page again.
  Future<void> reload({void Function()? beforeInit}) {
    h.events.clear();
    h.users.clear();
    h.requests.clear();
    return h.restart(
      mode,
      beforeInit: () {
        manager.web = isWeb;
        beforeInit?.call();
      },
    );
  }

  bool isWeb = false;

  /// Stores user info and attributes for the earlier user, who is user-1.
  Future<void> storeInfo() => store.setMany(
    _secure,
    values: {
      OidcConstants_Store.currentUserInfo: jsonEncode({'sub': 'user-1'}),
      OidcConstants_Store.currentUserAttributes: jsonEncode({'of': 'user-1'}),
    },
  );

  /// The stored session has neither.
  Future<void> clearInfo() => store.removeMany(
    _secure,
    keys: {
      OidcConstants_Store.currentUserInfo,
      OidcConstants_Store.currentUserAttributes,
    },
  );

  /// Fails when the user has values of somebody else.
  void expectOwnValues() {
    final user = manager.currentUser!;
    expect(user.userInfo['sub'], anyOf(isNull, user.uid));
    expect(user.attributes['of'], anyOf(isNull, user.uid));
  }

  /// The signed-in user signs in once more, in the running app.
  Future<OidcUser?> signInAgain() {
    manager.onAuthorize = (request) {
      h.codeNonce = request.nonce;
      return OidcAuthorizeResponse.fromJson({
        'code': 'code',
        'state': request.state,
      });
    };
    return manager.loginAuthorizationCodeFlow();
  }

  /// The app's own `saveUser()` throws the next time, after the manager's.
  void failSaveUser() => manager
    ..overrideRunsLast = true
    ..inOverride = () async => throw StateError('app');

  /// Stores the answer to a sign-out, as the redirect page does. Returns its
  /// state.
  Future<String> signOutRedirect() async {
    final signOut = OidcEndSessionState(
      postLogoutRedirectUri: Uri.parse('app://cb'),
      originalUri: null,
      options: null,
      managerId: manager.id,
    );
    await store.setStateData(
      state: signOut.id,
      stateData: signOut.toStorageString(),
    );
    await store.setStateResponseData(
      state: signOut.id,
      stateData: 'app://cb?state=${signOut.id}',
    );
    return signOut.id;
  }

  /// Another tab finishes the sign-out [state].
  Future<void> signOutInAnotherTab(String state) async {
    await store.removeMany(_secure, keys: _Store._sessionKeys);
    await finishInAnotherTab(state);
  }

  /// Another tab finishes the sign-in [state], and hasn't saved it yet.
  Future<void> finishInAnotherTab(String state) async {
    await store.setStateResponseData(state: state, stateData: null);
    await store.setStateData(state: state, stateData: null);
  }

  Future<bool> isStored(String state) async =>
      await store.getStateResponseData(state) != null ||
      await store.getStateCodeVerifier(state) != null;
}

void _test(
  String name,
  Future<void> Function(_Setup s) body, {
  bool registersClient = false,
  UserInfo? userInfo,
}) {
  for (final mode in OidcInitMode.values) {
    test(
      '$name, ${mode.name}',
      () => _run(
        _Setup(mode, registersClient: registersClient, userInfo: userInfo),
        body,
      ),
    );
  }
}

Future<void> _run(
  _Setup s,
  Future<void> Function(_Setup s) body,
) => inFakeTime(() async {
  final mode = s.mode;
  await s.h.start(mode);
  expect(s.manager.currentUser?.uid, 'user-1');
  await body(s);
  await s.manager.dispose();
}, seconds: 2000);

const _code = {'code': 'secret-code'};
const String _token = OidcConstants_Store.currentToken;

http.Response _json(int status, Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// The provider refuses an authorization code.
http.Response _refused() => _json(400, {'error': 'invalid_grant'});

void main() {
  group('a failed sign-in', () {
    _test('leaves the earlier user signed in and is reported once', (s) async {
      final state = await s.redirect({'error': 'access_denied'});
      await s.reload();

      expect(s.manager.currentUser?.uid, 'user-1');
      expect(s.manager.currentUser?.token.refreshToken, 'rt');
      final failure = s.failures.single;
      expect(s.manager.failedRedirectSignIn, same(failure));
      expect(failure.oauthErrorCode, 'access_denied');
      expect(failure.isTemporary, isFalse);
      expect(
        failure.error,
        isA<OidcException>().having(
          (e) => e.errorResponse?.error,
          'error',
          'access_denied',
        ),
      );
      expect(await s.store.getStateResponseData(state), isNull);

      await s.reload();
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(s.failures, isEmpty);
      expect(s.manager.failedRedirectSignIn, isNull);
    });

    // The E2E suite has the same case, on Android with a real provider.
    _test('that is finished later than its max_age allows', (s) async {
      await s.redirect(_code, maxAge: const Duration(seconds: 1));
      s.h.codeClaims = {
        'auth_time': clock.now().millisecondsSinceEpoch ~/ 1000,
      };
      sleepDevice(const Duration(seconds: 70));
      await s.reload();

      expect(s.manager.currentUser?.token.refreshToken, 'rt');
      expect(s.failures.single.isTemporary, isFalse);
      expect('${s.failures.single.error}', contains('max_age'));
    });

    _test('starts the app without an earlier session too', (s) async {
      await s.manager.forgetUser();
      await s.redirect({'error': 'access_denied'});
      await s.reload();

      expect(s.manager.currentUser, isNull);
      expect(s.manager.keptSession, isNull);
      expect(s.failures, hasLength(1));
      // The app works: the user can sign in.
      expect(await s.h.signInAsOther(), isNotNull);
    });

    _test('is no error of userChangesAfterInit()', (s) async {
      await s.redirect({'error': 'access_denied'});
      final users = <String?>[];
      final errors = <Object>[];
      await s.h.restart(
        s.mode,
        beforeInit: () => s.manager.userChangesAfterInit().listen(
          (user) => users.add(user?.uid),
          onError: errors.add,
        ),
      );
      expect(errors, isEmpty);
      expect(users, ['user-1']);
    });

    final cases =
        <
          String,
          ({
            Map<String, String> answer,
            bool isTemporary,
            void Function(_Setup s)? prepare,
          })
        >{
          'an error the provider calls temporary': (
            answer: {'error': 'temporarily_unavailable'},
            isTemporary: true,
            prepare: null,
          ),
          'the answer of another issuer': (
            answer: {'code': 'code', 'iss': 'https://evil.example.com'},
            isTemporary: false,
            prepare: null,
          ),
          'an answer without a code': (
            answer: {},
            isTemporary: false,
            prepare: null,
          ),
          'a code the provider refuses': (
            answer: _code,
            isTemporary: false,
            prepare: (s) => s.h.codeResponse = _refused,
          ),
          'a token endpoint that is down': (
            answer: _code,
            isTemporary: true,
            prepare: (s) => s.h.codeResponse = () => http.Response('down', 503),
          ),
          'no network': (
            answer: _code,
            isTemporary: true,
            prepare: (s) =>
                s.h.codeResponse = () => throw http.ClientException('off'),
          ),
          'an ID token with another nonce': (
            answer: _code,
            isTemporary: false,
            prepare: (s) => s.h.codeNonce = 'other',
          ),
          'an ID token for another client': (
            answer: _code,
            isTemporary: false,
            prepare: (s) => s.h.codeClaims = {'aud': 'client-2'},
          ),
          'an ID token that is none': (
            answer: _code,
            isTemporary: false,
            prepare: (s) => s.h.codeResponse = () => _json(200, {
              'access_token': 'secret-at',
              'token_type': 'Bearer',
              'refresh_token': 'secret-rt',
              'id_token': 'secret-id-token',
            }),
          ),
          'an answer that is cut off': (
            answer: _code,
            isTemporary: false,
            prepare: (s) => s.h.codeResponse = () => http.Response(
              '{"access_token":"secret-at","id_token":"secret-id',
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
          'an error that quotes a token and the redirect': (
            answer: _code,
            isTemporary: false,
            prepare: (s) =>
                s.h.codeResponse = () => throw const FormatException(
                  'Not valid: app://cb?code=secret-code',
                  'secret-at',
                ),
          ),
          'a session that cannot be saved': (
            answer: _code,
            isTemporary: true,
            prepare: (s) => s.store.writeFails = true,
          ),
        };
    for (final MapEntry(key: name, value: it) in cases.entries) {
      _test('$name: isTemporary is ${it.isTemporary}', (s) async {
        final state = await s.redirect(it.answer);
        it.prepare?.call(s);
        await s.reload();
        // Its answer is never used again.
        expect(await s.store.getStateResponseData(state), isNull);
        final failure = s.failures.single;
        expect(failure.isTemporary, it.isTemporary);
        expect(s.manager.failedRedirectSignIn, same(failure));
        for (final text in ['$failure', '${failure.error}']) {
          for (final secret in [
            'secret-',
            'at-code',
            'rt-code',
            state,
            s.h.codeNonce!,
          ]) {
            expect(text.contains(secret), isFalse, reason: text);
          }
        }
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(s.manager.currentUser?.token.refreshToken, 'rt');
        expect(await s.h.storedRefreshToken(), 'rt');
      });
    }

    _test('says that it was temporary when the keys cannot be loaded', (
      s,
    ) async {
      await s.redirect(_code);
      await s.store.removeMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'${s.h.issuer}/jwks'},
      );
      s.h.scenario.keys = Keys.status503;
      await s.reload();
      expect(s.failures.single.error, isA<OidcKeySetUnavailableException>());
      expect(s.failures.single.isTemporary, isTrue);
      // Nor can the earlier session be checked without them.
      expect(s.h.kept, [OidcStoredSessionKeptReason.keysUnavailable]);

      s.h.scenario.keys = Keys.ok;
      expect((await s.manager.restoreSession())?.uid, 'user-1');
      expect(s.manager.failedRedirectSignIn, isNotNull);
    });

    _test('says so as well when the answer itself is signed', (s) async {
      final state = await s.redirect(_code);
      final response = s.h.idToken(
        signingKey,
        claims: {'state': state, ..._code},
      );
      await s.store.setStateResponseData(
        state: state,
        stateData: 'app://cb?state=$state&response=$response',
      );
      await s.store.removeMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'${s.h.issuer}/jwks'},
      );
      s.h.scenario.keys = Keys.connectionError;
      await s.reload();
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(s.failures.single.isTemporary, isTrue);
    });

    for (final answerIsSigned in [false, true]) {
      _test('says that it was not temporary when the key set URL is refused, '
          '${answerIsSigned ? 'for the answer' : 'for the ID token'}', (
        s,
      ) async {
        final state = await s.redirect(_code);
        if (answerIsSigned) {
          final response = s.h.idToken(
            signingKey,
            claims: {'state': state, ..._code},
          );
          await s.store.setStateResponseData(
            state: state,
            stateData: 'app://cb?state=$state&response=$response',
          );
        }
        const documents = OidcStoreNamespace.discoveryDocument;
        final key = '${s.h.wellKnown}';
        final document = await s.store.get(documents, key: key);
        await s.store.set(
          documents,
          key: key,
          value: jsonEncode({
            ...jsonDecode(document!) as Map<String, dynamic>,
            'jwks_uri': 'http://op.example.com/jwks',
          }),
        );
        await s.reload();
        expect(s.failures.single.isTemporary, isFalse);
        expect(s.h.kept, [OidcStoredSessionKeptReason.keyUrlRefused]);
      });
    }

    _test('is forgotten when somebody signs in', (s) async {
      await s.redirect({'error': 'access_denied'});
      await s.reload();
      await s.manager.forgetUser();
      expect(s.manager.failedRedirectSignIn, isNull);

      await s.redirect({'error': 'access_denied'});
      await s.reload();
      expect(s.manager.failedRedirectSignIn, isNotNull);
      expect(await s.h.signInAsOther(), isNotNull);
      expect(s.manager.failedRedirectSignIn, isNull);
    });

    for (final signOut in ['forgetUser()', 'logout()']) {
      _test('tells userChanges() when $signOut clears it', (s) async {
        await s.manager.forgetUser();
        await s.redirect({'error': 'access_denied'});
        await s.reload();
        expect(s.manager.currentUser, isNull);
        final shown = <bool>[];
        final changes = s.manager.userChanges().listen(
          (_) => shown.add(s.manager.failedRedirectSignIn != null),
        );
        await s.h.settle();
        expect(shown, [true]);

        Future<void> end() => switch (signOut) {
          'logout()' => s.manager.logout(),
          _ => s.manager.forgetUser(),
        };
        await end();
        await s.h.settle();
        expect(shown, [true, false]);
        await end();
        await s.h.settle();
        expect(shown, [true, false], reason: 'nothing has changed');
        await changes.cancel();
      });
    }

    _test('stays when the provider ends a stored session', (s) async {
      await s.manager.forgetUser();
      await s.redirect({'error': 'access_denied'});
      await s.reload();
      await s.h.saveInAnotherTab();
      s.h.users.clear();
      // ignore: invalid_use_of_protected_member
      await s.manager.handleFrontChannelLogoutRequest(
        OidcFrontChannelLogoutIncomingRequest.fromJson({'iss': s.h.issuer}),
      );
      await s.h.settle();
      expect(await s.store.session, isEmpty);
      expect(s.manager.failedRedirectSignIn, isNotNull);
      expect(s.h.users, isEmpty, reason: 'nothing has changed');
    });
  });

  group('a sign-in of somebody else that is saved in part', () {
    void check(String name, Future<void> Function(_Setup s) body) =>
        _test(name, body, userInfo: UserInfo.ok);

    // Their user info and attributes replace the earlier ones in two steps, with
    // the token in between.
    for (final room in [0, 1, 2, 3, 4]) {
      check('leaves the earlier session whole, after $room keys', (s) async {
        await s.storeInfo();
        final before = await s.store.session;
        expect(before, hasLength(3));
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store.roomFor = room;
        await s.reload();

        expect(await s.store.session, before);
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(s.manager.currentUser?.userInfo['sub'], 'user-1');
        expect(s.failures.single.isTemporary, isTrue);
      });

      check('never mixes two users when the app ends after $room keys', (
        s,
      ) async {
        await s.storeInfo();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store.endsAfter = room;
        await s.manager.dispose();
        unawaited(s.h.restart(s.mode));
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(s.store.endsAfter, isNull);

        // The code was used, whatever became of the session.
        s.h.codeResponse = _refused;
        await s.reload();
        expect(s.manager.currentUser?.uid, room < 3 ? 'user-1' : 'user-2');
        s.expectOwnValues();
      });

      check('never mixes two users when the store stops after $room keys', (
        s,
      ) async {
        await s.storeInfo();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store
          ..roomFor = room
          ..whenFull = () => s.store.readFails = s.store.writeFails = true;
        await s.reload();
        expect(s.failures, hasLength(1));

        s.store.readFails = s.store.writeFails = false;
        await s.reload();
        expect(s.manager.currentUser?.uid, room < 3 ? 'user-1' : 'user-2');
        s.expectOwnValues();
      });
    }

    for (final room in [1, 2, 3, 4]) {
      check('leaves nothing when the earlier session cannot be written back, '
          'after $room keys', (s) async {
        await s.storeInfo();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store
          ..roomFor = room
          ..whenFull = () => s.store.writeFails = true;
        await s.reload();

        expect(await s.store.session, isEmpty);
        expect(s.manager.currentUser, isNull);
        expect(s.failures.single.isTemporary, isTrue);
      });
    }

    // The same user signs in again, so all is written at once.
    for (final room in [0, 1, 2]) {
      _test('leaves the session of a running app whole, after $room keys', (
        s,
      ) async {
        await s.storeInfo();
        final before = await s.store.session;
        s.store.roomFor = room;
        await expectLater(s.signInAgain(), throwsA(isA<StateError>()));
        expect(await s.store.session, before);
        expect(s.manager.currentUser?.uid, 'user-1');
        await s.reload();
        expect(s.manager.currentUser?.token.refreshToken, 'rt');
      });
    }

    // A step with nothing to change is left out, so there are fewer keys. Only
    // the web takes a missing value for an empty one.
    for (final (what, userInfo, hasInfo, isWeb, keys) in [
      ('without user info', UserInfo.off, true, false, 3),
      ('after a session without user info', UserInfo.ok, false, false, 5),
      // The web writes the whole session each time, because of the other tabs.
      ('on the web after one without user info', UserInfo.ok, false, true, 6),
      ('without user info on either side', UserInfo.off, false, false, 3),
    ]) {
      for (var room = 0; room <= keys; room++) {
        _test('never mixes two users $what, after $room keys', (s) async {
          if (hasInfo) {
            await s.storeInfo();
          } else {
            await s.clearInfo();
          }
          s.h.codeClaims = {'sub': 'user-2'};
          await s.redirect(_code);
          s
            ..isWeb = isWeb
            ..store.endsAfter = room;
          await s.manager.dispose();
          unawaited(s.reload());
          await Future<void>.delayed(const Duration(seconds: 5));
          // It is that many keys.
          expect(s.store.endsAfter, room == keys ? 0 : isNull);

          s.store.endsAfter = null;
          s.h.codeResponse = _refused;
          await s.reload();
          expect(s.manager.currentUser, isNotNull);
          s.expectOwnValues();
        }, userInfo: userInfo);
      }
    }

    for (final room in [0, 1, 2, 3, 4]) {
      check('never mixes two users when the earlier session cannot be read, '
          'after $room keys', (s) async {
        await s.storeInfo();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store
          ..endsAfter = room
          ..afterRead = () async {
            s.store.afterRead = null;
            throw StateError('read');
          };
        await s.manager.dispose();
        unawaited(s.h.restart(s.mode));
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(s.store.afterRead, isNull);
        expect(s.store.endsAfter, isNull);

        s.h.codeResponse = _refused;
        await s.reload();
        expect(s.manager.currentUser?.uid, room < 3 ? 'user-1' : 'user-2');
        s.expectOwnValues();
      });
    }

    // A store that moves values from an older place may fail to do so, and try
    // again at the next start. Until then it can't tell that they exist.
    for (final (what, missing) in [
      ('is missing', _Store._sessionKeys),
      ('is only a token', {..._Store._sessionKeys}..remove(_token)),
    ]) {
      for (final room in [0, 1, 2, 3, 4]) {
        check('never mixes two users when the earlier session $what in this '
            'run, after $room keys', (s) async {
          await s.storeInfo();
          final before = await s.store.session;
          s.h.codeClaims = {'sub': 'user-2'};
          await s.redirect(_code);
          await s.store.removeMany(_secure, keys: missing);
          s.store.endsAfter = room;
          await s.manager.dispose();
          unawaited(s.h.restart(s.mode));
          await Future<void>.delayed(const Duration(seconds: 5));
          expect(s.store.endsAfter, isNull);

          // Moved now, but not over a newer value.
          await s.store.setMany(
            _secure,
            values: {...before}
              ..removeWhere((key, _) => !missing.contains(key))
              ..addAll(await s.store.session),
          );
          s.h.codeResponse = _refused;
          await s.reload();
          expect(s.manager.currentUser?.uid, room < 3 ? 'user-1' : 'user-2');
          s.expectOwnValues();
        });
      }
    }

    // On the web, nothing stored means nobody's session.
    for (final (isWeb, how) in [(false, 'step by step'), (true, 'at once')]) {
      check('is written $how when nothing is stored', (s) async {
        await s.manager.forgetUser();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        var written = 0;
        s.store.beforeWrite = () async => written++;
        s.isWeb = isWeb;
        await s.reload();
        expect(s.manager.currentUser?.uid, 'user-2');
        expect(written, isWeb ? 1 : 3);
      });
    }

    // Nothing tells whose the earlier session is then.
    for (final room in [0, 1, 2, 3, 4]) {
      check('never mixes two users when the earlier session has no ID token, '
          'after $room keys', (s) async {
        await s.h.saveInAnotherTab(subject: null);
        await s.storeInfo();
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        s.store.endsAfter = room;
        await s.manager.dispose();
        unawaited(s.h.restart(s.mode));
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(s.store.endsAfter, isNull);

        final session = await s.store.session;
        final isNew = session[OidcConstants_Store.currentToken]!.contains(
          'rt-code',
        );
        expect(isNew, room >= 3);
        final values =
            '${session[OidcConstants_Store.currentUserInfo]} '
            '${session[OidcConstants_Store.currentUserAttributes]}';
        expect(values, isNot(contains(isNew ? 'user-1' : 'user-2')));
      });
    }

    check('leaves an earlier session that has only a token', (s) async {
      await s.clearInfo();
      s.h.codeClaims = {'sub': 'user-2'};
      await s.redirect(_code);
      s.store.roomFor = 2;
      for (var start = 0; start < 2; start++) {
        await s.reload();
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(s.failures, hasLength(start == 0 ? 1 : 0));
      }
    });

    _test('leaves what another tab has saved since', (s) async {
      s.h.codeClaims = {'sub': 'user-2'};
      await s.redirect(_code);
      s.store
        ..roomFor = 2
        ..whenFull = () => s.h.saveInAnotherTab(subject: 'user-3');
      await s.reload();
      expect(await s.h.storedRefreshToken(), 'rt-tab');
      expect(s.manager.currentUser?.uid, 'user-3');
    });
  });

  group("a sign-in that the app's saveUser() fails after it was saved", () {
    _test('leaves the earlier session', (s) async {
      await s.storeInfo();
      final before = await s.store.session;
      s.h.codeClaims = {'sub': 'user-2'};
      await s.redirect(_code);
      await s.reload(beforeInit: s.failSaveUser);
      expect(s.failures.single.error, isA<StateError>());
      expect(s.failures.single.isTemporary, isFalse);
      expect(await s.store.session, before);
      expect(s.manager.currentUser?.uid, 'user-1');

      await s.reload();
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(s.failures, isEmpty);
    });

    _test('leaves nothing without an earlier session', (s) async {
      await s.manager.forgetUser();
      await s.redirect(_code);
      await s.reload(beforeInit: s.failSaveUser);
      expect(await s.store.session, isEmpty);
      expect(s.manager.currentUser, isNull);
      expect(s.failures, hasLength(1));
    });

    for (final saves in [1, 2]) {
      _test('leaves the session of a running app in use, saved $saves times', (
        s,
      ) async {
        final before = await s.store.session;
        s
          ..failSaveUser()
          ..manager.overrideSaves = saves;
        await expectLater(s.signInAgain(), throwsA(isA<StateError>()));
        s.manager.overrideSaves = 1;
        expect(await s.store.session, before);
        expect(s.manager.currentUser?.token.refreshToken, 'rt');
        expect((await s.manager.refreshToken())?.uid, 'user-1');
      });
    }

    _test('stays when only a later save fails', (s) async {
      late Map<String, String> before;
      s.manager.afterValidateAndSave = () async {
        s.manager.afterValidateAndSave = null;
        before = await s.store.session;
        s.store.roomFor = 2;
        await s.manager.saveUser(
          s.manager.currentUser!.withUserInfo({'sub': 'user-1', 'name': 'U'}),
        );
      };
      await expectLater(s.signInAgain(), throwsA(isA<StateError>()));
      expect(await s.h.storedRefreshToken(), 'rt-code');
      expect(await s.store.session, before);
    });

    _test('is not saved again by a sign-out that was under way', (s) async {
      final removal = s.store.removal = Completer<void>();
      final signOut = s.manager.forgetUser();
      await Future<void>.delayed(const Duration(seconds: 1));
      s.failSaveUser();
      final signIn = expectLater(s.signInAgain(), throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(seconds: 5));
      removal.complete();
      await signOut;
      await signIn;
      await s.h.settle();
      expect(await s.store.session, isEmpty);
      expect(s.manager.currentUser, isNull);
    });

    _test('leaves whoever it has signed in itself', (s) async {
      s.manager
        ..overrideRunsLast = true
        ..inOverride = () async {
          await s.manager.forgetUser();
          await s.h.signInAsOther();
          throw StateError('app');
        };
      await expectLater(s.signInAgain(), throwsA(isA<StateError>()));
      expect(s.manager.currentUser?.uid, 'user-2');
      await s.reload();
      expect(s.manager.currentUser?.uid, 'user-2');
    });

    // The person signs out while the earlier session is being put back. Its
    // removal is over before that write, so nothing would remove it any more.
    for (final (at, signsOut) in [
      (
        'before',
        (_Store store, Future<void> Function() run) {
          store.afterRead = run;
        },
      ),
      (
        'during',
        (_Store store, Future<void> Function() run) {
          store.beforeWrite = run;
        },
      ),
    ]) {
      _test('leaves nothing after a sign-out $at the undo', (s) async {
        var writes = 0;
        s.manager
          ..overrideRunsLast = true
          ..inOverride = () async {
            signsOut(s.store, () async {
              s.store
                ..afterRead = null
                ..beforeWrite = null;
              await s.manager.forgetUser();
              s.store.beforeWrite = () async => writes++;
            });
            throw StateError('app');
          };
        await expectLater(s.signInAgain(), throwsA(isA<StateError>()));
        expect(await s.store.session, isEmpty);
        expect(s.manager.currentUser, isNull);
        if (at == 'before') expect(writes, 0);
      });
    }

    _test('leaves a kept session', (s) async {
      s.store.readFails = true;
      await s.reload();
      s.store.readFails = false;
      final kept = s.manager.keptSession;
      expect(kept, isNotNull);
      s.failSaveUser();
      await expectLater(s.h.signInAsOther(), throwsA(isA<StateError>()));
      expect(s.manager.keptSession, same(kept));
      expect((await s.manager.restoreSession())?.token.refreshToken, 'rt');
    });
  });

  _test('a sign-in after which the app fails has still worked', (s) async {
    s.h.codeClaims = {'sub': 'user-2'};
    await s.redirect(_code);
    await s.reload(
      beforeInit: () => s.manager.afterValidateAndSave = () async {
        s.manager.afterValidateAndSave = null;
        throw StateError('app');
      },
    );
    expect(s.manager.currentUser?.uid, 'user-2');
    expect(s.failures, isEmpty);
    expect(s.manager.failedRedirectSignIn, isNull);
  });

  _test('a sign-in that another tab has finished meanwhile is no failure', (
    s,
  ) async {
    final older = await s.redirect(_code);
    await Future<void>.delayed(const Duration(seconds: 5));
    final state = await s.redirect(_code);
    s.store.beforeVerifier = () => s.finishInAnotherTab(state);
    await s.reload();
    expect(s.h.requests, isNot(contains('POST /token')));
    expect(s.failures, isEmpty);
    expect(s.manager.currentUser?.uid, 'user-1');
    // The other tab decides about that one too.
    expect(await s.isStored(older), isTrue);
  });

  _test('a sign-out that another tab has finished meanwhile is no error', (
    s,
  ) async {
    final signOut = await s.signOutRedirect();
    await Future<void>.delayed(const Duration(seconds: 5));
    await s.redirect(_code);
    s.h.codeResponse = _refused;
    s.store.beforeVerifier = () => s.signOutInAnotherTab(signOut);
    await s.reload();
    expect(s.failures.single.oauthErrorCode, 'invalid_grant');
    expect(s.manager.currentUser, isNull);
  });

  group('several answers', () {
    _test('the newest sign-in wins, and the older ones are gone', (s) async {
      final older = await s.redirect({'error': 'access_denied'});
      await Future<void>.delayed(const Duration(seconds: 5));
      await s.redirect(_code);
      await s.reload();

      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.failures, isEmpty);
      expect(await s.isStored(older), isFalse);

      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.failures, isEmpty);
    });

    _test('an older one is not used when it is of another manager', (s) async {
      final older = await s.redirect(_code);
      final state = OidcState.fromStorageString(
        (await s.store.getStateData(older))!,
      );
      await s.store.setStateData(
        state: older,
        stateData: jsonEncode({
          ...jsonDecode(state.toStorageString()) as Map<String, dynamic>,
          'managerId': 'other',
        }),
      );
      await Future<void>.delayed(const Duration(seconds: 5));
      await s.redirect({'error': 'access_denied'});
      await s.reload();

      expect(s.failures.single.oauthErrorCode, 'access_denied');
      expect(s.manager.currentUser?.token.refreshToken, 'rt');
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(await s.isStored(older), isTrue, reason: "it isn't this one's");
    });

    _test('an older one is not used when its state has expired', (s) async {
      final older = await s.redirect(_code);
      sleepDevice(const Duration(hours: 25));
      await s.redirect({'error': 'access_denied'});
      await s.reload();

      expect(s.failures.single.oauthErrorCode, 'access_denied');
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(s.manager.currentUser?.token.refreshToken, isNot('rt-code'));
      expect(await s.isStored(older), isFalse);
    });

    _test('an older one is not used after a newer sign-out', (s) async {
      s.isWeb = true;
      final older = await s.redirect(_code);
      await Future<void>.delayed(const Duration(seconds: 5));
      await s.signOutRedirect();
      for (var start = 0; start < 2; start++) {
        await s.reload();
        expect(s.manager.currentUser, isNull);
        expect(s.h.requests, isNot(contains('POST /token')));
        expect(s.failures, isEmpty);
      }
      expect(await s.isStored(older), isFalse);
    });

    _test('one that is stored under a wrong name is removed', (s) async {
      await s.redirect(_code);
      await Future<void>.delayed(const Duration(seconds: 5));
      final newer = await s.redirect(_code);
      final data = await s.store.getStateData(newer);
      await s.finishInAnotherTab(newer);
      await s.store.setStateData(state: 'wrong', stateData: data);
      await s.store.setStateResponseData(state: 'wrong', stateData: 'app://cb');
      s.h.codeResponse = _refused;
      await s.reload();
      // Of the older one, which is tried all the same.
      expect(s.failures.single.oauthErrorCode, 'invalid_grant');
      expect(await s.isStored('wrong'), isFalse);
    });

    _test('all that failed are reported by one start', (s) async {
      await s.redirect({'error': 'access_denied'});
      await Future<void>.delayed(const Duration(seconds: 5));
      await s.redirect({'error': 'login_required'});
      await s.reload();

      expect(s.failures.map((it) => it.oauthErrorCode), [
        'login_required',
        'access_denied',
      ]);
      expect(s.manager.currentUser?.uid, 'user-1');
      await s.reload();
      expect(s.failures, isEmpty);
    });
  });

  group('a sign-in whose secrets cannot be read', () {
    /// The sign-in came back, but the store can't be read at that start.
    Future<String> startUnreadable(_Setup s, {bool kept = true}) async {
      final state = await s.redirect(_code);
      s.store.readFails = true;
      await s.reload();
      expect(s.manager.currentUser, isNull);
      expect(s.h.kept, [
        if (kept) OidcStoredSessionKeptReason.storeUnavailable,
      ]);
      expect(s.failures, isEmpty);
      expect(s.manager.failedRedirectSignIn, isNull);
      expect(s.h.requests, isNot(contains('POST /token')));
      expect(await s.store.getStateResponseData(state), isNotNull);
      return state;
    }

    _test('is finished by restoreSession()', (s) async {
      final state = await startUnreadable(s);

      // A retry that fails changes nothing.
      expect(await s.manager.restoreSession(), isNull);
      expect(await s.store.getStateResponseData(state), isNotNull);

      s.store.readFails = false;
      final user = await s.manager.restoreSession();
      expect(user?.token.refreshToken, 'rt-code');
      expect(s.manager.keptSession, isNull);
      expect(s.failures, isEmpty);
      expect(await s.isStored(state), isFalse);
    });

    _test('is finished by the next start', (s) async {
      await startUnreadable(s);
      s.store.readFails = false;
      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.failures, isEmpty);
    });

    _test('that fails at the retry leaves the earlier session', (s) async {
      await startUnreadable(s);
      s.store.readFails = false;
      s.h.codeResponse = _refused;
      final user = await s.manager.restoreSession();
      expect(user?.token.refreshToken, 'rt');
      expect(s.failures.single.oauthErrorCode, 'invalid_grant');
      expect(s.manager.failedRedirectSignIn, same(s.failures.single));
    });

    _test('is finished at once after a short error', (s) async {
      final older = await s.redirect(_code);
      await Future<void>.delayed(const Duration(seconds: 5));
      await s.redirect(_code);
      s.store.verifierFailures = 1;
      await s.reload();
      // Not by the older one, whose nonce is another.
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.failures, isEmpty);
      expect(await s.isStored(older), isFalse);
    });

    _test('does not keep a readable session from being restored', (s) async {
      await s.redirect(_code);
      s.store.verifierFailures = 2;
      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt');
      expect(s.failures, isEmpty);

      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
    });

    _test('fails when it has waited for longer than states are kept', (
      s,
    ) async {
      final state = await startUnreadable(s);
      sleepDevice(const Duration(hours: 23));
      expect(await s.manager.restoreSession(), isNull);
      expect(s.failures, isEmpty);

      sleepDevice(const Duration(hours: 2));
      // The store doesn't have to work for that.
      expect(await s.manager.restoreSession(), isNull);
      expect(s.failures.single.isTemporary, isTrue);
      expect(s.manager.failedRedirectSignIn, same(s.failures.single));
      expect(await s.store.getStateResponseData(state), isNull);

      s.store.readFails = false;
      expect((await s.manager.restoreSession())?.uid, 'user-1');
      expect(s.manager.currentUser?.token.refreshToken, isNot('rt-code'));
      expect(s.failures, hasLength(1));
    });

    _test('is dropped when somebody signs in', (s) async {
      final state = await startUnreadable(s);
      s.store.readFails = false;
      expect(await s.h.signInAsOther(), isNotNull);
      await s.h.settle();
      expect(await s.isStored(state), isFalse);

      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-pw');
      expect(s.failures, isEmpty);
    });

    for (final signOut in ['forgetUser()', 'logout()']) {
      for (final again in ['restoreSession()', 'the next start']) {
        _test('is ended by $signOut, also for $again', (s) async {
          s.isWeb = true;
          final state = await startUnreadable(s);
          await switch (signOut) {
            'logout()' => s.manager.logout(),
            _ => s.manager.forgetUser(),
          };
          s.store.readFails = false;
          await s.h.settle();
          if (again == 'restoreSession()') {
            await s.manager.restoreSession();
          } else {
            await s.reload();
          }
          expect(s.manager.currentUser, isNull);
          expect(s.h.requests, isNot(contains('POST /token')));
          expect(s.failures, isEmpty);
          expect(await s.isStored(state), isFalse);
        });
      }
    }

    for (final again in ['restoreSession()', 'the next start']) {
      _test('waits for its registered client too, until $again', (s) async {
        await startUnreadable(s);
        s.store.readFails = false;
        await (again == 'restoreSession()'
            ? s.manager.restoreSession()
            : s.reload());
        expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
        expect(s.h.registrations, 1);
        expect(s.failures, isEmpty);
      }, registersClient: true);
    }

    _test('waits next to an older sign-out that came back', (s) async {
      final signOut = await s.signOutRedirect();
      await Future<void>.delayed(const Duration(seconds: 5));
      await startUnreadable(s, kept: false);
      s.store.readFails = false;
      expect(await s.isStored(signOut), isFalse);
      expect(await s.store.session, isEmpty);

      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.failures, isEmpty);
    });

    // A second read could fail when the code is used already.
    _test('needs its code verifier and its state only once', (s) async {
      await s.redirect(_code);
      var (verifiers, states) = (0, 0);
      s.store.beforeVerifier = () async {
        if (++verifiers > 1) throw StateError('read');
        s.store.beforeState = () {
          if (++states > 1) throw StateError('read');
        };
      };
      await s.reload();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(verifiers, 1);
    });

    for (final failures in [1, 2]) {
      _test('waits as well when its state cannot be read $failures times', (
        s,
      ) async {
        s.h.codeClaims = {'sub': 'user-2'};
        await s.redirect(_code);
        // Right before the code is used.
        s.store.beforeVerifier = () async {
          var left = failures;
          s.store.beforeState = () {
            if (left-- > 0) throw StateError('read');
          };
        };
        await s.reload();
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(s.h.requests, isNot(contains('POST /token')));
        expect(s.failures, isEmpty);

        s.store
          ..beforeVerifier = null
          ..beforeState = null;
        await s.reload();
        expect(s.manager.currentUser?.uid, 'user-2');
        expect(s.failures, isEmpty);
      });
    }

    _test('does not make restoreSession() use the answer of a popup', (
      s,
    ) async {
      final waiting = await startUnreadable(s);
      s.store.readFails = false;
      await s.store.setStateResponseData(state: waiting, stateData: null);
      // The redirect page stores the answer before this page has read it.
      final state = await s.redirect(_code);
      await s.manager.restoreSession();
      expect(await s.store.getStateResponseData(state), isNotNull);
      expect(s.manager.currentUser?.token.refreshToken, 'rt');
    });
  });
}
