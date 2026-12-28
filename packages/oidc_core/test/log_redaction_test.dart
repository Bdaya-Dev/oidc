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

/// No log record may carry a value that completes, replays or correlates a
/// sign-in or a sign-out: `state`, `nonce`, `code`, `login_hint`, the tokens
/// and `session_state`.
const _code = 'secret-code-5f1c';
const _loginHint = 'secret-hint-alice@example.com';
const _sessionState = 'secret-session-state-9a2e';
const _accessToken = 'secret-access-token-77b0';
const _refreshToken = 'secret-refresh-token-31dd';
const List<String> _fixedSecrets = [
  _code,
  _loginHint,
  _sessionState,
  _accessToken,
  _refreshToken,
];

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  });

  OidcAuthorizeRequest? authorizeRequest;

  /// The PKCE verifier sent to the token endpoint.
  String? codeVerifier;
  OidcEndSessionRequest? endSessionRequest;

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    authorizeRequest = request;
    return OidcAuthorizeResponse.fromJson({
      'code': _code,
      'state': request.state,
      'session_state': _sessionState,
    });
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    endSessionRequest = request;
    return OidcEndSessionResponse.fromJson({'state': request.state});
  }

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

/// Fails (or never completes) the deletes of the chosen namespaces, with the
/// keys in the error text, as a store that quotes what it could not read or
/// write would.
class _FailingStore extends OidcMemoryStore {
  Set<OidcStoreNamespace> failing = {};
  Set<OidcStoreNamespace> hanging = {};
  final failures = <OidcStoreNamespace>[];

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (failing.contains(namespace)) {
      failures.add(namespace);
      throw FormatException('could not rewrite the index', keys.join(','));
    }
    if (hanging.contains(namespace)) {
      return Completer<void>().future;
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

final _signingKey = JsonWebKey.generate('RS256');

String _signIdToken(String? nonce) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': 'https://op.example.com',
            'sub': 'user-1',
            'aud': 'client-1',
            'nonce': ?nonce,
            'exp':
                clock
                    .now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch ~/
                1000,
            'iat': clock.now().millisecondsSinceEpoch ~/ 1000,
          }
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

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

  void expectNoSecrets(Iterable<String> secrets) {
    for (final record in records) {
      final text = '${record.message}\n${record.error}\n${record.object}';
      for (final secret in secrets) {
        expect(
          text,
          isNot(contains(secret)),
          reason: '${record.level.name} ${record.loggerName} leaked $secret',
        );
      }
    }
  }

  void expectLogged(String fragment) => expect(
    records.map((e) => e.message),
    contains(contains(fragment)),
    reason: 'the path under test did not run',
  );

