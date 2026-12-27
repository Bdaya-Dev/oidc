@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/retry_http_client.dart';
import 'package:test/test.dart';

const _secret = 'SECRETMARKER42';
const _issuer = 'https://op.example.com';

final _signingKey = JsonWebKey.generate('RS256');

String _sign(Map<String, Object?> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

Map<String, Object?> _claims({String issuer = _issuer, String? nonce}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return {
    'iss': issuer,
    'sub': 'user-1',
    'aud': 'client-1',
    'nonce': ?nonce,
    'iat': now,
    'exp': now + 3600,
  };
}

String _b64(String text) =>
    base64Url.encode(utf8.encode(text)).replaceAll('=', '');

/// What the token endpoint of a broken provider could send as a token.
final _brokenTokens = {
  'an opaque value': '${_secret}opaque',
  'a payload that is not base64': '${_b64('{"alg":"RS256"}')}.${_secret}x',
  'a signature that is not base64':
      '${_b64('{"alg":"RS256"}')}.${_b64('{"sub":"a"}')}.$_secret*!sig',
  'a payload that is not JSON':
      '${_b64('{"alg":"RS256"}')}.${_b64(_secret)}.c2ln',
};

Matcher get _oidcExceptionWithoutSecret => throwsA(
  isA<OidcException>().having(
    (e) => '$e ${e.message}',
    'text',
    isNot(contains(_secret)),
  ),
);

/// A token that decodes but whose signature does not match keeps the
/// verifier's own error, which quotes nothing.
Matcher _failsWithoutSecret(bool reachesVerification) => reachesVerification
    ? throwsA(predicate((e) => !'$e'.contains(_secret)))
    : _oidcExceptionWithoutSecret;

void main() {
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> subscription;
  late Level previousLevel;

  setUp(() {
    records = [];
    previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen(records.add);
  });

  tearDown(() async {
    await subscription.cancel();
    Logger.root.level = previousLevel;
  });

  void expectCleanLog(String fragment) {
    expect(
      records.map((e) => e.message),
      contains(contains(fragment)),
      reason: 'the path under test did not run',
    );
    for (final record in records) {
      expect(
        '${record.message}\n${record.error}\n${record.object}',
        isNot(contains(_secret)),
        reason: '${record.loggerName}: ${record.message}',
      );
    }
  }

  // Safari before 16.4 cannot build a lookbehind, and Chrome tests cannot
  // notice that.
  test('no pattern in the packages uses a lookbehind', () {
    final found = <String>[];
    for (final package in Directory('..').listSync().whereType<Directory>()) {
      for (final folder in ['lib', 'web', 'example/web']) {
        final directory = Directory('${package.path}/$folder');
        if (!directory.existsSync()) continue;
        for (final file in directory.listSync(recursive: true)) {
          if (file is! File || !RegExp(r'\.(dart|html)$').hasMatch(file.path)) {
            continue;
          }
          final text = file.readAsStringSync();
          if (text.contains('(?<=') || text.contains('(?<!')) {
            found.add(file.path);
          }
        }
      }
    }
    expect(found, isEmpty);
  });

  group('OidcInternalUtilities.redactUrlsInText', () {
    test('returns a text even when a pattern gives up', () {
      expect(
        () => OidcInternalUtilities.redactUrlsInText('a' * 8000000),
        returnsNormally,
      );
    });

    for (final name in [
      'logout_token',
      'registration_access_token',
      'request_uri',
      'auth_req_id',
      'device_secret',
      'username',
    ]) {
      test('hides the value of $name', () {
        expect(
          OidcInternalUtilities.redactUrlsInText('got $name=$_secret back'),
          'got $name=*** back',
        );
      });
    }

    for (final text in [
      'HTTP code=404 state=closed',
      'the helper stopped, exit code=5',
    ]) {
      test('leaves "$text" readable', () {
        expect(OidcInternalUtilities.redactUrlsInText(text), text);
      });
    }

    for (final text in [
      'code=$_secret&state=$_secret',
      'x&code=$_secret',
      'x#state=$_secret',
      'op.example?code=$_secret',
      'grant_type=authorization_code&code=$_secret',
    ]) {
      test('hides code and state in "$text"', () {
        expect(
          OidcInternalUtilities.redactUrlsInText(text),
          isNot(contains(_secret)),
        );
      });
    }
  });

  // On the web the browser's own parse error quotes the text it rejects.
  group('a JSON error from a browser', () {
    for (final message in [
      'SyntaxError: Unexpected token \'S\', "$_secret.body" is not valid JSON',
      'SyntaxError: JSON Parse error: Unexpected identifier "$_secret"',
      'SyntaxError: Unexpected token \'S\', "a\n$_secret" is not valid JSON',
    ]) {
      final error = FormatException(message);

      test('is logged without the text: $message', () {
        expect(
          '${OidcInternalUtilities.errorForLog(error)}',
          isNot(contains(_secret)),
        );
      });

      test('is not quoted by an OidcException: $message', () {
        expect(
          '${OidcException('could not read', internalException: error)}',
          isNot(contains(_secret)),
        );
      });
    }
  });

  test('a state mismatch does not name the expected state', () {
    expect(
      OidcEndpoints.parseAuthorizeResponse(
        responseUri: Uri.parse('https://app/cb?code=c&state=other'),
        expectedState: _secret,
      ),
      _oidcExceptionWithoutSecret,
    );
  });

  group('a token that cannot be decoded is not quoted', () {
    for (final MapEntry(key: name, value: broken) in _brokenTokens.entries) {
      for (final keys in [null, JsonWebKeyStore()..addKey(_signingKey)]) {
        test('ID token, $name, ${keys == null ? 'no' : 'with'} keys', () {
          expect(
            OidcUser.fromIdToken(
              token: OidcToken(creationTime: clock.now(), idToken: broken),
              keystore: keys,
            ),
            _failsWithoutSecret(keys != null && name.endsWith('JSON')),
          );
        });
      }

      test('signed UserInfo, $name', () {
        expect(
          OidcEndpoints.userInfo(
            userInfoEndpoint: Uri.parse('$_issuer/userinfo'),
            accessToken: 'at',
            keyStore: JsonWebKeyStore()..addKey(_signingKey),
            client: MockClient(
              (_) async => http.Response(
                broken,
                200,
                headers: {'content-type': 'application/jwt'},
              ),
            ),
          ),
          _failsWithoutSecret(name.endsWith('JSON')),
        );
      });

      test('aggregated claims, $name', () {
        expect(
          OidcEndpoints.userInfoFollowDistributedClaims(
            response: OidcUserInfoResponse.fromJson({
              'sub': 'user-1',
              '_claim_names': {'email': 'src1'},
              '_claim_sources': {
                'src1': {'JWT': broken},
              },
            }),
          ),
          _oidcExceptionWithoutSecret,
        );
      });
    }

    for (final MapEntry(key: name, value: broken) in _brokenTokens.entries) {
      test('a replacement ID token, $name', () async {
        final user = await OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: clock.now(),
            // {"alg":"none"} . {"sub":"user-1"}
            idToken: 'eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyLTEifQ.',
          ),
        );

        await expectLater(
          user.replaceToken(
            OidcToken(creationTime: clock.now(), idToken: broken),
          ),
          _failsWithoutSecret(false),
        );
      });
    }

    test('a stored state that is cut off', () {
      expect(
        () => OidcState.fromStorageString('{"nonce": "$_secret'),
        _oidcExceptionWithoutSecret,
      );
    });

    test('a stored state with a field that cannot be read', () {
      final stored = jsonEncode({
        OidcConstants_Store.operationDiscriminator:
            OidcConstants_OperationDiscriminators.endSession,
        'id': 'state-1',
        'created_at': 0,
        'post_logout_redirect_uri': 'https://app.example:bad/cb?state=$_secret',
      });

      expect(
        () => OidcState.fromStorageString(stored),
        _oidcExceptionWithoutSecret,
      );
    });
  });

  test('a launch error prints its cause without the URL query', () {
    final error = OidcBrowserLaunchException(
      internalException: StateError(
        'ShellExecute error code 31 for $_issuer/a?key=$_secret',
      ),
    );

    expect('$error', contains('ShellExecute error code 31'));
    expect('$error', isNot(contains(_secret)));
  });

  group('URLs stay out of', () {
    OidcMemoryStore store() => OidcMemoryStore();

    test('the message of a failed endpoint answer', () async {
      await expectLater(
        OidcEndpoints.userInfo(
          userInfoEndpoint: Uri.parse('$_issuer/userinfo?key=$_secret'),
          accessToken: 'at',
          client: MockClient((_) async => http.Response('{}', 500)),
        ),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            isNot(contains(_secret)),
          ),
        ),
      );
    });

    test('the message of a WebFinger redirect to http', () async {
      await expectLater(
        OidcEndpoints.webFinger(
          Uri.parse('$_issuer/.well-known/webfinger'),
          client: MockClient(
            (_) async => http.Response(
              '',
              302,
              headers: {'location': 'http://op.example.com/x?key=$_secret'},
            ),
          ),
        ),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            allOf(contains('https'), isNot(contains(_secret))),
          ),
        ),
      );
    });

    test('the log line of a key set served from the store', () async {
      final uri = Uri.parse('$_issuer/jwks?key=$_secret');
      final keys = store();
      var fail = false;
      final loader = OidcJwksStoreLoader(
        store: keys,
        cacheExpiry: Duration.zero,
        httpClient: MockClient((_) async {
          if (fail) throw http.ClientException('offline', uri);
          return http.Response('{"keys": []}', 200);
        }),
      );
      await loader.readAsString(uri);
      fail = true;
      await loader.readAsString(uri);

      expectCleanLog('using the stored copy');
    });

    test('the log line of a retried request', () async {
      var calls = 0;
      final client = OidcRetryHttpClient(
        retry: OidcHttpRetrySettings(initialDelay: Duration.zero),
        inner: MockClient((request) async {
          if (calls++ == 0) throw http.ClientException('offline');
          return http.Response('{}', 200);
        }),
      );
      addTearDown(client.close);

      await client.safeGets.get(Uri.parse('$_issuer/jwks?key=$_secret'));

      expectCleanLog('failed on attempt');
    });
  });

  group('the user manager', () {
    Future<_Manager> build(
      Future<http.Response> Function(http.Request) handler, {
      Map<String, Object?> metadata = const {},
    }) async {
      final manager = _Manager(
        discoveryDocument: OidcProviderMetadata.fromJson({
          'issuer': _issuer,
          'authorization_endpoint': '$_issuer/authorize',
          'token_endpoint': '$_issuer/token',
          ...metadata,
        }),
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: OidcMemoryStore(),
        keyStore: JsonWebKeyStore()..addKey(_signingKey),
        httpClient: MockClient(handler),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
        ),
      );
      addTearDown(manager.dispose);
      await manager.init();
      return manager;
    }

    http.Response tokens(_Manager manager, {String issuer = _issuer}) =>
        http.Response(
          jsonEncode({
            'access_token': 'at',
            'refresh_token': 'rt',
            'id_token': _sign(
              _claims(issuer: issuer, nonce: manager.nonce),
            ),
            'token_type': 'Bearer',
            'expires_in': 3600,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );

    final failure = http.ClientException(
      'failed',
      Uri.parse('$_issuer/endpoint?key=$_secret'),
    );

    test('logAndThrow cleans its message', () async {
      final manager = await build((_) async => http.Response('{}', 404));

      expect(
        () => manager.fail('could not open $_issuer/a?key=$_secret'),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            isNot(contains(_secret)),
          ),
        ),
      );
      expectCleanLog('could not open');
    });

    test('a failed revocation on sign-out', () async {
      late _Manager manager;
      manager = await build(
        (request) async {
          if (request.url.path == '/revoke') throw failure;
          return tokens(manager);
        },
        metadata: {'revocation_endpoint': '$_issuer/revoke'},
      );
      await manager.loginAuthorizationCodeFlow();

      await manager.logout();

      expectCleanLog('revocation on logout failed');
    });

    test('a failed UserInfo request', () async {
      late _Manager manager;
      manager = await build(
        (request) async {
          if (request.url.path == '/userinfo') throw failure;
          return tokens(manager);
        },
        metadata: {'userinfo_endpoint': '$_issuer/userinfo'},
      );
      try {
        await manager.loginAuthorizationCodeFlow();
      } on Object {
        // Only the log matters here.
      }

      expectCleanLog('UserInfo endpoint threw');
    });

    test('an ID token from another issuer', () async {
      late _Manager manager;
      manager = await build(
        (_) async => tokens(
          manager,
          issuer: 'https://other.example.com/?key=$_secret',
        ),
      );
      try {
        await manager.loginAuthorizationCodeFlow();
      } on Object {
        // Only the log matters here.
      }

      expectCleanLog('problem when validation JWT');
    });
  });
}

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  });

  String? nonce;

  Never fail(String message) => logAndThrow(message);

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    nonce = request.nonce;
    return OidcAuthorizeResponse.fromJson({
      'code': 'c',
      'state': request.state,
    });
  }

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
