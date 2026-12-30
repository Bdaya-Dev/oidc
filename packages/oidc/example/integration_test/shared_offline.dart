// Harness-agnostic offline-mode e2e logic, shared by both runners:
//   * `integration_test` (testWidgets) — used by the macOS CI job
//     (`flutter test integration_test`).
//   * Patrol (patrolTest)              — used by android/iOS/linux/windows.
//
// The ONLY coupling to the test harness is a `launch` callback (start/settle
// the app) and a `pump` callback (advance one frame), so the exact same
// offline-mode assertions run everywhere.
//
// NOTE: this file imports `dart:io` (SocketException) and therefore must NOT be
// bundled for the web target — the web Patrol job runs `--target
// patrol_test/app_test.dart` only.

import 'dart:collection';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// Starts the app (or pumps a placeholder widget) and settles it. Each runner
/// supplies its own implementation.
typedef LaunchApp = Future<void> Function();

/// Advances the widget tree by one frame (`tester.pump()` / `$.pump()`).
typedef PumpFrame = Future<void> Function();

const _issuer = 'https://test.example.com';
const _audience = 'test-client';
const _testSubject = 'user-123';

/// Signature verification is always-strict now; every id_token this file
/// mints is signed by this key, registered directly on the test manager's
/// keyStore (see [createManager]) so it verifies without needing a real
/// (mocked) `jwks_uri` fetch — these tests exercise OFFLINE / refresh
/// behaviour, not JWKS resolution.
final _signingKey = JsonWebKey.generate('RS256');

/// Asserts the manager enters offline mode after a refresh network failure and
/// keeps serving the cached token.
Future<void> runOfflineEntersOfflineMode(
  LaunchApp launch,
  PumpFrame pump,
) async {
  await launch();

  final tokenQueue = Queue<dynamic>()
    ..add(const SocketException('Network unreachable'));
  final manager = createManager(tokenQueue: tokenQueue);
  await manager.init();

  final initialToken = _buildToken('initial');
  final user = await manager.seedUserWithToken(initialToken);

  final events = <OidcEvent>[];
  final eventsSub = manager.events().listen(events.add);

  final refreshResult = await manager.refreshToken();
  await pump();

  expect(refreshResult, same(user));
  expect(refreshResult?.token.accessToken, 'access-initial');
  expect(manager.isInOfflineMode, isTrue);
  expect(
    events.whereType<OidcOfflineModeEnteredEvent>().length,
    greaterThanOrEqualTo(1),
  );
  expect(events.whereType<OidcOfflineAuthWarningEvent>(), isEmpty);

  await eventsSub.cancel();
  await manager.dispose();
}

/// Asserts the manager exits offline mode once a later refresh succeeds.
Future<void> runOfflineExitsAfterSuccess(
  LaunchApp launch,
  PumpFrame pump,
) async {
  await launch();

  final tokenQueue = Queue<dynamic>()
    ..add(const SocketException('Temporary failure'))
    ..add(_buildTokenResponse('refreshed'));
  final manager = createManager(tokenQueue: tokenQueue);
  await manager.init();

  final initialToken = _buildToken('initial');
  await manager.seedUserWithToken(initialToken);

  final events = <OidcEvent>[];
  final eventsSub = manager.events().listen(events.add);

  final firstAttempt = await manager.refreshToken();
  await pump();
  expect(firstAttempt, isNotNull);
  expect(firstAttempt?.token.accessToken, 'access-initial');
  expect(manager.isInOfflineMode, isTrue);

  final secondAttempt = await manager.refreshToken();
  await pump();
  expect(secondAttempt, isNotNull);
  expect(secondAttempt?.token.accessToken, 'access-refreshed');
  expect(manager.isInOfflineMode, isFalse);

  expect(events.whereType<OidcOfflineModeEnteredEvent>().length, 1);
  expect(events.whereType<OidcOfflineModeExitedEvent>().length, 1);
  expect(manager.visibleConsecutiveRefreshFailures, 0);

  await eventsSub.cancel();
  await manager.dispose();
}

