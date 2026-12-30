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

// The system can end the app while the user signs in in the browser. The
// platform keeps the redirect that comes back, and the next run of the app has
// to finish the sign-in from it: the state, nonce and code verifier are still
// in the store.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';
final Uri _wellKnown = Uri.parse('$_issuer/.well-known/openid-configuration');
final Uri _redirectUri = Uri.parse('com.example.app://cb');
final JsonWebKey _opKey = JsonWebKey.generate('RS256');

int _epoch(Duration fromNow) =>
    clock.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_opKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

/// A provider that redeems each authorization code once, for the subject and
/// nonce [issue] bound to it.
class _Op {
  final requests = <http.Request>[];
  final _codes = <String, ({String subject, String? nonce})>{};
  bool offline = false;

  /// Without it, the provider ignores a missing code verifier.
  bool supportsPkce = true;
  bool hangAfterRedeeming = false;
  final redeemed = Completer<void>();

  /// Holds back the answer to a redeemed code, once set.
  Completer<void>? codeAnswer;

  /// Holds back the discovery document, once set.
  Completer<void>? discoveryAnswer;

  /// Answers a refresh. Without it, the provider refuses the refresh token.
  Future<http.Response> Function()? onRefresh;

  /// Holds back the answer to a revocation, once set.
  Completer<http.Response>? revocationAnswer;

  /// Fails the request that redeems a code, once set.
  Object? codeError;

  /// Lets [code] be redeemed for the sign-in [request] describes.
  void issue(
    String code,
    OidcAuthorizeRequest request, {
    String subject = 'user-1',
  }) => _codes[code] = (subject: subject, nonce: request.nonce);

  List<http.Request> get tokenRequests =>
      requests.where((r) => r.url.path == '/token').toList();

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: const {'content-type': 'application/json'},
  );

  late final http.Client client = MockClient((request) async {
    if (offline) {
      throw const SocketException('offline');
    }
    requests.add(request);
    if (request.url.path.endsWith('openid-configuration')) {
      await discoveryAnswer?.future;
      return _json({
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'registration_endpoint': '$_issuer/register',
        'id_token_signing_alg_values_supported': ['RS256'],
      });
    }
    if (request.url.path == '/register') {
      return _json({
        'client_id': _clientId,
        'token_endpoint_auth_method': 'none',
      }, 201);
    }
    if (request.url.path == '/token') {
      if (request.bodyFields['grant_type'] == 'refresh_token') {
        return await onRefresh?.call() ??
            _json({'error': 'invalid_grant'}, 400);
      }
      if (codeError case final error?) {
        // ignore: only_throw_errors
        throw error;
      }
      final grant = _codes.remove(request.bodyFields['code']);
      if (grant == null ||
          (supportsPkce && request.bodyFields['code_verifier'] == null)) {
        return _json({'error': 'invalid_grant'}, 400);
      }
      if (hangAfterRedeeming) {
        redeemed.complete();
        await Completer<void>().future;
      }
      if (codeAnswer case final answer?) {
        redeemed.complete();
        await answer.future;
      }
      return tokens(grant.subject, nonce: grant.nonce, audience: audience);
    }
    if (request.url.path == '/revoke') {
      return await revocationAnswer?.future ?? http.Response('', 200);
    }
    return http.Response('not found', 404);
  });

  /// The client that the ID token of a redeemed code is for.
  String audience = _clientId;

  /// The answer that signs [subject] in for an hour.
  static http.Response tokens(
    String subject, {
    String? nonce,
    String audience = _clientId,
  }) => _json({
    'access_token': 'at-$subject',
    'refresh_token': 'rt-$subject',
    'token_type': 'Bearer',
    'expires_in': 3600,
    'id_token': _sign({
      'iss': _issuer,
      'sub': subject,
      'aud': audience,
      'exp': _epoch(const Duration(hours: 1)),
      'iat': _epoch(Duration.zero),
      'nonce': ?nonce,
    }),
  });
}

/// Can't delete anything while it is [failing], and can't read secrets while it
/// is [locked].
class _FailingStore extends OidcMemoryStore {
  bool failing = false;
  bool locked = false;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (locked && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('locked');
    }
    if (stateFailsAfterVerifier) {
      if (namespace == OidcStoreNamespace.state && _verifierRead) {
        _verifierRead = false;
        throw StateError('state');
      }
      _verifierRead = keys.any((key) => key.startsWith('code_verifier'));
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  /// Whether the state can't be read after the code verifier, which is right
  /// before the code is used.
  bool stateFailsAfterVerifier = false;
  bool _verifierRead = false;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (failing) {
      throw StateError('read-only');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// What a platform keeps for the app: redirects that no sign-in was waiting for.
class _Platform {
  final redirects = <Uri>[];

  /// The states of the sign-ins it was told to forget.
  final forgotten = <String>{};
  final arrivals = StreamController<void>.broadcast();
  int lists = 0;
  Error? listError;

  /// Holds back the answer to a list, once set.
  Completer<void>? listAnswer;
  Future<void> Function()? onForget;

  /// Holds back the answer to the next call to forget sign-ins, once set.
  Completer<void>? forgetAnswer;

  /// The state of the sign-in that [redirect] answers.
  static String stateOf(Uri redirect) => OidcAuthorizeRedirect.lookupState(
    OidcEndpoints.resolveAuthorizeResponseParameters(
      responseUri: redirect,
    ).parameters,
  )!;

  Future<Map<String, Uri>> list() async {
    lists++;
    await listAnswer?.future;
    if (listError case final error?) {
      throw error;
    }
    return {for (final redirect in redirects) stateOf(redirect): redirect};
  }

  Future<Set<String>> forget(Set<String> states) async {
    await onForget?.call();
    forgotten.addAll(states);
    final had = redirects.map(stateOf).toSet().intersection(states);
    redirects.removeWhere((redirect) => had.contains(stateOf(redirect)));
    final answer = forgetAnswer;
    forgetAnswer = null;
    await answer?.future;
    return had;
  }

  void capture(Uri redirect) {
    if (forgotten.contains(stateOf(redirect))) {
      return;
    }
    redirects.add(redirect);
    arrivals.add(null);
  }
}

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.store,
    required _Op op,
    required this.platform,
    super.id,
    OidcInitMode initMode = OidcInitMode.cacheFirst,
    String? responseMode,
    Uri? redirectUri,
    bool supportOfflineAuth = true,
    bool registersClient = false,
    OidcUserManagerHooks? hooks,
    this.isWeb = false,
  }) : super.lazy(
         discoveryDocumentUri: _wellKnown,
         httpClient: op.client,
         clientCredentials: OidcClientAuthentication.none(
           clientId: registersClient ? 'not-registered' : _clientId,
         ),
         keyStore: JsonWebKeyStore()..addKey(_opKey),
         settings: OidcUserManagerSettings(
           hooks: hooks,
           redirectUri: redirectUri ?? _redirectUri,
           postLogoutRedirectUri: Uri.parse('com.example.app://bye'),
           initMode: initMode,
           supportOfflineAuth: supportOfflineAuth,
           dynamicClientRegistration: registersClient
               ? OidcDynamicClientRegistrationSettings(
                   buildRequest: (_) => OidcClientRegistrationRequest(
                     redirectUris: [_redirectUri],
                   ),
                 )
               : null,
           extraAuthenticationParameters: {'response_mode': ?responseMode},
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
         ),
       );

  final _Platform platform;

  /// Completes with the request once the browser is open.
  final browser = Completer<OidcAuthorizeRequest>();

