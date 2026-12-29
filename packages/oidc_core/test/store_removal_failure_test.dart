// Signing out of a store that cannot remove the tokens: the person is signed
// out of the app all the same, and only a sign-out somebody asked for reports
// the failure.
// ignore_for_file: invalid_use_of_protected_member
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
import 'package:test/test.dart';

const _issuer = 'https://op.example.com';
final Uri _wellKnown = Uri.parse(
  '$_issuer/.well-known/openid-configuration',
);
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

String _signIdToken({
  String subject = 'user-1',
  String issuer = _issuer,
  Duration expiresIn = const Duration(hours: 1),
}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return (JsonWebSignatureBuilder()
        ..jsonContent = {
          'iss': issuer,
          'sub': subject,
          'aud': 'client-1',
          'exp': now + expiresIn.inSeconds,
          'iat': now,
        }
        ..addRecipient(_signingKey, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
}

Map<String, dynamic> _metadataJson({
  String issuer = _issuer,
  bool includeUserinfo = true,
  Map<String, dynamic> extra = const {},
}) => {
  'issuer': issuer,
  'authorization_endpoint': '$_issuer/authorize',
  'token_endpoint': '$_issuer/token',
  if (includeUserinfo) 'userinfo_endpoint': '$_issuer/userinfo',
  // No `jwks_uri`: the tests inject the signing key into the manager keyStore
  // directly, so id_token verification never needs a network JWKS fetch.
  'id_token_signing_alg_values_supported': ['RS256'],
  ...extra,
};

/// A concrete manager built via the `.lazy` constructor so the tests can drive
/// `init()` end-to-end against a discovery URL.
class _Manager extends OidcUserManagerBase {
  _Manager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  }) : super.lazy();

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => throw OidcException.serverError(
    errorResponse: OidcErrorResponse.fromJson({'error': 'login_required'}),
  );

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => answersEndSession
      ? OidcEndSessionResponse.fromJson({'state': request.state})
      : null;

  /// Whether the provider redirects back from the end-session endpoint.
  bool answersEndSession = false;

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
  }) => sessionStatus.stream;

  /// What the provider's page says about the session.
  final sessionStatus = StreamController<OidcMonitorSessionResult>.broadcast();
}

