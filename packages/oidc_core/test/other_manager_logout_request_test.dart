// Generating the RSA key takes longer than the default timeout in a browser.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// A stored front-channel logout request holds up the offline (cache-first)
// start only of the manager it is for.

const _issuer = 'https://op.example.com';
final Uri _wellKnown = Uri.parse('$_issuer/.well-known/openid-configuration');
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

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

/// How long an offline start may take.
const _bound = Duration(seconds: 5);

/// Runs `init()` with a network that never answers, or one that does.
Future<_Manager> _start(
  OidcStore store,
  OidcInitMode mode, {
  String? id,
  bool online = false,
}) async {
  final manager = _Manager(
    store: store,
    id: id,
    mode: mode,
    httpClient: MockClient((request) async {
      if (!online) {
        return Completer<http.Response>().future;
      }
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
  await manager.init().timeout(_bound);
  return manager;
}

/// Starts [id] twice without a network: both starts restore the session.
Future<void> _expectTwoOfflineStarts(OidcStore store, String? id) async {
  for (final run in [1, 2]) {
    final manager = await _start(store, OidcInitMode.cacheFirst, id: id);
    expect(manager.currentUser?.uid, 'user-1', reason: 'start $run');
  }
}

/// A logout request as the redirect page stores it, for [owner].
String _requestFor(String? owner) =>
    'app://fcl?requestType=front-channel-logout'
    '${owner == null ? '' : '&managerId=$owner'}';

void main() {
  // The manager that starts, and the other one the request is for.
  const pairs = <(String?, String?)>[(null, 'a'), ('b', 'a'), ('b', null)];

  for (final (id, owner) in pairs) {
    test(
      'manager $id starts offline with a request for manager $owner',
      () async {
        final store = await _store(
          OidcMemoryStore(),
          managers: [id, owner],
          session: true,
        );
        final request = _requestFor(owner);
        await store.setCurrentFrontChannelLogoutRequest(request);

        await _expectTwoOfflineStarts(store, id);
        expect(await store.getCurrentFrontChannelLogoutRequest(), request);

        // The manager it is for still handles it.
        await _start(store, OidcInitMode.cacheFirst, id: owner, online: true);
        expect(await store.getCurrentFrontChannelLogoutRequest(), isNull);
      },
    );
  }

  for (final id in [null, 'b']) {
    test('manager $id starts offline with no stored request', () async {
      final store = await _store(
        OidcMemoryStore(),
        managers: [id],
        session: true,
      );

      await _expectTwoOfflineStarts(store, id);
    });

    test(
      'manager $id starts offline after a request type given twice',
      () async {
        final store = await _store(
          OidcMemoryStore(),
          managers: [id],
          session: true,
        );
        await store.setCurrentFrontChannelLogoutRequest(
          '${_requestFor(id)}&requestType=other',
        );

        await _expectTwoOfflineStarts(store, id);
        expect(await store.getCurrentFrontChannelLogoutRequest(), isNull);
      },
    );

    for (final mode in OidcInitMode.values) {
      test(
        'manager $id handles its own request before restoring, ${mode.name}',
        () async {
          final store = await _store(
            OidcMemoryStore(),
            managers: [id],
            session: true,
          );
          await store.setCurrentFrontChannelLogoutRequest(_requestFor(id));

          // The blocking path: the request is handled on this start, which
          // ends without a user.
          final manager = await _start(store, mode, id: id, online: true);

          expect(manager.currentUser, isNull);
          expect(await store.getCurrentFrontChannelLogoutRequest(), isNull);
        },
      );
    }
  }
}
