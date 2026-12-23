@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
// The bounding client is internal; the facade-level tests use it directly.
import 'package:oidc_core/src/utils/timeout_http_client.dart';
import 'package:test/test.dart';

// OidcUserManagerSettings.httpTimeout: off by default, and when set it bounds
// every request the manager sends, cancels the stalled request, and fails with
// an OidcHttpTimeoutException that names the request.

final _signingKey = JsonWebKey.generate('RS256');

class _M extends OidcUserManagerBase {
  _M({
    required super.clientCredentials,
    required super.store,
    required super.settings,
    required super.discoveryDocument,
    super.httpClient,
    super.keyStore,
    this.onAuthorize,
  });

  _M.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  }) : onAuthorize = null,
       super.lazy();

  /// Called instead of opening a browser; the result is the flow's result.
  final Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest)?
  onAuthorize;

  void seed(OidcUser user) => userSubject.add(user);

  http.Client? get requestClientForTest => requestClient;

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => onAuthorize?.call(request);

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

/// A loopback server that accepts connections, reads the request and never
/// answers. A future completes for each connection the client closes, which
/// is how the tests see that a timed-out request was cancelled.
class _StallServer {
  _StallServer._(this._socket, {required this.sendHeaders}) {
    _socket.listen((client) {
      final closed = Completer<void>();
      _closed.add(closed.future);
      if (sendHeaders) {
        // Promise a body, then never send it.
        client.write(
          'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n'
          'content-length: 100\r\n\r\n',
        );
      }
      client.listen(
        (_) {},
        onDone: () {
          closed.complete();
          client.destroy();
        },
        onError: (Object _) {
          if (!closed.isCompleted) closed.complete();
        },
      );
    });
  }

  static Future<_StallServer> start({bool sendHeaders = false}) async =>
      _StallServer._(
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
        sendHeaders: sendHeaders,
      );

  final ServerSocket _socket;
  final bool sendHeaders;
  final _closed = <Future<void>>[];

  Uri uri(String path) => Uri.parse('http://127.0.0.1:${_socket.port}$path');

  /// Completes once every connection the server saw has been closed by the
  /// client.
  Future<void> allClosed() => Future.wait(_closed);

  int get connections => _closed.length;

  Future<void> close() => _socket.close();
}

OidcUserManagerSettings _settings({Duration? httpTimeout}) =>
    OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
      httpTimeout: httpTimeout,
    );

/// Finds [OidcHttpTimeoutException] in [error] or its chain of causes.
OidcHttpTimeoutException? _timeoutIn(Object? error) {
  var current = error;
  for (var i = 0; i < 5 && current != null; i++) {
    if (current is OidcHttpTimeoutException) return current;
    current = current is OidcException ? current.internalException : null;
  }
  return null;
}

Matcher _timedOut(Uri uri, String method, Duration timeout) => predicate(
  (e) {
    final t = _timeoutIn(e);
    return t != null &&
        t.uri == uri &&
        t.method == method &&
        t.timeout == timeout &&
        t.internalException is TimeoutException &&
        t.internalException.toString().contains(uri.toString());
  },
  'an error caused by OidcHttpTimeoutException($method $uri, $timeout)',
);

