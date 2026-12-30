@TestOn('browser')
// Generating the RSA key takes longer than the default timeout in a browser.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// Loads the shipped `redirect.html` with a front-channel logout link, as the
// provider does, then starts the app twice on what the page stored.

const _issuer = 'https://op.example.com';
final Uri _wellKnown = Uri.parse('$_issuer/.well-known/openid-configuration');
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

const _id = 'logout-request-redirect';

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
           frontChannelLogoutUri: Uri.parse('app://fcl?managerId=$_id'),
           initMode: mode,
         ),
       );

  @override
  bool get isWeb => true;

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

void main() {
  const store = OidcWebStore();
  // A parameter that cannot be decoded is covered by the oidc_core tests: the
  // test server refuses to serve a URL that holds one.
  const links = {
    'an iss that is not a URI': (query: 'iss=http://[x', signsOut: false),
    'another session': (
      query: 'managerId=$_id&iss=$_issuer&sid=sid-2',
      signsOut: false,
    ),
    'the stored session': (
      query: 'managerId=$_id&iss=$_issuer&sid=sid-1',
      signsOut: true,
    ),
  };

  Future<void> cleanUp() async {
    await store.setCurrentFrontChannelLogoutRequest(null);
    await store.removeMany(
      OidcStoreNamespace.secureTokens,
      keys: {OidcConstants_Store.currentToken},
      managerId: _id,
    );
  }

  for (final MapEntry(key: name, value: (:query, :signsOut)) in links.entries) {
    test('the app starts twice after a link with $name', () async {
      await store.init();
      await cleanUp();
      addTearDown(cleanUp);
      await _seedDiscovery(store, _id);
      await _seedSession(store, _id);

      final iframe =
          web.document.createElement('iframe') as web.HTMLIFrameElement
            ..src =
                '../example/web/redirect.html'
                '?requestType=front-channel-logout&$query';
      web.document.body!.append(iframe);
      // ignore: unnecessary_lambdas
      addTearDown(() => iframe.remove());

      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (await store.getCurrentFrontChannelLogoutRequest() == null) {
        expect(
          DateTime.now().isBefore(deadline),
          isTrue,
          reason: 'redirect.html stored nothing',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      for (final run in [1, 2]) {
        final requests = <String>[];
        final manager = _Manager(
          store: store,
          id: _id,
          mode: OidcInitMode.cacheFirst,
          httpClient: MockClient((request) async {
            requests.add(request.url.path);
            throw http.ClientException('offline', request.url);
          }),
        );
        addTearDown(manager.dispose);

        await manager.init();

        expect(
          manager.currentUser,
          signsOut ? isNull : isNotNull,
          reason: 'start $run',
        );
        expect(requests, isEmpty, reason: 'start $run');
      }
      expect(await store.getCurrentFrontChannelLogoutRequest(), isNull);
    });
  }
}
