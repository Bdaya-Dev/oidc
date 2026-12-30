// A secure store that can't be read: the app starts with nobody signed in, the
// session stays, and nothing is written until a sign-in starts.

import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;

/// Behaves like the default store on Android. While [broken], a read or a
/// removal of secure values throws and changes nothing. A write starts the
/// file over: every secure value is gone, and the store works again.
class _BreakableStore extends OidcMemoryStore {
  bool broken = false;

  /// Runs before a secure read, with its number.
  void Function(int read)? onRead;
  int reads = 0;

  /// Runs before a secure write and may throw. The write changes nothing then.
  void Function(Map<String, String> values)? onWrite;

  /// The keys of every secure write and removal.
  final List<String> changes = [];

  /// How often a write started the file over.
  int startedOver = 0;

  /// Runs after a secure write, before its caller hears of it.
  Future<void> Function(Iterable<String> keys)? afterWrite;

  Never _fail() => throw StateError('stored-text');

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      onRead?.call(++reads);
      if (broken) _fail();
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      onWrite?.call(values);
      changes.addAll(values.keys);
      if (broken) {
        broken = false;
        startedOver++;
        await super.removeMany(_secure, keys: await super.getAllKeys(_secure));
      }
    }
    await super.setMany(namespace, values: values, managerId: managerId);
    if (namespace == _secure) await afterWrite?.call(values.keys);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      if (broken) _fail();
      changes.addAll(keys);
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }

  /// Every secure value, read past the failure.
  Future<Map<String, String>> get content async =>
      super.getMany(_secure, keys: await super.getAllKeys(_secure));
}

class _Setup {
  _Setup(this.mode, {this.registersClient = false, Scenario? scenario})
    : h = Harness(
        scenario ?? Scenario(),
        store: _BreakableStore(),
        registersClient: registersClient,
      );

  final OidcInitMode mode;
  final bool registersClient;
  final Harness h;

  _BreakableStore get store => h.store as _BreakableStore;
  TestManager get manager => h.manager;
  late Map<String, String> before;

  List<OidcStoredSessionKeptEvent> get kept =>
      h.events.whereType<OidcStoredSessionKeptEvent>().toList();

  /// Starts once with a store that works, so that the session and the client
  /// registration are stored, then again with a broken one.
  Future<void> startBroken({bool session = true}) async {
    await h.start(mode);
    expect(h.signedIn, isTrue);
    if (!session) await manager.forgetUser();
    forgetHistory();
    before = await store.content;
    store.broken = true;
    await h.restart(mode);
  }

  Future<void> restart() async {
    forgetHistory();
    await h.restart(mode);
  }

  void forgetHistory() {
    h.events.clear();
    h.users.clear();
    h.requests.clear();
    h.tokenClients.clear();
    store.changes.clear();
  }

  /// Nobody is signed in, and nothing was sent or stored for it.
  Future<void> expectKept() async {
    expect(manager.currentUser, isNull);
    expect(kept.single.reason, OidcStoredSessionKeptReason.storeUnavailable);
    expect(kept.single.retryMayHelp, isTrue);
    expect(manager.keptSession, same(kept.single));
    expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
    await expectUntouched();
  }

  Future<void> expectUntouched() async {
    expect(store.changes, isEmpty);
    expect(await store.content, before);
    expect(h.requests, isNot(contains('POST /register')));
  }

  /// Answers the next sign-ins in the browser.
  void answerSignIn() => manager.onAuthorize = (request) {
    h.codeNonce = request.nonce;
    return OidcAuthorizeResponse.fromJson({
      'code': 'code',
      'state': request.state,
    });
  };

  Future<void> dispose() => manager.dispose();
}

void _test(
  String name,
  Future<void> Function(OidcInitMode mode) body,
) {
  for (final mode in OidcInitMode.values) {
    test(
      '$name, ${mode.name}',
      () => inFakeTime(() => body(mode), seconds: 8000),
    );
  }
}

bool _isRegistration(String key) =>
    key.startsWith(OidcUserManagerBase.clientRegistrationKeyPrefix);