/// Asserts the manager retries by itself while the token is still valid, and
/// exits offline mode once that works.
Future<void> runOfflineRetriesByItself(LaunchApp launch, PumpFrame pump) async {
  await launch();

  final tokenQueue = Queue<dynamic>()
    ..add(const SocketException('Temporary failure'))
    ..add(_buildTokenResponse('retried'));
  final manager = createManager(
    tokenQueue: tokenQueue,
    retryDelay: (_) => const Duration(seconds: 1),
  );
  await manager.init();
  await manager.seedUserWithToken(_buildToken('initial'));

  final exited = manager
      .events()
      .firstWhere((event) => event is OidcOfflineModeExitedEvent)
      .timeout(const Duration(seconds: 30));

  final user = await manager.refreshToken();
  expect(user?.token.accessToken, 'access-initial');
  expect(user?.token.isAccessTokenExpired(), isFalse);
  expect(manager.isInOfflineMode, isTrue);
  await pump();

  final event = await exited as OidcOfflineModeExitedEvent;
  expect(event.networkRestored, isTrue);
  expect(tokenQueue, isEmpty);
  expect(manager.currentUser?.token.accessToken, 'access-retried');
  expect(manager.isInOfflineMode, isFalse);

  await manager.dispose();
}

/// Asserts a repeat-refresh-failure warning is emitted once the configured
/// threshold is crossed.
Future<void> runOfflineEmitsWarning(LaunchApp launch, PumpFrame pump) async {
  await launch();

  final tokenQueue = Queue<dynamic>()
    ..add(const SocketException('failure-1'))
    ..add(const SocketException('failure-2'));
  final manager = createManager(tokenQueue: tokenQueue, warningThreshold: 2);
  await manager.init();

  final initialToken = _buildToken('initial');
  await manager.seedUserWithToken(initialToken);

  final events = <OidcEvent>[];
  final eventsSub = manager.events().listen(events.add);

  await manager.refreshToken();
  await pump();
  expect(events.whereType<OidcOfflineAuthWarningEvent>(), isEmpty);

  await manager.refreshToken();
  await pump();
  final warnings = events.whereType<OidcOfflineAuthWarningEvent>().toList();
  expect(
    warnings
        .where(
          (event) =>
              event.warningType == OfflineAuthWarningType.repeatRefreshFailure,
        )
        .length,
    greaterThanOrEqualTo(1),
  );

  await eventsSub.cancel();
  await manager.dispose();
}

/// Asserts that a user stays signed in when the app stops passing a storage of
/// its own to the default store, and that only the values of the app are left
/// in that storage.
Future<void> runDefaultStoreTakesOverAppStorage(LaunchApp launch) async {
  await launch();

  // A new one in every run: a session is taken over only once.
  final id = 'takeover-${clock.now().microsecondsSinceEpoch}';
  const plugin = FlutterSecureStorage();
  final appName = 'app value next to $id';
  const appValue = 'of the app';
  await plugin.write(key: appName, value: appValue);
  addTearDown(() => plugin.delete(key: appName));

  /// The tokens of this manager that the plugin holds. The value of the app has
  /// to be there every time.
  Future<Iterable<String>> tokensInPlugin() async {
    final values = await plugin.readAll();
    expect(values[appName], appValue);
    return values.keys.where((name) => name.contains('.$id.'));
  }

  final tokenQueue = Queue<dynamic>()
    ..add(_buildTokenResponse('initial'))
    ..add(_buildTokenResponse('refreshed'));
  Future<OfflineTestUserManager> start(OidcStore store) async {
    final manager = createManager(tokenQueue: tokenQueue, store: store, id: id);
    await manager.init();
    return manager;
  }

  final before = await start(
    OidcDefaultStore(secureStorageInstance: const AppSecureStorage(plugin)),
  );
  final user = await before.loginPassword(username: 'user', password: 'pass');
  expect(user?.token.accessToken, 'access-initial');
  await before.dispose();
  expect(await tokensInPlugin(), isNotEmpty);

  final after = await start(OidcDefaultStore());
  expect(after.currentUser?.uid, user!.uid);
  expect(after.currentUser?.token.accessToken, 'access-initial');
  expect(await tokensInPlugin(), isEmpty);
  final refreshed = await after.refreshToken();
  expect(refreshed?.token.accessToken, 'access-refreshed');
  await after.forgetUser();
  await after.dispose();

  final last = await start(OidcDefaultStore());
  expect(last.currentUser, isNull);
  expect(await tokensInPlugin(), isEmpty);
  await last.dispose();
}