  /// What the browser of a sign-in brings back. Usually nothing: the process is
  /// killed before.
  final browserAnswer = Completer<OidcAuthorizeResponse?>();

  /// Opens the browser of a logout. Without it, the user closes that at once.
  Future<OidcEndSessionResponse?> Function()? onEndSession;

  @override
  Future<Map<String, Uri>> interruptedRedirects() => platform.list();

  @override
  Future<Set<String>> forgetInterruptedSignIns(Set<String> states) =>
      platform.forget(states);

  @override
  Stream<void> interruptedRedirectArrivals() => platform.arrivals.stream;

  @override
  final bool isWeb;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    browser.complete(request);
    return browserAnswer.future;
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => onEndSession?.call();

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
  late _Platform platform;
  final managers = <_Manager>[];

  setUp(() {
    op = _Op();
    store = OidcMemoryStore();
    platform = _Platform();
  });

  tearDown(() async {
    for (final manager in managers) {
      await manager.dispose();
    }
    managers.clear();
    await platform.arrivals.close();
  });

  _Manager newManager({
    String? id,
    OidcInitMode initMode = OidcInitMode.cacheFirst,
    String? responseMode,
    Uri? redirectUri,
    bool supportOfflineAuth = true,
    bool registersClient = false,
    OidcUserManagerHooks? hooks,
    bool isWeb = false,
  }) {
    final manager = _Manager(
      registersClient: registersClient,
      hooks: hooks,
      isWeb: isWeb,
      store: store,
      op: op,
      platform: platform,
      id: id,
      initMode: initMode,
      supportOfflineAuth: supportOfflineAuth,
      responseMode: responseMode,
      redirectUri: redirectUri,
    );
    managers.add(manager);
    return manager;
  }

  /// Waits until the clock shows a later time. That of some systems moves in
  /// steps, and tests are faster than users.
  Future<void> nextMoment() async {
    final now = clock.now();
    while (!clock.now().isAfter(now)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  /// Starts a sign-in, whose browser stays open.
  Future<(_Manager, OidcAuthorizeRequest)> openSignIn({
    String? id,
    String? responseMode,
    Uri? redirectUri,
  }) async {
    final manager = newManager(
      id: id,
      responseMode: responseMode,
      redirectUri: redirectUri,
    );
    await manager.init();
    unawaited(
      manager.loginAuthorizationCodeFlow().then((_) {}, onError: (_) {}),
    );
    final request = await manager.browser.future;
    await nextMoment();
    return (manager, request);
  }

  /// Drops [manager], as if its process had been killed. Only the store and the
  /// platform survive.
  Future<void> kill(_Manager manager) async {
    managers.remove(manager);
    await manager.dispose();
    op.requests.clear();
    platform.lists = 0;
  }

  /// Opens the browser for a sign-in, and then the process is killed.
  Future<OidcAuthorizeRequest> interruptSignIn({
    String? id,
    String? responseMode,
    Uri? redirectUri,
  }) async {
    final (manager, request) = await openSignIn(
      id: id,
      responseMode: responseMode,
      redirectUri: redirectUri,
    );
    await kill(manager);
    return request;
  }

  Future<void> revoke(_Manager manager, {String path = 'revoke'}) =>
      manager.revokeAccessToken(
        revocationEndpointOverride: Uri.parse('$_issuer/$path'),
      );

  Future<void> expectNothingStoredFor(String state) async {
    expect(await store.getStateData(state), isNull);
    expect(await store.getStateResponseData(state), isNull);
    expect(await store.getStateCodeVerifier(state), isNull);
  }

  Future<void> expectNothingStored(OidcAuthorizeRequest request) =>
      expectNothingStoredFor(request.state!);

  Uri answer(OidcAuthorizeRequest request, {String code = 'code-1'}) =>
      _redirectUri.replace(
        queryParameters: {
          'code': code,
          'state': request.state,
          'iss': _issuer,
        },
      );

  /// Leaves a signed-in user in the store, from an earlier complete sign-in.
  Future<void> seedSession({String? id, String subject = 'user-0'}) async {
    final request = await interruptSignIn(id: id);
    op.issue('seed', request, subject: subject);
    platform.redirects.add(answer(request, code: 'seed'));
    final manager = newManager(id: id);
    await manager.init();
    expect(manager.currentUser?.uid, subject);
    managers.remove(manager);
    await manager.dispose();
    op.requests.clear();
  }

  group('a redirect captured before init', () {
    for (final mode in OidcInitMode.values) {
      test('is finished by init in ${mode.name} mode', () async {
        final request = await interruptSignIn();
        op.issue('code-1', request);
        platform.redirects.add(answer(request));

        final manager = newManager(initMode: mode);
        await manager.init();

        expect(manager.currentUser?.uid, 'user-1');
        expect(platform.redirects, isEmpty);
        expect(await store.getStateData(request.state!), isNull);
        expect(await store.getStateResponseData(request.state!), isNull);
        // PKCE and the nonce came from the store of the killed process.
        final sent = op.tokenRequests.single.bodyFields;
        expect(sent['code_verifier'], isNotEmpty);
      });
    }

    test('replaces the user the cache would have restored', () async {
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request, subject: 'user-2');
      platform.redirects.add(answer(request));

      final manager = newManager();
      await manager.init();

      expect(manager.currentUser?.uid, 'user-2');
    });

    test('is not finished again by the init after that', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      await newManager().init();
      op.requests.clear();

      final next = newManager();
      final failures = <OidcEvent>[];
      next.events().listen(failures.add);
      await next.init();

      expect(next.currentUser?.uid, 'user-1');
      expect(op.tokenRequests, isEmpty);
      expect(failures.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
    });

    test('carries a JARM response through signature verification', () async {
      final request = await interruptSignIn(responseMode: 'query.jwt');
      op.issue('code-1', request);
      platform.redirects.add(
        _redirectUri.replace(
          queryParameters: {
            'response': _sign({
              'iss': _issuer,
              'aud': _clientId,
              'exp': _epoch(const Duration(minutes: 5)),
              'code': 'code-1',
              'state': request.state,
            }),
          },
        ),
      );

      final manager = newManager(responseMode: 'query.jwt');
      await manager.init();

      expect(manager.currentUser?.uid, 'user-1');
      expect(platform.redirects, isEmpty);
    });

    test('is used once, also when the app is killed meanwhile', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      // The provider redeems the code, but the answer never reaches the app.
      op.hangAfterRedeeming = true;
      final killed = newManager();
      unawaited(killed.init().then((_) {}, onError: (_) {}));
      await op.redeemed.future;
      managers.remove(killed);
      expect(platform.redirects, isEmpty);
      expect(await store.getStateResponseData(request.state!), isNull);
      op.hangAfterRedeeming = false;

      final manager = newManager();
      final failures = <OidcEvent>[];
      manager.events().listen(failures.add);
      await manager.init();
      await pumpEventQueue();

      expect(manager.currentUser, isNull);
      expect(failures.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
      expect(op.tokenRequests, hasLength(1));
    });

    for (final killed in [false, true]) {
      test('is left to the next start when the app '
          '${killed ? 'is killed before it has' : 'cannot get'} the discovery '
          'document', () async {
        final request = await interruptSignIn();
        op.issue('code-1', request);
        platform.redirects.add(answer(request));
        await store.removeMany(
          OidcStoreNamespace.discoveryDocument,
          keys: await store.getAllKeys(OidcStoreNamespace.discoveryDocument),
        );
        final first = newManager();
        if (killed) {
          op.discoveryAnswer = Completer();
          unawaited(first.init().then((_) {}, onError: (_) {}));
          await pumpEventQueue();
          expect(op.requests, hasLength(1), reason: 'discovery is under way');
          managers.remove(first);
        } else {
          op.offline = true;
          await expectLater(first.init(), throwsA(anything));
        }
        expect(platform.redirects, hasLength(1));
        expect(await store.getStateResponseData(request.state!), isNull);
        op
          ..offline = false
          ..discoveryAnswer = null;

        final next = newManager();
        await next.init();
        expect(next.currentUser?.uid, 'user-1');
      });
    }

    test('is left to the next start when the client registration cannot be '
        'read', () async {
      final locking = store = _FailingStore();
      final first = newManager(registersClient: true);
      await first.init();
      unawaited(
        first.loginAuthorizationCodeFlow().then((_) {}, onError: (_) {}),
      );
      final request = await first.browser.future;
      await kill(first);
      op.issue('code-1', request);
      platform.redirects.add(answer(request));

      locking.locked = true;
      final second = newManager(registersClient: true);
      await second.init();
      expect(second.currentUser, isNull);
      expect(op.tokenRequests, isEmpty);
      expect(platform.redirects, hasLength(1));
      await kill(second);

      locking.locked = false;
      final third = newManager(registersClient: true);
      await third.init();
      expect(third.currentUser?.uid, 'user-1');
    });

    test('is finished once even if the platform cannot forget it', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      platform.onForget = () async => throw StateError('disk full');

      final manager = newManager();
      await manager.init();
      expect(manager.currentUser?.uid, 'user-1');
      expect(platform.redirects, hasLength(1));

      final next = newManager();
      await next.init();
      expect(next.currentUser?.uid, 'user-1');
      expect(op.tokenRequests, hasLength(1));
    });
  });

