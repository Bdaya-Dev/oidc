@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'keep_session/test_keys.dart';

// A stored session is kept when start-up cannot load the provider's keys, and
// still removed when the keys load and do not verify it. The user is signed in
// in neither case.

final JsonWebKey _key = JsonWebKey.fromJson(testKeyA)!;

/// Has [_key]'s kid, but did not sign the stored session.
final JsonWebKey _wrongKey = JsonWebKey.fromJson(testKeyC)!;

String _jwks(JsonWebKey key) => jsonEncode({
  'keys': [key.toJson()],
});

String _signed(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_key, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

class _Manager extends OidcUserManagerBase {
  _Manager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  }) : super.lazy();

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

/// Runs [body] in fake time. Cancelling a key stream completes on a root-zone
/// future, so each step also lets the real microtask queue run.
Future<void> _inFakeTime(Future<void> Function() body) async {
  final fake = FakeAsync();
  var done = false;
  Object? error;
  StackTrace? stack;
  fake.run(
    (_) => unawaited(
      body().then(
        (_) => done = true,
        onError: (Object e, StackTrace st) {
          error = e;
          stack = st;
          done = true;
        },
      ),
    ),
  );
  Future<void> settle() async {
    for (var i = 0; i < 100 && !done; i++) {
      fake.flushMicrotasks();
      await null;
    }
  }

  await settle();
  for (var s = 0; s < 300 && !done; s++) {
    fake.elapse(const Duration(seconds: 1));
    await settle();
  }
  if (error case final e?) Error.throwWithStackTrace(e, stack!);
  expect(done, isTrue);
}

enum _Keys { timeout, connectionError, status503, wrongKey }

