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
    OidcProviderMetadata? metadata,
  }) : super(
         discoveryDocument: metadata ?? _metadata(),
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
    Future<OidcAuthorizeRedirect?> Function(OidcAuthorizeRequest) onRedirect, {
    OidcProviderMetadata? metadata,
  }) async {
    final m = _RawManager(
      store: store,
      httpClient: op.client,
      metadata: metadata,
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

    test(
      "a verified JARM error without a state is the provider's error too",
      () async {
        final m = await rawManager(
          (request) async => OidcAuthorizeRedirect.uri(
            _jarmRedirect(
              _sign({
                'iss': _issuer,
                'aud': _clientId,
                'exp': _epoch(const Duration(minutes: 5)),
                'error': 'access_denied',
              }),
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
        expect(op.tokenRequests, isEmpty);
      },
    );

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

  group('a request that asked for JARM (downgrade)', () {
    Uri plain(OidcAuthorizeRequest request, [Map<String, String>? extra]) =>
        Uri.parse('com.example.app://cb').replace(
          queryParameters: {
            'code': 'plain-code',
            'state': request.state,
            ...?extra,
          },
        );

    for (final mode in ['jwt', 'query.jwt', 'fragment.jwt', 'form_post.jwt']) {
      test(
        'response_mode=$mode refuses a redirect without a response JWT',
        () async {
          final seen = <Object?>[];
          final m = await rawManager(
            (request) async => OidcAuthorizeRedirect.uri(
              plain(request),
              onProcessed: seen.add,
            ),
          );
          await expectLater(
            m.loginAuthorizationCodeFlow(
              extraParameters: {'response_mode': mode},
            ),
            throwsA(
              isA<OidcJarmResponseMissingException>()
                  .having((e) => e.requestedResponseMode, 'mode', mode)
                  .having((e) => e.code, 'code', 'jarm_response_missing'),
            ),
          );
          expect(op.tokenRequests, isEmpty);
          expect(m.currentUser, isNull);
          expect(seen.single, isA<OidcJarmResponseMissingException>());
        },
      );
    }

    test('refuses a plain error redirect too', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          Uri.parse('com.example.app://cb').replace(
            queryParameters: {'error': 'access_denied', 'state': request.state},
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(extraParameters: {'response_mode': 'jwt'}),
        throwsA(isA<OidcJarmResponseMissingException>()),
      );
    });

    test('accepts a response JWT delivered in the fragment', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          Uri.parse(
            'com.example.app://cb',
          ).replace(fragment: 'response=${_sign(_jarmClaims(request))}'),
        ),
      );
      final user = await m.loginAuthorizationCodeFlow(
        extraParameters: {'response_mode': 'fragment.jwt'},
      );
      expect(user, isNotNull);
      expect(op.tokenRequests.single.bodyFields['code'], 'jarm-code');
    });

    test('accepts a verified JARM response', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
        ),
      );
      final user = await m.loginAuthorizationCodeFlow(
        extraParameters: {'response_mode': 'query.jwt'},
      );
      expect(user, isNotNull);
      expect(op.tokenRequests.single.bodyFields['code'], 'jarm-code');
    });

    for (final mode in ['query', 'fragment', 'form_post']) {
      test(
        'a non-JARM response_mode=$mode still takes a plain redirect',
        () async {
          final m = await rawManager(
            (request) async => OidcAuthorizeRedirect.uri(plain(request)),
          );
          final user = await m.loginAuthorizationCodeFlow(
            extraParameters: {'response_mode': mode},
          );
          expect(user, isNotNull);
          expect(op.tokenRequests.single.bodyFields['code'], 'plain-code');
        },
      );
    }

    test(
      'a legacy (already parsed) response is refused for a JARM request',
      () async {
        final m = _LegacyManager(
          store: store,
          httpClient: op.client,
          onAuthorize: (request) {
            op.nonce = request.nonce;
            return OidcEndpoints.parseAuthorizeResponse(
              responseUri: plain(request),
            );
          },
        );
        await m.init();
        addTearDown(m.dispose);
        await expectLater(
          m.loginAuthorizationCodeFlow(
            extraParameters: {'response_mode': 'jwt'},
          ),
          throwsA(isA<OidcJarmResponseMissingException>()),
        );
        expect(op.tokenRequests, isEmpty);
      },
    );

    group('a stored redirect resumed by init()', () {
      /// Starts a flow that asks for [mode], stores [redirectFor] as the
      /// response (as redirect.html does for a same-page flow) and returns
      /// a fresh manager to resume it, plus the state key.
      Future<(_RawManager, String)> stored(
        String? mode,
        Uri Function(OidcAuthorizeRequest request) redirectFor,
      ) async {
        late String state;
        final first = await rawManager((request) async {
          state = request.state!;
          await store.setStateResponseData(
            state: state,
            stateData: redirectFor(request).toString(),
          );
          return null;
        });
        await first.loginAuthorizationCodeFlow(
          extraParameters: {'response_mode': ?mode},
        );
        final second = _RawManager(
          store: store,
          httpClient: op.client,
          onRedirect: (_) async => null,
        );
        addTearDown(second.dispose);
        return (second, state);
      }

      test('refuses a plain response and removes it with its state', () async {
        final (m, state) = await stored('jwt', plain);
        await m.init();
        expect(
          m.failedRedirectSignIn?.error,
          isA<OidcJarmResponseMissingException>(),
        );
        expect(op.tokenRequests, isEmpty);
        expect(await store.getStateResponseData(state), isNull);
        expect(await store.getStateData(state), isNull);
      });

      test('accepts a verified JARM response', () async {
        final (m, _) = await stored(
          'jwt',
          (request) => _jarmRedirect(_sign(_jarmClaims(request))),
        );
        await m.init();
        expect(op.tokenRequests.single.bodyFields['code'], 'jarm-code');
        expect(m.currentUser, isNotNull);
      });

      test('a non-JARM request still takes a plain response', () async {
        final (m, _) = await stored(null, plain);
        await m.init();
        expect(op.tokenRequests.single.bodyFields['code'], 'plain-code');
        expect(m.currentUser, isNotNull);
      });
    });
  });

  group('a JARM request with a decoy `response` elsewhere in the URL', () {
    // The plain parameters sit in one location and a `response` key (not
    // even a JWT) in the other. Whatever the mode, the plain code must never
    // be exchanged.
    Uri decoyInFragment(OidcAuthorizeRequest request) =>
        Uri.parse('com.example.app://cb').replace(
          queryParameters: {'code': 'bypass-code', 'state': request.state},
          fragment: 'response=decoy',
        );
    Uri decoyInQuery(OidcAuthorizeRequest request) =>
        Uri.parse(
          'com.example.app://cb',
        ).replace(
          queryParameters: {'response': 'decoy'},
          fragment: 'code=bypass-code&state=${request.state}',
        );

    for (final mode in ['jwt', 'query.jwt', 'fragment.jwt', 'form_post.jwt']) {
      for (final (name, decoy) in [
        ('plain query, decoy in the fragment', decoyInFragment),
        ('plain fragment, decoy in the query', decoyInQuery),
      ]) {
        test('response_mode=$mode, $name: refused', () async {
          final m = await rawManager(
            (request) async => OidcAuthorizeRedirect.uri(decoy(request)),
          );
          await expectLater(
            m.loginAuthorizationCodeFlow(
              extraParameters: {'response_mode': mode},
            ),
            throwsA(isA<OidcException>()),
          );
          expect(op.tokenRequests, isEmpty);
          expect(m.currentUser, isNull);
        });

        test('response_mode=$mode, $name, resumed by init(): refused and '
            'removed', () async {
          late String state;
          final first = await rawManager((request) async {
            state = request.state!;
            await store.setStateResponseData(
              state: state,
              stateData: decoy(request).toString(),
            );
            return null;
          });
          await first.loginAuthorizationCodeFlow(
            extraParameters: {'response_mode': mode},
          );
          final second = _RawManager(
            store: store,
            httpClient: op.client,
            onRedirect: (_) async => null,
          );
          addTearDown(second.dispose);
          await second.init();
          expect(second.failedRedirectSignIn?.error, isA<OidcException>());
          expect(op.tokenRequests, isEmpty);
          expect(await store.getStateResponseData(state), isNull);
        });
      }
    }

    test('query.jwt reads only the query: a valid JWT in the fragment is not '
        'used', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          Uri.parse('com.example.app://cb').replace(
            fragment: 'response=${_sign(_jarmClaims(request))}',
          ),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(
          extraParameters: {'response_mode': 'query.jwt'},
        ),
        throwsA(isA<OidcJarmResponseMissingException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });

    test('fragment.jwt reads only the fragment: a valid JWT in the query is '
        'not used', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(
          extraParameters: {'response_mode': 'fragment.jwt'},
        ),
        throwsA(isA<OidcJarmResponseMissingException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });
  });

  test('URL parameters next to a response JWT never override its verified '
      'claims', () async {
    String? sentState;
    final m = await rawManager((request) async {
      sentState = request.state;
      return OidcAuthorizeRedirect.uri(
        Uri.parse('com.example.app://cb').replace(
          queryParameters: {
            'response': _sign(_jarmClaims(request)),
            'code': 'evil-url-code',
            'state': 'evil-url-state',
            'iss': 'https://evil.example.com',
            'error': 'access_denied',
          },
        ),
      );
    });
    final user = await m.loginAuthorizationCodeFlow();
    expect(user, isNotNull);
    expect(sentState, isNotNull);
    expect(op.tokenRequests.single.bodyFields['code'], 'jarm-code');
  });

  group('JARM verification details', () {
    test('the alg allow-list is authorization_signing_alg_values_supported '
        'when the OP advertises it', () async {
      final metadata = OidcProviderMetadata.fromJson({
        ..._metadata().src,
        'authorization_signing_alg_values_supported': ['ES256'],
      });
      expect(OidcUserManagerBase.jarmSigningAlgorithms(metadata), ['ES256']);
      // The JWT is RS256: allowed for id_tokens, not for JARM here.
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
        ),
        metadata: metadata,
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(op.tokenRequests, isEmpty);
    });

    test('without it, the id_token list is used', () {
      expect(OidcUserManagerBase.jarmSigningAlgorithms(_metadata()), ['RS256']);
    });

    test('exp gets the same clock-skew leeway as id_tokens', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign(
              _jarmClaims(
                request,
                extra: {'exp': _epoch(const Duration(seconds: -30))},
              ),
            ),
          ),
        ),
      );
      // expiryTolerance defaults to one minute.
      expect(await m.loginAuthorizationCodeFlow(), isNotNull);
    });

    test('an encrypted (JWE) response is refused', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect('eyJhbGciOiJSU0EtT0FFUCJ9.a.b.c.d'),
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('encrypted JARM'),
          ),
        ),
      );
    });
  });

  group('resolveAuthorizeResponseParameters with a JARM responseMode', () {
    final uri = Uri.parse(
      'com.example.app://cb?response=q-jwt#response=f-jwt',
    );
    Map<String, dynamic> resolve(String mode, [Uri? u]) =>
        OidcEndpoints.resolveAuthorizeResponseParameters(
          responseUri: u ?? uri,
          responseMode: mode,
        ).parameters;

    test('query.jwt reads the query', () {
      expect(resolve('query.jwt')['response'], 'q-jwt');
    });
    test('fragment.jwt reads the fragment', () {
      expect(resolve('fragment.jwt')['response'], 'f-jwt');
    });
    for (final mode in ['jwt', 'form_post.jwt']) {
      test('$mode resolves by the response key', () {
        expect(
          resolve(
            mode,
            Uri.parse('com.example.app://cb?state=s#response=f'),
          )['response'],
          'f',
        );
      });
    }
  });

  group('lookupState and expectedState', () {
    test('lookupState reads the JWT state for a JARM response, else the plain '
        'state', () {
      final request = OidcAuthorizeRequest(
        responseType: const ['code'],
        clientId: _clientId,
        redirectUri: Uri.parse('com.example.app://cb'),
        scope: const ['openid'],
        state: 'jwt-state',
      );
      final jwt = _sign(_jarmClaims(request));
      expect(
        OidcAuthorizeRedirect.lookupState({'response': jwt, 'state': 'url'}),
        'jwt-state',
      );
      expect(OidcAuthorizeRedirect.lookupState({'state': 'plain'}), 'plain');
      expect(OidcAuthorizeRedirect.lookupState({'response': 'a.b'}), isNull);
      expect(
        OidcAuthorizeRedirect.lookupState({'response': 'a.!!!.c'}),
        isNull,
      );
      expect(OidcAuthorizeRedirect.lookupState(const {}), isNull);
    });

    test('a verified state that differs from expectedState is refused, and '
        'onProcessed gets the error', () async {
      final seen = <Object?>[];
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(_sign(_jarmClaims(request))),
          expectedState: 'some-other-flow',
          onProcessed: seen.add,
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
      expect(op.tokenRequests, isEmpty);
      expect(seen.single, isA<OidcException>());
    });

    test('a verified error for another flow is reported as a state mismatch, '
        'not as an error of this flow', () async {
      final m = await rawManager(
        (request) async => OidcAuthorizeRedirect.uri(
          _jarmRedirect(
            _sign({
              'iss': _issuer,
              'aud': _clientId,
              'exp': _epoch(const Duration(minutes: 5)),
              'error': 'access_denied',
              'state': 'another-flow',
            }),
          ),
          expectedState: request.state,
        ),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(
          isA<OidcException>()
              .having((e) => e.errorResponse, 'errorResponse', isNull)
              .having((e) => e.message, 'message', contains('does not match')),
        ),
      );
    });

    test('a stored verified error for another flow is reported as a state '
        'mismatch and leaves that flow alone', () async {
      final states = <String>[];
      final first = await rawManager((request) async {
        states.add(request.state!);
        return null;
      });
      await first.loginAuthorizationCodeFlow();
      await first.loginAuthorizationCodeFlow();
      final (a, b) = (states[0], states[1]);
      await store.setStateResponseData(
        state: a,
        stateData: _jarmRedirect(
          _sign({
            'iss': _issuer,
            'aud': _clientId,
            'exp': _epoch(const Duration(minutes: 5)),
            'error': 'access_denied',
            'state': b,
          }),
        ).toString(),
      );
      final second = _RawManager(
        store: store,
        httpClient: op.client,
        onRedirect: (_) async => null,
      );
      addTearDown(second.dispose);
      await second.init();
      expect(
        second.failedRedirectSignIn?.error,
        isA<OidcException>()
            .having((e) => e.errorResponse, 'errorResponse', isNull)
            .having((e) => e.message, 'message', contains('does not match')),
      );
      expect(await store.getStateResponseData(a), isNull);
      expect(await store.getStateData(b), isNotNull);
    });

    test('a stored response whose verified state differs from its key is '
        'refused and removed', () async {
      // Two flows are started; the response stored under flow A's key is a
      // genuine JWT for flow B (as a redirect page tricked by a forged
      // lookup key would store it).
      final states = <String>[];
      final first = await rawManager((request) async {
        states.add(request.state!);
        return null;
      });
      await first.loginAuthorizationCodeFlow();
      await first.loginAuthorizationCodeFlow();
      final (a, b) = (states[0], states[1]);
      final forB = OidcAuthorizeRequest(
        responseType: const ['code'],
        clientId: _clientId,
        redirectUri: Uri.parse('com.example.app://cb'),
        scope: const ['openid'],
        state: b,
      );
      await store.setStateResponseData(
        state: a,
        stateData: _jarmRedirect(_sign(_jarmClaims(forB))).toString(),
      );
      final second = _RawManager(
        store: store,
        httpClient: op.client,
        onRedirect: (_) async => null,
      );
      addTearDown(second.dispose);
      await second.init();
      expect(
        second.failedRedirectSignIn?.error,
        isA<OidcException>().having(
          (e) => e.message,
          'message',
          contains('does not match'),
        ),
      );
      expect(op.tokenRequests, isEmpty);
      expect(await store.getStateResponseData(a), isNull);
      // Flow B is not touched: its state is still there to complete.
      expect(await store.getStateData(b), isNotNull);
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