  group('two managers of one name use a redirect once', () {
    for (final beforeInit in [true, false]) {
      for (final refused in [false, true]) {
        test('when it arrives ${beforeInit ? 'before' : 'after'} init'
            '${refused ? ', also when the provider refused' : ''}', () async {
          final request = await interruptSignIn();
          op.issue('code-1', request);
          final redirect = refused
              ? _redirectUri.replace(
                  queryParameters: {
                    'error': 'access_denied',
                    'state': request.state,
                    'iss': _issuer,
                  },
                )
              : answer(request);
          if (beforeInit) {
            platform.redirects.add(redirect);
          }
          final both = [newManager(), newManager()];
          final failures = <OidcEvent>[];
          for (final manager in both) {
            manager.events().listen((event) {
              if (event is OidcRedirectSignInFailedEvent) {
                failures.add(event);
              }
            });
          }
          await Future.wait(both.map((manager) => manager.init()));
          if (!beforeInit) {
            platform.capture(redirect);
          }
          await pumpEventQueue();

          expect(op.tokenRequests, hasLength(refused ? 0 : 1));
          expect(
            both.where((manager) => manager.currentUser != null),
            hasLength(refused ? 0 : 1),
          );
          expect(failures, hasLength(refused ? 1 : 0));
          expect(platform.redirects, isEmpty);
          await expectNothingStored(request);
        });
      }
    }
  });

  group('a redirect captured after init', () {
    test('is finished at once', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      final manager = newManager();
      await manager.init();
      expect(manager.currentUser, isNull);

      final signedIn = manager.userChanges().firstWhere((u) => u != null);
      platform.capture(answer(request));

      expect((await signedIn)?.uid, 'user-1');
      await pumpEventQueue();
      expect(platform.redirects, isEmpty);
    });

    test('replaces another user who is signed in', () async {
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request, subject: 'user-2');
      final manager = newManager(initMode: OidcInitMode.blockingValidate);
      await manager.init();
      expect(manager.currentUser?.uid, 'user-0');
      expect(manager.currentUser?.keystore, isNotNull);
      final events = <OidcEvent>[];
      manager.events().listen(events.add);

      platform.capture(answer(request));
      await pumpEventQueue();

      expect(manager.currentUser?.uid, 'user-2');
      expect(
        events.whereType<OidcPreLogoutEvent>().single.currentUser?.uid,
        'user-0',
      );
      expect(events.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
      final next = newManager();
      await next.init();
      expect(next.currentUser?.uid, 'user-2');
    });

    test('is finished once when it arrives while init is running', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      final manager = newManager();
      final failures = <OidcEvent>[];
      manager.events().listen(failures.add);
      final signedIn = manager.userChanges().firstWhere((u) => u != null);
      final init = manager.init();
      platform.capture(answer(request));
      await init;

      expect((await signedIn)?.uid, 'user-1');
      await pumpEventQueue();
      expect(op.tokenRequests, hasLength(1));
      expect(failures.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
    });

    test('is finished once when its arrival is announced twice', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      final manager = newManager();
      await manager.init();
      final failures = <OidcEvent>[];
      manager.events().listen(failures.add);

      final signedIn = manager.userChanges().firstWhere((u) => u != null);
      platform
        ..capture(answer(request))
        ..arrivals.add(null);

      expect((await signedIn)?.uid, 'user-1');
      await pumpEventQueue();
      expect(op.tokenRequests, hasLength(1));
      expect(failures.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
    });

    test('is left to the platform when the manager is disposed', () async {
      final request = await interruptSignIn();
      final manager = newManager();
      await manager.init();
      await manager.dispose();
      final lists = platform.lists;

      platform.capture(answer(request));
      await pumpEventQueue();

      expect(platform.lists, lists);
      expect(platform.redirects, hasLength(1));
    });

    test('is left to the platform when the manager is disposed right '
        'after', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      final manager = newManager();
      await manager.init();

      platform.capture(answer(request));
      // The arrival has reached the manager, which has not acted on it yet.
      await Future<void>.value();
      await manager.dispose();
      await pumpEventQueue();

      expect(op.tokenRequests, isEmpty);
      expect(platform.redirects, hasLength(1));
      final next = newManager();
      await next.init();
      expect(next.currentUser?.uid, 'user-1');
    });