/// A store that cannot read the persisted key set back.
class _NoKeySetReadStore extends OidcMemoryStore {
  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (keys.any((k) => k.endsWith('::oidc_jwks_fetched_at'))) {
      throw StateError('store read failed');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

var _n = 0;

typedef _Outcome = ({bool signedIn, bool tokensKept, int jwksRequests});

/// Starts a manager over a stored session and reports where it settles.
///
/// With [failAfter], the key set answers that many requests before [keys]
/// takes effect. [afterInit] runs on the started manager.
Future<_Outcome> _start({
  required OidcInitMode mode,
  _Keys? keys,
  int? failAfter,
  bool expiredAccessToken = false,
  OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
  OidcMemoryStore? memoryStore,
  Future<void> Function(_Manager manager)? afterInit,
}) async {
  // A new issuer per run: the refetch rate limit is static, per issuer.
  final issuer = 'https://op-${_n++}.example.com';
  final wellKnown = Uri.parse('$issuer/.well-known/openid-configuration');
  final jwksUri = '$issuer/jwks';
  var jwksRequests = 0;
  late _Outcome outcome;

  await _inFakeTime(() async {
    var issued = 0;
    String idToken() {
      final now = clock.now().millisecondsSinceEpoch ~/ 1000;
      return _signed({
        'iss': issuer,
        'sub': 'user-1',
        'aud': 'client-1',
        'jti': '${issued++}',
        'exp': now + 3600,
        'iat': now,
      });
    }

    final client = MockClient((request) async {
      if (request.url.path == '/token') {
        return http.Response(
          jsonEncode({
            'access_token': 'at-2',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'rt-2',
            'id_token': idToken(),
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (!request.url.toString().startsWith(jwksUri)) {
        return http.Response('{}', 404);
      }
      jwksRequests++;
      final answer = failAfter != null && jwksRequests <= failAfter
          ? null
          : keys;
      switch (answer) {
        case _Keys.timeout:
          await Future<void>.delayed(const Duration(seconds: 12));
          return http.Response(_jwks(_key), 200);
        case _Keys.connectionError:
          throw http.ClientException('Connection refused', request.url);
        case _Keys.status503:
          return http.Response('{}', 503);
        case _Keys.wrongKey:
          return http.Response(_jwks(_wrongKey), 200);
        case null:
          return http.Response(_jwks(_key), 200);
      }
    });
    final store = memoryStore ?? OidcMemoryStore();
    await store.init();
    await store.setMany(
      OidcStoreNamespace.discoveryDocument,
      values: {
        '$wellKnown': jsonEncode({
          'issuer': issuer,
          'authorization_endpoint': '$issuer/authorize',
          'token_endpoint': '$issuer/token',
          'jwks_uri': jwksUri,
          'id_token_signing_alg_values_supported': ['RS256'],
        }),
        '$wellKnown::oidc_discovery_fetched_at':
            '${clock.now().millisecondsSinceEpoch}',
      },
    );
    await store.setMany(
      OidcStoreNamespace.secureTokens,
      values: {
        OidcConstants_Store.currentToken: jsonEncode(
          OidcToken(
            creationTime: clock.now().toUtc().subtract(
              expiredAccessToken ? const Duration(hours: 2) : Duration.zero,
            ),
            idToken: idToken(),
            accessToken: 'at',
            refreshToken: 'rt',
            tokenType: 'Bearer',
            expiresIn: const Duration(hours: 1),
          ).toJson(),
        ),
      },
    );
    final manager = _Manager.lazy(
      discoveryDocumentUri: wellKnown,
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'client-1',
      ),
      store: store,
      httpClient: client,
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        initMode: mode,
        httpTimeout: const Duration(seconds: 5),
        // Every verification fetches, so a later one can fail.
        jwksCacheMaxAge: failAfter == null
            ? const Duration(days: 1)
            : Duration.zero,
        shouldRemoveInvalidToken: shouldRemoveInvalidToken,
      ),
    );
    await manager.init();
    await Future<void>.delayed(const Duration(seconds: 90));
    await afterInit?.call(manager);
    outcome = (
      signedIn: manager.currentUser != null,
      tokensKept:
          await store.get(
            OidcStoreNamespace.secureTokens,
            key: OidcConstants_Store.currentToken,
          ) !=
          null,
      jwksRequests: jwksRequests,
    );
    printOnFailure('$outcome');
    await manager.dispose();
  });
  return outcome;
}

void main() {
  for (final mode in OidcInitMode.values) {
    group(mode.name, () {
      for (final keys in [
        _Keys.timeout,
        _Keys.connectionError,
        _Keys.status503,
      ]) {
        test('keeps the session when the keys fail: ${keys.name}', () async {
          final outcome = await _start(mode: mode, keys: keys);
          // The first attempt and the one-off refetch.
          expect(outcome.jwksRequests, 2);
          expect(outcome.signedIn, isFalse);
          expect(outcome.tokensKept, isTrue);
        });
      }

      test('removes the session when the loaded keys do not match', () async {
        final outcome = await _start(mode: mode, keys: _Keys.wrongKey);
        expect(outcome.signedIn, isFalse);
        expect(outcome.tokensKept, isFalse);
      });

      test('signs the user in when the keys load', () async {
        final outcome = await _start(mode: mode);
        expect(outcome.signedIn, isTrue);
        expect(outcome.tokensKept, isTrue);
      });

      test('keeps the session when the keys fail after a refresh', () async {
        final outcome = await _start(
          mode: mode,
          keys: _Keys.connectionError,
          failAfter: 1,
          expiredAccessToken: true,
        );
        expect(outcome.signedIn, isFalse);
        expect(outcome.tokensKept, isTrue);
      });

      test(
        'does not ask shouldRemoveInvalidToken about keys it could not load',
        () async {
          var asked = 0;
          final outcome = await _start(
            mode: mode,
            keys: _Keys.connectionError,
            failAfter: 1,
            expiredAccessToken: true,
            shouldRemoveInvalidToken: (user, errors) {
              asked++;
              return true;
            },
          );
          expect(asked, 0);
          expect(outcome.signedIn, isFalse);
          expect(outcome.tokensKept, isTrue);
        },
      );
    });
  }

  for (final mode in OidcInitMode.values) {
    test('${mode.name}: keeps the session when the store cannot be read and '
        'the keys fail', () async {
      final outcome = await _start(
        mode: mode,
        keys: _Keys.connectionError,
        memoryStore: _NoKeySetReadStore(),
      );
      expect(outcome.signedIn, isFalse);
      expect(outcome.tokensKept, isTrue);
    });
  }

  test('a failed store read does not replace the fetch error', () async {
    final cause = http.ClientException('Connection refused');
    final store = _NoKeySetReadStore();
    await store.init();

    await expectLater(
      OidcJwksStoreLoader(
        store: store,
        httpClient: MockClient((_) async => throw cause),
      ).readAsString(Uri.parse('https://op.example.com/jwks')),
      throwsA(
        isA<OidcKeySetUnavailableException>().having(
          (e) => e.internalException,
          'internalException',
          same(cause),
        ),
      ),
    );
  });

  test('a forced refresh reports a key fetch timeout as transient', () async {
    Object? thrown;
    final outcome = await _start(
      mode: OidcInitMode.blockingValidate,
      keys: _Keys.timeout,
      failAfter: 1,
      afterInit: (manager) async {
        expect(manager.currentUser, isNotNull);
        try {
          await manager.getAccessToken(forceRefresh: true);
        } on Object catch (e) {
          thrown = e;
        }
      },
    );

    expect(
      thrown,
      isA<OidcKeySetUnavailableException>()
          .having((e) => e.kind, 'kind', OidcTokenRefreshFailureKind.transient)
          .having(
            (e) => e.internalException,
            'internalException',
            isA<OidcHttpTimeoutException>(),
          ),
    );
    expect(outcome.tokensKept, isTrue);
  });

  test('the failed fetch stays reachable and is logged', () async {
    final cause = http.ClientException('Connection refused');
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
    final store = OidcMemoryStore();
    await store.init();

    await expectLater(
      OidcJwksStoreLoader(
        store: store,
        httpClient: MockClient((_) async => throw cause),
      ).readAsString(Uri.parse('https://op.example.com/jwks')),
      throwsA(
        isA<OidcKeySetUnavailableException>().having(
          (e) => e.internalException,
          'internalException',
          same(cause),
        ),
      ),
    );
    expect(
      records.where(
        (r) => r.loggerName == 'Oidc.JwksStoreLoader' && r.error == cause,
      ),
      hasLength(1),
    );
  });

  test('offline handling classifies the failed fetch by its cause', () {
    OfflineAuthErrorType categorize(Object cause) =>
        OidcOfflineAuthErrorHandler.categorizeError(
          OidcKeySetUnavailableException(
            uri: Uri.parse('https://op.example.com/jwks'),
            cause: cause,
          ),
        );

    expect(
      categorize(http.ClientException('refused')),
      OfflineAuthErrorType.networkUnavailable,
    );
    expect(
      categorize(TimeoutException('slow')),
      OfflineAuthErrorType.networkTimeout,
    );
    expect(categorize(JoseException('503')), OfflineAuthErrorType.unknown);
    // The answer was about the key request, not about the session.
    for (final cause in <Object>[
      http.Response('', 401),
      http.Response('', 404),
      OidcException.serverError(
        errorResponse: OidcErrorResponse.fromJson({'error': 'invalid_grant'}),
      ),
    ]) {
      expect(categorize(cause), OfflineAuthErrorType.unknown);
    }
  });
}
