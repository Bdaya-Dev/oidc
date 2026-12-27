// Generating the RSA key takes longer than the default timeout in a browser.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// A stored front-channel logout request that no manager could handle is
// removed, and init() carries on as if it had never been there.

const _issuer = 'https://op.example.com';
final Uri _wellKnown = Uri.parse('$_issuer/.well-known/openid-configuration');
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

/// Put into every bad request and into the failing store's error.
const _marker = 'secretmarker7f3a';

/// One bad value per way a request can be unusable.
const _bad = <String, String>{
  'a query that cannot be decoded':
      'app://fcl?requestType=front-channel-logout&x=$_marker&sid=%FF',
  'an iss that is not a URI':
      'app://fcl?requestType=front-channel-logout&iss=http://[$_marker',
  'a value that is not a URI': 'http://[$_marker',
  'an unrelated parameter that cannot be decoded':
      'app://fcl?requestType=front-channel-logout&m=$_marker&x=%FF',
  'a request type given twice':
      'app://fcl?requestType=front-channel-logout&x=$_marker&requestType=other',
  'another request type': 'app://fcl?requestType=other&x=$_marker',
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

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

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

/// A store whose logout request can't be removed.
class _StuckRequestStore extends OidcMemoryStore {
  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (namespace == OidcStoreNamespace.request) {
      throw StateError('cannot remove $_marker');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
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
  await pumpEventQueue();
  return (manager, duringInit);
}

/// Starts twice, expecting the start a store without the request would give.
Future<void> _expectTwoCleanStarts(
  OidcStore store,
  OidcInitMode mode, {
  required bool session,
  String? id,
}) async {
  for (final run in [1, 2]) {
    final (manager, requests) = await _start(store, mode, id: id);
    expect(
      manager.currentUser,
      session ? isNotNull : isNull,
      reason: 'start $run',
    );
    if (session && mode == OidcInitMode.cacheFirst) {
      // The offline restore.
      expect(requests, isEmpty, reason: 'start $run');
    }
  }
}

List<LogRecord> _captureLogs() {
  final records = <LogRecord>[];
  final previousLevel = Logger.root.level;
  Logger.root.level = Level.ALL;
  final subscription = Logger.root.onRecord.listen(records.add);
  addTearDown(() async {
    await subscription.cancel();
    Logger.root.level = previousLevel;
  });
  return records;
}

void _expectNoMarker(List<LogRecord> records) {
  expect(
    records.where((r) => r.message.contains('unusable stored')),
    isNotEmpty,
  );
  for (final r in records) {
    for (final part in [r.message, '${r.error}', '${r.stackTrace}']) {
      expect(part, isNot(contains(_marker)));
    }
  }
}

void main() {
  for (final mode in OidcInitMode.values) {
    group(mode.name, () {
      for (final MapEntry(key: name, value: request) in _bad.entries) {
        for (final id in [null, 'b']) {
          for (final session in [true, false]) {
            test('removes $name, id $id, session $session', () async {
              final records = _captureLogs();
              final store = await _store(
                OidcMemoryStore(),
                managers: [id],
                session: session,
              );
              await store.setCurrentFrontChannelLogoutRequest(request);

              await _expectTwoCleanStarts(
                store,
                mode,
                session: session,
                id: id,
              );

              expect(await store.getCurrentFrontChannelLogoutRequest(), isNull);
              _expectNoMarker(records);
            });

            test(
              'starts when $name cannot be removed, id $id, session $session',
              () async {
                final records = _captureLogs();
                final store = await _store(
                  _StuckRequestStore(),
                  managers: [id],
                  session: session,
                );
                await store.setCurrentFrontChannelLogoutRequest(request);

                await _expectTwoCleanStarts(
                  store,
                  mode,
                  session: session,
                  id: id,
                );

                expect(
                  await store.getCurrentFrontChannelLogoutRequest(),
                  request,
                );
                _expectNoMarker(records);
              },
            );
          }
        }

        // Several managers on one store. The bad entry names another manager,
        // or nobody (which is the manager with no id).
        for (final owner in ['&managerId=a', '']) {
          for (final starting in [null, 'b']) {
            if (owner.isEmpty && starting == null) continue;
            test(
              'manager $starting removes $name owned by '
              '${owner.isEmpty ? 'nobody' : 'another manager'}',
              () async {
                final store = await _store(
                  OidcMemoryStore(),
                  managers: [null, 'a', 'b'],
                  session: true,
                );
                await store.setCurrentFrontChannelLogoutRequest(
                  '$request$owner',
                );

                await _expectTwoCleanStarts(
                  store,
                  mode,
                  session: true,
                  id: starting,
                );

                expect(
                  await store.getCurrentFrontChannelLogoutRequest(),
                  isNull,
                );
                // The other managers start as usual afterwards.
                for (final other in [null, 'a', 'b']) {
                  final (manager, _) = await _start(store, mode, id: other);
                  expect(manager.currentUser, isNotNull, reason: '$other');
                }
              },
            );
          }
        }
      }

      group('a readable request behaves as before', () {
        for (final starting in [null, 'b']) {
          test(
            'manager $starting leaves one for another manager in place',
            () async {
              const request =
                  'app://fcl?requestType=front-channel-logout&managerId=a';
              final store = await _store(
                OidcMemoryStore(),
                managers: [starting],
                session: true,
              );
              await store.setCurrentFrontChannelLogoutRequest(request);

              for (final run in [1, 2]) {
                final (manager, _) = await _start(store, mode, id: starting);
                expect(manager.currentUser, isNotNull, reason: 'start $run');
              }

              expect(
                await store.getCurrentFrontChannelLogoutRequest(),
                request,
              );
            },
          );
        }

        test('a failure while handling one still surfaces', () async {
          final store = await _store(
            _StuckRequestStore(),
            managers: ['b'],
            session: true,
          );
          await store.setCurrentFrontChannelLogoutRequest(
            'app://fcl?requestType=front-channel-logout&managerId=b',
          );

          await expectLater(
            _start(store, mode, id: 'b'),
            throwsA(isA<StateError>()),
          );
        });
      });
    });
  }
}
