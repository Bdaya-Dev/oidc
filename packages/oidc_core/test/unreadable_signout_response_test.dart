// Generating the RSA key takes longer than the default timeout in a browser.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// A stored sign-out (end-session) response completes the sign-out, whatever its
// URL holds: the key it is stored under already names the sign-out.

const _issuer = 'https://op.example.com';
final Uri _wellKnown = Uri.parse('$_issuer/.well-known/openid-configuration');
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

/// Responses whose URL does not give the state back.
const _bad = <String, String>{
  'an undecodable parameter': 'app://cb?state=state-1&x=%FF',
  'an undecodable state': 'app://cb?state=%FF',
  'the state in the fragment': 'app://cb#state=state-1',
  'the state given twice': 'app://cb?state=state-1&state=other',
  'a normal query': 'app://cb?state=state-1',
};

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.store,
    required super.httpClient,
    required OidcInitMode mode,
    super.id,
  }) : super.lazy(
         discoveryDocumentUri: _wellKnown,
         clientCredentials: const OidcClientAuthentication.none(
           clientId: 'client-1',
         ),
         keyStore: JsonWebKeyStore()..addKey(_signingKey),
         settings: OidcUserManagerSettings(
           redirectUri: Uri.parse('app://cb'),
           initMode: mode,
         ),
       );

  @override
  bool get isWeb => false;

  /// How often the stored tokens were loaded.
  int tokenLoads = 0;

  @override
  Future<void> loadCachedTokens({bool forceRebuild = false}) {
    tokenLoads++;
    return super.loadCachedTokens(forceRebuild: forceRebuild);
  }

  /// The `session_state` of every end-session confirmation that was started.
  final confirmations = <String?>[];

  @override
  Future<void> startEndSessionConfirmation(String? sessionState) async {
    confirmations.add(sessionState);
  }

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  /// Whether the provider answers a `logout()` in the running app.
  bool answersLogout = false;

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => answersLogout
      ? OidcEndSessionResponse.fromJson({'state': request.state})
      : null;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}

/// A store that fails to remove from [failing].
class _StuckStore extends OidcMemoryStore {
  _StuckStore(this.failing);

  final OidcStoreNamespace failing;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (namespace == failing) {
      throw StateError('cannot remove');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A store that keeps its list of state keys the way a persistent one does,
/// reading and then writing it, and takes a while to write a state.
class _KeyListStore extends OidcMemoryStore {
  final stateKeys = <String>{};

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async => namespace == OidcStoreNamespace.state
      ? {...stateKeys}
      : await super.getAllKeys(namespace, managerId: managerId);

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.state) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await super.setMany(namespace, values: values, managerId: managerId);
    if (namespace == OidcStoreNamespace.state) {
      stateKeys.addAll(values.keys);
    }
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await super.removeMany(namespace, keys: keys, managerId: managerId);
    if (namespace == OidcStoreNamespace.state) {
      final remaining = stateKeys.difference(keys);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      stateKeys
        ..clear()
        ..addAll(remaining);
    }
  }
}

/// A store whose removal of a stored response, or of the session, never finishes.
class _HangingStore extends OidcMemoryStore {
  _HangingStore({this.ofSession = false});

  final bool ofSession;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) =>
      (ofSession
          ? keys.contains(OidcConstants_Store.currentToken)
          : namespace == OidcStoreNamespace.stateResponse)
      ? Completer<void>().future
      : super.removeMany(namespace, keys: keys, managerId: managerId);
}

Future<void> _seedDiscovery(OidcStore store, String? managerId) =>
    store.setMany(
      OidcStoreNamespace.discoveryDocument,
      managerId: managerId,
      values: {
        _wellKnown.toString(): jsonEncode({
          'issuer': _issuer,
          'authorization_endpoint': '$_issuer/authorize',
          'token_endpoint': '$_issuer/token',
          'userinfo_endpoint': '$_issuer/userinfo',
          'id_token_signing_alg_values_supported': ['RS256'],
        }),
        '$_wellKnown::oidc_discovery_fetched_at': clock
            .now()
            .millisecondsSinceEpoch
            .toString(),
      },
    );

Future<void> _seedSession(OidcStore store, String? managerId) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  final idToken =
      (JsonWebSignatureBuilder()
            ..jsonContent = {
              'iss': _issuer,
              'sub': 'user-1',
              'sid': 'sid-1',
              'aud': 'client-1',
              'exp': now + 3600,
              'iat': now,
            }
            ..addRecipient(_signingKey, algorithm: 'RS256'))
          .build()
          .toCompactSerialization();
  return store.setMany(
    OidcStoreNamespace.secureTokens,
    managerId: managerId,
    values: {
      OidcConstants_Store.currentToken: jsonEncode(
        OidcToken(
          creationTime: clock.now().toUtc(),
          idToken: idToken,
          accessToken: 'at-cached',
          tokenType: 'Bearer',
          expiresIn: const Duration(hours: 1),
        ).toJson(),
      ),
    },
  );
}