/// A MockClient that records every request path and answers the standard
/// discovery / userinfo / token endpoints.
http.Client _client(
  List<String> log, {
  bool failDiscovery = false,
  bool failTokenInvalidGrant = false,
  Map<String, dynamic>? metadata,
}) => MockClient((req) async {
  log.add(req.url.path);
  final path = req.url.path;
  if (path.endsWith('openid-configuration')) {
    if (failDiscovery) {
      throw const SocketException('offline');
    }
    return http.Response(
      jsonEncode(metadata ?? _metadataJson()),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
  if (path.endsWith('/userinfo')) {
    return http.Response(
      jsonEncode({'sub': 'user-1'}),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
  if (path.endsWith('/token')) {
    if (failTokenInvalidGrant) {
      // RFC 6749 §5.2 terminal error: a revoked/rotated refresh token.
      return http.Response(
        jsonEncode({
          'error': 'invalid_grant',
          'error_description': 'refresh token revoked',
        }),
        400,
        headers: const {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode({
        'access_token': 'at-refreshed',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'id_token': _signIdToken(),
      }),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
  return http.Response('{}', 404);
});

String _tokenJson({
  String? idToken,
  String accessToken = 'at-cached',
  String? refreshToken,
  Duration expiresIn = const Duration(hours: 1),
  DateTime? creationTime,
  String? sessionState,
}) => jsonEncode(
  OidcToken(
    creationTime: creationTime ?? clock.now().toUtc(),
    idToken: idToken ?? _signIdToken(),
    accessToken: accessToken,
    tokenType: 'Bearer',
    expiresIn: expiresIn,
    refreshToken: refreshToken,
    sessionState: sessionState,
  ).toJson(),
);

_Manager _lazyManager({
  required OidcStore store,
  required http.Client client,
  OidcUserManagerSettings? settings,
}) => _Manager.lazy(
  discoveryDocumentUri: _wellKnown,
  clientCredentials: const OidcClientAuthentication.none(clientId: 'client-1'),
  store: store,
  httpClient: client,
  keyStore: JsonWebKeyStore()..addKey(_signingKey),
  settings:
      settings ?? OidcUserManagerSettings(redirectUri: Uri.parse('app://cb')),
);

/// The text of the store's errors, which must never reach a log.
const _secret = 'made-up-secret-in-the-error';

/// Removes what it is asked to and then reports that it could not.
class _FailingRemoveStore extends OidcMemoryStore {
  bool failing = false;

  /// Namespaces where removing fails once.
  final failOnce = <OidcStoreNamespace>{};

  /// Nothing at all can be removed, not only the session.
  bool failingEverywhere = false;

  /// What a damaged index of keys still lists, or null when it is healthy.
  Set<String>? damagedIndex;

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async =>
      damagedIndex ?? await super.getAllKeys(namespace, managerId: managerId);

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (failingEverywhere ||
        failOnce.remove(namespace) ||
        (failing && namespace == OidcStoreNamespace.secureTokens)) {
      throw StateError(_secret);
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

String _expired({String? refreshToken}) => _tokenJson(
  idToken: _signIdToken(expiresIn: const Duration(hours: -1)),
  expiresIn: const Duration(seconds: -3600),
  refreshToken: refreshToken,
);

void main() {
  late List<LogRecord> records;
  late List<Object> unhandled;

  setUp(() {
    records = [];
    unhandled = [];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
  });

  tearDown(() {
    for (final record in records) {
      expect('${record.message} ${record.error}', isNot(contains(_secret)));
    }
  });

  /// Runs [body] where an error nobody awaits is collected in [unhandled].
  Future<void> guarded(Future<void> Function() body) async {
    final done = Completer<void>();
    unawaited(
      runZonedGuarded(() async {
        try {
          await body();
          await pumpEventQueue(times: 100);
          done.complete();
        } on Object catch (e, st) {
          done.completeError(e, st);
        }
      }, (e, st) => unhandled.add(e)),
    );
    await done.future;
  }

  Future<_Manager> manager(
    String token, {
    OidcInitMode mode = OidcInitMode.blockingValidate,
    http.Client? client,
    _FailingRemoveStore? store,
    bool sessionManagement = false,
  }) async {
    final effective = store ?? _FailingRemoveStore();
    await effective.init();
    await effective.set(
      OidcStoreNamespace.secureTokens,
      key: OidcConstants_Store.currentToken,
      value: token,
    );
    final result = _lazyManager(
      store: effective,
      client: client ?? _client([]),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        initMode: mode,
        sessionManagementSettings: OidcSessionManagementSettings(
          enabled: sessionManagement,
        ),
      ),
    );
    addTearDown(result.dispose);
    return result;
  }

  Future<(_Manager, _FailingRemoveStore, List<OidcEvent>, List<OidcUser?>)>
  signedIn({
    String? refreshToken,
    http.Client? client,
    bool sessionManagement = false,
  }) async {
    final store = _FailingRemoveStore();
    final m = await manager(
      _tokenJson(
        refreshToken: refreshToken,
        sessionState: sessionManagement ? 'session-1' : null,
      ),
      store: store,
      client:
          client ??
          _client(
            [],
            metadata: _metadataJson(
              extra: {
                if (sessionManagement)
                  'check_session_iframe': '$_issuer/check-session',
              },
            ),
          ),
      sessionManagement: sessionManagement,
    );
    await m.init();
    expect(m.currentUser, isNotNull);
    final events = <OidcEvent>[];
    final users = <OidcUser?>[];
    m.events().listen(events.add);
    m.userChanges().listen(users.add);
    store.failing = true;
    return (m, store, events, users);
  }

  void expectSignedOut(
    _Manager m,
    List<OidcEvent> events,
    List<OidcUser?> users,
  ) {
    expect(m.currentUser, isNull);
    expect(events.whereType<OidcPreLogoutEvent>(), hasLength(1));
    expect(users.last, isNull);
  }

  for (final call in ['forgetUser', 'logout']) {
    test('$call signs the person out and still reports the error', () async {
      final (m, _, events, users) = await signedIn();

      await expectLater(
        call == 'logout' ? m.logout() : m.forgetUser(),
        throwsStateError,
      );
      await pumpEventQueue();

      expectSignedOut(m, events, users);
    });
  }

  for (final mode in OidcInitMode.values) {
    for (final (damage, listed) in [
      // Cut off or not a list: nothing can be read from it.
      ('an unreadable', <String>{}),
      ('a partly readable', {OidcConstants_Store.currentUserInfo}),
    ]) {
      test('after a sign-out with $damage index of keys, the next '
          '${mode.name} start signs nobody in', () async {
        final store = _FailingRemoveStore();
        final m = await manager(_tokenJson(), mode: mode, store: store);
        await m.init();
        expect(m.currentUser, isNotNull);
        await pumpEventQueue(times: 100);
        store.damagedIndex = listed;

        await m.forgetUser();

        final next = _lazyManager(
          store: store,
          client: _client([]),
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('app://cb'),
            initMode: mode,
          ),
        );
        addTearDown(next.dispose);
        await next.init();
        await pumpEventQueue(times: 100);
        expect(next.currentUser, isNull);
        expect(
          await store.get(
            OidcStoreNamespace.secureTokens,
            key: OidcConstants_Store.currentToken,
          ),
          isNull,
        );
      });
    }
  }

  test('forgetUser with nobody signed in removes nothing that is there and '
      'sends no event', () async {
    final store = _FailingRemoveStore();
    await store.init();
    final m = _lazyManager(store: store, client: _client([]));
    addTearDown(m.dispose);
    await m.init();
    final events = <OidcEvent>[];
    final users = <OidcUser?>[];
    m.events().listen(events.add);
    m.userChanges().listen(users.add);
    await pumpEventQueue();
    users.clear();

    await m.forgetUser();
    await pumpEventQueue();

    expect(events, isEmpty);
    expect(users, isEmpty);
  });

  group('a sign-out nobody asked for carries on', () {
    test('an expired token without a refresh token', () async {
      await guarded(() async {
        final (m, _, events, users) = await signedIn();
        m.handleTokenExpired(m.currentUser!.token);
        await pumpEventQueue(times: 100);
        expectSignedOut(m, events, users);
      });
      expect(unhandled, isEmpty);
    });

    test('an expired token whose refresh is refused', () async {
      await guarded(() async {
        final (m, _, events, users) = await signedIn(
          refreshToken: 'rt',
          client: _client([], failTokenInvalidGrant: true),
        );
        m.handleTokenExpired(m.currentUser!.token);
        // Another tab may save a newer session for up to ten seconds.
        await m.userChanges().firstWhere((user) => user == null);
        await pumpEventQueue(times: 200);
        expectSignedOut(m, events, users);
      });
      expect(unhandled, isEmpty);
    });

    test('a front-channel logout request', () async {
      await guarded(() async {
        final (m, _, events, users) = await signedIn();
        await m.handleFrontChannelLogoutRequest(
          OidcFrontChannelLogoutIncomingRequest.fromJson(const {}),
        );
        await pumpEventQueue();
        expectSignedOut(m, events, users);
      });
      expect(unhandled, isEmpty);
    });

    test('a silent check the provider answers with login_required', () async {
      await guarded(() async {
        final (m, _, events, users) = await signedIn(
          sessionManagement: true,
        );
        await pumpEventQueue();
        m.sessionStatus.add(const OidcValidMonitorSessionResult(changed: true));
        await m
            .userChanges()
            .firstWhere((user) => user == null)
            .timeout(const Duration(seconds: 10));
        await pumpEventQueue();
        expectSignedOut(m, events, users);
      });
      expect(unhandled, isEmpty);
    });
  });

  group('a stored sign-out result', () {
    /// A store holding a session and the answer to a sign-out of it, as a web
    /// page leaves them when the provider redirects back.
    Future<_FailingRemoveStore> withResult({String? answeredState}) async {
      final store = _FailingRemoveStore();
      await store.init();
      final state = OidcEndSessionState(
        postLogoutRedirectUri: Uri.parse('app://logout'),
        originalUri: null,
        options: null,
      );
      await store.setStateData(
        state: state.id,
        stateData: state.toStorageString(),
      );
      await store.setStateResponseData(
        state: state.id,
        stateData: 'app://logout?state=${answeredState ?? state.id}',
      );
      return store;
    }

    Iterable<LogRecord> warnings() =>
        records.where((r) => r.message.startsWith('Signed out, but'));

    for (final everywhere in [false, true]) {
      final what = everywhere
          ? 'nothing at all can be removed'
          : 'only the session cannot be removed';
      test('does not stop init() when $what', () async {
        final store = await withResult();
        await guarded(() async {
          final m = await manager(_tokenJson(), store: store);
          store
            ..failing = true
            ..failingEverywhere = everywhere;

          await m.init();

          expect(m.didInit, isTrue);
          expect(m.currentUser, isNull);
          expect(warnings().single.error, StateError);
        });
        expect(unhandled, isEmpty);
      });
    }

    test('signs the person out whatever state its address names', () async {
      final store = await withResult(answeredState: 'someone-else');
      final m = await manager(_tokenJson(), store: store);

      await m.init();

      expect(m.currentUser, isNull);
    });

    for (final namespace in [
      OidcStoreNamespace.secureTokens,
      OidcStoreNamespace.stateResponse,
      OidcStoreNamespace.state,
    ]) {
      test('is not applied again when removing from ${namespace.value} failed '
          'once', () async {
        final store = await withResult();
        final first = await manager(_tokenJson(), store: store);
        store.failOnce.add(namespace);
        await first.init();

        // Someone signs in before the next start.
        final second = await manager(_tokenJson(), store: store);
        await second.init();

        expect(second.currentUser, isNotNull);
      });
    }
  });

  test('logout() with an answer signs the person out when nothing at all can '
      'be removed, and gives the caller the store error', () async {
    final store = _FailingRemoveStore();
    final m = await manager(_tokenJson(), store: store);
    await m.init();
    store.failingEverywhere = true;
    m.answersEndSession = true;

    await expectLater(
      m.logout(postLogoutRedirectUriOverride: Uri.parse('app://logout')),
      throwsStateError,
    );

    expect(m.currentUser, isNull);
  });

  for (final mode in OidcInitMode.values) {
    group('${mode.name} init still completes with', () {
      for (final (name, token, refused) in [
        ('an expired session without a refresh token', _expired, false),
        (
          'an expired session whose refresh is refused',
          () => _expired(refreshToken: 'rt'),
          true,
        ),
        ('a stored token that cannot be parsed', () => 'garbage', false),
      ]) {
        test(name, () async {
          await guarded(() async {
            final m = await manager(
              token(),
              mode: mode,
              store: _FailingRemoveStore()..failing = true,
              client: _client([], failTokenInvalidGrant: refused),
            );
            await m.init();
            await pumpEventQueue(times: 200);
            expect(m.didInit, isTrue);
            expect(m.currentUser, isNull);
          });
          expect(unhandled, isEmpty);
        });
      }
    });
  }

  test('a refused refresh response returns its normal result', () async {
    var idToken = '';
    final base = _client([]);
    final (m, _, _, _) = await signedIn(
      refreshToken: 'rt',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at2',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'id_token': idToken,
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response.fromStream(
          await base.send(http.Request(req.method, req.url)),
        );
      }),
    );
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    idToken =
        (JsonWebSignatureBuilder()
              ..jsonContent = {
                'iss': _issuer,
                'sub': 'user-1',
                'aud': 'someone-else',
                'exp': now + 3600,
                'iat': now,
              }
              ..addRecipient(_signingKey, algorithm: 'RS256'))
            .build()
            .toCompactSerialization();

    expect(await m.refreshToken(), isNull);
    expect(m.currentUser, isNotNull);
  });
}
