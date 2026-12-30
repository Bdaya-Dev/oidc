// Somebody signs in while another user is signed in, or while the session of
// another user is stored.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;
const String _token = OidcConstants_Store.currentToken;
const String _userInfo = OidcConstants_Store.currentUserInfo;
const String _attributes = OidcConstants_Store.currentUserAttributes;

/// The session of the harness is of `user-1`, whoever signs in is `user-2`.
const _first = 'user-1';
const _second = 'user-2';

/// A store whose session writes can fail or take their time.
class _Store extends OidcMemoryStore {
  /// The number of the session write to fail, counted from now on.
  int? failing;

  /// Whether every session write fails.
  bool isFull = false;

  /// How long the next session write takes.
  Duration? delay;

  /// Whether the session can't be read.
  bool isUnreadable = false;

  /// While set, the removal of a session waits for it.
  Completer<void>? removalGate;

  /// Whether no session can be removed.
  bool failsToRemove = false;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure && keys.contains(_token)) {
      await removalGate?.future;
      if (failsToRemove) throw StateError('remove');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (isUnreadable && namespace == _secure) throw StateError('read');
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == _secure &&
        values.keys.any({_token, _userInfo, _attributes}.contains)) {
      if (delay case final time?) {
        delay = null;
        await wait(time);
      }
      if (isFull) throw StateError('full');
      if (failing case final left?) {
        failing = left == 1 ? null : left - 1;
        if (left == 1) throw StateError('write');
      }
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

String _halfHash(String value) {
  final digest = sha256.convert(ascii.encode(value)).bytes;
  return base64Url.encode(digest.sublist(0, 16)).replaceAll('=', '');
}

Future<OidcUser?> _withCode(Harness h) {
  h.manager.authorizationGate = Completer()..complete();
  return h.manager.loginAuthorizationCodeFlow();
}

Future<OidcUser?> _withFrontChannelToken(Harness h, {required bool hasCode}) {
  h.manager.onAuthorize = (request) {
    h.manager.nonce = request.nonce;
    return OidcAuthorizeResponse.fromJson({
      if (hasCode) 'code': 'code',
      'state': request.state,
      'id_token': h.idToken(
        h.signInSigner,
        claims: {
          'sub': h.signInSubject,
          'nonce': request.nonce,
          if (hasCode) 'c_hash': _halfHash('code'),
        },
      ),
    });
  };
  return hasCode
      ? h.manager.loginHybridFlow()
      : h.manager.loginImplicitFlow(responseType: ['id_token']);
}

final Map<String, Future<OidcUser?> Function(Harness h)> _signIns = {
  'password': (h) => h.signInAsOther(),
  'device code': (h) => h.manager.loginDeviceCodeFlow(),
  'authorization code': _withCode,
  'implicit': (h) => _withFrontChannelToken(h, hasCode: false),
  'hybrid': (h) => _withFrontChannelToken(h, hasCode: true),
};

extension on Harness {
  _Store get faulty => store as _Store;

  List<OidcPreLogoutEvent> get preLogouts =>
      events.whereType<OidcPreLogoutEvent>().toList();

  Future<Map<String, String>> get storedSession =>
      store.getMany(_secure, keys: {_token, _userInfo, _attributes});

  /// The first user signs in at the start, with user info and attributes.
  Future<void> startAsFirst() async {
    await prepare(OidcInitMode.blockingValidate);
    await store.setMany(
      _secure,
      values: {
        _userInfo: jsonEncode({'sub': _first}),
        _attributes: jsonEncode({'of': _first}),
      },
    );
    await manager.init();
    await settle();
    expectFirst();
    expect(revoked, isEmpty);
  }

  /// The first user signs in at the start with a session that has only an ID
  /// token, as after a sign-in with `response_type=id_token`.
  Future<void> startWithIdTokenOnly() async {
    await prepare(OidcInitMode.blockingValidate);
    await saveInAnotherTab(token: idTokenOnly(_first));
    await manager.init();
    await settle();
    expect(manager.currentUser?.uid, _first);
    expect(manager.currentUser?.token.accessToken, isNull);
    events.clear();
  }

  OidcToken idTokenOnly(String subject) => OidcToken(
    creationTime: clock.now().toUtc(),
    idToken: idToken(signingKey, claims: {'sub': subject}),
  );

  /// Whom each pre-logout event was about.
  List<String?> get left => [
    for (final event in preLogouts)
      event.currentUser?.uid ?? 'stored ${event.unverifiedSubject}',
  ];

  Future<String?> get storedSubject async =>
      switch ((await storedSession)[_token]) {
        final token? => oidcSubjectOf(token),
        null => null,
      };

  /// The browser returns a code for [subject] from now on.
  void answerFor(String subject) {
    codeClaims = {'sub': subject};
    manager.onAuthorize = (request) {
      codeNonce = request.nonce;
      return OidcAuthorizeResponse.fromJson({
        'code': 'code',
        'state': request.state,
      });
    };
  }

  /// The user info for the access token [of] is held back until the result
  /// completes.
  Completer<void> holdUserInfo({required String of}) {
    final gate = Completer<void>();
    onRequest = (request) async {
      final token = request.headers['authorization'] ?? '';
      if (request.url.path == '/userinfo' && token.endsWith(' $of')) {
        await gate.future;
      }
    };
    return gate;
  }

  /// The app's own `saveUser()` takes three seconds more the next time, once
  /// the session is stored.
  void saveSlowly() => manager
    ..overrideRunsLast = true
    ..inOverride = () => wait(const Duration(seconds: 3));

  void expectFirst() {
    final user = manager.currentUser;
    expect(user?.uid, _first);
    expect(user?.userInfo['sub'], _first);
    expect(user?.attributes, {'of': _first});
  }

  /// The second user is signed in and stored, with nothing of the first one.
  Future<void> expectSecond() async {
    final user = manager.currentUser;
    expect(user?.uid, _second);
    expect(user?.attributes, isEmpty);
    expect(user?.userInfo['sub'], anyOf(isNull, _second));
    final stored = await storedSession;
    expect(oidcSubjectOf(stored[_token]!), _second);
    expect(stored[_attributes], '{}');
    expect(stored[_userInfo], isNot(contains(_first)));
  }
}

String? oidcSubjectOf(String rawToken) {
  final token = jsonDecode(rawToken) as Map<String, dynamic>;
  final payload = (token['id_token'] as String).split('.')[1];
  final claims =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(payload))))
          as Map<String, dynamic>;
  return claims['sub'] as String?;
}

/// Runs [check] with the first user signed in.
Future<void> _run(
  Future<void> Function(Harness h) check, {
  Scenario Function() scenario = _plain,
}) => inFakeTime(() async {
  final h = Harness(scenario(), store: _Store());
  await h.startAsFirst();
  await check(h);
  await h.manager.dispose();
});

Scenario _plain() => Scenario();