void main() {
  const timeout = Duration(milliseconds: 300);
  const clientAuth = OidcClientAuthentication.none(clientId: 'client-1');

  test('httpTimeout is off by default and the client is used as given', () {
    final client = MockClient((_) async => http.Response('{}', 200));
    final manager = _M(
      discoveryDocument: OidcProviderMetadata.fromJson({'issuer': 'x'}),
      clientCredentials: clientAuth,
      store: OidcMemoryStore(),
      settings: _settings(),
      httpClient: client,
    );
    expect(manager.settings.httpTimeout, isNull);
    expect(manager.requestClientForTest, same(client));
  });

  test('without a timeout a slow response still completes', () async {
    final client = MockClient((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return http.Response(
        jsonEncode({'issuer': 'https://op.example.com'}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final manager = _M.lazy(
      discoveryDocumentUri: Uri.parse(
        'https://op.example.com/.well-known/openid-configuration',
      ),
      clientCredentials: clientAuth,
      store: OidcMemoryStore(),
      settings: _settings(),
      httpClient: client,
    );
    await manager.init();
    expect(manager.discoveryDocument.issuer.toString(), contains('op.example'));
  });

  group('with httpTimeout set', () {
    late _StallServer server;
    setUp(() async => server = await _StallServer.start());
    tearDown(() => server.close());

    test(
      'no httpClient: a stalled discovery GET fails with a timeout naming '
      'it, and the connection is closed',
      () async {
        final discovery = server.uri('/.well-known/openid-configuration');
        final manager = _M.lazy(
          discoveryDocumentUri: discovery,
          clientCredentials: clientAuth,
          store: OidcMemoryStore(),
          settings: _settings(httpTimeout: timeout),
        );

        final sw = Stopwatch()..start();
        await expectLater(
          manager.init(),
          throwsA(_timedOut(discovery, 'GET', timeout)),
        );
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
        expect(server.connections, 1);
        await server.allClosed().timeout(const Duration(seconds: 5));
      },
    );

    test(
      "the app's IOClient: the request is aborted, the client stays usable",
      () async {
        final discovery = server.uri('/.well-known/openid-configuration');
        final appClient = IOClient();
        addTearDown(appClient.close);
        final manager = _M.lazy(
          discoveryDocumentUri: discovery,
          clientCredentials: clientAuth,
          store: OidcMemoryStore(),
          settings: _settings(httpTimeout: timeout),
          httpClient: appClient,
        );

        await expectLater(
          manager.init(),
          throwsA(_timedOut(discovery, 'GET', timeout)),
        );
        await server.allClosed().timeout(const Duration(seconds: 5));

        // The manager did not close the app's client.
        final healthy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => healthy.close(force: true));
        healthy.listen((r) async {
          r.response.write('ok');
          await r.response.close();
        });
        final res = await appClient.get(
          Uri.parse('http://127.0.0.1:${healthy.port}/'),
        );
        expect(res.body, 'ok');
      },
    );

    test(
      'an app client that cannot abort still fails within the timeout',
      () async {
        final never = MockClient(
          (_) => Completer<http.Response>().future,
        );
        final discovery = Uri.parse(
          'https://op.example.com/.well-known/openid-configuration',
        );
        final manager = _M.lazy(
          discoveryDocumentUri: discovery,
          clientCredentials: clientAuth,
          store: OidcMemoryStore(),
          settings: _settings(httpTimeout: timeout),
          httpClient: never,
        );

        final sw = Stopwatch()..start();
        await expectLater(
          manager.init(),
          throwsA(_timedOut(discovery, 'GET', timeout)),
        );
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      },
    );

    test('a stalled token request (refresh) times out the same way', () async {
      final tokenEndpoint = server.uri('/token');
      final manager = _M(
        discoveryDocument: OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
          'token_endpoint': tokenEndpoint.toString(),
          'grant_types_supported': ['authorization_code', 'refresh_token'],
        }),
        clientCredentials: clientAuth,
        store: OidcMemoryStore(),
        keyStore: JsonWebKeyStore()..addKey(_signingKey),
        settings: _settings(httpTimeout: timeout),
      );
      await manager.init();
      final now = clock.now().millisecondsSinceEpoch ~/ 1000;
      final idToken =
          (JsonWebSignatureBuilder()
                ..jsonContent = {
                  'iss': 'https://op.example.com',
                  'sub': 'user-1',
                  'aud': 'client-1',
                  'exp': now + 3600,
                  'iat': now,
                }
                ..addRecipient(_signingKey, algorithm: 'RS256'))
              .build()
              .toCompactSerialization();
      manager.seed(
        await OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: clock.now(),
            idToken: idToken,
            accessToken: 'at',
            refreshToken: 'rt-1',
            tokenType: 'Bearer',
          ),
        ),
      );

      await expectLater(
        manager.refreshToken(),
        throwsA(_timedOut(tokenEndpoint, 'POST', timeout)),
      );
      await server.allClosed().timeout(const Duration(seconds: 5));
    });
  });

  test('a body that stalls after the headers also times out', () async {
    final server = await _StallServer.start(sendHeaders: true);
    addTearDown(server.close);
    final discovery = server.uri('/.well-known/openid-configuration');
    final manager = _M.lazy(
      discoveryDocumentUri: discovery,
      clientCredentials: clientAuth,
      store: OidcMemoryStore(),
      settings: _settings(httpTimeout: timeout),
    );

    await expectLater(
      manager.init(),
      throwsA(_timedOut(discovery, 'GET', timeout)),
    );
    await server.allClosed().timeout(const Duration(seconds: 5));
  });

  test('a timeout is classified as a transient network timeout', () {
    final e = OidcHttpTimeoutException(
      method: 'POST',
      uri: Uri.parse('https://op.example.com/token'),
      timeout: timeout,
    );
    expect(e, isA<OidcException>());
    expect(e.kind, OidcTokenRefreshFailureKind.transient);
    expect(
      OidcOfflineAuthErrorHandler.categorizeError(e),
      OfflineAuthErrorType.networkTimeout,
    );
    expect(e.toString(), contains('https://op.example.com/token'));
  });

  test('the message and the cause leave out the query and user info', () {
    final url = Uri.parse(
      'https://user:pw@op.example.com/authorize?code=secret-code#frag',
    );
    final e = OidcHttpTimeoutException(
      method: 'GET',
      uri: url,
      timeout: timeout,
    );
    for (final text in [e.toString(), e.internalException.toString()]) {
      expect(text, contains('https://op.example.com/authorize'));
      expect(text, isNot(contains('secret-code')));
      expect(text, isNot(contains('pw')));
      expect(text, isNot(contains('frag')));
    }
    expect(e.uri, url, reason: 'the field keeps the full URL');
  });

  group('refresh callers keep the typed exception', () {
    late _StallServer server;
    setUp(() async => server = await _StallServer.start());
    tearDown(() => server.close());

    Future<_M> stalledTokenManager() async {
      final manager = _M(
        discoveryDocument: OidcProviderMetadata.fromJson({
          'issuer': _issuer,
          'authorization_endpoint': '$_issuer/authorize',
          'token_endpoint': server.uri('/token').toString(),
          'grant_types_supported': ['authorization_code', 'refresh_token'],
        }),
        clientCredentials: clientAuth,
        store: OidcMemoryStore(),
        keyStore: JsonWebKeyStore()..addKey(_signingKey),
        settings: _settings(httpTimeout: timeout),
      );
      await manager.init();
      manager.seed(await _expiredUser());
      return manager;
    }

    test('getAccessToken() throws OidcHttpTimeoutException itself', () async {
      final manager = await stalledTokenManager();
      Object? thrown;
      try {
        await manager.getAccessToken();
      } on Object catch (e) {
        thrown = e;
      }
      expect(thrown, isA<OidcHttpTimeoutException>());
      expect((thrown! as OidcHttpTimeoutException).uri, server.uri('/token'));
      expect(
        OidcOfflineAuthErrorHandler.categorizeError(thrown),
        OfflineAuthErrorType.networkTimeout,
      );
    });

    test('signInSilent() throws OidcHttpTimeoutException itself', () async {
      final manager = await stalledTokenManager();
      Object? thrown;
      try {
        await manager.signInSilent();
      } on Object catch (e) {
        thrown = e;
      }
      expect(thrown, isA<OidcHttpTimeoutException>());
      expect(
        OidcOfflineAuthErrorHandler.categorizeError(thrown!),
        OfflineAuthErrorType.networkTimeout,
      );
    });
  });

  // One row per manager request that a test can reach without a browser.
  // Every other call site sends through the same `requestClient` field.
  group('every reachable manager request is bounded', () {
    final rows =
        <
          ({
            String name,
            String method,
            String path,
            bool userInfo,
            Future<void> Function(_M) action,
          })
        >[
          (
            name: 'token (refresh)',
            method: 'POST',
            path: '/token',
            userInfo: false,
            action: (m) => m.refreshToken(),
          ),
          (
            name: 'UserInfo',
            method: 'GET',
            path: '/userinfo',
            userInfo: true,
            action: (m) => m.refreshToken(),
          ),
          (
            name: 'revocation (logout)',
            method: 'POST',
            path: '/revoke',
            userInfo: false,
            action: (m) => m.logout(),
          ),
        ];
    for (final row in rows) {
      test(
        '${row.name}: a stalled ${row.method} ${row.path} times out',
        () async {
          final client = _OpClient(stallPath: row.path);
          final manager = _M(
            discoveryDocument: _opMetadata(),
            clientCredentials: clientAuth,
            store: OidcMemoryStore(),
            httpClient: client,
            settings: OidcUserManagerSettings(
              redirectUri: Uri.parse('com.example.app://cb'),
              userInfoSettings: OidcUserInfoSettings(
                sendUserInfoRequest: row.userInfo,
              ),
              httpTimeout: timeout,
            ),
          );
          await manager.init();
          manager.seed(await _expiredUser());

          // Some requests fail the call (token); others (UserInfo, revocation)
          // are logged and the call goes on. Either way the timeout has to show
          // up, naming the stalled request.
          final logged = <Object?>[];
          final sub = Logger.root.onRecord.listen((r) => logged.add(r.error));
          addTearDown(sub.cancel);
          Object? thrown;
          try {
            await row.action(manager);
          } on Object catch (e) {
            thrown = e;
          }
          final seen = [thrown, ...logged].map(_timeoutIn).nonNulls.toList();
          expect(
            seen,
            contains(
              isA<OidcHttpTimeoutException>()
                  .having((e) => e.method, 'method', row.method)
                  .having((e) => e.uri.path, 'path', row.path),
            ),
          );
        },
      );
    }
  });

  group('JARM and signed UserInfo fetch JWKS through the given client', () {
    String signedJarm() =>
        (JsonWebSignatureBuilder()
              ..jsonContent = {
                'iss': _issuer,
                'aud': 'client-1',
                'exp': clock.now().millisecondsSinceEpoch ~/ 1000 + 300,
                'code': 'c1',
                'state': 's1',
              }
              ..addRecipient(_signingKey, algorithm: 'RS256'))
            .build()
            .toCompactSerialization();

    Uri jarmUri() => Uri.parse('https://app.example.com/cb').replace(
      queryParameters: {OidcConstants_AuthParameters.response: signedJarm()},
    );

    test('JARM: the JWKS GET goes through the client', () async {
      final client = _OpClient();
      final resp = await OidcEndpoints.parseAuthorizeResponse(
        responseUri: jarmUri(),
        keyStore: JsonWebKeyStore()..addKeySetUrl(Uri.parse('$_issuer/jwks')),
        allowedAlgorithms: const ['RS256'],
        expectedAudience: 'client-1',
        client: client,
      );
      expect(resp.code, 'c1');
      expect(client.paths, contains('/jwks'));
    });

    test(
      'JARM without a client keeps the loader of the calling zone',
      () async {
        final outer = _OpClient();
        final resp = await JsonWebKeySetLoader.runZoned(
          () => OidcEndpoints.parseAuthorizeResponse(
            responseUri: jarmUri(),
            keyStore: JsonWebKeyStore()
              ..addKeySetUrl(Uri.parse('https://jwks.invalid/jwks')),
            allowedAlgorithms: const ['RS256'],
            expectedAudience: 'client-1',
          ),
          loader: DefaultJsonWebKeySetLoader(httpClient: outer),
        );
        expect(resp.code, 'c1');
        expect(outer.paths, contains('/jwks'));
      },
    );

    test(
      'manager: a stored JARM response resumed by init() fetches JWKS through '
      'the manager client',
      () async {
        // The jwks_uri host never resolves, so a JWKS fetch that bypasses the
        // manager's client fails the JARM check and no code is exchanged.
        final metadata = OidcProviderMetadata.fromJson({
          ..._opMetadata().src,
          'jwks_uri': 'https://jwks.invalid/jwks',
        });
        final store = OidcMemoryStore();
        final client = _OpClient();
        _M build({
          Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest)?
          onAuthorize,
        }) => _M(
          discoveryDocument: metadata,
          clientCredentials: clientAuth,
          store: store,
          httpClient: client,
          settings: _settings(),
          onAuthorize: onAuthorize,
        );

        // The first manager stores its authorize state and, standing in for
        // a redirect that arrives after the app went away, a JARM response.
        final first = build(
          onAuthorize: (request) async {
            await store.setStateResponseData(
              state: request.state!,
              stateData: Uri.parse('com.example.app://cb')
                  .replace(
                    queryParameters: {
                      OidcConstants_AuthParameters.response:
                          (JsonWebSignatureBuilder()
                                ..jsonContent = {
                                  'iss': _issuer,
                                  'aud': 'client-1',
                                  'exp':
                                      clock.now().millisecondsSinceEpoch ~/
                                          1000 +
                                      300,
                                  'code': 'jarm-code',
                                  'state': request.state,
                                }
                                ..addRecipient(
                                  _signingKey,
                                  algorithm: 'RS256',
                                ))
                              .build()
                              .toCompactSerialization(),
                    },
                  )
                  .toString(),
            );
            return null;
          },
        );
        await first.init();
        expect(await first.loginAuthorizationCodeFlow(), isNull);
        await first.dispose();
        client.paths.clear();

        // A fresh manager resumes it. Whatever happens to the id_token later,
        // the code exchange only happens once the JARM signature verified,
        // and that needs the JWKS from the manager's client.
        final second = build();
        addTearDown(second.dispose);
        try {
          await second.init();
        } on Object {
          // The test id_token carries no nonce; only the request order
          // matters here.
        }
        expect(client.paths, contains('/token'));
        expect(client.paths, contains('/jwks'));
        expect(
          client.paths.indexOf('/jwks'),
          lessThan(client.paths.indexOf('/token')),
        );
      },
    );

    test('JARM: a stalled JWKS GET times out', () async {
      final server = await _StallServer.start();
      addTearDown(server.close);
      await expectLater(
        OidcEndpoints.parseAuthorizeResponse(
          responseUri: jarmUri(),
          keyStore: JsonWebKeyStore()..addKeySetUrl(server.uri('/jwks')),
          allowedAlgorithms: const ['RS256'],
          expectedAudience: 'client-1',
          client: OidcTimeoutHttpClient(timeout: timeout),
        ),
        throwsA(_timedOut(server.uri('/jwks'), 'GET', timeout)),
      );
    });

    test('signed UserInfo: the JWKS GET goes through the client', () async {
      final client = _OpClient(signedUserInfo: true);
      final resp = await OidcEndpoints.userInfo(
        userInfoEndpoint: Uri.parse('$_issuer/userinfo'),
        accessToken: 'at',
        keyStore: JsonWebKeyStore()..addKeySetUrl(Uri.parse('$_issuer/jwks')),
        allowedAlgorithms: const ['RS256'],
        client: client,
      );
      expect(resp.src['name'], 'From the JWT');
      expect(client.paths, containsAllInOrder(['/userinfo', '/jwks']));
    });

    test('signed UserInfo: a stalled JWKS GET times out', () async {
      final jwksStalls = _OpClient(signedUserInfo: true, stallPath: '/jwks');
      await expectLater(
        OidcEndpoints.userInfo(
          userInfoEndpoint: Uri.parse('$_issuer/userinfo'),
          accessToken: 'at',
          keyStore: JsonWebKeyStore()..addKeySetUrl(Uri.parse('$_issuer/jwks')),
          allowedAlgorithms: const ['RS256'],
          client: OidcTimeoutHttpClient(timeout: timeout, inner: jwksStalls),
        ),
        throwsA(_timedOut(Uri.parse('$_issuer/jwks'), 'GET', timeout)),
      );
    });
  });
}

