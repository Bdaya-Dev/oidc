@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _issuer = 'https://op.example.com';
final _signingKey = JsonWebKey.generate('RS256');

String _signIdToken({
  String subject = 'user-1',
  String? nonce,
  Duration expiresIn = const Duration(hours: 1),
  String issuer = _issuer,
  String? sid,
}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return (JsonWebSignatureBuilder()
        ..jsonContent = {
          'iss': issuer,
          'sub': subject,
          'aud': 'client-1',
          'exp': now + expiresIn.inSeconds,
          'iat': now,
          'nonce': ?nonce,
          'sid': ?sid,
        }
        ..addRecipient(_signingKey, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
}

String _rawIdToken(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

class _M extends OidcUserManagerBase {
  _M({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    this.onAuthorize,
    this.monitorStream,
  });

  _M.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  }) : onAuthorize = null,
       monitorStream = null,
       super.lazy();

  Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest request)?
  onAuthorize;
  Future<OidcEndSessionResponse?> Function(OidcEndSessionRequest request)?
  onEndSessionOverride;
  Stream<OidcMonitorSessionResult>? monitorStream;

  void seed(OidcUser user) => userSubject.add(user);
  Future<void> saveUserRaw(OidcUser user) => saveUser(user);

  // Public wrappers over the @protected extension surface.
  Future<OidcUser?> validateAndSaveUserTest(OidcUser user) =>
      validateAndSaveUser(user: user, metadata: discoveryDocument);
  Future<void> handleTokenExpiringTest(OidcToken t) => handleTokenExpiring(t);
  void handleTokenExpiredTest(OidcToken t) => handleTokenExpired(t);
  void emitWarningTest() => emitOfflineAuthWarning(
    warningType: OfflineAuthWarningType.usingExpiredToken,
    message: 'test',
  );
  bool offlineExcessiveTest() => isOfflineDurationExcessive();

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => onAuthorize == null ? null : onAuthorize!(request);

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async =>
      onEndSessionOverride == null ? null : onEndSessionOverride!(request);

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
  }) => monitorStream ?? const Stream.empty();
}

OidcProviderMetadata _metadata({Map<String, dynamic> extra = const {}}) =>
    OidcProviderMetadata.fromJson({
      'issuer': _issuer,
      'authorization_endpoint': '$_issuer/authorize',
      'token_endpoint': '$_issuer/token',
      'userinfo_endpoint': '$_issuer/userinfo',
      ...extra,
    });

Future<OidcUser> _seedUser({
  bool expired = false,
  String subject = 'user-1',
  String? sessionState,
  String? sid,
}) => OidcUser.fromIdToken(
  token: OidcToken(
    creationTime: expired
        ? clock.now().subtract(const Duration(hours: 2))
        : clock.now(),
    idToken: _signIdToken(
      subject: subject,
      expiresIn: expired ? const Duration(hours: -1) : const Duration(hours: 1),
      sid: sid,
    ),
    accessToken: 'at-seed',
    refreshToken: 'rt-seed',
    tokenType: 'Bearer',
    expiresIn: const Duration(hours: 1),
    sessionState: sessionState,
  ),
);

_M _make({
  required http.Client client,
  OidcProviderMetadata? metadata,
  OidcUserManagerSettings? settings,
  Future<OidcAuthorizeResponse?> Function(OidcAuthorizeRequest request)?
  onAuthorize,
  Future<OidcEndSessionResponse?> Function(OidcEndSessionRequest request)?
  onEndSession,
  Stream<OidcMonitorSessionResult>? monitorStream,
  OidcStore? store,
}) => _M(
  discoveryDocument: metadata ?? _metadata(),
  clientCredentials: const OidcClientAuthentication.none(clientId: 'client-1'),
  store: store ?? OidcMemoryStore(),
  httpClient: client,
  keyStore: JsonWebKeyStore()..addKey(_signingKey),
  onAuthorize: onAuthorize,
  monitorStream: monitorStream,
  settings:
      settings ??
      OidcUserManagerSettings(redirectUri: Uri.parse('com.example.app://cb')),
)..onEndSessionOverride = onEndSession;