/// Runs [check] with the first user signed in and the session monitor on. With
/// `reportLogout` it learns that the provider has logged them out.
Future<void> _runWithMonitor(
  Future<void> Function(Harness h, Future<void> Function() reportLogout) check,
) => inFakeTime(() async {
  final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
  final h = Harness(Scenario(), store: _Store())..sessionMonitor = monitor;
  await h.prepare(OidcInitMode.blockingValidate);
  final token =
      jsonDecode((await h.storedSession)[_token]!) as Map<String, dynamic>;
  await h.store.setMany(
    _secure,
    values: {
      _token: jsonEncode({...token, 'session_state': 'state'}),
    },
  );
  await h.manager.init();
  await h.settle();
  h.events.clear();
  h.manager.onAuthorize = (request) => throw OidcException.serverError(
    errorResponse: OidcErrorResponse.fromJson({
      'error': 'login_required',
      'state': request.state,
    }),
  );
  await check(h, () async {
    monitor.add(const OidcValidMonitorSessionResult(changed: true));
    await wait(const Duration(seconds: 1));
    expect(h.manager.authorizations, 1);
  });
  await h.manager.dispose();
  await monitor.close();
});

/// Starts a sign-in in the same tab and stores its answer, as the redirect page
/// does. The page that started it is gone then.
Future<void> _comeBack(Harness h, {required String subject}) async {
  late OidcAuthorizeRequest sent;
  h.manager.onAuthorize = (request) {
    sent = request;
    throw const OidcException('the page is gone');
  };
  await expectLater(
    h.manager.loginAuthorizationCodeFlow(),
    throwsA(isA<OidcException>()),
  );
  h
    ..codeNonce = sent.nonce
    ..codeClaims = {'sub': subject};
  await h.store.setStateResponseData(
    state: sent.state!,
    stateData:
        '${Uri.parse('app://cb').replace(
          queryParameters: {'state': sent.state, 'code': 'code'},
        )}',
  );
}

