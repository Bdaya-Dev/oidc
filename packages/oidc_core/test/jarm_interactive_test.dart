@TestOn('vm')
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// JARM on the interactive path: the platform hands the manager the raw
// redirect (OidcAuthorizeRedirect.uri) and the manager parses it and verifies
// the `response` JWT with its own key store and client. A subclass that only
// implements the older getAuthorizationResponse keeps working unchanged.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';
final _opKey = JsonWebKey.generate('RS256');
final _otherKey = JsonWebKey.generate('RS256');

OidcProviderMetadata _metadata() => OidcProviderMetadata.fromJson({
  'issuer': _issuer,
  'authorization_endpoint': '$_issuer/authorize',
  'token_endpoint': '$_issuer/token',
  'id_token_signing_alg_values_supported': ['RS256'],
});

int _epoch(Duration fromNow) =>
    clock.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims, {JsonWebKey? key}) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(key ?? _opKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

/// Swaps the payload of a signed compact JWT for [claims], keeping the
/// original header and signature: the signature no longer matches.
String _tamper(String jwt, Map<String, dynamic> claims) {
  final parts = jwt.split('.');
  final payload = base64Url
      .encode(utf8.encode(jsonEncode(claims)))
      .replaceAll('=', '');
  return '${parts[0]}.$payload.${parts[2]}';
}

Map<String, dynamic> _jarmClaims(
  OidcAuthorizeRequest request, {
  String code = 'jarm-code',
  Map<String, dynamic>? extra,
}) => {
  'iss': _issuer,
  'aud': _clientId,
  'exp': _epoch(const Duration(minutes: 5)),
  'code': code,
  'state': request.state,
  ...?extra,
};

Uri _jarmRedirect(String jwt) => Uri.parse(
  'com.example.app://cb',
).replace(queryParameters: {OidcConstants_AuthParameters.response: jwt});

/// A fake OP token endpoint. It records every request and answers the code
/// exchange with an id_token bound to the nonce of the last authorize request.
class _Op {
  final requests = <http.Request>[];
  String? nonce;

  late final http.Client client = MockClient((request) async {
    requests.add(request);
    if (request.url.path == '/token') {
      final idToken = _sign({
        'iss': _issuer,
        'sub': 'user-1',
        'aud': _clientId,
        'exp': _epoch(const Duration(hours: 1)),
        'iat': _epoch(Duration.zero),
        'nonce': ?nonce,
      });
      return http.Response(
        jsonEncode({
          'access_token': 'at',
          'token_type': 'Bearer',
          'expires_in': 3600,
          'id_token': idToken,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response('not found', 404);
  });

  List<http.Request> get tokenRequests =>
      requests.where((r) => r.url.path == '/token').toList();
}

/// A manager whose platform returns the raw redirect.
class _RawManager extends OidcUserManagerBase {
  _RawManager({
    required super.store,
    required super.httpClient,
    required this.onRedirect,
  }) : super(
         discoveryDocument: _metadata(),
         clientCredentials: const OidcClientAuthentication.none(
           clientId: _clientId,
         ),
         settings: OidcUserManagerSettings(
           redirectUri: Uri.parse('com.example.app://cb'),
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
         ),
         keyStore: JsonWebKeyStore()..addKey(_opKey),
       );

  final Future<OidcAuthorizeRedirect?> Function(OidcAuthorizeRequest)
  onRedirect;

  int legacyCalls = 0;

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => onRedirect(request);

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    legacyCalls++;
    return null;
  }

  @override
  bool get isWeb => false;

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

/// A third-party manager written before getAuthorizationRedirect existed: it
/// implements only getAuthorizationResponse and parses the redirect itself.
class _LegacyManager extends OidcUserManagerBase {
  _LegacyManager({
    required super.store,
    required super.httpClient,
    required this.onAuthorize,
  }) : super(
         discoveryDocument: _metadata(),
         clientCredentials: const OidcClientAuthentication.none(
           clientId: _clientId,
         ),
         settings: OidcUserManagerSettings(
           redirectUri: Uri.parse('com.example.app://cb'),
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
         ),
         keyStore: JsonWebKeyStore()..addKey(_opKey),
       );

  final Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest)
  onAuthorize;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => onAuthorize(request);

  @override
  bool get isWeb => false;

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

void main() {
  late _Op op;
  late OidcMemoryStore store;

  setUp(() {
    op = _Op();
    store = OidcMemoryStore();
  });

  Future<_RawManager> rawManager(
    Future<OidcAuthorizeRedirect?> Function(OidcAuthorizeRequest) onRedirect,
  ) async {
    final m = _RawManager(
      store: store,
      httpClient: op.client,
      onRedirect: (request) {
        op.nonce = request.nonce;
        return onRedirect(request);
      },
    );
    await m.init();
    addTearDown(m.dispose);
    return m;
  }

  group('a raw redirect with a JARM response', () {
    test(
      'is verified by the manager and the inner code is exchanged',
      () async {
        final m = await rawManager(
          (request) async => OidcAuthorizeRedirect.uri(
            _jarmRedirect(_sign(_jarmClaims(request))),
          ),
        );
        final user = await m.loginAuthorizationCodeFlow();
        expect(user, isNotNull);
        expect(user!.claims.subject, 'user-1');
        expect(op.tokenRequests, hasLength(1));
        expect(op.tokenRequests.single.bodyFields['code'], 'jarm-code');
        expect(m.legacyCalls, 0);
      },
    );

    test('a tampered JWT is rejected and no code is exchanged', () async {
      final m = await rawManager((request) async {
        final good = _sign(_jarmClaims(request));
        final forged = _tamper(good, _jarmClaims(request, code: 'forged'));
        return OidcAuthorizeRedirect.uri(_jarmRedirect(forged));
      });
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(op.tokenRequests, isEmpty);
      expect(m.currentUser, isNull);
    });

    test('a JWT signed by a key the OP does not own is rejected', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request), key: _otherKey)),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });

    test('a JWT for another client (aud) is rejected', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign(_jarmClaims(request, extra: {'aud': 'someone-else'})),
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('aud'),
          ),
        ),
      );
      expect(op.tokenRequests, isEmpty);
    });

    test('an expired JWT is rejected', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign(
              _jarmClaims(
                request,
                extra: {'exp': _epoch(const Duration(minutes: -5))},
              ),
            ),
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });

    test('a verified JARM error response surfaces as a server error and '
        'clears the stored response', () async {
      String? state;
      final m = await rawManager((request) async {
        state = request.state;
        await store.setStateResponseData(
          state: request.state!,
          stateData: 'stale',
        );
        return OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign({
              'iss': _issuer,
              'aud': _clientId,
              'exp': _epoch(const Duration(minutes: 5)),
              'error': 'access_denied',
              'state': request.state,
            }),
          ),
        );
      });
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.errorResponse?.error,
            'error',
            'access_denied',
          ),
        ),
      );
      expect(await store.getStateResponseData(state!), isNull);
      expect(op.tokenRequests, isEmpty);
    });

    test('a JWT whose inner iss is another issuer is rejected', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign(
              _jarmClaims(request, extra: {'iss': 'https://evil.example.com'}),
            ),
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });
  });

  group('a raw redirect without JARM', () {
    test(
      'parses as before, and the overrides reach the code exchange',
      () async {
        final m = await rawManager(
          (request) async => OidcAuthorizeRedirect.uri(
            Uri.parse('com.example.app://cb').replace(
              queryParameters: {'code': 'plain-code', 'state': request.state},
            ),
            overrides: {
              OidcConstants_AuthParameters.redirectUri:
                  'http://127.0.0.1:4321/cb',
            },
          ),
        );
        final user = await m.loginAuthorizationCodeFlow();
        expect(user, isNotNull);
        final body = op.tokenRequests.single.bodyFields;
        expect(body['code'], 'plain-code');
        expect(body['redirect_uri'], 'http://127.0.0.1:4321/cb');
      },
    );

    test('an error redirect surfaces as a server error', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          Uri.parse('com.example.app://cb').replace(
            queryParameters: {'error': 'access_denied', 'state': request.state},
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.errorResponse?.error,
            'error',
            'access_denied',
          ),
        ),
      );
    });
  });

  group('onProcessed', () {
    test('is called once with null after a successful parse', () async {
      final seen = <Object?>[];
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
          onProcessed: seen.add,
        ),
      );
      await m.loginAuthorizationCodeFlow();
      expect(seen, [null]);
    });

    test('is called once with the error when verification fails', () async {
      final seen = <Object?>[];
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request), key: _otherKey)),
          onProcessed: seen.add,
        ),
      );
      await expectLater(m.loginAuthorizationCodeFlow(), throwsA(anything));
      expect(seen, hasLength(1));
      expect(seen.single, isNotNull);
    });

    test('a throwing callback does not replace the original error', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign(_jarmClaims(request, extra: {'aud': 'someone-else'})),
          ),
          onProcessed: (_) => throw StateError('ack failed'),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('aud'),
          ),
        ),
      );
    });

    test('a throwing callback does not fail a good response', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
          onProcessed: (_) => throw StateError('ack failed'),
        ),
      );
      expect(await m.loginAuthorizationCodeFlow(), isNotNull);
    });
  });

  group('a manager that implements only getAuthorizationResponse', () {
    Future<_LegacyManager> legacyManager(
      Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest) onAuthorize,
    ) async {
      final m = _LegacyManager(
        store: store,
        httpClient: op.client,
        onAuthorize: (request) {
          op.nonce = request.nonce;
          return onAuthorize(request);
        },
      );
      await m.init();
      addTearDown(m.dispose);
      return m;
    }

    test('signs in exactly as before through the default bridge', () async {
      final m = await legacyManager(
        (request) => OidcEndpoints.parseAuthorizeResponse(
          responseUri: Uri.parse('com.example.app://cb').replace(
            queryParameters: {'code': 'legacy-code', 'state': request.state},
          ),
        ),
      );
      final user = await m.loginAuthorizationCodeFlow();
      expect(user, isNotNull);
      expect(op.tokenRequests.single.bodyFields['code'], 'legacy-code');
    });

    test('a cancelled flow still returns null', () async {
      final m = await legacyManager((request) async => null);
      expect(await m.loginAuthorizationCodeFlow(), isNull);
    });

    test('its own JARM parse still fails closed', () async {
      final m = await legacyManager(
        (request) => OidcEndpoints.parseAuthorizeResponse(
          responseUri: _jarmRedirect(_sign(_jarmClaims(request))),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('no key store'),
          ),
        ),
      );
      expect(op.tokenRequests, isEmpty);
    });
  });

  group('OidcAuthorizeRedirect.resolve', () {
    final request = OidcAuthorizeRequest(
      responseType: const ['code'],
      clientId: _clientId,
      redirectUri: Uri.parse('com.example.app://cb'),
      scope: const ['openid'],
      state: 'state-1',
    );

    test('without a key store refuses a JARM response', () async {
      final redirect = OidcAuthorizeRedirect.uri(
        _jarmRedirect(_sign(_jarmClaims(request))),
      );
      await expectLater(
        redirect.resolve(),
        throwsA(isA<OidcException>()),
      );
    });

    test('with the key store returns the verified inner parameters', () async {
      final redirect = OidcAuthorizeRedirect.uri(
        _jarmRedirect(_sign(_jarmClaims(request))),
        overrides: {OidcConstants_AuthParameters.redirectUri: 'x://y'},
      );
      final response = await redirect.resolve(
        keyStore: JsonWebKeyStore()..addKey(_opKey),
        allowedAlgorithms: const ['RS256'],
        expectedAudience: _clientId,
      );
      expect(response.code, 'jarm-code');
      expect(response.state, 'state-1');
      expect(response.redirectUri, Uri.parse('x://y'));
    });

    test('a parsed redirect returns its response unchanged', () async {
      final parsed = OidcAuthorizeResponse.fromJson({
        'code': 'c',
        'state': 's',
      });
      expect(
        await OidcAuthorizeRedirect.parsed(parsed).resolve(),
        same(parsed),
      );
    });
  });
}