/// A store whose [OidcStoreNamespace.secureTokens] removals fail while
/// [failSecureRemove] is set: a locked keychain at cleanup time.
class _SecureRemoveFailingStore extends OidcMemoryStore {
  bool failSecureRemove = false;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (failSecureRemove && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('the keychain is locked');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A store whose removals in the state namespaces throw.
class _StaleRemoveFailingStore extends OidcMemoryStore {
  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.state ||
        namespace == OidcStoreNamespace.stateResponse) {
      throw StateError('disk full');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A store that cannot list the keys of the state namespace.
class _ListFailingStore extends OidcMemoryStore {
  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.state) {
      throw StateError('cannot list');
    }
    return super.getAllKeys(namespace, managerId: managerId);
  }
}

/// A store whose secureTokens removals never complete.
class _HangingSecureRemoveStore extends OidcMemoryStore {
  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (namespace == OidcStoreNamespace.secureTokens) {
      return Completer<void>().future;
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A store whose removals take a few milliseconds, so a background sweep that
/// starts first still loses the race against init()'s own reads.
class _SlowRemoveStore extends OidcMemoryStore {
  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Removals outside secureTokens take a few milliseconds (so a background
/// sweep that starts first loses the race against init()'s own read) and
/// secureTokens removals never complete.
class _SlowThenHangingStore extends OidcMemoryStore {
  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      return Completer<void>().future;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

void main() {
  group('validateAndSaveUser + UserInfo', () {
    test('a matching-sub UserInfo response is merged into the user', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'id_token': _signIdToken(),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        if (req.url.path.endsWith('/userinfo')) {
          return http.Response(
            jsonEncode({'sub': 'user-1', 'email': 'a@b.com'}),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(client: client);
      await manager.init();

      final user = await manager.loginPassword(username: 'u', password: 'p');
      expect(user, isNotNull);
      expect(user!.userInfo['email'], 'a@b.com');
      expect(manager.lastSuccessfulServerContact, isNotNull);
      await manager.dispose();
    });

    test('a mismatched-sub UserInfo response fails validation', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at',
              'token_type': 'Bearer',
              'id_token': _signIdToken(),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        if (req.url.path.endsWith('/userinfo')) {
          return http.Response(
            jsonEncode({'sub': 'someone-else'}),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(client: client);
      await manager.init();

      final user = await manager.loginPassword(username: 'u', password: 'p');
      expect(user, isNull, reason: 'sub mismatch must reject the login');
      await manager.dispose();
    });

    test(
      'a UserInfo network error enters offline mode and keeps the user',
      () async {
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            return http.Response(
              jsonEncode({
                'access_token': 'at',
                'token_type': 'Bearer',
                'refresh_token': 'rt',
                'id_token': _signIdToken(),
              }),
              200,
              headers: const {'content-type': 'application/json'},
            );
          }
          if (req.url.path.endsWith('/userinfo')) {
            throw const SocketException('offline');
          }
          return http.Response('{}', 404);
        });
        final manager = _make(
          client: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            supportOfflineAuth: true,
          ),
        );
        await manager.init();
        final events = <OidcEvent>[];
        final sub = manager.events().listen(events.add);

        final user = await manager.loginPassword(username: 'u', password: 'p');
        await Future<void>.delayed(Duration.zero);

        expect(
          user,
          isNotNull,
          reason: 'cached identity survives userinfo loss',
        );
        expect(manager.isInOfflineMode, isTrue);
        expect(events.whereType<OidcOfflineModeEnteredEvent>(), isNotEmpty);
        await sub.cancel();
        await manager.dispose();
      },
    );
  });

  group('createUserFromToken account-swap guard', () {
    test('a refreshed id_token with a different sub is rejected', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at2',
              'token_type': 'Bearer',
              'refresh_token': 'rt2',
              'id_token': _signIdToken(subject: 'attacker'),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      manager.seed(await _seedUser());

      await expectLater(
        manager.refreshToken(),
        throwsA(
          predicate(
            (e) =>
                e is OidcException &&
                e.toString().contains('account swap') &&
                !e.toString().contains('attacker') &&
                !e.toString().contains('user-1'),
          ),
        ),
      );
      await manager.dispose();
    });
  });

  group('offline / expiry protected handlers', () {
    test(
      'handleTokenExpired forgets the user on a TERMINAL refresh failure '
      'without offline support (#154)',
      () async {
        // #154: an expired token that still carries a refresh token is no
        // longer forgotten unconditionally — the forget is deferred to the
        // refresh outcome. A terminal failure (invalid_grant) is a genuinely
        // dead session, so the user IS forgotten (after the failure event).
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            return http.Response(
              jsonEncode({'error': 'invalid_grant'}),
              400,
              headers: const {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });
        final manager = _make(
          client: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await manager.init();
        final user = await _seedUser();
        manager.seed(user);
        final events = <OidcEvent>[];
        final sub = manager.events().listen(events.add);

        manager.handleTokenExpiredTest(user.token);
        await pumpEventQueue();

        expect(events.whereType<OidcTokenExpiredEvent>(), isNotEmpty);
        expect(
          events.whereType<OidcTokenRefreshFailedEvent>().single.kind,
          OidcTokenRefreshFailureKind.terminal,
        );
        expect(manager.currentUser, isNull);
        await sub.cancel();
        await manager.dispose();
      },
    );

    test(
      'handleTokenExpired in offline mode warns instead of logging out',
      () async {
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            throw const SocketException('offline');
          }
          return http.Response('{}', 404);
        });
        final manager = _make(
          client: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            supportOfflineAuth: true,
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await manager.init();
        final user = await _seedUser(expired: true);
        manager.seed(user);
        // Enter offline mode via a failed manual refresh.
        await manager.refreshToken();
        expect(manager.isInOfflineMode, isTrue);

        final events = <OidcEvent>[];
        final sub = manager.events().listen(events.add);
        manager.handleTokenExpiredTest(user.token);
        await Future<void>.delayed(Duration.zero);

        expect(
          events.whereType<OidcOfflineAuthWarningEvent>(),
          isNotEmpty,
          reason: 'expired token in offline mode should warn, not log out',
        );
        expect(manager.currentUser, isNotNull);
        await sub.cancel();
        await manager.dispose();
      },
    );

    test('handleTokenExpiring refreshes the token on success', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'refreshed',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'refresh_token': 'rt-new',
              'id_token': _signIdToken(),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      final user = await _seedUser();
      manager.seed(user);
      final events = <OidcEvent>[];
      final sub = manager.events().listen(events.add);

      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final lines = <String>[];
      final logs = Logger.root.onRecord.listen((r) => lines.add(r.message));
      addTearDown(() async {
        Logger.root.level = previousLevel;
        await logs.cancel();
      });

      await manager.handleTokenExpiringTest(user.token);

      final refreshed = lines.where((l) => l.startsWith('Refreshed a token'));
      expect(refreshed, isNotEmpty);
      expect(refreshed.join(), isNot(contains(manager.currentUser!.uid)));
      expect(events.whereType<OidcTokenExpiringEvent>(), isNotEmpty);
      expect(manager.currentUser?.token.accessToken, 'refreshed');
      await sub.cancel();
      await manager.dispose();
    });

    test(
      'handleTokenExpiring is a no-op when there is no refresh token',
      () async {
        final client = MockClient((req) async => http.Response('{}', 404));
        final manager = _make(
          client: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await manager.init();
        final noRefresh = OidcToken(
          accessToken: 'at',
          tokenType: 'Bearer',
          creationTime: clock.now(),
          expiresIn: const Duration(hours: 1),
        );
        final events = <OidcEvent>[];
        final sub = manager.events().listen(events.add);
        await manager.handleTokenExpiringTest(noRefresh);
        expect(events.whereType<OidcTokenExpiringEvent>(), isNotEmpty);
        await sub.cancel();
        await manager.dispose();
      },
    );

    test('emitOfflineAuthWarning surfaces a warning event', () async {
      final client = MockClient((req) async => http.Response('{}', 404));
      final manager = _make(client: client);
      await manager.init();
      final events = <OidcEvent>[];
      final sub = manager.events().listen(events.add);
      manager.emitWarningTest();
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<OidcOfflineAuthWarningEvent>(), isNotEmpty);
      expect(manager.offlineExcessiveTest(), isFalse);
      await sub.cancel();
      await manager.dispose();
    });
  });