void main() {
  group('another user signs in', () {
    for (final MapEntry(key: name, value: signIn) in _signIns.entries) {
      test('with $name and replaces the earlier one', () async {
        await _run((h) async {
          h.events.clear();
          h.users.clear();
          final atEvent = <String?>[];
          h.manager.events().listen((event) {
            if (event is OidcPreLogoutEvent) {
              atEvent.add(h.manager.currentUser?.uid);
            }
          });

          final user = await signIn(h);
          await h.settle();

          expect(user?.uid, _second);
          await h.expectSecond();
          expect(h.users.map((user) => user?.uid), [_second]);
          expect(h.preLogouts.single.currentUser?.uid, _first);
          expect(h.preLogouts.single.currentUser?.attributes, {'of': _first});
          // The earlier user is still there when the app hears of it.
          expect(atEvent, [_first]);
          expect(h.revoked, ['rt', 'at']);
        });
      });

      test('with $name, and it is the same one', () async {
        await _run((h) async {
          h
            ..signInSubject = _first
            ..events.clear();
          expect((await signIn(h))?.uid, _first);
          await h.settle();
          expect(h.manager.currentUser?.attributes, {'of': _first});
          expect((await h.storedSession)[_attributes], contains(_first));
          expect(h.preLogouts, isEmpty);
          expect(h.revoked, isEmpty);
        });
      });

      test('with $name, and the ID token is not genuine', () async {
        await _run((h) async {
          h
            ..signInSigner = forgedKey
            ..events.clear();
          final before = await h.storedSession;
          await expectLater(signIn(h), throwsA(anything));
          await h.settle();
          h.expectFirst();
          expect(await h.storedSession, before);
          expect(h.preLogouts, isEmpty);
          expect(h.revoked, isEmpty);
        });
      });
    }

    for (final (where, issuerOf) in <(String, String Function(String own))>[
      ('at another provider', (_) => 'https://other.example.com'),
      ('in another realm of the same host', (own) => '$own/realms/other'),
    ]) {
      test('$where, where they have the same subject', () async {
        await _run((h) async {
          h.events.clear();
          final issuer = issuerOf(h.issuer);
          final host = Uri.parse(issuer).origin;
          String moved(Uri? endpoint) => '$host${endpoint!.path}';
          final own = h.manager.discoveryDocument;
          final other = OidcProviderMetadata.fromJson({
            ...own.src,
            'issuer': issuer,
            'authorization_endpoint': moved(own.authorizationEndpoint),
            'token_endpoint': moved(own.tokenEndpoint),
            'jwks_uri': moved(own.jwksUri),
            'revocation_endpoint': moved(own.revocationEndpoint),
          });
          h
            ..codeClaims = {'sub': _first, 'iss': issuer}
            ..manager.onAuthorize = (request) {
              h.codeNonce = request.nonce;
              return OidcAuthorizeResponse.fromJson({
                'code': 'code',
                'state': request.state,
              });
            };
          await h.manager.loginAuthorizationCodeFlow(
            discoveryDocumentOverride: other,
          );
          await h.settle();

          final user = h.manager.currentUser;
          expect(user?.claims.issuer, Uri.parse(issuer));
          expect(user?.attributes, isEmpty);
          expect(
            h.preLogouts.single.currentUser?.claims.issuer,
            own.issuer,
          );
          // The new provider must not see the tokens of the old one.
          expect(h.revoked, isEmpty);
        });
      });
    }

    test('and only then the token of a running refresh arrives', () async {
      await _run((h) async {
        final gate = h.refreshGate = Completer();
        final refreshed = h.manager.refreshToken().then<Object?>(
          (user) => user?.uid,
          onError: (Object e) => e,
        );
        await wait(const Duration(seconds: 1));
        expect(h.sentRefreshTokens, ['rt']);
        await h.signInAsOther();
        gate.complete();
        final result = await refreshed;
        await h.settle();
        await h.expectSecond();
        // The call doesn't get the tokens of somebody else.
        expect(result, isNull);
        expect(h.revoked, unorderedEquals(['rt', 'at', 'rt-2', 'at-2']));
      });
    });

    test('after a refresh, and the new tokens are revoked', () async {
      await _run((h) async {
        await h.manager.refreshToken();
        h.expectFirst();
        await h.signInAsOther();
        await h.settle();
        expect(h.revoked, ['rt-2', 'at-2']);
      });
    });

    test('and nothing is revoked without revokeTokensOnLogout', () async {
      await _run(
        scenario: () => Scenario(revokeTokensOnLogout: false),
        (h) async {
          await h.signInAsOther();
          await h.settle();
          await h.expectSecond();
          expect(h.preLogouts, hasLength(1));
          expect(h.revoked, isEmpty);
        },
      );
    });

    test('and does not wait for the revocation', () async {
      await _run((h) async {
        h.revocationGate = Completer();
        await h.signInAsOther().timeout(const Duration(seconds: 1));
        await h.expectSecond();
        h.revocationGate!.complete();
      });
    });

    test('and a revocation that fails changes nothing', () async {
      await _run((h) async {
        h.revocationFails = true;
        await h.signInAsOther();
        await h.settle();
        await h.expectSecond();
        // One attempt each.
        expect(h.revoked, ['rt', 'at']);
      });
    });

    test('and a store that finishes late still ends with them', () async {
      for (final work in <Future<void> Function(Harness h)>[
        (h) => h.manager.refreshToken(),
        (h) => h.manager.saveUser(h.manager.currentUser!),
      ]) {
        await _run((h) async {
          h.faulty.delay = const Duration(seconds: 5);
          final done = work(h);
          await h.signInAsOther();
          await done;
          await h.settle();
          await h.expectSecond();
        });
      }
    });

    test('and the app takes its time to save them', () async {
      await _run((h) async {
        h.manager
          ..overrideRunsLast = true
          ..inOverride = () async {
            // Not told before the new session is safe.
            expect(h.preLogouts, isEmpty);
            await wait(const Duration(seconds: 5));
          };
        h.events.clear();
        await h.signInAsOther();
        await h.settle();
        await h.expectSecond();
        expect(h.preLogouts, hasLength(1));
      });
    });

    test('and the app signs out when it hears of it', () async {
      await _run((h) async {
        h.events.clear();
        var calls = 0;
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent && calls++ == 0) {
            unawaited(h.manager.forgetUser());
          }
        });
        h.users.clear();
        expect(await h.signInAsOther(), isNull);
        await h.settle();
        expect(h.users, [isNull]);
        expect(h.signedIn, isFalse);
        expect(await h.storedSession, isEmpty);
        expect(h.revoked, containsAll(['rt-pw', 'at-pw']));
        expect(h.left, [_first]);
      });
    });

    test('and the app signs out with a logout() when it hears of it', () async {
      await _run((h) async {
        h.events.clear();
        var calls = 0;
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent && calls++ == 0) {
            unawaited(h.manager.logout());
          }
        });
        expect(await h.signInAsOther(), isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(await h.storedSession, isEmpty);
        expect(h.left, [_first]);
      });
    });

    test('and the provider logs them out while the app hears of it', () async {
      await _run((h) async {
        final before = await h.storedSession;
        h.signInClaims = {'sid': 'sid-2'};
        var calls = 0;
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent && calls++ == 0) {
            unawaited(
              // What the manager does with a request of the provider.
              // ignore: invalid_use_of_protected_member
              h.manager.handleFrontChannelLogoutRequest(
                OidcFrontChannelLogoutIncomingRequest.fromJson({
                  'iss': h.issuer,
                  'sid': 'sid-2',
                }),
              ),
            );
          }
        });
        h.users.clear();
        expect(await h.signInAsOther(), isNull);
        await h.settle();
        expect(calls, 1);
        expect(h.users, isEmpty);
        h.expectFirst();
        expect(await h.storedSession, before);
      });
    });

    for (final (moment, isLate) in [
      ('while the new one is being saved', false),
      ('while the app hears of the new one', true),
    ]) {
      test('and the provider logs the earlier one out $moment', () async {
        await _run(
          scenario: () => Scenario(storedClaims: {'sid': 'sid-1'}),
          (h) async {
            h.signInClaims = {'sid': 'sid-2'};
            Future<void>? handled;
            void logOut() =>
                // What the manager does with a request of the provider.
                // ignore: invalid_use_of_protected_member
                handled ??= h.manager.handleFrontChannelLogoutRequest(
                  OidcFrontChannelLogoutIncomingRequest.fromJson({
                    'iss': h.issuer,
                    'sid': 'sid-1',
                  }),
                );
            if (isLate) {
              h.manager.events().listen((event) {
                if (event is OidcPreLogoutEvent) logOut();
              });
            } else {
              h.faulty.delay = const Duration(seconds: 5);
            }
            h
              ..events.clear()
              ..users.clear();
            final signedIn = h.signInAsOther();
            if (!isLate) {
              await wait(const Duration(seconds: 2));
              expect(h.manager.currentUser?.uid, _first);
              logOut();
            }
            expect((await signedIn)?.uid, _second);
            expect(handled, isNotNull);
            await handled;
            await h.settle();
            await h.expectSecond();
            expect(h.users.map((user) => user?.uid), [_second]);
            expect(h.preLogouts.single.currentUser?.uid, _first);
          },
        );
      });
    }

    test('and the app saves the earlier one once more when it hears of '
        'it', () async {
      await _run((h) async {
        Future<void>? saved;
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent) {
            saved ??= h.manager.saveUser(
              event.currentUser!.setAttributes({'of': 'the app'}),
            );
          }
        });
        await h.signInAsOther();
        expect(saved, isNotNull);
        await saved;
        await h.settle();
        await h.expectSecond();
      });
    });

    test('and an older sign-in of a third one ends later', () async {
      await _run((h) async {
        final browser = h.manager.authorizationGate = Completer();
        final older = h.manager.loginAuthorizationCodeFlow();
        await wait(const Duration(seconds: 1));
        expect(h.manager.authorizations, 1);
        h.events.clear();
        expect((await h.signInAsOther())?.uid, _second);
        h.signInSubject = 'user-3';
        browser.complete();
        expect(await older, isNull);
        await h.settle();
        await h.expectSecond();
        expect(h.preLogouts, hasLength(1));
      });
    });

    test('and the app begins a logout() when it hears of it, which '
        'fails', () async {
      await _run((h) async {
        final before = await h.storedSession;
        h.manager.endSessionError = const OidcException('no browser');
        var calls = 0;
        h.manager.events().listen((event) {
          if (event is OidcPreLogoutEvent && calls++ == 0) {
            unawaited(h.manager.logout().then((_) {}, onError: (_) {}));
          }
        });
        expect(await h.signInAsOther(), isNull);
        await h.settle();
        h.expectFirst();
        expect(await h.storedSession, before);

        // Their session has gone on, so its end is told as any other.
        h.events.clear();
        await h.manager.forgetUser();
        expect(h.left, [_first]);
      });
    });
  });

  group('while the new user is being saved', () {
    test('a logout() begins and fails, and the earlier one stays', () async {
      await _run((h) async {
        final before = await h.storedSession;
        h.saveSlowly();
        final signedIn = h.signInAsOther();
        await wait(const Duration(seconds: 1));
        expect(await h.storedSubject, _second);
        h.manager.endSessionError = const OidcException('no browser');
        await expectLater(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://cb'),
          ),
          throwsA(isA<OidcException>()),
        );
        expect(await signedIn, isNull);
        await h.settle();
        h.expectFirst();
        expect(await h.storedSession, before);
      });
    });

    test('a logout() begins, and the app ends before it is over', () async {
      await _run((h) async {
        h.saveSlowly();
        final signedIn = h.signInAsOther();
        await wait(const Duration(seconds: 1));
        h.manager.endSessionGate = Completer();
        unawaited(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://cb'),
          ),
        );
        expect(await signedIn, isNull);
        await wait(const Duration(seconds: 1));
        await h.restart(OidcInitMode.blockingValidate);
        // Whose tokens are revoked.
        expect(h.manager.currentUser?.uid, isNot(_second));
        expect(await h.storedSubject, isNot(_second));
      });
    });

    test('a logout() fails, and a running refresh is saved', () async {
      await _run(scenario: () => Scenario(revokeTokensOnLogout: false), (
        h,
      ) async {
        final answer = h.refreshGate = Completer();
        h.saveSlowly();
        final refreshed = h.manager.refreshToken();
        await wait(const Duration(seconds: 1));
        final signedIn = h.signInAsOther();
        await wait(const Duration(seconds: 1));
        h.manager.endSessionError = const OidcException('no browser');
        await expectLater(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://cb'),
          ),
          throwsA(isA<OidcException>()),
        );
        expect(await signedIn, isNull);
        answer.complete();
        expect((await refreshed)?.token.refreshToken, 'rt-2');
        await h.settle();
        expect(await h.storedSubject, _first);
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.revoked, isNot(contains('rt-2')));
      });
    });

    test('the app forgets the user, and nobody is stored', () async {
      await _run((h) async {
        h
          ..events.clear()
          ..saveSlowly();
        final signedIn = h.signInAsOther();
        await wait(const Duration(seconds: 1));
        await h.manager.forgetUser();
        expect(await signedIn, isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(await h.storedSession, isEmpty);
        expect(h.left, [_first]);
      });
    });

    for (final (subject, works) in [
      (_second, true),
      (_first, true),
      (_second, false),
    ]) {
      test("the earlier one's token expires for good, and the sign-in of "
          '$subject ${works ? 'works' : 'fails'}', () async {
        await _run(
          scenario: () => Scenario(refreshToken: null),
          (h) async {
            h
              ..signInSubject = subject
              ..events.clear()
              ..users.clear();
            h.manager
              ..overrideRunsLast = true
              ..inOverride = () async {
                await wait(const Duration(seconds: 3));
                if (!works) throw StateError('app');
              };
            final signedIn = h.signInAsOther()..ignore();
            await wait(const Duration(seconds: 1));
            expect(h.manager.currentUser?.token.accessToken, 'at');
            // What the timer of that token does.
            // ignore: invalid_use_of_protected_member
            h.manager.handleTokenExpired(h.manager.currentUser!.token);
            if (works) {
              expect((await signedIn)?.uid, subject);
              await h.settle();
              expect(h.users.map((user) => user?.uid), [subject]);
              expect(await h.storedRefreshToken(), 'rt-pw');
              expect(h.left, [if (subject != _first) _first]);
            } else {
              await expectLater(signedIn, throwsStateError);
              await h.settle();
              // As without a sign-in.
              expect(h.users, [isNull]);
              expect(await h.storedSession, isEmpty);
              expect(h.left, [_first]);
            }
          },
        );
      });
    }

    for (final isOwn in [false, true]) {
      test(
        "the app isn't asked to save a refresh of the earlier one, "
        '${isOwn ? 'with a token of the app' : 'made by the manager'}',
        () async {
          await _run(scenario: () => Scenario(httpTimeout: null), (h) async {
            final answer = h.refreshGate = Completer();
            final refreshed = h.manager.refreshToken(
              overrideRefreshToken: isOwn ? 'rt-app' : null,
            );
            await wait(const Duration(seconds: 1));
            expect(h.sentRefreshTokens, [if (isOwn) 'rt-app' else 'rt']);
            h
              ..manager.saves.clear()
              ..saveSlowly();
            final signedIn = h.signInAsOther();
            await wait(const Duration(seconds: 1));
            answer.complete();
            expect((await signedIn)?.uid, _second);
            expect(await refreshed, isNull);
            await h.settle();
            expect(h.manager.saves, [_second]);
            expect(h.revoked, containsAll(['rt-2', 'at-2']));
            await h.expectSecond();
          });
        },
      );
    }

    test("the app isn't asked to save the earlier one when the start has "
        'checked them', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            isLoadedTokenAcceptable: (_, _) => true,
            staleDiscovery: true,
            discoveryLoads: true,
          ),
          store: _Store(),
        );
        final document = Completer<void>();
        h.onRequest = (request) async {
          if (request.url == h.wellKnown) await document.future;
        };
        await h.prepare(OidcInitMode.cacheFirst);
        await h.manager.init();
        expect(h.manager.currentUser?.uid, _first);
        // The earlier one is stored until it is over.
        h.manager.inOverride = () => wait(const Duration(seconds: 3));
        final signedIn = h.signInAsOther();
        await wait(const Duration(seconds: 1));
        expect(h.manager.saves, [_second]);
        document.complete();
        await wait(const Duration(seconds: 1));
        expect(await h.storedSubject, _first);
        expect((await signedIn)?.uid, _second);
        await h.settle();
        expect(h.manager.saves, [_second]);
        await h.expectSecond();
        await h.manager.dispose();
      });
    });

    test('the app signs in a third one, who stays when it fails', () async {
      await _run(
        scenario: () => Scenario(refreshClaims: {'sub': 'user-3'}),
        (h) async {
          h.answerFor('user-3');
          h.manager
            ..overrideRunsLast = true
            ..inOverride = () async {
              await h.manager.loginAuthorizationCodeFlow();
              await wait(const Duration(seconds: 3));
              throw StateError('app');
            };
          final signedIn = expectLater(h.signInAsOther(), throwsStateError);
          await wait(const Duration(seconds: 1));
          expect(h.manager.currentUser?.uid, 'user-3');
          final refreshed = h.manager.refreshToken();
          await signedIn;
          expect((await refreshed)?.token.refreshToken, 'rt-2');
          await h.settle();
          expect(h.manager.currentUser?.uid, 'user-3');
          expect(await h.storedSubject, 'user-3');
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.revoked, isNot(contains('rt-2')));
        },
      );
    });

    for (final isLate in [false, true]) {
      test('the session monitor finds the earlier one logged out, '
          '${isLate ? 'after' : 'before'} the new one is stored', () async {
        await _runWithMonitor((h, reportLogout) async {
          final answer = h.signInGate = Completer();
          if (isLate) {
            answer.complete();
            h.saveSlowly();
          }
          final signedIn = h.signInAsOther();
          await wait(const Duration(seconds: 1));
          await reportLogout();
          if (!isLate) {
            // They are signed out at once, as without a sign-in.
            expect(h.signedIn, isFalse);
            answer.complete();
          }
          expect((await signedIn)?.uid, _second);
          await h.settle();
          await h.expectSecond();
          expect(h.left, [_first]);
        });
      });
    }
  });

  group('what was begun for the earlier user ends later:', () {
    test('a refresh, and the session monitor finds them logged out', () async {
      await _runWithMonitor((h, reportLogout) async {
        final answer = h.refreshGate = Completer();
        final refreshed = h.manager.refreshToken();
        await wait(const Duration(seconds: 1));
        expect(h.sentRefreshTokens, ['rt']);
        await reportLogout();
        expect(h.signedIn, isFalse);
        answer.complete();
        expect(await refreshed, isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(await h.storedSession, isEmpty);
        expect(h.left, [_first]);
      });
    });

    test('a refresh, and the app keeps the new session somewhere '
        'else', () async {
      await _run((h) async {
        final answer = h.refreshGate = Completer();
        final refreshed = h.manager.refreshToken();
        await wait(const Duration(seconds: 1));
        h.manager.overrideSaves = 0;
        expect((await h.signInAsOther())?.uid, _second);
        answer.complete();
        expect(await refreshed, isNull);
        await h.settle();
        expect(h.manager.currentUser?.uid, _second);
        expect(h.revoked, containsAll(['rt-2', 'at-2']));
      });
    });

    for (final isUnreadable in [false, true]) {
      test(
        'a silent sign-in, with a store that can${isUnreadable ? 'not' : ''} '
        'be read',
        () async {
          await _run(
            scenario: () => Scenario(refreshToken: null, userInfo: UserInfo.ok),
            (h) async {
              h
                ..answerFor(_first)
                ..manager.web = true;
              final info = h.holdUserInfo(of: 'at-code');
              final browser = h.signInGate = Completer();
              final signedIn = h.signInAsOther();
              await wait(const Duration(seconds: 1));
              final silent = expectLater(
                h.manager.signInSilent(),
                throwsA(isA<OidcException>()),
              );
              await wait(const Duration(seconds: 1));
              browser.complete();
              expect((await signedIn)?.uid, _second);
              h.faulty.isUnreadable = isUnreadable;
              info.complete();
              await silent;
              await h.settle();
              h.faulty.isUnreadable = false;
              await h.expectSecond();
              expect(h.left, [_first]);
              expect(h.revoked, isNot(contains('at-pw')));
            },
          );
        },
      );
    }

    for (final (what, end) in <(String, Future<void> Function(Harness h))>[
      ('somebody else signs in', (h) => h.signInAsOther()),
      ('the app forgets them', (h) => h.manager.forgetUser()),
    ]) {
      test('validateAndSaveUser(), and $what', () async {
        await _run(
          scenario: () => Scenario(userInfo: UserInfo.ok),
          (h) async {
            final info = h.holdUserInfo(of: 'at');
            final again = h.manager.saveCurrentUserAgain();
            await wait(const Duration(seconds: 1));
            await end(h);
            final (user, stored) = (
              h.manager.currentUser,
              await h.storedSession,
            );
            expect(user?.uid, isNot(_first));
            info.complete();
            expect(await again, isNull);
            await h.settle();
            expect(h.manager.currentUser, same(user));
            expect(await h.storedSession, stored);
          },
        );
      });

      test('saveUser(), and $what', () async {
        await _run((h) async {
          h.faulty.delay = const Duration(seconds: 3);
          final saved = h.manager.saveUser(h.manager.currentUser!);
          await wait(const Duration(seconds: 1));
          await end(h);
          await saved;
          await h.settle();
          expect(await h.storedSubject, isNot(_first));
          expect(h.manager.currentUser?.uid, isNot(_first));
        });
      });
    }

    test('saveUser() with the tokens from before they signed in '
        'again', () async {
      await _run((h) async {
        final earlier = h.manager.currentUser!;
        h.signInSubject = _first;
        await h.signInAsOther();
        await h.manager.saveUser(earlier.setAttributes({'of': 'the app'}));
        expect(await h.storedRefreshToken(), 'rt-pw');
        expect((await h.storedSession)[_attributes], contains(_first));
      });
    });

    test('saveUser(), and the manager is disposed, which ends no '
        'session', () async {
      await _run((h) async {
        final saved = h.manager.saveUser(
          h.manager.currentUser!.setAttributes({'of': 'the app'}),
        );
        await h.manager.dispose();
        await saved;
        expect((await h.storedSession)[_attributes], contains('the app'));
      });
    });

    test('forgetUser(), which has told the app and revokes nothing', () async {
      await _run((h) async {
        h.events.clear();
        h.manager.inOverride = () => wait(const Duration(seconds: 3));
        final forgotten = h.manager.forgetUser();
        await wait(const Duration(seconds: 1));
        expect((await h.signInAsOther())?.uid, _second);
        await forgotten;
        await h.settle();
        await h.expectSecond();
        expect(h.left, [_first]);
        expect(h.revoked, isEmpty);
      });
    });
  });

  test('two sign-ins in a row revoke each token once', () async {
    await _run((h) async {
      h
        ..events.clear()
        ..revocationGate = Completer()
        ..saveSlowly();
      final second = h.signInAsOther();
      await wait(const Duration(seconds: 1));
      h.answerFor('user-3');
      final third = h.manager.loginAuthorizationCodeFlow();
      expect((await second)?.uid, _second);
      expect((await third)?.uid, 'user-3');
      h.revocationGate!.complete();
      await h.settle();
      expect(h.manager.currentUser?.uid, 'user-3');
      expect(h.left, [_first, _second]);
      expect(h.revoked, unorderedEquals(['rt', 'at', 'rt-pw', 'at-pw']));
    });
  });

  test('two users of the app with one account at the provider keep its '
      'tokens', () async {
    await inFakeTime(() async {
      late final Harness h;
      h = Harness(
        Scenario(
          getIdToken: (token) async => h.idToken(
            signingKey,
            claims: {'sub': token.accessToken == 'at-pw' ? 'app-2' : 'app-1'},
          ),
        ),
        store: _Store(),
      );
      await h.start(OidcInitMode.blockingValidate);
      h
        ..signInSubject = _first
        ..events.clear();
      expect((await h.signInAsOther())?.uid, 'app-2');
      await h.settle();
      expect(h.left, ['app-1']);
      // For some providers a revocation would end the new session as well.
      expect(h.revoked, isEmpty);
      await h.manager.dispose();
    });
  });

  group('the earlier user stays', () {
    for (final write in [1, 2, 3]) {
      test('when write $write of the new session fails', () async {
        await _run(
          scenario: () => Scenario(userInfo: UserInfo.ok),
          (h) async {
            h.events.clear();
            final before = await h.storedSession;
            h.faulty.failing = write;
            await expectLater(h.signInAsOther(), throwsA(anything));
            await h.settle();
            expect(h.faulty.failing, isNull);
            h.expectFirst();
            expect(await h.storedSession, before);
            expect(h.preLogouts, isEmpty);
            expect(h.revoked, isEmpty);
            // The session goes on.
            expect((await h.manager.refreshToken())?.uid, _first);
          },
        );
      });
    }

    test('when the app fails to save the new one', () async {
      await _run((h) async {
        h.events.clear();
        final before = await h.storedSession;
        h.manager
          ..overrideRunsLast = true
          ..inOverride = () async => throw StateError('app');
        await expectLater(h.signInAsOther(), throwsStateError);
        await h.settle();
        h.expectFirst();
        expect(await h.storedSession, before);
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);
      });
    });

    test('when the app does not accept the new one', () async {
      await _run((h) async {
        h.events.clear();
        final before = await h.storedSession;
        h.manager.refusedSubject = _second;
        expect(await h.signInAsOther(), isNull);
        await h.settle();
        h.expectFirst();
        expect(await h.storedSession, before);
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);
      });
    });

    test('when nothing in the answer says who signed in', () async {
      await _run(
        scenario: () => Scenario(
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyResponse: (response) async => OidcTokenResponse.fromJson(
                {...response.src}..remove('id_token'),
              ),
            ),
          ),
        ),
        (h) async {
          final before = await h.storedSession;
          await expectLater(h.signInAsOther(), throwsA(anything));
          h.expectFirst();
          expect(await h.storedSession, before);
        },
      );
    });

    test('when nobody asked for the sign-in', () async {
      await _run(
        scenario: () => Scenario(refreshToken: null),
        (h) async {
          final before = await h.storedSession;
          h.manager
            ..web = true
            ..authorizationGate = (Completer()..complete());
          await expectLater(
            h.manager.signInSilent(),
            throwsA(isA<OidcException>()),
          );
          await h.settle();
          expect(h.manager.authorizations, 1);
          h.expectFirst();
          expect(await h.storedSession, before);
          expect(h.preLogouts, isEmpty);
        },
      );
    });

    test('when nobody asked, and the answer does not say who it is', () async {
      await _run(
        scenario: () => Scenario(
          refreshToken: null,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyResponse: (response) async => OidcTokenResponse.fromJson(
                {...response.src}..remove('id_token'),
              ),
            ),
          ),
        ),
        (h) async {
          h.manager
            ..web = true
            ..authorizationGate = (Completer()..complete());
          await expectLater(
            h.manager.signInSilent(),
            throwsA(
              isA<OidcException>().having(
                (e) => e.message,
                'message',
                contains("didn't return the id_token"),
              ),
            ),
          );
          await h.settle();
          h.expectFirst();
          expect(h.preLogouts, isEmpty);
        },
      );
    });

    test('when nobody asked, and their keys were not checked yet', () async {
      await inFakeTime(() async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final h = Harness(Scenario())..sessionMonitor = monitor;
        await h.prepare(OidcInitMode.cacheFirst);
        final token =
            jsonDecode((await h.storedSession)[_token]!)
                as Map<String, dynamic>;
        await h.store.setMany(
          _secure,
          values: {
            _token: jsonEncode({...token, 'session_state': 'state'}),
          },
        );
        final keys = h.keysGate = Completer();
        await h.manager.init();
        await wait(const Duration(seconds: 1));
        expect(h.manager.currentUser?.uid, _first);
        expect(h.manager.currentUser?.keystore, isNull);
        expect(monitor.hasListener, isTrue);

        // The provider's session has changed, so the manager asks who is there.
        h.manager.authorizationGate = Completer()..complete();
        monitor.add(const OidcValidMonitorSessionResult(changed: true));
        await wait(const Duration(seconds: 1));
        expect(h.manager.authorizations, 1);
        keys.complete();
        await h.settle();
        expect(h.manager.currentUser?.uid, _first);
        expect(await h.storedRefreshToken(), 'rt');
        expect(h.preLogouts, isEmpty);
        await h.manager.dispose();
        await monitor.close();
      });
    });
  });

  group('a sign-in comes back at the start', () {
    test('and replaces the stored session of another user', () async {
      await _run((h) async {
        await _comeBack(h, subject: _second);
        h.events.clear();
        await h.restart(OidcInitMode.blockingValidate);
        await h.expectSecond();
        final event = h.preLogouts.single;
        expect(event.currentUser, isNull);
        expect(event.unverifiedSubject, _first);
        expect('${event.unverifiedIssuer}', h.issuer);
        expect(h.revoked, ['rt', 'at']);
      });
    });

    test('and is of the same user', () async {
      await _run((h) async {
        await _comeBack(h, subject: _first);
        h.events.clear();
        await h.restart(OidcInitMode.blockingValidate);
        expect(h.manager.currentUser?.uid, _first);
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);
      });
    });

    test('and the stored tokens are of another provider', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(storedClaims: {'iss': 'https://other.example.com'}),
          store: _Store(),
        );
        await h.prepare(OidcInitMode.blockingValidate);
        final stored = await h.storedSession;
        await h.store.removeMany(_secure, keys: stored.keys.toSet());
        await h.manager.init();
        await _comeBack(h, subject: _second);
        await h.store.setMany(_secure, values: stored);
        h.events.clear();
        await h.restart(OidcInitMode.blockingValidate);
        await h.expectSecond();
        expect(h.preLogouts.single.unverifiedSubject, _first);
        // Its tokens are none of this provider's business.
        expect(h.revoked, isEmpty);
        await h.manager.dispose();
      });
    });
  });

  test('a session that is kept with a used-up refresh token is '
      'replaced', () async {
    await inFakeTime(() async {
      final store = _Store();
      final h = Harness(Scenario(accessTokenExpired: true), store: store);
      await h.prepare(OidcInitMode.blockingValidate);
      store.isFull = true;
      await h.manager.init();
      await h.settle();
      expect(h.kept, [OidcStoredSessionKeptReason.storeWriteFailed]);
      expect(await h.storedRefreshToken(), 'rt');
      store.isFull = false;

      await h.signInAsOther();
      await h.settle();
      await h.expectSecond();
      expect(h.preLogouts.single.unverifiedSubject, _first);
      // The one that couldn't be saved is still good at the provider.
      expect(h.revoked, contains('rt-2'));
      await h.manager.dispose();
    });
  });

  group('nobody is signed in, and a silent sign-in', () {
    /// The session of the first user is kept, because the keys can't be loaded
    /// at the start.
    Future<void> withKept(Future<void> Function(Harness h) check) =>
        inFakeTime(() async {
          final h = Harness(Scenario(keys: Keys.connectionError));
          await h.start(OidcInitMode.blockingValidate);
          expect(h.signedIn, isFalse);
          expect(h.manager.keptSession, isNotNull);
          h.scenario.keys = Keys.ok;
          h.events.clear();
          h.manager
            ..web = true
            ..authorizationGate = (Completer()..complete());
          await check(h);
          await h.manager.dispose();
        });

    test('brings somebody else than the stored session, which '
        'stays', () async {
      await withKept((h) async {
        final before = await h.storedSession;
        final kept = h.manager.keptSession;
        await expectLater(
          h.manager.signInSilent(),
          throwsA(isA<OidcException>()),
        );
        await h.settle();
        expect(h.manager.authorizations, 1);
        expect(h.signedIn, isFalse);
        expect(await h.storedSession, before);
        expect(h.manager.keptSession, same(kept));
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);

        // The app starts a normal sign-in then.
        expect((await _withCode(h))?.uid, _second);
        await h.settle();
        expect(h.preLogouts.single.unverifiedSubject, _first);
        expect(h.revoked, ['rt', 'at']);
      });
    });

    test('brings the user of the stored session', () async {
      await withKept((h) async {
        h.signInSubject = _first;
        expect((await h.manager.signInSilent())?.uid, _first);
        await h.settle();
        expect(await h.storedRefreshToken(), 'rt-pw');
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);
      });
    });
  });

  group('in another tab', () {
    Future<void> withTabs(
      Future<void> Function(Tabs tabs, Harness a, Harness b) check,
    ) => withTwoTabs(_plain, (tabs, a, b) async {
      await a.manager.init();
      await check(tabs, a, b);
    });

    // The tab of the sign-in has raised the event.
    test('the new user is taken over', () async {
      await withTabs((tabs, a, b) async {
        await b.manager.init();
        await a.signInAsOther();
        await b.manager.refreshToken();
        await wait(const Duration(seconds: 1));
        expect(b.manager.currentUser?.uid, _second);
        expect(a.preLogouts.single.currentUser?.uid, _first);
        expect(b.preLogouts, isEmpty);
        expect(
          b.users.skipWhile((user) => user == null),
          everyElement(isNotNull),
        );
        expect(oidcSubjectOf((await b.storedSession)[_token]!), _second);
      });
    });

    test('the earlier user is not saved over the new one', () async {
      await withTabs((tabs, a, b) async {
        await b.manager.init();
        await a.signInAsOther();
        final stale = b.manager.currentUser!;
        expect(stale.uid, _first);
        await b.manager.saveUser(stale.setAttributes({'of': _first}));
        final stored = await b.storedSession;
        expect(oidcSubjectOf(stored[_token]!), _second);
        expect(stored[_attributes], '{}');
      });
    });

    test("the new user is published when the app's own saveUser() also has the "
        'earlier one to save', () async {
      await _run((h) async {
        final earlier = h.manager.currentUser!;
        await h.signInAsOther();
        h.manager.inOverride = () => h.manager.saveUser(earlier);
        final saved = await h.manager.validateAndSaveUser(
          user: h.manager.currentUser!.setAttributes({'of': 'the app'}),
          metadata: h.manager.discoveryDocument,
        );
        expect(h.manager.saves.reversed.take(2), [_first, _second]);
        expect(saved?.attributes, {'of': 'the app'});
        expect(h.manager.currentUser, same(saved));
        expect(await h.storedSubject, _second);
        expect((await h.storedSession)[_attributes], '{"of":"the app"}');
      });
    });

    for (final isReplaced in [true, false]) {
      test('a user whom the app checks and saves again is '
          '${isReplaced ? 'not published after that' : 'published if nobody '
                    'else has signed in'}', () async {
        await withTabs((tabs, a, b) async {
          await b.manager.init();
          if (isReplaced) await a.signInAsOther();
          final held = b.manager.currentUser!;
          final before = await b.storedSession;
          b.users.clear();
          final saved = await b.manager.validateAndSaveUser(
            user: held.setAttributes({'of': 'the app'}),
            metadata: b.manager.discoveryDocument,
          );
          await wait(const Duration(seconds: 1));
          if (isReplaced) {
            expect(saved, isNull);
            expect(b.manager.currentUser, same(held));
            expect(b.users, isEmpty);
            expect(await b.storedSession, before);
          } else {
            expect(saved?.attributes, {'of': 'the app'});
            expect(b.manager.currentUser, same(saved));
            expect(b.users, [same(saved)]);
            expect((await b.storedSession)[_attributes], '{"of":"the app"}');
          }
        });
      });
    }

    for (final subject in [_first, 'user-3']) {
      test('the new user is replaced by $subject in a tab that still has the '
          'earlier one', () async {
        await _run((h) async {
          await h.saveInAnotherTab(subject: _second);
          h
            ..signInSubject = subject
            ..events.clear();
          expect((await h.signInAsOther())?.uid, subject);
          await h.settle();
          expect(await h.storedSubject, subject);
          // The other tab has raised the event of the earlier one.
          expect(h.left, ['stored $_second']);
          expect(h.revoked, unorderedEquals(['rt-tab', 'at-tab']));
        });
      });
    }

    test('a session is replaced that does not say whose it is', () async {
      await _run((h) async {
        await h.manager.forgetUser();
        await h.settle();
        await h.saveInAnotherTab(subject: null);
        h.events.clear();
        expect((await h.signInAsOther())?.uid, _second);
        await h.settle();
        expect(h.preLogouts, isEmpty);
        expect(h.revoked, isEmpty);
      });
    });

    test('a refresh of the earlier user ends after the sign-in', () async {
      await withTabs((tabs, a, b) async {
        await b.manager.init();
        final held = tabs.holdNextRefresh(answered: true);
        final refreshed = b.manager.refreshToken();
        await held.arrived;
        expect((await a.signInAsOther())?.uid, _second);
        held.letGo();
        await refreshed;
        await wait(const Duration(seconds: 5));
        expect(b.manager.currentUser?.uid, _second);
        expect(b.revoked, unorderedEquals(['rt-2', 'at-2']));
      });
    });

    for (final (userInfo, write) in [
      (UserInfo.off, 1),
      (UserInfo.ok, 1),
      (UserInfo.ok, 2),
    ]) {
      test('the earlier user is saved while the tab of the sign-in hangs, '
          'user info ${userInfo.name}, write $write', () async {
        await withTwoTabs(() => Scenario(userInfo: userInfo), (
          tabs,
          a,
          b,
        ) async {
          await a.store.setMany(
            _secure,
            values: {
              _userInfo: jsonEncode({'sub': _first}),
              _attributes: jsonEncode({'of': _first}),
            },
          );
          await a.manager.init();
          await b.manager.init();
          final hang = Completer<void>();
          var left = write;
          tabs.store.beforeChange = ({required isWrite}) async {
            if (isWrite && left-- == 1) await hang.future;
          };
          final signedIn = a.signInAsOther();
          await wait(const Duration(seconds: 2));
          expect(left, 0);
          await b.manager.refreshToken();
          expect(tabs.locks.takeOvers, greaterThan(0));
          hang.complete();
          await signedIn;
          await wait(const Duration(seconds: 1));
          final stored = await a.storedSession;
          final other = await a.storedSubject == _first ? _second : _first;
          expect(
            '${stored[_userInfo]} ${stored[_attributes]}',
            isNot(contains(other)),
          );
        });
      });
    }

    test("the earlier user's new refresh token is saved while the tab of the "
        'refresh hangs', () async {
      await withTwoTabs(() => Scenario(userInfo: UserInfo.ok), (
        tabs,
        a,
        b,
      ) async {
        await a.manager.init();
        await b.manager.init();
        // Nothing but the refresh token of the answer can be used.
        b.scenario.refresh = Refresh.forgedSigner;
        final hang = Completer<void>();
        var isHanging = false;
        tabs.store.beforeChange = ({required isWrite}) async {
          if (isWrite && !isHanging) {
            isHanging = true;
            await hang.future;
          }
        };
        final refreshed = b.manager.refreshToken().then(
          (_) {},
          onError: (_) {},
        );
        await wait(const Duration(seconds: 2));
        expect(isHanging, isTrue);
        expect((await a.signInAsOther())?.uid, _second);
        expect((await a.storedSession)[_userInfo], contains(_second));
        expect(tabs.locks.takeOvers, greaterThan(0));
        hang.complete();
        await refreshed;
        final stored = await a.storedSession;
        final other = await a.storedSubject == _first ? _second : _first;
        expect(
          '${stored[_userInfo]} ${stored[_attributes]}',
          isNot(contains(other)),
        );
      });
    });

    test('a silent sign-in of the earlier user is refused', () async {
      await withTwoTabs(() => Scenario(refreshToken: null), (tabs, a, b) async {
        await a.manager.init();
        await b.manager.init();
        await a.signInAsOther();
        final before = await a.storedSession;
        expect(b.manager.currentUser?.uid, _first);
        b
          ..signInSubject = _first
          ..manager.web = true
          ..manager.authorizationGate = (Completer()..complete());
        await expectLater(
          b.manager.signInSilent(),
          throwsA(isA<OidcException>()),
        );
        expect(b.manager.authorizations, 1);
        expect(await a.storedSession, before);
      });
    });

    test('a start under way ends with the new user', () async {
      await withTabs((tabs, a, b) async {
        final keys = b.keysGate = Completer();
        final started = b.manager.init();
        await wait(const Duration(seconds: 1));
        await a.signInAsOther();
        keys.complete();
        await started;
        await wait(const Duration(seconds: 1));
        expect(b.manager.currentUser?.uid, _second);
        expect(oidcSubjectOf((await b.storedSession)[_token]!), _second);
      });
    });
  });

  group('the session ends in other ways', () {
    test('forgetUser() during a logout() leaves no token behind', () async {
      await _run((h) async {
        final refresh = h.refreshGate = Completer();
        final browser = h.manager.endSessionGate = Completer();
        unawaited(h.manager.refreshToken().then((_) {}, onError: (_) {}));
        await wait(const Duration(seconds: 1));
        final loggedOut = h.manager.logout(
          // Otherwise the logout doesn't wait for the browser.
          postLogoutRedirectUriOverride: Uri.parse('app://cb'),
        );
        await wait(const Duration(seconds: 1));
        refresh.complete();
        await wait(const Duration(seconds: 1));
        expect(h.manager.currentUser?.token.refreshToken, 'rt-2');

        await h.manager.forgetUser();
        browser.complete();
        await loggedOut;
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(h.revoked, unorderedEquals(['rt', 'at', 'rt-2', 'at-2']));
      });
    });

    for (final (name, end) in <(String, Future<void> Function(Harness h))>[
      ('forgetUser()', (h) => h.manager.forgetUser()),
      ('logout()', (h) => h.manager.logout()),
      ('another user signs in', (h) => h.signInAsOther()),
    ]) {
      test('$name, and there is only an ID token', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(), store: _Store());
          await h.startWithIdTokenOnly();
          await end(h);
          await h.settle();
          expect(h.manager.currentUser?.uid, isNot(_first));
          expect(h.left, [_first]);
          expect(h.revoked, isEmpty);
          await h.manager.dispose();
        });
      });
    }

    test('another tab has saved a session with only an ID token after '
        'forgetUser() ended one', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(), store: _Store());
        await h.startWithIdTokenOnly();
        await h.manager.forgetUser();
        await h.saveInAnotherTab(token: h.idTokenOnly('user-3'));
        await h.signInAsOther();
        await h.settle();
        expect(h.left, [_first, 'stored user-3']);
        await h.manager.dispose();
      });
    });

    for (final (check, isAcceptable) in [('checked', null), ('used', true)]) {
      test('forgetUser() fails to delete the session, which is $check again '
          'before another user signs in', () async {
        await _run(
          scenario: () => Scenario(
            isLoadedTokenAcceptable: (_, _) => isAcceptable,
          ),
          (h) async {
            h.events.clear();
            h.faulty.failsToRemove = true;
            await expectLater(h.manager.forgetUser(), throwsStateError);
            expect(h.signedIn, isFalse);
            expect(h.left, [_first]);
            expect((await h.manager.restoreSession())?.uid, _first);
            h.faulty.failsToRemove = false;
            h.events.clear();
            expect((await h.signInAsOther())?.uid, _second);
            await h.settle();
            expect(h.left, [_first]);
            expect(h.revoked, unorderedEquals(['rt', 'at']));
            await h.expectSecond();
          },
        );
      });
    }

    test('the session monitor finds the user logged out, and the store does '
        'not end the removal before another one has signed in', () async {
      await _runWithMonitor((h, reportLogout) async {
        final removal = h.faulty.removalGate = Completer();
        await reportLogout();
        await wait(const Duration(seconds: 5));
        expect(h.signedIn, isFalse);
        expect((await h.signInAsOther())?.uid, _second);
        await h.settle();
        await h.expectSecond();
        removal.complete();
        await h.settle();
        await h.expectSecond();
        expect(h.left, [_first]);
      });
    });

    test('the session monitor finds the user logged out, and the app takes '
        'its time to clean up while another one signs in', () async {
      await _runWithMonitor((h, reportLogout) async {
        h.manager.inOverride = () => wait(const Duration(seconds: 20));
        await reportLogout();
        await wait(const Duration(seconds: 5));
        expect(h.signedIn, isFalse);
        h.manager.inOverride = null;
        expect((await h.signInAsOther())?.uid, _second);
        // So the new session couldn't be written once more.
        h.faulty.isFull = true;
        await h.settle();
        await h.expectSecond();
        expect(h.left, [_first]);
      });
    });

    for (final subject in [_first, _second]) {
      test('a refused user, but the tab goes on with a session of $subject '
          'that another one saved', () async {
        await _run(
          scenario: () => Scenario(refresh: Refresh.invalidGrant),
          (h) async {
            h.manager.onForget = () async {
              h.manager.onForget = null;
              await h.saveInAnotherTab(subject: subject);
              await h.manager.loadCachedTokens(forceRebuild: true);
            };
            h.events.clear();
            await h.manager.refreshToken().then((_) {}, onError: (_) {});
            await h.settle();
            expect(h.manager.currentUser?.uid, subject);
            expect(await h.storedRefreshToken(), 'rt-tab');
            // Nothing was deleted here.
            expect(h.preLogouts, isEmpty);
          },
        );
      });
    }
  });
}
