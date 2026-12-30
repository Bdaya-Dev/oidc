@TestOn('vm')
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

/// A same-tab sign-in ends with the redirect page storing the provider's answer,
/// which `init()` reads on the next start.
class _TestManager extends OidcUserManagerBase {
  _TestManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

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

/// Removals in [failing] throw, and those in [hanging] never finish.
class _FaultyStore extends OidcMemoryStore {
  final failing = <OidcStoreNamespace>{};
  final hanging = <OidcStoreNamespace>{};

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (failing.contains(namespace)) {
      throw StateError('cannot delete ${keys.join()}');
    }
    if (hanging.contains(namespace)) {
      return Completer<void>().future;
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

const _issuer = 'https://op.example.com';
const _state = 'secret-state-6e1d';
const _query = 'secret-query-92ab';
final _signingKey = JsonWebKey.generate('RS256');

String _jwt(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': _issuer,
            'aud': 'client-1',
            'exp':
                clock
                    .now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch ~/
                1000,
            'iat': clock.now().millisecondsSinceEpoch ~/ 1000,
            ...claims,
          }
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

http.Response _keySet() => http.Response(
  jsonEncode(JsonWebKeySet.fromKeys([_signingKey]).toJson()),
  200,
);

final Uri _cancelled = Uri.parse('com.example.app://cb').replace(
  queryParameters: {
    'error': 'access_denied',
    'error_description': _query,
    'state': _state,
  },
);

void main() {
  late _FaultyStore store;
  late int keyFailures;
  late int tokenRequests;

  setUp(() {
    store = _FaultyStore();
    keyFailures = 0;
    tokenRequests = 0;
  });

  _TestManager manager(OidcInitMode initMode) => _TestManager(
    discoveryDocument: OidcProviderMetadata.fromJson(const {
      'issuer': _issuer,
      'authorization_endpoint': '$_issuer/authorize',
      'token_endpoint': '$_issuer/token',
      'jwks_uri': '$_issuer/jwks',
      'id_token_signing_alg_values_supported': ['RS256'],
    }),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
    store: store,
    httpClient: MockClient((req) async {
      if (req.url.path == '/jwks') {
        if (keyFailures > 0) {
          keyFailures--;
          throw http.ClientException('offline');
        }
        return _keySet();
      }
      tokenRequests++;
      return http.Response('{}', 404);
    }),
    settings: OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      initMode: initMode,
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    ),
  );

  Future<void> seed({required bool session, Uri? response}) async {
    await store.init();
    if (session) {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {
          OidcConstants_Store.currentToken: jsonEncode(
            OidcToken(
              creationTime: clock.now(),
              idToken: _jwt({'sub': 'user-1'}),
              accessToken: 'access-token',
              tokenType: 'Bearer',
              expiresIn: const Duration(hours: 1),
            ).toJson(),
          ),
        },
      );
    }
    await store.setStateData(
      state: _state,
      stateData: OidcAuthorizeState(
        id: _state,
        redirectUri: Uri.parse('com.example.app://cb'),
        clientId: 'client-1',
        codeChallenge: null,
        originalUri: null,
        nonce: 'nonce',
        extraTokenParams: null,
        extraTokenHeaders: null,
        options: const {'webLaunchMode': 'samePage'},
      ).toStorageString(),
    );
    await store.setStateCodeVerifier(state: _state, codeVerifier: 'verifier');
    await store.setStateResponseData(
      state: _state,
      stateData: (response ?? _cancelled).toString(),
    );
  }

  /// Starts the app, which reports the cancelled sign-in and goes on.
  Future<_TestManager> startCancelled(OidcInitMode initMode) async {
    final started = manager(initMode);
    await started.init().timeout(const Duration(seconds: 20));
    final failure = started.failedRedirectSignIn;
    expect(failure?.oauthErrorCode, 'access_denied');
    expect(failure?.isTemporary, isFalse);
    return started;
  }

  for (final initMode in OidcInitMode.values) {
    for (final session in [true, false]) {
      test('a cancelled sign-in is reported once, then the next start works '
          '(${initMode.name}, stored session: $session)', () async {
        await seed(session: session);

        final first = await startCancelled(initMode);
        expect(first.currentUser?.claims.subject, session ? 'user-1' : null);
        await first.dispose();

        final second = manager(initMode);
        await second.init();
        expect(second.failedRedirectSignIn, isNull);
        expect(second.currentUser?.claims.subject, session ? 'user-1' : null);
        expect(await store.getStateResponseData(_state), isNull);
        // The person can still go back and finish there.
        expect(await store.getStateData(_state), isNotNull);
        expect(await store.getStateCodeVerifier(_state), isNotNull);
        expect(tokenRequests, 0);
        await second.dispose();
      });
    }
  }