Future<T> _store<T extends OidcStore>(
  T store, {
  required List<String?> managers,
  required bool session,
}) async {
  await store.init();
  for (final id in managers) {
    await _seedDiscovery(store, id);
    if (session) {
      await _seedSession(store, id);
    }
  }
  return store;
}

/// Runs `init()` and returns the manager with the requests `init()` sent.
Future<(_Manager, List<String>)> _start(
  OidcStore store,
  OidcInitMode mode, {
  String? id,
  bool settle = true,
}) async {
  final requests = <String>[];
  final manager = _Manager(
    store: store,
    id: id,
    mode: mode,
    httpClient: MockClient((request) async {
      requests.add(request.url.path);
      if (request.url.path == '/userinfo') {
        return http.Response(
          jsonEncode({'sub': 'user-1'}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    }),
  );
  addTearDown(manager.dispose);
  await manager.init();
  final duringInit = List.of(requests);
  if (settle) {
    await pumpEventQueue();
  }
  return (manager, duringInit);
}

Future<void> _seedSignOut(OidcStore store, String? id, String response) async {
  await store.setStateData(
    state: 'state-1',
    stateData: OidcEndSessionState(
      id: 'state-1',
      managerId: id,
      postLogoutRedirectUri: Uri.parse('app://cb'),
      originalUri: null,
      options: null,
      sessionState: 'session-1',
    ).toStorageString(),
  );
  await store.setStateResponseData(state: 'state-1', stateData: response);
}

Future<String?> _session(OidcStore store, String? id) => store.get(
  OidcStoreNamespace.secureTokens,
  key: OidcConstants_Store.currentToken,
  managerId: id,
);

/// A sign-in that was started and has not come back yet.
Future<void> _seedSignIn(OidcStore store, String? id) => store.setStateData(
  state: 'state-1',
  stateData: OidcAuthorizeState(
    id: 'state-1',
    managerId: id,
    redirectUri: Uri.parse('app://cb'),
    codeChallenge: 'challenge',
    originalUri: null,
    nonce: 'nonce-1',
    clientId: 'client-1',
    extraTokenParams: null,
    extraTokenHeaders: null,
    options: null,
  ).toStorageString(),
);

/// Starts [id] twice: the stored session is kept and nobody is signed out.
Future<void> _expectStillSignedIn(
  OidcStore store,
  OidcInitMode mode, {
  required String? id,
}) async {
  final before = await _session(store, id);
  for (final run in [1, 2]) {
    final (manager, _) = await _start(store, mode, id: id);
    expect(manager.currentUser?.uid, 'user-1', reason: 'start $run');
    expect(manager.confirmations, isEmpty, reason: 'start $run');
    expect(await _session(store, id), before, reason: 'start $run');
  }
}

void main() {
  for (final mode in OidcInitMode.values) {
    group(mode.name, () {
      for (final id in [null, 'b']) {
        for (final MapEntry(key: name, value: response) in _bad.entries) {
          test('completes the sign-out: $name, id $id', () async {
            final store = await _store(
              OidcMemoryStore(),
              managers: [id],
              session: true,
            );
            await _seedSignOut(store, id, response);

            final (first, _) = await _start(store, mode, id: id);

            expect(first.currentUser, isNull);
            expect(first.confirmations, ['session-1']);
            expect(await _session(store, id), isNull);
            expect(await store.getStateData('state-1'), isNull);
            expect(await store.getStateResponseData('state-1'), isNull);

            final (second, _) = await _start(store, mode, id: id);
            expect(second.currentUser, isNull);
            expect(second.confirmations, isEmpty);
          });

          test(
            'starts when the response cannot be removed: $name, id $id',
            () async {
              final store = await _store(
                _StuckStore(OidcStoreNamespace.stateResponse),
                managers: [id],
                session: true,
              );
              await _seedSignOut(store, id, response);

              for (final run in [1, 2]) {
                final (manager, _) = await _start(store, mode, id: id);
                expect(manager.currentUser, isNull, reason: 'start $run');
              }
              expect(await _session(store, id), isNull);
            },
          );
        }

        test('starts signed out when the session cannot be removed, '
            'id $id', () async {
          final store = await _store(
            _StuckStore(OidcStoreNamespace.secureTokens),
            managers: [id],
            session: true,
          );
          await _seedSignOut(store, id, 'app://cb?state=state-1');

          final (manager, _) = await _start(store, mode, id: id);

          expect(manager.currentUser, isNull);
          expect(await store.getStateData('state-1'), isNull);
        });
      }

      for (final id in [null, 'b']) {
        for (final MapEntry(key: name, value: response) in _bad.entries) {
          test(
            'ignores a response with no stored state: $name, id $id',
            () async {
              final store = await _store(
                OidcMemoryStore(),
                managers: [id],
                session: true,
              );
              await store.setStateResponseData(
                state: 'state-1',
                stateData: response,
              );

              await _expectStillSignedIn(store, mode, id: id);
            },
          );

          test(
            "ignores a response for another manager's sign-out: $name, id $id",
            () async {
              final store = await _store(
                OidcMemoryStore(),
                managers: ['a', id],
                session: true,
              );
              await _seedSignOut(store, 'a', response);

              await _expectStillSignedIn(store, mode, id: id);

              expect(await store.getStateData('state-1'), isNotNull);
              expect(await store.getStateResponseData('state-1'), response);
              expect(await _session(store, 'a'), isNotNull);
            },
          );
        }

        test(
          'ignores a response no sign-out is waiting under, id $id',
          () async {
            final store = await _store(
              OidcMemoryStore(),
              managers: [id],
              session: true,
            );
            await _seedSignOut(store, id, 'app://cb?state=state-1');
            await store.setStateResponseData(state: 'state-1', stateData: null);
            await store.setStateResponseData(
              state: 'state-2',
              stateData: 'app://cb?state=state-1',
            );

            await _expectStillSignedIn(store, mode, id: id);

            expect(await store.getStateData('state-1'), isNotNull);
          },
        );

        test(
          'a sign-out response for a sign-in is reported once and signs nobody '
          'out, id $id',
          () async {
            final store = await _store(
              OidcMemoryStore(),
              managers: [id],
              session: true,
            );
            final before = await _session(store, id);
            await _seedSignIn(store, id);
            await store.setStateResponseData(
              state: 'state-1',
              stateData: 'app://cb?state=state-1',
            );

            final (manager, _) = await _start(store, mode, id: id);

            expect(manager.currentUser, isNotNull);
            expect(manager.failedRedirectSignIn?.error, isA<OidcException>());
            expect(await _session(store, id), before);
            await _expectStillSignedIn(store, mode, id: id);
          },
        );
      }

      test('does not go on to load the stored tokens', () async {
        final store = await _store(
          OidcMemoryStore(),
          managers: [null],
          session: true,
        );
        await _seedSignOut(store, null, 'app://cb?state=state-1');

        final (manager, _) = await _start(store, mode);

        expect(manager.tokenLoads, 0);
      });

      test('a sign-in started right after init() stays listed', () async {
        final store = await _store(
          _KeyListStore(),
          managers: [null],
          session: true,
        );
        await _seedSignOut(store, null, 'app://cb?state=state-1');

        final (manager, _) = await _start(store, mode, settle: false);
        await manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(const Duration(milliseconds: 300));

        final listed = await store.getAllKeys(OidcStoreNamespace.state);
        expect(listed, hasLength(1));
        expect(await store.getStateData(listed.single), isNotNull);
      });

      test('a sign-in that a logout() starts at once stays listed', () async {
        final store = await _store(
          _KeyListStore(),
          managers: [null],
          session: true,
        );
        final (manager, _) = await _start(store, mode);
        expect(manager.currentUser, isNotNull);

        Future<OidcUser?>? signIn;
        final users = manager.userChanges().listen((user) {
          if (user == null) signIn ??= manager.loginAuthorizationCodeFlow();
        });
        addTearDown(users.cancel);
        manager.answersLogout = true;
        await manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://cb'),
        );
        expect(signIn, isNotNull);
        await signIn;
        await Future<void>.delayed(const Duration(milliseconds: 300));

        final listed = await store.getAllKeys(OidcStoreNamespace.state);
        expect(listed, hasLength(1));
        expect(await store.getStateData(listed.single), contains('nonce'));
      });

      test(
        'a session that is never removed does not keep the answer',
        () async {
          final store = await _store(
            _HangingStore(ofSession: true),
            managers: [null],
            session: true,
          );
          await _seedSignOut(store, null, 'app://cb?state=state-1');

          unawaited(_start(store, mode));
          await Future<void>.delayed(const Duration(seconds: 7));

          expect(await store.getStateData('state-1'), isNull);
          expect(await store.getStateResponseData('state-1'), isNull);
        },
      );

      test('a removal that never finishes does not hold up init()', () async {
        final records = <LogRecord>[];
        final subscription = Logger.root.onRecord.listen(records.add);
        addTearDown(subscription.cancel);
        final store = await _store(
          _HangingStore(),
          managers: [null],
          session: true,
        );
        await _seedSignOut(store, null, 'app://cb?state=state-1');

        final (manager, _) = await _start(
          store,
          mode,
        ).timeout(const Duration(seconds: 20));

        expect(manager.currentUser, isNull);
        expect(manager.confirmations, ['session-1']);
        expect(await _session(store, null), isNull);
        expect(await store.getStateData('state-1'), isNull);
        final slow = records.where(
          (r) => r.message.contains('taking too long'),
        );
        expect(slow, hasLength(1));
        expect(slow.single.message, isNot(contains('state-1')));
      });

      test("another manager's sign-out is left alone", () async {
        final store = await _store(
          OidcMemoryStore(),
          managers: ['a', 'b'],
          session: true,
        );
        await _seedSignOut(store, 'a', 'app://cb?state=%FF');

        final (manager, _) = await _start(store, mode, id: 'b');

        expect(manager.currentUser, isNotNull);
        expect(manager.confirmations, isEmpty);
        expect(await store.getStateData('state-1'), isNotNull);
        expect(await store.getStateResponseData('state-1'), isNotNull);
      });
    });
  }
}