    test('is left to the platform when init failed', () async {
      final request = await interruptSignIn();
      store = OidcMemoryStore();
      op.offline = true;
      final manager = newManager();
      await expectLater(manager.init(), throwsA(anything));
      final lists = platform.lists;

      platform.capture(answer(request));
      await pumpEventQueue();

      expect(platform.lists, lists);
      expect(platform.redirects, hasLength(1));
    });
  });

  group('a finished sign-in and the check of the stored session', () {
    /// Two hours later the stored session has to be refreshed.
    Future<void> later(Future<void> Function() body) => withClock(
      Clock(() => DateTime.now().add(const Duration(hours: 2))),
      body,
    );

    Future<String?> storedSubject() async {
      final raw = await store.get(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentToken,
      );
      return raw == null
          ? null
          : (jsonDecode(raw) as Map<String, dynamic>)['access_token']
                as String?;
    }

    for (final (name, late) in [
      ('succeeds', () => _Op.tokens('user-0')),
      (
        'ends that session',
        () => http.Response('{"error":"invalid_grant"}', 400),
      ),
    ]) {
      test('it wins while the check is running, which then $name', () async {
        await seedSession();
        final request = await interruptSignIn();
        op.issue('code-1', request);
        final refreshing = Completer<void>();
        final refreshed = Completer<http.Response>();
        op.onRefresh = () {
          refreshing.complete();
          return refreshed.future;
        };
        await later(() async {
          final manager = newManager(supportOfflineAuth: false);
          await manager.init();
          expect(manager.currentUser?.uid, 'user-0');
          await refreshing.future;

          final signedIn = manager.userChanges().firstWhere(
            (u) => u?.uid == 'user-1',
          );
          platform.capture(answer(request));
          await signedIn;
          refreshed.complete(late());
          await pumpEventQueue();

          expect(manager.currentUser?.uid, 'user-1');
          expect(await storedSubject(), 'at-user-1');
        });
      });
    }

    for (final mode in OidcInitMode.values) {
      test('it is finished after the check ended that session '
          '(${mode.name})', () async {
        await seedSession();
        final request = await interruptSignIn();
        op.issue('code-1', request);
        await later(() async {
          final manager = newManager(
            initMode: mode,
            supportOfflineAuth: false,
          );
          await manager.init();
          await manager.userChanges().firstWhere((u) => u == null);
          await pumpEventQueue();
          expect(await storedSubject(), isNull);

          final signedIn = manager.userChanges().firstWhere((u) => u != null);
          platform.capture(answer(request));

          expect((await signedIn)?.uid, 'user-1');
        });
      });
    }
  });

  group('a sign-out ends an interrupted sign-in', () {
    late OidcAuthorizeRequest request;
    late _Manager manager;
    late List<OidcEvent> failures;

    /// Leaves user-0 signed in, with another sign-in open in the browser.
    Future<void> prepare({OidcInitMode mode = OidcInitMode.cacheFirst}) async {
      await seedSession();
      request = await interruptSignIn();
      op.issue('code-1', request);
      manager = newManager(initMode: mode);
      failures = [];
      manager.events().listen((event) {
        if (event is OidcRedirectSignInFailedEvent) {
          failures.add(event);
        }
      });
    }

    Future<void> expectNobody() async {
      await pumpEventQueue();
      expect(manager.currentUser, isNull);
      expect(failures, isEmpty);
      expect(platform.redirects, isEmpty);
      expect(await store.getStateData(request.state!), isNull);
      expect(await store.getStateResponseData(request.state!), isNull);
      final next = newManager();
      await next.init();
      expect(next.currentUser, isNull);
    }

    final signOuts = <String, Future<void> Function()>{
      'forgetUser()': () => manager.forgetUser(),
      'logout()': () => manager.logout(),
    };

    for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
      test('$name before the redirect arrives', () async {
        await prepare();
        await manager.init();
        await signOut();

        platform.capture(answer(request));

        await expectNobody();
        expect(op.tokenRequests, isEmpty);
      });

      test('$name while the code is being redeemed', () async {
        await prepare();
        await manager.init();
        op.codeAnswer = Completer();

        platform.capture(answer(request));
        await op.redeemed.future;
        await signOut();
        op.codeAnswer!.complete();

        await expectNobody();
      });

      test('$name while init is redeeming the code', () async {
        await prepare();
        platform.redirects.add(answer(request));
        op.codeAnswer = Completer();

        final init = manager.init();
        await op.redeemed.future;
        await signOut();
        op.codeAnswer!.complete();
        await init;

        await expectNobody();
      });
    }

    // logout() needs the discovery document, so it can't be called this early.
    for (final pkce in [true, false]) {
      test('forgetUser() while init is loading the discovery document of a '
          'provider ${pkce ? 'with' : 'without'} PKCE', () async {
        op.supportsPkce = pkce;
        await prepare(mode: OidcInitMode.blockingValidate);
        await store.removeMany(
          OidcStoreNamespace.discoveryDocument,
          keys: await store.getAllKeys(OidcStoreNamespace.discoveryDocument),
        );
        platform.redirects.add(answer(request));
        op.discoveryAnswer = Completer();

        final init = manager.init();
        await pumpEventQueue();
        expect(op.requests, hasLength(1), reason: 'discovery is under way');
        await manager.forgetUser();
        op.discoveryAnswer!.complete();
        await init;

        await expectNobody();
      });
    }

    test('a sign-in that the next run of the app interrupts is finished '
        'again', () async {
      await prepare();
      await manager.init();
      await manager.forgetUser();

      final next = await interruptSignIn();
      op.issue('code-2', next, subject: 'user-2');
      platform.redirects.add(answer(next, code: 'code-2'));
      final after = newManager();
      await after.init();

      expect(after.currentUser?.uid, 'user-2');
    });
  });

  test(
    'one that arrives leaves a newer one that is open in the browser',
    () async {
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request, subject: 'user-0');
      final manager = newManager();
      await manager.init();
      await nextMoment();
      final signIn = manager.loginAuthorizationCodeFlow();
      final newer = await manager.browser.future;
      await nextMoment();
      op.issue('code-2', newer, subject: 'user-0');
      platform.capture(answer(request));
      await pumpEventQueue();
      expect(op.tokenRequests, hasLength(1));
      expect(platform.forgotten, isNot(contains(newer.state)));
      expect(await store.getStateData(newer.state!), isNotNull);

      manager.browserAnswer.complete(
        OidcAuthorizeResponse.fromJson({
          'code': 'code-2',
          'state': newer.state,
          'iss': _issuer,
        }),
      );
      expect(await signIn, isNotNull);
      expect(op.tokenRequests, hasLength(2));
    },
  );

  test(
    'one whose redirect is being taken uses no code when a newer one works',
    () async {
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request, subject: 'user-0');
      final manager = newManager();
      await manager.init();
      await nextMoment();
      final signIn = manager.loginAuthorizationCodeFlow();
      final newer = await manager.browser.future;
      op.issue('code-2', newer, subject: 'user-0');
      final taken = platform.forgetAnswer = Completer<void>();
      platform.capture(answer(request));
      await pumpEventQueue();
      expect(platform.forgotten, contains(request.state));
      manager.browserAnswer.complete(
        OidcAuthorizeResponse.fromJson({
          'code': 'code-2',
          'state': newer.state,
          'iss': _issuer,
        }),
      );
      expect(await signIn, isNotNull);
      taken.complete();
      await pumpEventQueue();
      expect(op.tokenRequests.map((it) => it.bodyFields['code']), ['code-2']);
    },
  );

  test('a newer sign-in ends one that is still open in the browser', () async {
    await seedSession();
    final request = await interruptSignIn();
    op.issue('code-1', request);
    final manager = newManager();
    await manager.init();
    await nextMoment();
    final signIn = manager.loginAuthorizationCodeFlow();
    final newer = await manager.browser.future;
    op.issue('code-2', newer, subject: 'user-0');
    manager.browserAnswer.complete(
      OidcAuthorizeResponse.fromJson({
        'code': 'code-2',
        'state': newer.state,
        'iss': _issuer,
      }),
    );
    expect(await signIn, isNotNull);
    await pumpEventQueue();
    expect(platform.forgotten, contains(request.state));
    await expectNothingStored(request);

    platform.capture(answer(request));
    await pumpEventQueue();
    expect(op.tokenRequests, hasLength(1));
    expect(manager.currentUser?.uid, 'user-0');
  });

  group('a revocation that is still under way', () {
    late OidcAuthorizeRequest request;
    late _Manager manager;
    late List<OidcEvent> failures;
    late Future<void> revoked;

    /// Leaves user-0 signed in, with another sign-in open in the browser that an
    /// earlier run of the app has started, and calls for the revocation.
    Future<void> begin({bool seeds = true}) async {
      if (seeds) await seedSession();
      request = await interruptSignIn();
      op
        ..issue('code-1', request, subject: 'user-0')
        ..revocationAnswer = Completer();
      manager = newManager();
      failures = [];
      manager.events().listen((event) {
        if (event is OidcRedirectSignInFailedEvent) {
          failures.add(event);
        }
      });
      await manager.init();
      await pumpEventQueue();
      revoked = revoke(manager);
    }

    void succeed() => op.revocationAnswer!.complete(http.Response('', 200));

    Future<void> expectNobody() async {
      expect(manager.currentUser, isNull);
      expect(failures, isEmpty);
      expect(platform.redirects, isEmpty);
      await expectNothingStored(request);
      final next = newManager();
      await next.init();
      expect(next.currentUser, isNull);
    }

    test(
      'ends a sign-in that is finished meanwhile, once it succeeds',
      () async {
        await begin();
        platform.capture(answer(request));
        await pumpEventQueue();
        expect(op.tokenRequests, hasLength(1));
        expect(manager.currentUser, isNotNull);

        succeed();
        await revoked;
        await pumpEventQueue();

        await expectNobody();
      },
    );

    test('leaves it alone when it fails', () async {
      await begin();
      platform.capture(answer(request));
      await pumpEventQueue();

      op.revocationAnswer!.complete(http.Response('not found', 404));
      await expectLater(revoked, throwsA(isA<OidcException>()));
      await pumpEventQueue();

      expect(op.tokenRequests, hasLength(1));
      expect(manager.currentUser, isNotNull);
      expect(failures, isEmpty);
    });

    test('ends every sign-in that waits, also while the first one is being '
        'finished', () async {
      await seedSession();
      final other = await interruptSignIn();
      op.issue('code-2', other, subject: 'user-0');
      await begin(seeds: false);
      op.codeAnswer = Completer();
      platform.redirects.add(answer(other, code: 'code-2'));
      platform.capture(answer(request));
      await op.redeemed.future;

      succeed();
      await revoked;
      op.codeAnswer!.complete();
      await pumpEventQueue();

      expect(
        op.tokenRequests,
        hasLength(1),
        reason: 'the other code is unused',
      );
      await expectNothingStored(other);
      await expectNobody();
    });

    test('ends one that waits also when a newer user stays', () async {
      await begin();
      await nextMoment();
      final signIn = manager.loginAuthorizationCodeFlow();
      final newer = await manager.browser.future;
      op.issue('code-2', newer, subject: 'user-0');
      manager.browserAnswer.complete(
        OidcAuthorizeResponse.fromJson({
          'code': 'code-2',
          'state': newer.state,
          'iss': _issuer,
        }),
      );
      expect(await signIn, isNotNull);

      succeed();
      await revoked;

      expect(manager.currentUser, isNotNull);
      expect(platform.forgotten, contains(request.state));
      await expectNothingStored(request);
    });

    test('ends one that was being prepared when it was called', () async {
      await seedSession();
      op.revocationAnswer = Completer();
      manager = newManager();
      await manager.init();
      await pumpEventQueue();
      final signIn = manager.loginAuthorizationCodeFlow();
      final revoked = revoke(manager);
      final request = await manager.browser.future;
      await nextMoment();

      succeed();
      await revoked;

      expect(platform.forgotten, contains(request.state));
      await expectNothingStored(request);
      op.issue('code-1', request);
      manager.browserAnswer.complete(
        OidcAuthorizeResponse.fromJson({
          'code': 'code-1',
          'state': request.state,
          'iss': _issuer,
        }),
      );
      expect(await signIn, isNull);
      expect(op.tokenRequests, isEmpty);
    });
  });

  group('a sign-out lasts after the app is killed', () {
    final signOuts = <String, Future<void> Function(_Manager)>{
      'forgetUser()': (manager) => manager.forgetUser(),
      'logout()': (manager) => manager.logout(),
      'logout() without a browser': (manager) async {
        manager.onEndSession = () async => throw StateError('no browser');
        await expectLater(manager.logout(), throwsStateError);
      },
      'logout() with an open browser': (manager) async {
        final open = Completer<void>();
        manager.onEndSession = () {
          open.complete();
          return Completer<OidcEndSessionResponse?>().future;
        };
        unawaited(manager.logout());
        await open.future;
      },
      'a revocation': revoke,
    };

    /// Starts the app once more. The user finishes [request] in the browser
    /// before or after that, and still nobody is signed in by it.
    Future<void> expectEnded(
      OidcAuthorizeRequest request, {
      required bool redirectFirst,
      String? id,
    }) async {
      if (redirectFirst) {
        platform.capture(answer(request));
      }
      final next = newManager(id: id);
      final failures = <OidcRedirectSignInFailedEvent>[];
      next.events().listen((event) {
        if (event is OidcRedirectSignInFailedEvent) {
          failures.add(event);
        }
      });
      await next.init();
      if (!redirectFirst) {
        platform.capture(answer(request));
      }
      await pumpEventQueue();

      expect(next.currentUser?.uid, isNot('user-1'));
      expect(op.tokenRequests, isEmpty);
      expect(failures, isEmpty);
      await expectNothingStored(request);
    }

    for (final id in [null, 'a']) {
      final withId = id == null ? '' : ', with an id';
      for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
        for (final redirectFirst in [true, false]) {
          final time = redirectFirst ? 'before' : 'after';
          test('$name while the sign-in is open, the redirect comes $time the '
              'next start$withId', () async {
            await seedSession(id: id);
            final (manager, request) = await openSignIn(id: id);
            op.issue('code-1', request);
            await signOut(manager);
            await kill(manager);

            expect(platform.forgotten, contains(request.state));
            await expectEnded(request, redirectFirst: redirectFirst, id: id);
          });

          test('$name in the run after the one that was killed, the redirect '
              'comes $time the next start$withId', () async {
            await seedSession(id: id);
            final request = await interruptSignIn(id: id);
            op.issue('code-1', request);
            final manager = newManager(id: id);
            await manager.init();
            await signOut(manager);
            await kill(manager);

            expect(platform.forgotten, contains(request.state));
            await expectEnded(request, redirectFirst: redirectFirst, id: id);
          });
        }
      }

      test('but a revocation that fails leaves the sign-in to the next start'
          '$withId', () async {
        await seedSession(id: id);
        final (manager, request) = await openSignIn(id: id);
        op.issue('code-1', request);
        await expectLater(
          revoke(manager, path: 'no-such-page'),
          throwsA(isA<OidcException>()),
        );
        await kill(manager);
        expect(platform.forgotten, isNot(contains(request.state)));

        platform.capture(answer(request));
        final next = newManager(id: id);
        await next.init();
        expect(next.currentUser?.uid, 'user-1');
      });

      test('forgetUser() when the platform cannot forget the sign-in'
          '$withId', () async {
        final (manager, request) = await openSignIn(id: id);
        op.issue('code-1', request);
        platform.onForget = () async => throw StateError('disk full');
        await manager.forgetUser();
        await kill(manager);

        await expectEnded(request, redirectFirst: true, id: id);
      });

      test('forgetUser() when the store cannot delete anything'
          '$withId', () async {
        final failing = store = _FailingStore();
        final (manager, request) = await openSignIn(id: id);
        op.issue('code-1', request);
        failing.failing = true;
        await expectLater(manager.forgetUser(), throwsStateError);
        failing.failing = false;
        await kill(manager);

        platform.capture(answer(request));
        final next = newManager(id: id);
        await next.init();
        expect(next.currentUser, isNull);
        expect(op.tokenRequests, isEmpty);
      });

      test('forgetUser() when nothing can be deleted, and the redirect comes '
          'in the same run$withId', () async {
        final failing = store = _FailingStore();
        final request = await interruptSignIn(id: id);
        op.issue('code-1', request);
        final manager = newManager(id: id);
        await manager.init();
        failing.failing = true;
        platform.onForget = () async => throw StateError('disk full');
        await expectLater(manager.forgetUser(), throwsStateError);

        platform.capture(answer(request));
        await pumpEventQueue();
        expect(manager.currentUser, isNull);
        expect(op.tokenRequests, isEmpty);
      });

      test('forgetUser() right before the code would be used, also when '
          'nothing can be deleted$withId', () async {
        final failing = store = _FailingStore();
        final request = await interruptSignIn(id: id);
        op.issue('code-1', request);
        platform.redirects.add(answer(request));
        final manager = newManager(id: id);
        final failures = <OidcEvent>[];
        manager.events().listen(failures.add);
        platform.onForget = () {
          platform.onForget = null;
          failing.failing = true;
          return manager.forgetUser();
        };
        await manager.init();
        await pumpEventQueue();

        expect(manager.currentUser, isNull);
        expect(op.tokenRequests, isEmpty);
        expect(failures.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
      });

      test('when the clock was set back after the sign-in began'
          '$withId', () async {
        final request = await withClock(
          Clock(() => DateTime.now().add(const Duration(hours: 1))),
          () => interruptSignIn(id: id),
        );
        op.issue('code-1', request);
        final manager = newManager(id: id);
        await manager.init();
        await manager.forgetUser();
        await kill(manager);

        await expectEnded(request, redirectFirst: true, id: id);
      });

      for (final MapEntry(key: name, value: signOut) in {
        'forgetUser()': signOuts['forgetUser()']!,
        'logout()': signOuts['logout()']!,
      }.entries) {
        for (final isWeb in [false, true]) {
          test('$name: the call of an open sign-in returns null'
              '${isWeb ? ' on the web' : ''}$withId', () async {
            await seedSession(id: id);
            final manager = newManager(id: id, isWeb: isWeb);
            await manager.init();
            final signIn = manager.loginAuthorizationCodeFlow();
            final request = await manager.browser.future;
            await nextMoment();
            op.issue('code-1', request);
            await signOut(manager);
            expect(await store.getStateData(request.state!), isNull);
            manager.browserAnswer.complete(
              OidcAuthorizeResponse.fromJson({
                'code': 'code-1',
                'state': request.state,
                'iss': _issuer,
              }),
            );

            expect(await signIn, isNull);
            expect(manager.currentUser, isNull);
            expect(op.tokenRequests, isEmpty);
            await expectNothingStored(request);
          });
        }

        test('$name while a sign-in is being prepared: no browser opens'
            '$withId', () async {
          await seedSession(id: id);
          final manager = newManager(id: id);
          await manager.init();
          final signIn = manager.loginAuthorizationCodeFlow();
          final signedOut = signOut(manager);

          expect(await signIn, isNull);
          await signedOut;
          expect(manager.browser.isCompleted, isFalse);
          expect(manager.currentUser, isNull);
          final states = await store.getMany(
            OidcStoreNamespace.state,
            keys: await store.getAllKeys(OidcStoreNamespace.state),
          );
          expect(
            states.values.map(OidcState.fromStorageString),
            everyElement(isNot(isA<OidcAuthorizeState>())),
          );
        });
      }

      test('but a sign-in that began after it is finished$withId', () async {
        final first = newManager(id: id);
        await first.init();
        await first.forgetUser();
        // Another manager of the same name, for example in a second engine.
        final request = await interruptSignIn(id: id);
        op.issue('code-1', request);

        final signedIn = first.userChanges().firstWhere((u) => u != null);
        platform.capture(answer(request));

        expect((await signedIn)?.uid, 'user-1');
      });
    }

    for (final (id, other) in [(null, 'b'), ('a', null), ('a', 'b')]) {
      for (final MapEntry(key: name, value: signOut) in {
        'forgetUser()': signOuts['forgetUser()']!,
        'logout()': signOuts['logout()']!,
      }.entries) {
        test('but $name of the manager $id leaves the sign-in of the manager '
            '$other', () async {
          await seedSession(id: id);
          final request = await interruptSignIn(id: other);
          op.issue('code-1', request);
          final manager = newManager(id: id);
          await manager.init();
          await signOut(manager);
          await kill(manager);
          expect(platform.forgotten, isNot(contains(request.state)));

          platform.capture(answer(request));
          final next = newManager(id: other);
          await next.init();
          expect(next.currentUser?.uid, 'user-1');
        });
      }
    }
  });

  group('a sign-in that cannot be finished', () {
    Future<(_Manager, List<OidcRedirectSignInFailedEvent>)> start() async {
      final manager = newManager();
      final failures = <OidcRedirectSignInFailedEvent>[];
      manager.events().listen((event) {
        if (event is OidcRedirectSignInFailedEvent) {
          failures.add(event);
        }
      });
      await manager.init();
      await pumpEventQueue();
      return (manager, failures);
    }

    test('does not fail init and keeps the cached user', () async {
      await seedSession();
      final request = await interruptSignIn();
      // The code was never issued: the token endpoint answers invalid_grant.
      platform.redirects.add(answer(request));

      final (manager, failures) = await start();

      expect(manager.currentUser?.uid, 'user-0');
      expect(manager.failedRedirectSignIn, same(failures.single));
      final error = failures.single.error;
      expect(error, isA<OidcException>());
      expect((error as OidcException).errorResponse?.error, 'invalid_grant');
      expect(await store.getStateResponseData(request.state!), isNull);
    });

    test("reports the provider's own error", () async {
      final request = await interruptSignIn();
      platform.redirects.add(
        _redirectUri.replace(
          queryParameters: {
            'error': 'access_denied',
            'state': request.state,
            'iss': _issuer,
          },
        ),
      );

      final (manager, failures) = await start();

      expect(manager.currentUser, isNull);
      final error = failures.single.error as OidcException;
      expect(error.errorResponse?.error, 'access_denied');
      expect(op.tokenRequests, isEmpty);
    });

    test('because its ID token is not for this app is reported and keeps the '
        'cached user', () async {
      await seedSession();
      final request = await interruptSignIn();
      op
        ..issue('code-1', request)
        ..audience = 'another-client';
      platform.redirects.add(answer(request));

      final (manager, failures) = await start();

      expect(manager.currentUser?.uid, 'user-0');
      final error = failures.single.error as OidcException;
      expect(error.internalException, isNotNull);
    });

    for (final again in ['restoreSession()', 'the next start']) {
      test('because the store cannot be read waits for $again', () async {
        final locking = store = _FailingStore();
        await seedSession();
        final request = await interruptSignIn();
        op.issue('code-1', request);
        platform.redirects.add(answer(request));

        locking.locked = true;
        var (manager, failures) = await start();
        expect(manager.currentUser, isNull);
        expect(manager.keptSession, isNotNull);
        expect(platform.redirects, hasLength(1));
        expect(await store.getStateData(request.state!), isNotNull);
        // Nor does the retry use it up.
        expect(await manager.restoreSession(), isNull);
        expect(platform.redirects, hasLength(1));
        expect(op.tokenRequests, isEmpty);
        expect(failures, isEmpty);
        expect(manager.failedRedirectSignIn, isNull);

        locking.locked = false;
        if (again == 'restoreSession()') {
          expect((await manager.restoreSession())?.uid, 'user-1');
        } else {
          await kill(manager);
          (manager, failures) = await start();
          expect(manager.currentUser?.uid, 'user-1');
        }
        expect(manager.keptSession, isNull);
        expect(platform.redirects, isEmpty);
        expect(
          op.tokenRequests.single.bodyFields['code_verifier'],
          isNotEmpty,
        );
        expect(failures, isEmpty);
      });
    }

    test('because its state cannot be read waits for the next start', () async {
      final locking = store = _FailingStore();
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      locking.stateFailsAfterVerifier = true;

      var (manager, failures) = await start();
      expect(manager.currentUser?.uid, 'user-0');
      expect(platform.redirects, hasLength(1));
      expect(op.tokenRequests, isEmpty);
      expect(failures, isEmpty);

      locking.stateFailsAfterVerifier = false;
      await kill(manager);
      (manager, failures) = await start();
      expect(manager.currentUser?.uid, 'user-1');
      expect(failures, isEmpty);
    });

    for (final locks in [false, true]) {
      group(
        'next to an older one, ${locks ? 'the store locked' : 'at once'}',
        () {
          /// Both came back. With [locks], the store can't be read at that start.
          Future<(_Manager, List<OidcRedirectSignInFailedEvent>)> startWithTwo({
            required bool newerWorks,
            required bool olderWorks,
          }) async {
            final locking = store = _FailingStore();
            await seedSession();
            final older = await interruptSignIn();
            final newer = await interruptSignIn();
            if (olderWorks) op.issue('code-old', older, subject: 'user-old');
            if (newerWorks) op.issue('code-new', newer, subject: 'user-new');
            platform.redirects.addAll([
              answer(older, code: 'code-old'),
              answer(newer, code: 'code-new'),
            ]);
            locking.locked = locks;
            final (manager, failures) = await start();
            if (locks) {
              expect(manager.currentUser, isNull);
              expect(failures, isEmpty);
              expect(platform.redirects, hasLength(2));
              locking.locked = false;
              await manager.restoreSession();
              await pumpEventQueue();
            }
            expect(platform.redirects, isEmpty);
            for (final request in [older, newer]) {
              expect(await store.getStateData(request.state!), isNull);
              expect(await store.getStateCodeVerifier(request.state!), isNull);
            }
            return (manager, failures);
          }

          test('is the one that counts', () async {
            final (manager, failures) = await startWithTwo(
              newerWorks: true,
              olderWorks: true,
            );
            expect(manager.currentUser?.uid, 'user-new');
            expect(op.tokenRequests, hasLength(1));
            expect(failures, isEmpty);
          });

          test('leaves it to the older one, and is reported', () async {
            final (manager, failures) = await startWithTwo(
              newerWorks: false,
              olderWorks: true,
            );
            expect(manager.currentUser?.uid, 'user-old');
            expect(failures, hasLength(1));
          });

          test('is reported, as is the older one', () async {
            final (manager, failures) = await startWithTwo(
              newerWorks: false,
              olderWorks: false,
            );
            expect(manager.currentUser?.uid, 'user-0');
            expect(failures, hasLength(2));
          });
        },
      );
    }
  });

  group('a redirect', () {
    late OidcAuthorizeRequest request;

    setUp(() async {
      request = await interruptSignIn();
      op.issue('code-1', request);
    });

    Future<_Manager> initWith(Uri redirect) async {
      platform.redirects.add(redirect);
      final manager = newManager();
      await manager.init();
      expect(manager.currentUser, isNull);
      expect(op.tokenRequests, isEmpty);
      return manager;
    }

    test('of a sign-in it does not know is left for another manager', () async {
      final redirect = _redirectUri.replace(
        queryParameters: {'code': 'code-1', 'state': 'state-of-another'},
      );
      await initWith(redirect);
      expect(platform.redirects, [redirect]);
      expect(await store.getStateResponseData('state-of-another'), isNull);
    });

    for (final (configured, returned) in [
      ('com.example.app://cb', 'com.example.app://cb/'),
      ('com.example.app://cb/', 'com.example.app://cb'),
      ('com.example.app://cb/path', 'com.example.app://cb/path/'),
      ('com.example.app://cb/path/', 'com.example.app://cb/path'),
      ('com.example.app:/path', 'com.example.app:/path/'),
      ('com.example.app://cb', 'com.example.app://cb'),
      ('https://app.example.com', 'https://app.example.com/'),
      ('https://app.example.com/', 'https://app.example.com'),
    ]) {
      test('at $returned instead of $configured is accepted', () async {
        final redirectUri = Uri.parse(configured);
        final request = await interruptSignIn(redirectUri: redirectUri);
        op.issue('code-2', request);
        platform.redirects.add(
          Uri.parse(
            returned,
          ).replace(
            queryParameters: {'code': 'code-2', 'state': request.state},
          ),
        );
        final manager = newManager(redirectUri: redirectUri);
        await manager.init();
        expect(manager.currentUser?.uid, 'user-1');
      });
    }

    test('for a sign-in older than a day is not used', () async {
      final redirect = answer(request);
      await withClock(
        Clock.fixed(clock.now().add(const Duration(days: 2))),
        () async {
          // The stale-state sweep of one start removes the sign-in...
          await newManager().init();
          // ...so its redirect has nothing to be matched with any more.
          await initWith(redirect);
        },
      );
    });

    test('for a sign-out is dropped', () async {
      final state = OidcEndSessionState(
        postLogoutRedirectUri: Uri.parse('com.example.app://bye'),
        originalUri: null,
        options: const {},
      );
      await store.setStateData(
        state: state.id,
        stateData: state.toStorageString(),
      );
      final redirect = Uri.parse(
        'com.example.app://bye',
      ).replace(queryParameters: {'state': state.id});
      await initWith(redirect);
      expect(platform.redirects, isEmpty);
    });
  });

  group('an answer to a sign-in', () {
    const code = {'code': 'code-1'};
    const error = {'error': 'access_denied'};

    Future<OidcUser?> codeFlow(_Manager manager) =>
        manager.loginAuthorizationCodeFlow();

    /// Signs in with [flow]. The browser comes back with [answer] to the request
    /// it was opened with. Also returns the state that is stored for it.
    Future<(_Manager, String, Future<OidcUser?>)> signIn(
      Map<String, dynamic> Function(OidcAuthorizeRequest request) answer, {
      Future<OidcUser?> Function(_Manager)? flow,
      OidcUserManagerHooks? hooks,
    }) async {
      final manager = newManager(id: 'a', hooks: hooks);
      await manager.init();
      final result = (flow ?? codeFlow)(manager)..ignore();
      final request = await manager.browser.future;
      final state = (await store.getAllKeys(OidcStoreNamespace.state)).single;
      op.issue('code-1', request);
      final json = answer(request);
      if (json.containsKey('error')) {
        manager.browserAnswer.completeError(
          OidcException.serverError(
            errorResponse: OidcErrorResponse.fromJson(json),
          ),
        );
      } else {
        manager.browserAnswer.complete(OidcAuthorizeResponse.fromJson(json));
      }
      return (manager, state, result);
    }

    Matcher failsWith(String message) => throwsA(
      isA<OidcException>().having((e) => '$e', 'text', contains(message)),
    );

    Future<void> expectFailedForItsState(
      (_Manager, String, Future<OidcUser?>) signIn,
    ) async {
      final (manager, state, result) = signIn;
      await expectLater(result, failsWith('correct state value'));
      expect(manager.currentUser, isNull);
      expect(op.tokenRequests, isEmpty);
      await expectNothingStoredFor(state);
    }

    final flows = {
      'code flow': codeFlow,
      'implicit flow': (_Manager manager) => manager.loginImplicitFlow(
        responseType: [
          OidcConstants_AuthorizationEndpoint_ResponseType.idToken,
        ],
      ),
    };
    for (final MapEntry(key: name, value: flow) in flows.entries) {
      for (final answer in [code, error]) {
        test('with a state that is not stored fails it '
            '($name, ${answer.keys.single})', () async {
          await expectFailedForItsState(
            await signIn((_) => {...answer, 'state': 'other'}, flow: flow),
          );
        });
      }
    }

    test('without a state still reports the error of the provider', () async {
      final (_, _, result) = await signIn((_) => error);
      await expectLater(result, failsWith('access_denied'));
    });

    test('with an empty state still reports the error of the provider, and '
        'fails it otherwise', () async {
      final (_, _, refused) = await signIn((_) => {...error, 'state': ''});
      await expectLater(refused, failsWith('access_denied'));

      store = OidcMemoryStore();
      await expectFailedForItsState(
        await signIn((_) => {...code, 'state': ''}),
      );
    });

    test('with the state from the extra parameters reports the error of the '
        'provider', () async {
      final (_, _, result) = await signIn(
        (request) => {...error, 'state': request.toMap()['state']},
        flow: (manager) => manager.loginAuthorizationCodeFlow(
          extraParameters: {'state': 'mine'},
        ),
      );
      await expectLater(result, failsWith('access_denied'));
    });

    for (final inPlace in [true, false]) {
      group('whose state a hook wraps '
          '(${inPlace ? 'same' : 'new'} request)', () {
        late OidcUserManagerHooks hooks;

        setUp(() {
          hooks = OidcUserManagerHooks(
            authorization: OidcHook(
              modifyRequest: (hookRequest) async {
                final request = hookRequest.request;
                final state = 'tenant.${request.state}';
                if (inPlace) {
                  request.state = state;
                } else {
                  hookRequest.request = OidcAuthorizeRequest(
                    responseType: request.responseType,
                    clientId: request.clientId,
                    redirectUri: request.redirectUri,
                    scope: request.scope,
                    nonce: request.nonce,
                    codeChallenge: request.codeChallenge,
                    codeChallengeMethod: request.codeChallengeMethod,
                    state: state,
                  );
                }
                return hookRequest;
              },
              modifyResponse: (response) async => response == null
                  ? null
                  : OidcAuthorizeResponse.fromJson({
                      ...response.src,
                      'state': response.state!.replaceFirst('tenant.', ''),
                    }),
            ),
          );
        });

        test('completes it once the hook has unwrapped it', () async {
          final (_, state, result) = await signIn(
            (request) => {...code, 'state': request.state},
            hooks: hooks,
          );
          expect((await result)?.uid, 'user-1');
          await expectNothingStoredFor(state);
        });

        test('reports the error of the provider', () async {
          final (_, _, result) = await signIn(
            (request) => {...error, 'state': request.state},
            hooks: hooks,
          );
          await expectLater(result, failsWith('access_denied'));
        });

        test('fails it with a state that is not stored', () async {
          await expectFailedForItsState(
            await signIn((_) => {...code, 'state': 'other'}, hooks: hooks),
          );
        });
      });
    }
  });

  group('an answer to a logout', () {
    late _Manager manager;

    setUp(() async {
      await seedSession(id: 'a');
      manager = newManager(id: 'a');
      await manager.init();
    });

    void answerWith(String? state) =>
        manager.onEndSession = () async =>
            OidcEndSessionResponse.fromJson({'state': ?state});

    test('with a state that is not stored signs nobody out', () async {
      answerWith('other');

      await expectLater(
        manager.logout(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('correct state value'),
          ),
        ),
      );

      expect(manager.currentUser?.uid, 'user-0');
    });

    test('with the state of an earlier logout signs the user out', () async {
      final earlier = OidcEndSessionState(
        postLogoutRedirectUri: Uri.parse('com.example.app://bye'),
        originalUri: null,
        options: const {},
        managerId: 'a',
      );
      await store.setStateData(
        state: earlier.id,
        stateData: earlier.toStorageString(),
      );
      answerWith(earlier.id);

      await manager.logout();

      expect(manager.currentUser, isNull);
      expect(await store.getStateData(earlier.id), isNull);
    });

    test('without a state signs the user out', () async {
      answerWith(null);
      await manager.logout();
      expect(manager.currentUser, isNull);
    });
  });

  test('two managers of one app each finish their own sign-in', () async {
    final first = await interruptSignIn(id: 'a');
    final second = await interruptSignIn(id: 'b');
    op
      ..issue('code-a', first, subject: 'user-a')
      ..issue('code-b', second, subject: 'user-b');
    platform.redirects.addAll([
      answer(second, code: 'code-b'),
      answer(first, code: 'code-a'),
    ]);

    final a = newManager(id: 'a');
    await a.init();
    expect(a.currentUser?.uid, 'user-a');
    expect(platform.redirects, [answer(second, code: 'code-b')]);

    final b = newManager(id: 'b');
    await b.init();
    expect(b.currentUser?.uid, 'user-b');
    expect(platform.redirects, isEmpty);
    expect(a.currentUser?.uid, 'user-a');
  });

  test('an interrupted sign-in does not break an offline start', () async {
    await seedSession();
    final request = await interruptSignIn();
    platform.redirects.add(answer(request));
    op.offline = true;

    final manager = newManager();
    await manager.init();

    expect(manager.currentUser?.uid, 'user-0');
  });

  test('a platform that fails does not fail init', () async {
    await seedSession();
    platform.listError = UnimplementedError('no such feature');
    final manager = newManager();
    await manager.init();
    expect(manager.currentUser?.uid, 'user-0');
  });

  for (final mode in OidcInitMode.values) {
    test('a platform that never answers does not hold init up '
        '(${mode.name})', () async {
      await seedSession();
      final request = await interruptSignIn();
      op.issue('code-1', request, subject: 'user-0');
      platform.listAnswer = Completer();
      final manager = newManager(initMode: mode);
      await manager.init().timeout(const Duration(seconds: 15));
      expect(manager.currentUser?.uid, 'user-0');
      expect(op.tokenRequests, isEmpty);

      // Once it answers again, the next redirect is taken as always.
      platform
        ..listAnswer = null
        ..capture(answer(request));
      await pumpEventQueue();
      expect(op.tokenRequests, hasLength(1));
      expect(platform.redirects, isEmpty);
    });
  }

  /// Everything that is logged while [body] runs.
  Future<String> logOf(Future<void> Function() body) async {
    final oldLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final log = StringBuffer();
    final subscription = Logger.root.onRecord.listen(
      (r) => log.writeln('${r.message} ${r.error}'),
    );
    try {
      await body();
    } finally {
      await subscription.cancel();
      Logger.root.level = oldLevel;
    }
    return log.toString();
  }

  test(
    'nothing in the log names the redirect, the code or the state',
    () async {
      final request = await interruptSignIn();
      platform.redirects.add(answer(request, code: 'secret-code'));
      platform.onForget = () async => throw FormatException(
        'bad redirect',
        answer(request, code: 'secret-code').toString(),
      );
      final log = await logOf(() async {
        await newManager().init();
        platform.onForget = null;
        await newManager().init();
      });
      expect(log, isNotEmpty);
      expect(log, isNot(contains('secret-code')));
      expect(log, isNot(contains(request.state)));
    },
  );

  test('the log names only the type of the error of a sign-in that could not '
      'be finished', () async {
    final request = await interruptSignIn();
    platform.redirects.add(answer(request));
    op.codeError = const FormatException('secret-text', 'secret-source');
    final manager = newManager();
    final failures = <OidcRedirectSignInFailedEvent>[];
    manager.events().listen((event) {
      if (event is OidcRedirectSignInFailedEvent) {
        failures.add(event);
      }
    });
    final log = await logOf(() async {
      await manager.init();
      await pumpEventQueue();
    });
    expect('${failures.single.error}', contains('secret-text'));
    expect(log, contains('A sign-in that came back failed (FormatException).'));
    expect(log, isNot(contains('secret-')));
  });
}