final Matcher _unreadable = throwsA(
  isA<OidcException>().having(
    (e) => e.message,
    'message',
    contains('secure store could not be read'),
  ),
);

void main() {
  group('start-up', () {
    _test('starts, keeps the session, and a retry signs in', (mode) async {
      final records = <LogRecord>[];
      final logs = Logger.root.onRecord.listen(records.add);
      final s = _Setup(mode);
      await s.startBroken();
      await s.expectKept();

      // A retry that fails changes nothing either.
      expect(await s.manager.restoreSession(), isNull);
      await s.h.settle();
      expect(s.kept, hasLength(2));
      expect(s.manager.keptSession, same(s.kept.last));
      await s.expectUntouched();

      s.store.broken = false;
      final restored = await s.manager.restoreSession();
      expect(restored?.uid, 'user-1');
      expect(restored?.keystore, isNotNull);
      expect(s.manager.keptSession, isNull);
      await s.dispose();
      await logs.cancel();
      final text = records.map((r) => '${r.message} ${r.error}').join();
      expect(text, contains('StateError'));
      expect(text, isNot(contains('stored-text')));
    });

    _test('the next start signs in from the stored session', (mode) async {
      final s = _Setup(mode);
      await s.startBroken();
      s.store.broken = false;
      await s.restart();
      expect(s.manager.currentUser?.uid, 'user-1');
      expect(s.kept, isEmpty);
      await s.dispose();
    });

    _test('a store whose key is gone allows a new sign-in', (mode) async {
      final s = _Setup(mode);
      await s.startBroken();
      await s.expectKept();
      s.answerSignIn();
      final user = await s.manager.loginAuthorizationCodeFlow();
      expect(user?.uid, 'user-1');
      expect(s.manager.keptSession, isNull);
      await s.restart();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      await s.dispose();
    });

    for (final failing in [1, 2]) {
      test('cache-first: only read $failing before the check fails', () {
        return inFakeTime(() async {
          final s = _Setup(OidcInitMode.cacheFirst);
          await s.h.start(s.mode);
          s.forgetHistory();
          s.store
            ..reads = 0
            ..onRead = (read) => s.store.broken = read == failing;
          await s.h.restart(s.mode);
          expect(s.manager.currentUser?.keystore, isNotNull);
          expect(s.kept, isEmpty);
          await s.dispose();
        });
      });
    }
  });

  group('client registration', () {
    _test('waits for a store that works again', (mode) async {
      final s = _Setup(mode, registersClient: true);
      await s.startBroken();
      await s.expectKept();
      expect(s.manager.clientRegistration, isNull);

      s.store.broken = false;
      s.h.scenario.refresh = Refresh.ok;
      expect((await s.manager.restoreSession())?.uid, 'user-1');
      expect(s.manager.clientCredentials.clientId, 'client-1');
      await s.manager.refreshToken();
      expect(s.h.tokenClients, ['client-1']);
      expect(s.h.registrations, 1);
      await s.dispose();
    });

    test('a store that fails for one read only still signs in', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.h.start(s.mode);
        s.store
          ..reads = 0
          ..onRead = (read) => s.store.broken = read == 1;
        await s.h.restart(s.mode);
        expect(s.manager.currentUser?.uid, 'user-1');
        expect(s.manager.clientCredentials.clientId, 'client-1');
        expect(s.h.registrations, 1);
        await s.dispose();
      });
    });

    _test('a sign-in with a lost key registers and is kept', (mode) async {
      final s = _Setup(mode, registersClient: true);
      await s.startBroken();
      s
        ..answerSignIn()
        ..forgetHistory();
      expect(await s.manager.loginAuthorizationCodeFlow(), isNotNull);
      expect(s.h.tokenClients, ['client-2']);
      // Android can end the app while the browser is open.
      expect(
        s.store.changes.first,
        startsWith(OidcUserManagerBase.clientRegistrationKeyPrefix),
      );

      await s.restart();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
      expect(s.manager.clientCredentials.clientId, 'client-2');
      expect(s.h.registrations, 2);
      await s.dispose();
    });

    _test('a cancelled sign-in keeps the new registration', (mode) async {
      final s = _Setup(mode, registersClient: true);
      await s.startBroken();
      expect(await s.manager.loginAuthorizationCodeFlow(), isNull);
      expect(s.manager.currentUser, isNull);

      s.answerSignIn();
      expect(await s.manager.loginAuthorizationCodeFlow(), isNotNull);
      expect(s.h.registrations, 2);
      await s.dispose();
    });

    test('a sign-in after a failed check stores it again', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.cacheFirst, registersClient: true);
        await s.h.start(s.mode);
        s.store
          ..reads = 0
          // The token, the registration and the user are read, the check fails.
          ..onRead = (read) => s.store.broken = read >= 4;
        await s.h.restart(s.mode);
        expect(s.manager.keptSession, isNotNull);
        expect(s.manager.clientCredentials.clientId, 'client-1');

        s.answerSignIn();
        s.store.onRead = null;
        expect(await s.manager.loginAuthorizationCodeFlow(), isNotNull);
        await s.restart();
        expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
        expect(s.manager.clientCredentials.clientId, 'client-1');
        expect(s.h.registrations, 1);
        await s.dispose();
      });
    });

    test('a sign-in does not store it again once it is forgotten', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.cacheFirst, registersClient: true);
        await s.h.start(s.mode);
        s.store
          ..reads = 0
          ..onRead = (read) => s.store.broken = read >= 4;
        await s.h.restart(s.mode);
        expect(s.manager.clientRegistration, isNotNull);

        s.store
          ..onRead = null
          ..broken = false;
        await s.manager.forgetClientRegistration();
        s.store.broken = true;
        s.answerSignIn();
        expect(await s.manager.loginAuthorizationCodeFlow(), isNotNull);
        expect(s.store.startedOver, 1);
        expect((await s.store.content).keys.where(_isRegistration), isEmpty);
        await s.dispose();
      });
    });

    _test('a refresh does not store it again once it is forgotten', (
      mode,
    ) async {
      final s = _Setup(mode, registersClient: true);
      await s.h.start(s.mode);
      await s.manager.forgetClientRegistration();
      s.h.onRequest = (request) async {
        if (request.url.path == '/token') {
          s.store.onRead = (_) => s.store.broken = true;
        }
      };
      await Future<void>.delayed(const Duration(hours: 1));
      expect(s.store.startedOver, 1);
      expect((await s.store.content).keys.where(_isRegistration), isEmpty);
      await s.dispose();
    });

    _test('a refresh does not undo an update that is being stored', (
      mode,
    ) async {
      final s = _Setup(mode, registersClient: true);
      await s.h.start(s.mode);
      final written = Completer<void>();
      final refreshed = Completer<void>();
      Future<void>? reading;
      s.store.afterWrite = (keys) async {
        if (written.isCompleted) {
          refreshed.complete();
        } else if (keys.any(_isRegistration)) {
          written.complete();
          await refreshed.future;
        }
      };
      s.h.onRequest = (request) async {
        if (request.url.path == '/token') {
          reading = s.manager.readClientRegistration();
          await written.future;
          s.store.onRead = (_) => s.store.broken = true;
        }
      };
      await Future<void>.delayed(const Duration(hours: 1));
      await reading;
      expect(s.store.startedOver, 1);
      expect(s.manager.clientRegistration?.registrationAccessToken, 'rat-2');
      expect(jsonEncode(await s.store.content), contains('rat-2'));
      await s.dispose();
    });

    test('the password and implicit sign-ins resolve it too', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        s.store.broken = false;
        expect(
          await s.manager.loginPassword(username: 'u', password: 'p'),
          isNotNull,
        );
        expect(s.h.tokenClients, ['client-1']);

        await s.startAgainBroken();
        s.store.broken = false;
        String? client;
        s.manager.onAuthorize = (request) {
          client = request.clientId;
          throw const OidcException('closed');
        };
        await expectLater(
          s.manager.loginImplicitFlow(responseType: ['id_token']),
          throwsA(isA<OidcException>()),
        );
        expect(client, 'client-1');
        expect(s.h.registrations, 1);
        await s.dispose();
      });
    });

    test('a failed registration is tried again at the sign-in', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        // The store works again, but holds no registration.
        s.store.broken = false;
        await s.store.removeMany(
          _secure,
          keys: {
            for (final key in s.before.keys)
              if (_isRegistration(key)) key,
          },
        );
        s.h.onRequest = (request) async {
          if (request.url.path == '/register') throw StateError('offline');
        };
        expect(await s.manager.restoreSession(), isNull);
        expect(
          s.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.checkFailed,
        );
        expect(await s.h.sessionKept, isTrue);

        s.h.onRequest = null;
        s.answerSignIn();
        expect(await s.manager.loginAuthorizationCodeFlow(), isNotNull);
        expect(s.h.tokenClients, ['client-2']);
        await s.dispose();
      });
    });

    test('the device sign-in resolves it too', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        s.store.broken = false;
        String? client;
        s.h.onRequest = (request) async {
          if (request.url.path == '/device') {
            client = request.bodyFields['client_id'];
            throw StateError('enough');
          }
        };
        await expectLater(
          s.manager.loginDeviceCodeFlow(
            discoveryDocumentOverride: OidcProviderMetadata.fromJson({
              ...s.manager.discoveryDocument.src,
              'device_authorization_endpoint': '${s.h.issuer}/device',
            }),
          ),
          throwsA(anything),
        );
        expect(client, 'client-1');
        await s.dispose();
      });
    });

    test('two sign-ins at once register one client', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        await Future.wait([
          s.manager.loginAuthorizationCodeFlow(),
          s.manager.loginAuthorizationCodeFlow(),
        ]);
        expect(s.h.registrations, 2);
        await s.dispose();
      });
    });

    test('what needs a client throws until there is one', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        s.h.requests.clear();
        final needsClient = throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('client registration'),
          ),
        );
        await expectLater(s.manager.exchange('t'), needsClient);
        await expectLater(s.manager.introspectToken(token: 't'), needsClient);
        expect(s.h.requests, isEmpty);
        await s.expectUntouched();
        await s.dispose();
      });
    });

    test('a sign-out finds it and ends the waiting session', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        s.store.broken = false;
        await s.manager.logout();
        expect(await s.h.sessionKept, isFalse);
        expect(s.h.endSessions.single.clientId, 'client-1');
        await s.dispose();
      });
    });

    test('a sign-out sends nothing as a client that is not registered', () {
      return inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.startBroken();
        // The session can be read again, the registration can't.
        s.store
          ..broken = false
          ..reads = 0
          ..onRead = (read) => s.store.broken = read > 1;
        await expectLater(s.manager.logout(), throwsA(isA<OidcException>()));
        expect(s.store.reads, greaterThan(1));
        expect(s.h.revoked, isEmpty);
        expect(s.h.endSessions, isEmpty);

        s.store
          ..onRead = null
          ..broken = false;
        expect(await s.h.sessionKept, isFalse);
        await s.dispose();
      });
    });

    test('a pending sign-in result waits for the next start', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate, registersClient: true);
        await s.h.start(s.mode);
        OidcAuthorizeRequest? sent;
        s.manager.onAuthorize = (request) {
          sent = request;
          throw const OidcException('the page is gone');
        };
        await expectLater(
          s.manager.loginAuthorizationCodeFlow(),
          throwsA(isA<OidcException>()),
        );
        s.h.codeNonce = sent!.nonce;
        await s.store.setStateResponseData(
          state: sent!.state!,
          stateData: 'app://cb?code=code&state=${sent!.state}',
        );

        s
          ..forgetHistory()
          ..before = await s.store.content;
        s.store.broken = true;
        await s.h.restart(s.mode);
        await s.expectKept();
        expect(s.h.tokenClients, isEmpty);

        s.store.broken = false;
        await s.restart();
        expect(s.manager.currentUser?.token.refreshToken, 'rt-code');
        await s.dispose();
      });
    });
  });

  group('writes without a sign-in', () {
    for (final registersClient in [false, true]) {
      test('silent sign-ins throw, client registration $registersClient', () {
        return inFakeTime(() async {
          final s = _Setup(
            OidcInitMode.cacheFirst,
            registersClient: registersClient,
          );
          await s.startBroken();
          s.manager.web = true;
          for (final signIn in [
            s.manager.signInSilent,
            () => s.manager.loginAuthorizationCodeFlow(
              promptOverride: ['none'],
            ),
            () => s.manager.loginAuthorizationCodeFlow(
              extraParameters: {'prompt': 'none'},
            ),
            () => s.manager.loginImplicitFlow(
              responseType: ['id_token'],
              promptOverride: ['none'],
            ),
          ]) {
            await expectLater(signIn(), _unreadable);
          }
          expect(s.manager.authorizations, 0);
          await s.expectUntouched();

          // The store works again, so they run.
          s.store.broken = false;
          await s.manager.signInSilent();
          expect(s.manager.authorizations, 1);
          await s.dispose();
        });
      });
    }

    test('a sign-in is silent too when the settings ask for no prompt', () {
      return inFakeTime(() async {
        final s = _Setup(
          OidcInitMode.cacheFirst,
          scenario: Scenario(prompt: ['none']),
        );
        await s.startBroken();
        for (final signIn in [
          s.manager.loginAuthorizationCodeFlow,
          () => s.manager.loginImplicitFlow(responseType: ['id_token']),
        ]) {
          await expectLater(signIn(), _unreadable);
        }
        expect(s.manager.authorizations, 0);
        await s.expectUntouched();
        await s.dispose();
      });
    });

    // A browser opens a popup only right after a click.
    test('a sign-in opens its popup before it waits for the store', () {
      return inFakeTime(() async {
        final s = _Setup(OidcInitMode.cacheFirst);
        await s.startBroken();
        for (final signIn in [
          s.manager.loginAuthorizationCodeFlow,
          () => s.manager.loginImplicitFlow(responseType: ['id_token']),
        ]) {
          s.manager.redirectsPrepared = 0;
          s.store.broken = true;
          final signingIn = signIn();
          expect(s.manager.redirectsPrepared, 1);
          await signingIn;
        }
        await s.dispose();
      });
    });

    for (final (name, signIn) in <(String, Future<void> Function(TestManager))>[
      ('password', (m) => m.loginPassword(username: 'u', password: 'p')),
      ('code', (m) => m.loginAuthorizationCodeFlow()),
      ('implicit', (m) => m.loginImplicitFlow(responseType: ['id_token'])),
    ]) {
      test("are allowed after a sign-in's own write, $name", () async {
        await inFakeTime(() async {
          final s = _Setup(OidcInitMode.blockingValidate);
          await s.startBroken();
          await signIn(s.manager);
          // Reads fail again, but none is needed.
          s.store.onRead = (_) => s.store.broken = true;
          final before = s.manager.authorizations;
          await s.manager.loginAuthorizationCodeFlow(promptOverride: ['none']);
          expect(s.manager.authorizations, before + 1);
          await s.dispose();
        });
      });
    }

    test('are allowed after a read that finds nothing', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate);
        await s.startBroken(session: false);
        await s.expectKept();
        s.store.broken = false;
        expect(await s.manager.restoreSession(), isNull);
        expect(s.manager.keptSession, isNull);
        s.manager.web = true;
        await s.manager.signInSilent();
        expect(s.manager.authorizations, 1);
        expect(s.store.changes, isNotEmpty);
        await s.dispose();
      });
    });

    _test('a refresh stores its new token after a retry', (mode) async {
      final s = _Setup(mode);
      await s.startBroken();
      s.store.broken = false;
      s.h.scenario.refresh = Refresh.ok;
      await s.manager.restoreSession();
      await Future<void>.delayed(const Duration(hours: 1));
      expect(s.h.sentRefreshTokens, isNotEmpty);
      expect(await s.h.storedRefreshToken(), 'rt-2');
      await s.restart();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-2');
      await s.dispose();
    });

    _test('a refresh stores its new token after a sign-in', (mode) async {
      final s = _Setup(mode);
      await s.startBroken();
      s.answerSignIn();
      s.h.scenario.refresh = Refresh.ok;
      await s.manager.loginAuthorizationCodeFlow();
      await Future<void>.delayed(const Duration(hours: 1));
      expect(s.h.sentRefreshTokens, isNotEmpty);
      expect(await s.h.storedRefreshToken(), 'rt-2');
      await s.restart();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-2');
      await s.dispose();
    });

    _test('a refresh whose last read fails loses no client', (mode) async {
      final s = _Setup(mode, registersClient: true);
      await s.h.start(mode);
      s.forgetHistory();
      s.h.onRequest = (request) async {
        if (request.url.path == '/token') {
          s.store.onRead = (_) => s.store.broken = true;
        }
      };
      await Future<void>.delayed(const Duration(hours: 1));
      expect(s.h.sentRefreshTokens, ['rt']);
      expect(s.store.startedOver, 1);

      s.h.onRequest = null;
      s.store
        ..onRead = null
        ..broken = false;
      await s.restart();
      expect(s.manager.currentUser?.token.refreshToken, 'rt-2');
      expect(s.manager.clientCredentials.clientId, 'client-1');
      expect(s.h.registrations, 1);
      await s.dispose();
    });

    for (final tokenIsRefused in [false, true]) {
      _test(
        'a sign-in whose last read fails loses no client, '
        '${tokenIsRefused ? 'nor when the token cannot be stored' : 'stored'}',
        (mode) async {
          final s = _Setup(mode, registersClient: true);
          await s.h.start(mode);
          s.forgetHistory();
          s.h.signInSubject = 'user-1';
          s.h.onRequest = (request) async {
            if (request.url.path == '/token') {
              s.store.onRead = (_) {
                s.store
                  ..onRead = null
                  ..broken = true;
              };
            }
          };
          if (tokenIsRefused) {
            s.store.onWrite = (values) {
              if (values.containsKey(OidcConstants_Store.currentToken)) {
                throw StateError('no space left');
              }
            };
          }
          final signIn = s.manager.loginPassword(username: 'u', password: 'p');
          if (tokenIsRefused) {
            await expectLater(signIn, throwsStateError);
          } else {
            await signIn;
          }
          expect(s.store.startedOver, 1);

          s.h.onRequest = null;
          s.store.onWrite = null;
          await s.restart();
          expect(
            s.manager.currentUser?.token.refreshToken,
            tokenIsRefused ? null : 'rt-pw',
          );
          expect(s.manager.clientCredentials.clientId, 'client-1');
          expect(s.h.registrations, 1);
          await s.dispose();
        },
      );
    }

    test('a refresh with a token of the app waits for the store', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.blockingValidate);
        await s.startBroken();
        await expectLater(
          s.manager.refreshToken(overrideRefreshToken: 'mine'),
          _unreadable,
        );
        expect(s.h.sentRefreshTokens, isEmpty);
        await s.expectUntouched();
        await s.dispose();
      });
    });

    test('managing the client throws and sends nothing', () async {
      await inFakeTime(() async {
        final s = _Setup(OidcInitMode.cacheFirst, registersClient: true);
        await s.h.start(s.mode);
        s
          ..forgetHistory()
          ..before = await s.store.content;
        s.store
          ..reads = 0
          ..onRead = (read) => s.store.broken = read >= 4;
        await s.h.restart(s.mode);
        expect(s.manager.clientRegistration, isNotNull);
        await expectLater(s.manager.readClientRegistration(), _unreadable);
        await expectLater(
          s.manager.updateClientRegistration(),
          _unreadable,
        );
        expect(s.h.requests, isNot(contains('GET /register/client')));
        await s.expectUntouched();

        s.store
          ..onRead = null
          ..broken = false;
        await s.manager.readClientRegistration();
        expect(jsonEncode(await s.store.content), contains('rat-2'));
        await s.dispose();
      });
    });
  });
}

extension on _Setup {
  Future<void> startAgainBroken() async {
    store.broken = true;
    await h.restart(mode);
  }
}