  group('session monitoring', () {
    Future<_M> build(Stream<OidcMonitorSessionResult> stream) async {
      String? capturedNonce;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'reauth-at',
              'token_type': 'Bearer',
              'id_token': _signIdToken(nonce: capturedNonce),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        metadata: _metadata(
          extra: {'check_session_iframe': '$_issuer/checksession'},
        ),
        monitorStream: stream,
        onAuthorize: (request) async {
          capturedNonce = request.nonce;
          return OidcAuthorizeResponse.fromJson({
            'code': 'reauth-code',
            'state': request.state,
          });
        },
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          sessionManagementSettings: const OidcSessionManagementSettings(
            enabled: true,
          ),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      return manager;
    }

    test('a changed session triggers re-authorization', () async {
      final controller = StreamController<OidcMonitorSessionResult>.broadcast();
      final manager = await build(controller.stream);
      manager.seed(await _seedUser(sessionState: 'sess-1'));
      await Future<void>.delayed(Duration.zero);

      controller.add(const OidcValidMonitorSessionResult(changed: true));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Re-authorization ran the code flow with the reauth token.
      expect(manager.currentUser?.token.accessToken, 'reauth-at');
      await controller.close();
      await manager.dispose();
    });

    test('an unchanged/unknown session result is a no-op', () async {
      final controller = StreamController<OidcMonitorSessionResult>.broadcast();
      final manager = await build(controller.stream);
      manager.seed(await _seedUser(sessionState: 'sess-1'));
      await Future<void>.delayed(Duration.zero);

      controller
        ..add(const OidcValidMonitorSessionResult(changed: false))
        ..add(const OidcUnknownMonitorSessionResult(data: 'x'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(manager.currentUser?.token.accessToken, 'at-seed');
      await controller.close();
      await manager.dispose();
    });

    test('a session error result stops monitoring', () async {
      final controller = StreamController<OidcMonitorSessionResult>.broadcast();
      final manager = await build(controller.stream);
      manager.seed(await _seedUser(sessionState: 'sess-1'));
      await Future<void>.delayed(Duration.zero);

      controller.add(const OidcErrorMonitorSessionResult());
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(manager.currentUser?.token.accessToken, 'at-seed');
      await controller.close();
      await manager.dispose();
    });
  });

  group('ensureDiscoveryDocument (lazy)', () {
    OidcProviderMetadata docJson() => OidcProviderMetadata.fromJson({
      'issuer': _issuer,
      'authorization_endpoint': '$_issuer/authorize',
      'token_endpoint': '$_issuer/token',
    });

    final wellKnown = OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse(_issuer),
    );

    test(
      'fetches, validates and caches the document from the network',
      () async {
        final store = OidcMemoryStore();
        final client = MockClient((req) async {
          if (req.url.path.contains('openid-configuration')) {
            return http.Response(
              jsonEncode(docJson().src),
              200,
              headers: const {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });
        final manager = _M.lazy(
          discoveryDocumentUri: wellKnown,
          clientCredentials: const OidcClientAuthentication.none(
            clientId: 'client-1',
          ),
          store: store,
          httpClient: client,
          keyStore: JsonWebKeyStore()..addKey(_signingKey),
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await manager.init();
        expect(manager.discoveryDocument.issuer.toString(), _issuer);

        // Second lazy manager over the same store loads it from cache.
        final cached = await store.get(
          OidcStoreNamespace.discoveryDocument,
          key: wellKnown.toString(),
        );
        expect(cached, isNotNull);
        await manager.dispose();
      },
    );

    test(
      'throws when the document cannot be fetched and is not cached',
      () async {
        final client = MockClient((req) async {
          throw const SocketException('offline');
        });
        final manager = _M.lazy(
          discoveryDocumentUri: wellKnown,
          clientCredentials: const OidcClientAuthentication.none(
            clientId: 'client-1',
          ),
          store: OidcMemoryStore(),
          httpClient: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
          ),
        );
        await expectLater(manager.init(), throwsA(isA<OidcException>()));
      },
    );
  });

  group('loadStateResult (redirect return)', () {
    test(
      'a stored authorize state + response is processed on the next init',
      () async {
        final store = OidcMemoryStore();
        String? capturedNonce;
        String? capturedState;
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            return http.Response(
              jsonEncode({
                'access_token': 'redirect-at',
                'token_type': 'Bearer',
                'expires_in': 3600,
                'id_token': _signIdToken(nonce: capturedNonce),
              }),
              200,
              headers: const {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });

        // First manager prepares (and stores) the authorize state, then a
        // redirect "response" is injected while the flow is abandoned — exactly
        // the web same-page redirect-away shape that init() resumes.
        final first = _make(
          client: client,
          store: store,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
          onAuthorize: (request) async {
            capturedNonce = request.nonce;
            capturedState = request.state;
            await store.setStateResponseData(
              state: request.state!,
              stateData: Uri.parse('com.example.app://cb')
                  .replace(
                    queryParameters: {
                      'code': 'redirect-code',
                      'state': request.state,
                    },
                  )
                  .toString(),
            );
            return null;
          },
        );
        await first.init();
        final abandoned = await first.loginAuthorizationCodeFlow();
        expect(abandoned, isNull);
        expect(capturedState, isNotNull);
        await first.dispose();

        // A fresh manager over the same store resumes the pending response.
        final second = _make(
          client: client,
          store: store,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await second.init();
        expect(second.currentUser, isNotNull);
        expect(second.currentUser?.token.accessToken, 'redirect-at');
        await second.dispose();
      },
    );
  });

  group('loadStateResult (stored error response, #507)', () {
    // The nonce of the sign-in that [seed] has started.
    String? nonce;
    final client = MockClient(
      (req) async => req.url.path.endsWith('/token')
          ? http.Response(
              jsonEncode({
                'access_token': 'at-507',
                'token_type': 'Bearer',
                'expires_in': 3600,
                'id_token': _signIdToken(nonce: nonce),
              }),
              200,
              headers: const {'content-type': 'application/json'},
            )
          : http.Response('{}', 404),
    );
    OidcUserManagerSettings settings() => OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    );

    Future<void> answer(
      OidcStore store,
      String state,
      Map<String, String> parameters,
    ) => store.setStateResponseData(
      state: state,
      stateData: Uri.parse('com.example.app://cb')
          .replace(
            queryParameters: {'state': state, 'iss': _issuer, ...parameters},
          )
          .toString(),
    );

    /// Starts a sign-in that leaves the page, and returns its state.
    Future<String> seed(OidcStore store) async {
      String? state;
      final first = _make(
        client: client,
        store: store,
        settings: settings(),
        onAuthorize: (request) async {
          state = request.state;
          nonce = request.nonce;
          return null;
        },
      );
      await first.init();
      await first.loginAuthorizationCodeFlow();
      await first.dispose();
      expect(await store.getStateCodeVerifier(state!), isNotNull);
      return state!;
    }

    /// Who is signed in after a start, and the sign-in that failed in it.
    Future<({OidcUser? user, OidcRedirectSignInFailedEvent? failure})> start(
      OidcStore store,
    ) async {
      final manager = _make(client: client, store: store, settings: settings());
      try {
        await manager.init();
        return (
          user: manager.currentUser,
          failure: manager.failedRedirectSignIn,
        );
      } finally {
        await manager.dispose();
      }
    }

    Future<void> expectCancelled(OidcStore store) async {
      final (:user, :failure) = await start(store);
      expect(user, isNull);
      expect(failure?.oauthErrorCode, 'access_denied');
    }

    Future<void> expectNothing(OidcStore store) async {
      final (:user, :failure) = await start(store);
      expect(user, isNull);
      expect(failure, isNull);
    }

    test('an error from the provider is reported by one start', () async {
      final store = OidcMemoryStore();
      final state = await seed(store);
      await answer(store, state, {'error': 'access_denied'});

      await expectCancelled(store);

      expect(await store.getStateResponseData(state), isNull);
      await expectNothing(store);
      await expectNothing(store);
    });

    test('a sign-in finished after an earlier Cancel signs in', () async {
      final store = OidcMemoryStore();
      final state = await seed(store);
      await answer(store, state, {'error': 'access_denied'});
      await expectCancelled(store);

      // The person goes back to the sign-in page and finishes there.
      await answer(store, state, {'code': 'code-507'});
      final (:user, :failure) = await start(store);

      expect(user?.token.accessToken, 'at-507');
      expect(failure, isNull);
      expect(await store.getStateData(state), isNull);
      expect(await store.getStateCodeVerifier(state), isNull);
      expect(await store.getStateResponseData(state), isNull);
    });

    test('a second Cancel is reported once as well', () async {
      final store = OidcMemoryStore();
      final state = await seed(store);
      await answer(store, state, {'error': 'access_denied'});
      await expectCancelled(store);
      await answer(store, state, {'error': 'access_denied'});

      await expectCancelled(store);
      await expectNothing(store);
    });

    test('an answer that is refused uses up the request', () async {
      final store = OidcMemoryStore();
      final state = await seed(store);
      await answer(store, state, {
        'error': 'access_denied',
        'iss': 'https://other.example.com',
      });

      final (:user, :failure) = await start(store);

      expect(user, isNull);
      expect(
        failure?.error,
        isA<OidcException>()
            .having((e) => e.errorResponse, 'errorResponse', isNull)
            .having((e) => e.message, 'message', contains('RFC 9207')),
      );

      expect(await store.getStateResponseData(state), isNull);
      expect(await store.getStateData(state), isNull);
      expect(await store.getStateCodeVerifier(state), isNull);
      await expectNothing(store);
    });

    test('a sign-out ends the cancelled sign-in too', () async {
      final store = OidcMemoryStore();
      final state = await seed(store);
      await answer(store, state, {'error': 'access_denied'});
      await expectCancelled(store);

      final manager = _make(client: client, store: store, settings: settings());
      await manager.init();
      await manager.forgetUser();
      await manager.dispose();

      expect(await store.getStateData(state), isNull);
      expect(await store.getStateCodeVerifier(state), isNull);
    });
  });

  group('loadStateResult (stale redirect, sweep loses the race)', () {
    test(
      'a 2-day-old error redirect is dropped, not reported by init(), even '
      'when the background sweep is slower than the read',
      () async {
        final store = _SlowRemoveStore();
        String? capturedState;
        final client = MockClient((req) async => http.Response('{}', 404));
        OidcUserManagerSettings settings() => OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        );
        final first = _make(
          client: client,
          store: store,
          settings: settings(),
          onAuthorize: (request) async {
            capturedState = request.state;
            await store.setStateResponseData(
              state: request.state!,
              stateData: Uri.parse('com.example.app://cb')
                  .replace(
                    queryParameters: {
                      'error': 'temporarily_unavailable',
                      'state': request.state,
                      'iss': _issuer,
                    },
                  )
                  .toString(),
            );
            return null;
          },
        );
        await first.init();
        // The flow started two days ago.
        await withClock(
          Clock.fixed(clock.now().subtract(const Duration(days: 2))),
          first.loginAuthorizationCodeFlow,
        );
        await first.dispose();
        await store.setStateCodeVerifier(
          state: capturedState!,
          codeVerifier: 'verifier-old',
        );
        expect(await store.getStateData(capturedState!), isNotNull);

        final second = _make(
          client: client,
          store: store,
          settings: settings(),
        );
        await second.init();
        expect(second.failedRedirectSignIn, isNull);
        expect(second.currentUser, isNull);
        // The read dropped the old flow without throwing; its removal runs
        // detached next to the sweep, so wait for the sweep to settle before
        // looking at the store.
        await second.staleStateSweep;
        expect(await store.getStateResponseData(capturedState!), isNull);
        expect(await store.getStateCodeVerifier(capturedState!), isNull);
        expect(await store.getStateData(capturedState!), isNull);
        await second.staleStateSweep;
        await second.dispose();
      },
    );
  });

  group('loadStateResult (corrupt stored state)', () {
    test(
      'an unparseable stored state is dropped without logging its value, and '
      'the valid pending result after it is still processed',
      () async {
        final store = _SlowRemoveStore();
        await store.init();
        String? validState;
        final client = MockClient((req) async => http.Response('{}', 404));
        OidcUserManagerSettings settings() => OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        );
        final first = _make(
          client: client,
          store: store,
          settings: settings(),
          onAuthorize: (request) async {
            validState = request.state;
            await store.setStateResponseData(
              state: request.state!,
              stateData: Uri.parse('com.example.app://cb')
                  .replace(
                    queryParameters: {
                      'error': 'temporarily_unavailable',
                      'state': request.state,
                      'iss': _issuer,
                    },
                  )
                  .toString(),
            );
            return null;
          },
        );
        await first.init();
        await first.loginAuthorizationCodeFlow();
        await first.dispose();
        // Re-insert the valid state behind the corrupt one, so the read loop
        // meets the corrupt entry first.
        final validData = await store.getStateData(validState!);
        final validResponse = await store.getStateResponseData(validState!);
        await store.setStateData(state: validState!, stateData: null);
        await store.setStateResponseData(state: validState!, stateData: null);
        await store.setStateData(
          state: 'corrupt',
          stateData: 'SECRET-not-json',
        );
        await store.setStateResponseData(
          state: 'corrupt',
          stateData: 'com.example.app://cb?code=SECRET-code',
        );
        await store.setStateCodeVerifier(
          state: 'corrupt',
          codeVerifier: 'SECRET-verifier',
        );
        await store.setStateData(state: validState!, stateData: validData);
        await store.setStateResponseData(
          state: validState!,
          stateData: validResponse,
        );

        final records = <LogRecord>[];
        final previous = Logger.root.level;
        Logger.root.level = Level.ALL;
        final sub = Logger.root.onRecord.listen(records.add);
        addTearDown(() async {
          await sub.cancel();
          Logger.root.level = previous;
        });

        final second = _make(
          client: client,
          store: store,
          settings: settings(),
        );
        // The corrupt state is skipped; the valid error redirect behind it
        // is still reported.
        await second.init();
        expect(
          second.failedRedirectSignIn?.oauthErrorCode,
          'temporarily_unavailable',
        );
        await second.dispose();
        await second.staleStateSweep;

        expect(await store.getStateData('corrupt'), isNull);
        expect(await store.getStateResponseData('corrupt'), isNull);
        expect(await store.getStateCodeVerifier('corrupt'), isNull);
        expect(await store.getStateResponseData(validState!), isNull);
        expect(
          records.any((r) => r.level >= Level.WARNING),
          isTrue,
          reason: 'the corrupt state is logged as a warning',
        );
        expect(
          records.map((r) => '${r.message} ${r.error}').join('\n'),
          isNot(contains('SECRET')),
        );
      },
    );

    test('a corrupt state does not abort the stale sweep', () async {
      final store = OidcMemoryStore();
      await store.init();
      await store.setStateData(state: 'corrupt', stateData: 'not-json');
      final old = OidcAuthorizeState(
        createdAt: clock.now().subtract(const Duration(days: 3)),
        redirectUri: Uri.parse('com.example.app://cb'),
        codeChallenge: 'c',
        originalUri: null,
        nonce: 'n',
        clientId: 'client-1',
        extraTokenParams: const {},
        extraTokenHeaders: const {},
        options: const {},
      );
      await store.setStateData(
        state: 'old',
        stateData: old.toStorageString(),
      );
      final manager = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: store,
      );
      await manager.init();
      await manager.staleStateSweep;
      expect(await store.getStateData('corrupt'), isNull);
      expect(await store.getStateData('old'), isNull);
      await manager.dispose();
    });
  });

  group('loadStateResult cleanup never stalls init()', () {
    OidcUserManagerSettings settings() => OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    );
    String errorRedirect({String iss = _issuer}) =>
        Uri.parse('com.example.app://cb')
            .replace(
              queryParameters: {'error': 'temporarily_unavailable', 'iss': iss},
            )
            .toString();

    // Seeds one flow (state + error redirect + verifier) through a real
    // login, optionally started in the past, and returns its state key.
    Future<String> seedFlow(
      OidcStore store, {
      Duration? age,
      String iss = _issuer,
    }) async {
      String? key;
      final first = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: store,
        settings: settings(),
        onAuthorize: (request) async {
          key = request.state;
          await store.setStateResponseData(
            state: request.state!,
            stateData: errorRedirect(iss: iss).replaceFirst(
              '?',
              '?state=${request.state}&',
            ),
          );
          return null;
        },
      );
      await first.init();
      if (age == null) {
        await first.loginAuthorizationCodeFlow();
      } else {
        await withClock(
          Clock.fixed(clock.now().subtract(age)),
          first.loginAuthorizationCodeFlow,
        );
      }
      await first.dispose();
      await store.setStateCodeVerifier(state: key!, codeVerifier: 'verifier');
      return key!;
    }

    test('a stale error redirect on a store whose delete never completes '
        'does not hang init()', () async {
      final store = _SlowThenHangingStore();
      final key = await seedFlow(store, age: const Duration(days: 2));
      final manager = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: store,
        settings: settings(),
      );
      await manager.init().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('init() waited for the stale-state cleanup'),
      );
      expect(manager.currentUser, isNull);
      // The verifier delete never finishes, so the state key stays.
      expect(await store.getStateData(key), isNotNull);
      await manager.dispose();
    });