  // After a Cancel only the answer is deleted. One that can't be read ends the
  // sign-in, so everything of it is.
  final unreadable = Uri.parse('com.example.app://cb').replace(
    queryParameters: {'response': 'no-jwt', 'state': _state},
  );
  for (final (name, namespace, response) in [
    ('response', OidcStoreNamespace.stateResponse, _cancelled),
    ('response', OidcStoreNamespace.stateResponse, unreadable),
    ('code verifier', OidcStoreNamespace.secureTokens, unreadable),
    ('state', OidcStoreNamespace.state, unreadable),
  ]) {
    final isCancel = response == _cancelled;
    final after = isCancel ? 'after a Cancel' : 'of an unreadable answer';

    Future<void> start() async {
      final started = manager(OidcInitMode.values.first);
      addTearDown(started.dispose);
      await started.init().timeout(const Duration(seconds: 20));
      final failure = started.failedRedirectSignIn;
      expect(failure, isNotNull);
      expect(failure?.oauthErrorCode, isCancel ? 'access_denied' : null);
      expect('${failure?.error}', isNot(contains('cannot delete')));
    }

    test(
      'a $name delete $after that fails does not replace the error',
      () async {
        await seed(session: false, response: response);
        store.failing.add(namespace);

        await start();

        // The state is what a later sweep finds the others by.
        expect(await store.getStateData(_state), isNotNull);
        expect(
          await store.getStateResponseData(_state),
          namespace == OidcStoreNamespace.stateResponse ? isNotNull : isNull,
        );
      },
    );

    test('a $name delete $after that never finishes does not block '
        'init()', () async {
      await seed(session: false, response: response);
      store.hanging.add(namespace);

      await start();
    });
  }

  test('an answer that cannot be read is deleted with its sign-in', () async {
    await seed(session: true, response: unreadable);

    final started = manager(OidcInitMode.values.first);
    addTearDown(started.dispose);
    await started.init();
    expect(started.failedRedirectSignIn, isNotNull);
    expect(started.currentUser?.claims.subject, 'user-1');
    expect(await store.getStateData(_state), isNull);
    expect(await store.getStateResponseData(_state), isNull);
    expect(await store.getStateCodeVerifier(_state), isNull);
  });

  test(
    'a signed response whose key load fails once is not tried again',
    () async {
      await seed(
        session: true,
        response: Uri.parse('com.example.app://cb').replace(
          queryParameters: {
            'response': _jwt({'code': 'code', 'state': _state}),
          },
        ),
      );
      keyFailures = 1;

      final first = manager(OidcInitMode.blockingValidate);
      await first.init();
      expect(first.failedRedirectSignIn?.isTemporary, isTrue);
      expect(first.currentUser?.claims.subject, 'user-1');
      await first.dispose();
      expect(keyFailures, 0);
      expect(await store.getStateResponseData(_state), isNull);

      final second = manager(OidcInitMode.blockingValidate);
      await second.init();
      expect(second.failedRedirectSignIn, isNull);
      expect(second.currentUser?.claims.subject, 'user-1');
      expect(tokenRequests, 0);
      await second.dispose();
    },
  );

  test('no log line holds the state or the URL query', () async {
    final records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);

    for (final namespace in [null, OidcStoreNamespace.stateResponse]) {
      store = _FaultyStore();
      await seed(session: true);
      if (namespace != null) {
        store.failing.add(namespace);
      }
      addTearDown((await startCancelled(OidcInitMode.values.first)).dispose);
    }
    store = _FaultyStore();
    await seed(session: true);
    store.hanging.add(OidcStoreNamespace.stateResponse);
    addTearDown((await startCancelled(OidcInitMode.values.first)).dispose);

    final logged = records
        .map((r) => '${r.message} ${r.error ?? ''} ${r.stackTrace ?? ''}')
        .join('\n');
    expect(logged, isNot(contains(_state)));
    expect(logged, isNot(contains(_query)));
    // The failed and the unfinished clean-up are both reported.
    expect(logged, contains('StateError'));
    expect(logged, contains('taking too long'));
  });
}