/// The class for an app that keeps its storage, as in
/// docs/oidc-migrating-to-6.md.
class AppSecureStorage implements OidcSecureStorage {
  const AppSecureStorage(this._storage);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String name) => _storage.read(key: name);

  @override
  Future<void> write(String name, String value) =>
      _storage.write(key: name, value: value);

  @override
  Future<void> delete(String name) => _storage.delete(key: name);
}

OfflineTestUserManager createManager({
  required Queue<dynamic> tokenQueue,
  OidcStore? store,
  String? id,
  int warningThreshold = 3,
  OidcOfflineRefreshRetryDelayCallback retryDelay =
      defaultOfflineRefreshRetryDelay,
}) {
  final metadata = OidcProviderMetadata.fromJson({
    'issuer': _issuer,
    'authorization_endpoint': '$_issuer/authorize',
    'token_endpoint': '$_issuer/token',
    'jwks_uri': '$_issuer/jwks',
    'response_types_supported': ['code'],
    'subject_types_supported': ['public'],
    'id_token_signing_alg_values_supported': ['RS256'],
    'token_endpoint_auth_methods_supported': ['none'],
    'grant_types_supported': ['authorization_code', 'refresh_token'],
  });

  final settings = OidcUserManagerSettings(
    redirectUri: Uri.parse('com.example.test:/callback'),
    scope: const ['openid', 'offline_access'],
    supportOfflineAuth: true,
    offlineRepeatFailureWarningThreshold: warningThreshold,
    offlineRefreshRetryDelay: retryDelay,
    userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    refreshBefore: (_) => null,
    hooks: OidcUserManagerHooks(
      token: OidcHook<OidcTokenHookRequest, OidcTokenResponse>(
        modifyExecution: (request, defaultExecution) async {
          if (tokenQueue.isEmpty) {
            return defaultExecution(request);
          }
          final entry = tokenQueue.removeFirst();
          if (entry is OidcTokenResponse) {
            return entry;
          }
          if (entry is Future<OidcTokenResponse>) {
            return entry;
          }
          if (entry is OidcTokenResponse Function(OidcTokenHookRequest)) {
            return entry(request);
          }
          if (entry is Exception) {
            throw entry;
          }
          if (entry is Error) {
            throw entry;
          }
          throw StateError(
            'Unsupported token hook entry: ${entry.runtimeType}',
          );
        },
      ),
    ),
  );

  return OfflineTestUserManager(
    discoveryDocument: metadata,
    clientCredentials: const OidcClientAuthentication.none(clientId: _audience),
    store: store ?? OidcMemoryStore(),
    settings: settings,
    keyStore: JsonWebKeyStore()..addKey(_signingKey),
    id: id,
  );
}

OidcToken _buildToken(String label) {
  final response = _buildTokenResponse(label);
  return OidcToken.fromResponse(response, sessionState: 'session-$label');
}

OidcTokenResponse _buildTokenResponse(String label) {
  final idToken = _createSignedIdToken(validity: const Duration(minutes: 10));
  return OidcTokenResponse.fromJson({
    'access_token': 'access-$label',
    'refresh_token': 'refresh-$label',
    'token_type': 'Bearer',
    'expires_in': 600,
    'id_token': idToken,
  });
}

String _createSignedIdToken({Duration validity = const Duration(minutes: 5)}) {
  final now = clock.now();
  final builder = JsonWebSignatureBuilder()
    ..jsonContent = {
      'iss': _issuer,
      'sub': _testSubject,
      'aud': _audience,
      'exp': (now.add(validity).millisecondsSinceEpoch ~/ 1000),
      'iat': (now.millisecondsSinceEpoch ~/ 1000),
    }
    ..addRecipient(_signingKey, algorithm: 'RS256');
  return builder.build().toCompactSerialization();
}

class OfflineTestUserManager extends OidcUserManager {
  OfflineTestUserManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    super.id,
  });

  OfflineTestUserManager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    super.id,
  }) : super.lazy();

  int get visibleConsecutiveRefreshFailures => consecutiveRefreshFailures;

  Future<OidcUser> seedUserWithToken(OidcToken token) async {
    final user = await createUserFromToken(
      token: token,
      nonce: null,
      attributes: null,
      userInfo: null,
      metadata: currentDiscoveryDocument!,
    );
    if (user == null) {
      throw StateError('Failed to seed user for tests');
    }
    return user;
  }
}