    test('a corrupt state with a stored response on a store whose delete '
        'never completes does not hang init()', () async {
      final store = _SlowThenHangingStore();
      await store.init();
      await store.setStateData(state: 'corrupt', stateData: 'not-json');
      await store.setStateResponseData(
        state: 'corrupt',
        stateData: 'com.example.app://cb?code=c',
      );
      await store.setStateCodeVerifier(state: 'corrupt', codeVerifier: 'v');
      final manager = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: store,
        settings: settings(),
      );
      await manager.init().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('init() waited for the corrupt-state cleanup'),
      );
      expect(manager.currentUser, isNull);
      expect(await store.getStateData('corrupt'), isNotNull);
      await manager.dispose();
    });

    test('a refused redirect on a store whose delete never completes '
        'is reported with its own error once the bound passes', () async {
      final store = _HangingSecureRemoveStore();
      final key = await seedFlow(store, iss: 'https://other.example.com');
      fakeAsync((async) {
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          store: store,
          settings: settings(),
        );
        var done = false;
        unawaited(manager.init().then<void>((_) => done = true));
        async.flushMicrotasks();
        expect(done, isFalse, reason: 'waits for the cleanup up to the bound');
        async.elapse(const Duration(minutes: 1));
        expect(done, isTrue, reason: 'the bound passed; init() must settle');
        expect(
          manager.failedRedirectSignIn?.error,
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('RFC 9207'),
          ),
        );
      });
      // The response was removed before the verifier delete hung; the state
      // key is kept for the sweep.
      expect(await store.getStateResponseData(key), isNull);
      expect(await store.getStateData(key), isNotNull);
    });
  });

  group('loadStateResult cleanup failures (#507 follow-ups)', () {
    test(
      'a failing cleanup delete keeps the original error and leaves the '
      'state key in place so the cleanup stays retryable',
      () async {
        final store = _SecureRemoveFailingStore();
        String? capturedState;
        final client = MockClient((req) async => http.Response('{}', 404));
        OidcUserManagerSettings settings() => OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        );
        final first = _make(
          client: client,
          store: store,
          settings: settings(),
          onAuthorize: (request) async {
            capturedState = request.state;
            await store.setStateResponseData(
              state: request.state!,
              stateData: Uri.parse('com.example.app://cb')
                  .replace(
                    queryParameters: {
                      'error': 'temporarily_unavailable',
                      'state': request.state,
                      'iss': 'https://other.example.com',
                    },
                  )
                  .toString(),
            );
            return null;
          },
        );
        await first.init();
        await first.loginAuthorizationCodeFlow();
        await first.dispose();
        await store.setStateCodeVerifier(
          state: capturedState!,
          codeVerifier: 'verifier-507',
        );

        store.failSecureRemove = true;
        final second = _make(
          client: client,
          store: store,
          settings: settings(),
        );
        await second.init();
        expect(
          second.failedRedirectSignIn?.error,
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('RFC 9207'),
          ),
        );
        await second.dispose();

        // The verifier delete failed, so the state key (which the stale sweep
        // enumerates) must still be there to retry from.
        expect(await store.getStateData(capturedState!), isNotNull);
        expect(await store.getStateResponseData(capturedState!), isNull);
      },
    );
  });

  group('authorization-code flow cleanup order', () {
    test(
      'a failing verifier delete leaves the state key for the stale sweep',
      () async {
        final store = _SecureRemoveFailingStore();
        String? capturedState;
        String? capturedNonce;
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            return http.Response(
              jsonEncode({
                'access_token': 'at',
                'token_type': 'Bearer',
                'id_token': _signIdToken(nonce: capturedNonce),
              }),
              200,
              headers: const {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });
        final manager = _make(
          client: client,
          store: store,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
          onAuthorize: (request) async {
            capturedState = request.state;
            capturedNonce = request.nonce;
            return OidcAuthorizeResponse.fromJson({
              'code': 'c',
              'state': request.state,
            });
          },
        );
        await manager.init();
        store.failSecureRemove = true;

        // A storage failure after a successful exchange must not turn the
        // login into an error.
        final user = await manager.loginAuthorizationCodeFlow();

        expect(user, isNotNull);
        expect(manager.currentUser, isNotNull);
        expect(capturedState, isNotNull);
        expect(await store.getStateData(capturedState!), isNotNull);
        await manager.dispose();
      },
    );
  });

  group('stale state sweep failures', () {
    test('a failing stale-state delete does not fail init', () async {
      final store = _StaleRemoveFailingStore();
      await store.setStateData(state: 'old', stateData: 'not-json');
      final errors = <Object>[];
      await runZonedGuarded(() async {
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          store: store,
        );
        await manager.init();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await manager.dispose();
      }, (e, st) => errors.add(e));
      expect(errors, isEmpty, reason: 'no uncaught async error');
    });
  });

  group('background housekeeping errors', () {
    test('a hanging stale-state delete does not block init', () async {
      final store = _HangingSecureRemoveStore();
      await store.setStateData(state: 'old', stateData: 'not-json');
      final manager = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: store,
      );
      await manager.init().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('init() waited for the stale-state sweep'),
      );
      expect(manager.didInit, isTrue);
      expect(manager.staleStateSweep, isNotNull);
      await manager.dispose();
    });

    test('a store that cannot list state keys does not fail init', () async {
      final manager = _make(
        client: MockClient((req) async => http.Response('{}', 404)),
        store: _ListFailingStore(),
      );
      await manager.init();
      expect(manager.didInit, isTrue);
      await manager.dispose();
    });

    test(
      'a failing session re-authorization is logged, not uncaught',
      () async {
        final records = <LogRecord>[];
        final previous = Logger.root.level;
        Logger.root.level = Level.ALL;
        final logSub = Logger.root.onRecord.listen(records.add);
        final controller =
            StreamController<OidcMonitorSessionResult>.broadcast();
        final errors = <Object>[];
        await runZonedGuarded(() async {
          final manager = _make(
            client: MockClient((req) async => http.Response('{}', 404)),
            metadata: _metadata(
              extra: {'check_session_iframe': '$_issuer/checksession'},
            ),
            monitorStream: controller.stream,
            // No error response, so the re-authorization rethrows.
            onAuthorize: (request) async => throw const OidcException('boom'),
            settings: OidcUserManagerSettings(
              redirectUri: Uri.parse('com.example.app://cb'),
              sessionManagementSettings: const OidcSessionManagementSettings(
                enabled: true,
              ),
              userInfoSettings: const OidcUserInfoSettings(
                sendUserInfoRequest: false,
              ),
            ),
          );
          await manager.init();
          manager.seed(await _seedUser(sessionState: 'sess-1'));
          await Future<void>.delayed(Duration.zero);
          controller.add(const OidcValidMonitorSessionResult(changed: true));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await controller.close();
          await manager.dispose();
        }, (e, st) => errors.add(e));
        await logSub.cancel();
        Logger.root.level = previous;
        expect(errors, isEmpty);
        expect(
          records.where((r) => r.message.contains('re-authorization failed')),
          isNotEmpty,
        );
      },
    );
  });

  group('loadLogoutRequests', () {
    test('a stored front-channel logout request is consumed on init', () async {
      final store = OidcMemoryStore();
      final requestUri = Uri.parse('com.example.app://cb').replace(
        queryParameters: {
          OidcConstants_Store.requestType:
              OidcConstants_Store.frontChannelLogout,
        },
      );
      await store.set(
        OidcStoreNamespace.request,
        key: OidcConstants_Store.frontChannelLogout,
        value: requestUri.toString(),
      );
      final client = MockClient((req) async => http.Response('{}', 404));
      final manager = _make(
        client: client,
        store: store,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          frontChannelLogoutUri: requestUri,
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      // The request was consumed (removed) during init.
      final leftover = await store.getCurrentFrontChannelLogoutRequest();
      expect(leftover, isNull);
      await manager.dispose();
    });
  });

  group('offline mode exit', () {
    test('a successful refresh after a failure exits offline mode', () async {
      var failing = true;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          if (failing) throw const SocketException('offline');
          return http.Response(
            jsonEncode({
              'access_token': 'recovered',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'refresh_token': 'rt-new',
              'id_token': _signIdToken(),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          supportOfflineAuth: true,
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      manager.seed(await _seedUser());

      await manager.refreshToken();
      expect(manager.isInOfflineMode, isTrue);

      final events = <OidcEvent>[];
      final sub = manager.events().listen(events.add);
      failing = false;
      final recovered = await manager.refreshToken();

      expect(recovered?.token.accessToken, 'recovered');
      expect(manager.isInOfflineMode, isFalse);
      expect(events.whereType<OidcOfflineModeExitedEvent>(), isNotEmpty);
      await sub.cancel();
      await manager.dispose();
    });
  });

  // The prompt=none re-authorization is private: the session monitor is its
  // only caller, so these tests drive it the way production does, by having
  // the monitor report a changed session.
  group('session-change re-authorization error handling', () {
    OidcUserManagerSettings sessionSettings() => OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      sessionManagementSettings: const OidcSessionManagementSettings(
        enabled: true,
      ),
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    );

    OidcProviderMetadata sessionMetadata() =>
        _metadata(extra: {'check_session_iframe': '$_issuer/checksession'});

    Future<OidcAuthorizeResponse?> loginRequired(
      OidcAuthorizeRequest request,
    ) async => throw OidcException.serverError(
      errorResponse: OidcErrorResponse.fromJson({
        'error': 'login_required',
        'state': ?request.state,
      }),
    );

    /// Seeds [user], lets the manager start its session monitor, then reports
    /// a changed session so the manager starts a prompt=none sign-in.
    Future<void> seedAndReportChange(
      _M manager,
      StreamController<OidcMonitorSessionResult> monitor,
      OidcUser user,
    ) async {
      manager.seed(user);
      await Future<void>.delayed(Duration.zero);
      monitor.add(const OidcValidMonitorSessionResult(changed: true));
    }

    test(
      'an authorization error without offline support forgets the user',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final prompts = <List<String>?>[];
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: sessionSettings(),
          onAuthorize: (request) {
            prompts.add(request.prompt);
            return loginRequired(request);
          },
        );
        await manager.init();

        await seedAndReportChange(
          manager,
          monitor,
          await _seedUser(sessionState: 'sess-1'),
        );

        await manager
            .userChanges()
            .firstWhere((u) => u == null)
            .timeout(const Duration(seconds: 5));
        expect(prompts, [
          ['none'],
        ]);
        expect(manager.currentUser, isNull);
        await monitor.close();
        await manager.dispose();
      },
    );

    test(
      'a token-exchange error (invalid_grant) does not forget the user',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final tokenRequested = Completer<void>();
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/token')) {
            if (!tokenRequested.isCompleted) tokenRequested.complete();
            return http.Response(
              jsonEncode({'error': 'invalid_grant'}),
              400,
              headers: const {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });
        final manager = _make(
          client: client,
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: sessionSettings(),
          onAuthorize: (request) async => OidcAuthorizeResponse.fromJson({
            'code': 'c',
            'state': request.state,
          }),
        );
        await manager.init();
        final seeded = await _seedUser(sessionState: 'sess-1');

        await seedAndReportChange(manager, monitor, seeded);

        await tokenRequested.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(manager.currentUser, same(seeded));
        await monitor.close();
        await manager.dispose();
      },
    );

    test(
      'an authorization error still forgets the user when a refresh swapped '
      'the user object mid-check',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final entered = Completer<void>();
        final gate = Completer<void>();
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: sessionSettings(),
          onAuthorize: (request) async {
            entered.complete();
            await gate.future;
            return loginRequired(request);
          },
        );
        await manager.init();

        await seedAndReportChange(
          manager,
          monitor,
          await _seedUser(sessionState: 'sess-1'),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        // Same subject, new object: what a token refresh produces.
        manager.seed(await _seedUser(sessionState: 'sess-1'));
        final forgotten = manager.userChanges().firstWhere((u) => u == null);
        gate.complete();

        await forgotten.timeout(const Duration(seconds: 5));
        expect(manager.currentUser, isNull);
        await monitor.close();
        await manager.dispose();
      },
    );

    test(
      'an authorization error does not forget a newer session of the same '
      'subject (different sid)',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final entered = Completer<void>();
        final gate = Completer<void>();
        final failed = Completer<void>();
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: sessionSettings(),
          onAuthorize: (request) async {
            entered.complete();
            await gate.future;
            try {
              return await loginRequired(request);
            } finally {
              failed.complete();
            }
          },
        );
        await manager.init();

        await seedAndReportChange(
          manager,
          monitor,
          await _seedUser(sid: 'sid-a', sessionState: 'sess-1'),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        final newer = await _seedUser(sid: 'sid-b', sessionState: 'sess-2');
        manager.seed(newer);
        gate.complete();

        await failed.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(manager.currentUser, same(newer));
        await monitor.close();
        await manager.dispose();
      },
    );

    test(
      'an authorization error does not forget a newer user that signed in '
      'while the check was in flight',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final entered = Completer<void>();
        final gate = Completer<void>();
        final failed = Completer<void>();
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: sessionSettings(),
          onAuthorize: (request) async {
            entered.complete();
            await gate.future;
            try {
              return await loginRequired(request);
            } finally {
              failed.complete();
            }
          },
        );
        await manager.init();

        await seedAndReportChange(
          manager,
          monitor,
          await _seedUser(sessionState: 'sess-1'),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        final newer = await _seedUser(
          subject: 'user-2',
          sessionState: 'sess-2',
        );
        manager.seed(newer);
        gate.complete();

        await failed.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(manager.currentUser, same(newer));
        await monitor.close();
        await manager.dispose();
      },
    );

    test(
      'with offline auth on, an authorization error keeps the user',
      () async {
        final monitor = StreamController<OidcMonitorSessionResult>.broadcast();
        final failed = Completer<void>();
        final manager = _make(
          client: MockClient((req) async => http.Response('{}', 404)),
          metadata: sessionMetadata(),
          monitorStream: monitor.stream,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            supportOfflineAuth: true,
            sessionManagementSettings: const OidcSessionManagementSettings(
              enabled: true,
            ),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
          onAuthorize: (request) async {
            try {
              return await loginRequired(request);
            } finally {
              failed.complete();
            }
          },
        );
        await manager.init();
        final seeded = await _seedUser(sessionState: 'sess-1');

        await seedAndReportChange(manager, monitor, seeded);

        await failed.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(manager.currentUser, same(seeded));
        await monitor.close();
        await manager.dispose();
      },
    );
  });

  group('createUserFromToken issuer-swap guard', () {
    test('a refreshed id_token with a different issuer is rejected', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at2',
              'token_type': 'Bearer',
              'refresh_token': 'rt2',
              'id_token': _signIdToken(issuer: 'https://evil.example.com'),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      manager.seed(await _seedUser());

      await expectLater(
        manager.refreshToken(),
        throwsA(
          predicate(
            (e) =>
                e is OidcException &&
                e.toString().contains('does not match') &&
                !e.toString().contains('evil.example.com') &&
                !e.toString().contains(_issuer),
          ),
        ),
      );
      await manager.dispose();
    });
  });

  group('validateUser id_token edge cases (rejected logins)', () {
    Future<OidcUser?> loginWith(Map<String, dynamic> claims) async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'at',
              'token_type': 'Bearer',
              'id_token': _rawIdToken(claims),
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _make(
        client: client,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      final user = await manager.loginPassword(username: 'u', password: 'p');
      await manager.dispose();
      return user;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

    test('an azp that is not the client_id is rejected', () async {
      expect(
        await loginWith({
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'iat': now,
          'exp': now + 3600,
          'azp': 'not-the-client',
        }),
        isNull,
      );
    });

    test('multiple audiences without azp is rejected', () async {
      expect(
        await loginWith({
          'iss': _issuer,
          'sub': 'user-1',
          'aud': ['client-1', 'another'],
          'iat': now,
          'exp': now + 3600,
        }),
        isNull,
      );
    });

    test('a not-yet-valid (future nbf) id_token is rejected', () async {
      expect(
        await loginWith({
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'iat': now,
          'exp': now + 3600,
          'nbf': now + 3600,
        }),
        isNull,
      );
    });

    test('an id_token missing the sub claim is rejected', () async {
      expect(
        await loginWith({
          'iss': _issuer,
          'aud': 'client-1',
          'iat': now,
          'exp': now + 3600,
        }),
        isNull,
      );
    });

    test('an id_token missing the iat claim is rejected', () async {
      expect(
        await loginWith({
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'exp': now + 3600,
        }),
        isNull,
      );
    });
  });

  group('handleSuccessfulAuthResponse guards', () {
    Future<void> expectThrows(
      OidcProviderMetadata metadata,
      Map<String, dynamic> Function(String? state) response,
    ) async {
      final client = MockClient((req) async => http.Response('{}', 404));
      final manager = _make(
        client: client,
        metadata: metadata,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
        onAuthorize: (request) async =>
            OidcAuthorizeResponse.fromJson(response(request.state)),
      );
      await manager.init();
      await expectLater(
        manager.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      await manager.dispose();
    }

    test('a response without a state parameter is rejected', () async {
      await expectThrows(_metadata(), (_) => {'code': 'c'});
    });

    test('a code-flow response without a code is rejected', () async {
      await expectThrows(_metadata(), (state) => {'state': ?state});
    });

    test('a response with no token endpoint is rejected', () async {
      await expectThrows(
        OidcProviderMetadata.fromJson({
          'issuer': _issuer,
          'authorization_endpoint': '$_issuer/authorize',
        }),
        (state) => {'code': 'c', 'state': ?state},
      );
    });
  });

  group('loadStateResult end-session branch', () {
    test('a stored end-session state + response forgets the user', () async {
      final store = OidcMemoryStore();
      final client = MockClient((req) async => http.Response('{}', 404));
      String? capturedState;
      final first = _make(
        client: client,
        store: store,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
        // The redirect page stores the answer, and the page of the app that asked
        // for it is gone, as after a logout in the same tab.
        onEndSession: (request) async {
          capturedState = request.state;
          await store.setStateResponseData(
            state: request.state!,
            stateData: Uri.parse('com.example.app://logout')
                .replace(
                  queryParameters: {'state': request.state},
                )
                .toString(),
          );
          throw const OidcException('the page is gone');
        },
      );
      await first.init();
      first.seed(await _seedUser());
      await expectLater(first.logout(), throwsA(isA<OidcException>()));
      expect(capturedState, isNotNull);
      await first.dispose();

      final second = _make(
        client: client,
        store: store,
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      // Persist a user so init has something to forget when the end-session
      // response resolves.
      await second.saveUserRaw(await _seedUser());
      await second.init();
      expect(second.currentUser, isNull);
      await second.dispose();
    });
  });

  group('ensureDiscoveryDocument bad cache', () {
    test('an unparseable cached document is discarded and refetched', () async {
      final store = OidcMemoryStore();
      final wellKnown = OidcUtils.getOpenIdConfigWellKnownUri(
        Uri.parse(_issuer),
      );
      await store.set(
        OidcStoreNamespace.discoveryDocument,
        key: wellKnown.toString(),
        value: 'not-valid-json{',
      );
      final client = MockClient((req) async {
        if (req.url.path.contains('openid-configuration')) {
          return http.Response(
            jsonEncode({
              'issuer': _issuer,
              'authorization_endpoint': '$_issuer/authorize',
              'token_endpoint': '$_issuer/token',
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      final manager = _M.lazy(
        discoveryDocumentUri: wellKnown,
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: store,
        httpClient: client,
        keyStore: JsonWebKeyStore()..addKey(_signingKey),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('com.example.app://cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
      );
      await manager.init();
      expect(manager.discoveryDocument.issuer.toString(), _issuer);
      await manager.dispose();
    });
  });

  group('front-channel logout listener wiring', () {
    test(
      'init subscribes when a frontChannelLogoutUri is configured',
      () async {
        final client = MockClient((req) async => http.Response('{}', 404));
        final manager = _make(
          client: client,
          settings: OidcUserManagerSettings(
            redirectUri: Uri.parse('com.example.app://cb'),
            frontChannelLogoutUri: Uri.parse('com.example.app://fclo'),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
        );
        await manager.init();
        expect(manager.didInit, isTrue);
        await manager.dispose();
      },
    );
  });
}