const _issuer = 'https://op.example.com';

OidcProviderMetadata _opMetadata() => OidcProviderMetadata.fromJson({
  'issuer': _issuer,
  'authorization_endpoint': '$_issuer/authorize',
  'token_endpoint': '$_issuer/token',
  'userinfo_endpoint': '$_issuer/userinfo',
  'jwks_uri': '$_issuer/jwks',
  'revocation_endpoint': '$_issuer/revoke',
  'grant_types_supported': ['authorization_code', 'refresh_token'],
  'id_token_signing_alg_values_supported': ['RS256'],
  'userinfo_signing_alg_values_supported': ['RS256'],
});

String _idToken() {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return (JsonWebSignatureBuilder()
        ..jsonContent = {
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'exp': now + 3600,
          'iat': now,
        }
        ..addRecipient(_signingKey, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
}

/// A signed-in user whose access token has expired, so getAccessToken() and
/// signInSilent() go to the token endpoint.
Future<OidcUser> _expiredUser() => OidcUser.fromIdToken(
  token: OidcToken(
    creationTime: clock.now().subtract(const Duration(hours: 2)),
    expiresIn: const Duration(minutes: 5),
    idToken: _idToken(),
    accessToken: 'at-expired',
    refreshToken: 'rt-1',
    tokenType: 'Bearer',
  ),
);

/// Answers like a small OP on `https://op.example.com` and records every
/// path it was asked for. A request to [stallPath] never gets an answer.
class _OpClient extends http.BaseClient {
  _OpClient({this.stallPath, this.signedUserInfo = false});

  final String? stallPath;
  final bool signedUserInfo;
  final paths = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    paths.add(path);
    if (path == stallPath) {
      return Completer<http.StreamedResponse>().future;
    }
    final (int status, String type, String body) = switch (path) {
      '/token' => (
        200,
        'application/json',
        jsonEncode({
          'access_token': 'at-2',
          'token_type': 'Bearer',
          'expires_in': 3600,
          'refresh_token': 'rt-2',
          'id_token': _idToken(),
        }),
      ),
      '/jwks' => (
        200,
        'application/json',
        jsonEncode({
          'keys': [_signingKey.toJson()],
        }),
      ),
      '/userinfo' when signedUserInfo => (
        200,
        'application/jwt',
        (JsonWebSignatureBuilder()
              ..jsonContent = {'sub': 'user-1', 'name': 'From the JWT'}
              ..addRecipient(_signingKey, algorithm: 'RS256'))
            .build()
            .toCompactSerialization(),
      ),
      '/userinfo' => (
        200,
        'application/json',
        jsonEncode({'sub': 'user-1'}),
      ),
      _ => (404, 'text/plain', 'no route for $path'),
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {'content-type': type},
      request: request,
    );
  }
}