  Future<(_Manager, String idToken)> signIn(_FailingStore store) async {
    late _Manager manager;
    late String idToken;
    manager = _Manager(
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': 'https://op.example.com',
        'authorization_endpoint': 'https://op.example.com/authorize',
        'token_endpoint': 'https://op.example.com/token',
        'end_session_endpoint': 'https://op.example.com/end-session',
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'client-1',
      ),
      store: store,
      keyStore: JsonWebKeyStore()..addKey(_signingKey),
      httpClient: MockClient((request) async {
        if (request.url.path != '/token') {
          return http.Response('{}', 404);
        }
        manager.codeVerifier = request.bodyFields['code_verifier'];
        idToken = _signIdToken(manager.authorizeRequest!.nonce);
        return http.Response(
          jsonEncode({
            'access_token': _accessToken,
            'refresh_token': _refreshToken,
            'id_token': idToken,
            'token_type': 'Bearer',
            'expires_in': 3600,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
        postLogoutRedirectUri: Uri.parse('com.example.app://logged-out'),
        sessionManagementSettings: const OidcSessionManagementSettings(
          enabled: true,
        ),
      ),
    );
    addTearDown(manager.dispose);
    await manager.init();
    final user = await manager.loginAuthorizationCodeFlow(
      loginHint: _loginHint,
    );
    expect(user, isNotNull);
    await pumpEventQueue();
    return (manager, idToken);
  }

  test('a sign-in and a sign-out log none of their secrets', () async {
    final (manager, idToken) = await signIn(_FailingStore());
    await manager.logout();
    await pumpEventQueue();

    expect(manager.currentUser, isNull);
    expectLogged("can't monitor user session");
    expectLogged("can't check the ended session");
    expectNoSecrets([
      ..._fixedSecrets,
      idToken,
      manager.authorizeRequest!.state!,
      manager.authorizeRequest!.nonce!,
      manager.codeVerifier!,
      manager.endSessionRequest!.state!,
    ]);
  });

  test('a failed state cleanup after sign-in does not log the state', () async {
    // The code verifier lives in `secureTokens`; its delete is part of the
    // cleanup that follows a sign-in.
    final store = _FailingStore()..failing = {OidcStoreNamespace.secureTokens};
    final (manager, idToken) = await signIn(store);

    expect(store.failures, isNotEmpty);
    expectLogged('Failed to clean up the authorization state');
    expectNoSecrets([
      ..._fixedSecrets,
      idToken,
      manager.authorizeRequest!.state!,
      manager.authorizeRequest!.nonce!,
    ]);
  });

  group('stored states handled at startup', () {
    const stateKey = 'secret-state-key-c41d';

    Future<void> initWith(
      _FailingStore store, {
      required String stateData,
      required String response,
    }) async {
      await store.init();
      await store.setStateData(state: stateKey, stateData: stateData);
      await store.setStateResponseData(state: stateKey, stateData: response);
      final manager = _Manager(
        discoveryDocument: OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
        }),
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: store,
        httpClient: MockClient((_) async => http.Response('{}', 404)),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
        ),
      );
      addTearDown(manager.dispose);
      try {
        await manager.init();
      } on OidcException {
        // The error redirect case reports the OP's error from init().
      }
      await pumpEventQueue();
    }

    test('an unreadable state that cannot be removed', () async {
      final store = _FailingStore()
        ..failing = {OidcStoreNamespace.stateResponse};
      await initWith(
        store,
        stateData: 'not a state',
        response: 'com.example.app://cb?state=$stateKey&code=$_code',
      );

      expectLogged('Dropping an unreadable stored state');
      expectLogged('Failed to remove the unreadable stored state');
      expectNoSecrets([stateKey, _code]);
    });

    test('an error redirect whose cleanup hangs', () async {
      final store = _FailingStore()
        ..hanging = {OidcStoreNamespace.stateResponse};
      final state = OidcAuthorizeState(
        id: stateKey,
        codeChallenge: null,
        redirectUri: Uri.parse('com.example.app://cb'),
        clientId: 'client-1',
        originalUri: null,
        nonce: 'secret-nonce-20ab',
        extraTokenParams: null,
        extraTokenHeaders: null,
        options: null,
      );
      await initWith(
        store,
        stateData: state.toStorageString(),
        response: 'com.example.app://cb?state=$stateKey&error=access_denied',
      );

      expectLogged('is taking too long');
      expectNoSecrets([stateKey, 'secret-nonce-20ab']);
    });
  });

  test('a sign-in that fails at the token endpoint logs no secret', () async {
    Object? thrown;
    late _Manager manager;
    manager = _Manager(
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': 'https://op.example.com',
        'authorization_endpoint': 'https://op.example.com/authorize',
        'token_endpoint': 'https://op.example.com/token?key=$_accessToken',
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'client-1',
      ),
      store: OidcMemoryStore(),
      httpClient: MockClient((request) async {
        if (request.url.path != '/token') {
          return http.Response('{}', 404);
        }
        return http.Response('{"truncated": "$_refreshToken', 200);
      }),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
      ),
    );
    addTearDown(manager.dispose);
    await manager.init();
    try {
      await manager.loginAuthorizationCodeFlow(loginHint: _loginHint);
    } on Object catch (e) {
      thrown = e;
    }

    expect(thrown, isA<OidcException>());
    final secrets = [
      ..._fixedSecrets,
      manager.authorizeRequest!.state!,
      manager.authorizeRequest!.nonce!,
    ];
    final text = '$thrown ${(thrown! as OidcException).message}';
    for (final secret in secrets) {
      expect(text, isNot(contains(secret)));
    }
    expectNoSecrets(secrets);
  });

  test('a failed stale-state sweep does not log the state', () async {
    const stateKey = 'secret-state-key-8e07';
    final store = _FailingStore();
    await store.init();
    await store.setStateData(state: stateKey, stateData: 'not a state');
    store.failing = {OidcStoreNamespace.stateResponse};

    await OidcState.clearStaleState(store: store, age: Duration.zero);

    expectLogged('stale state');
    expectNoSecrets([stateKey]);
  });
}
