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
        'id_token_signing_alg_values_supported': ['RS256'],
      });
    }
    if (request.url.path == '/token') {
      if (request.bodyFields['grant_type'] == 'refresh_token') {
        return await onRefresh?.call() ??
            _json({'error': 'invalid_grant'}, 400);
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
      return tokens(grant.subject, nonce: grant.nonce);
    }
    return http.Response('not found', 404);
  });

  /// The answer that signs [subject] in for an hour.
  static http.Response tokens(String subject, {String? nonce}) => _json({
    'access_token': 'at-$subject',
    'refresh_token': 'rt-$subject',
    'token_type': 'Bearer',
    'expires_in': 3600,
    'id_token': _sign({
      'iss': _issuer,
      'sub': subject,
      'aud': _clientId,
      'exp': _epoch(const Duration(hours: 1)),
      'iat': _epoch(Duration.zero),
      'nonce': ?nonce,
    }),
  });
}

/// What a platform keeps for the app: redirects that no sign-in was waiting for.
class _Platform {
  final redirects = <Uri>[];
  final acknowledged = <Uri>[];
  final arrivals = StreamController<void>.broadcast();
  int lists = 0;
  Error? listError;
  Future<void> Function()? onAcknowledge;

  void capture(Uri redirect) {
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
  }) : super.lazy(
         discoveryDocumentUri: _wellKnown,
         httpClient: op.client,
         clientCredentials: const OidcClientAuthentication.none(
           clientId: _clientId,
         ),
         keyStore: JsonWebKeyStore()..addKey(_opKey),
         settings: OidcUserManagerSettings(
           redirectUri: redirectUri ?? _redirectUri,
           postLogoutRedirectUri: Uri.parse('com.example.app://bye'),
           initMode: initMode,
           supportOfflineAuth: supportOfflineAuth,
           extraAuthenticationParameters: {'response_mode': ?responseMode},
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
         ),
       );

  final _Platform platform;

  /// Completes with the request once the browser is open. The sign-in then
  /// never returns: the process it runs in is about to be killed.
  final browser = Completer<OidcAuthorizeRequest>();

  @override
  Future<int> restoreInterruptedRedirects() async {
    platform.lists++;
    if (platform.listError case final error?) {
      throw error;
    }
    return storeInterruptedRedirects(
      platform.redirects.toList(),
      acknowledge: (redirect) async {
        await platform.onAcknowledge?.call();
        platform.redirects.remove(redirect);
        platform.acknowledged.add(redirect);
      },
    );
  }

  @override
  Stream<void> interruptedRedirectArrivals() => platform.arrivals.stream;

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    browser.complete(request);
    return Completer<OidcAuthorizeResponse?>().future;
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
  }) {
    final manager = _Manager(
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

  /// Opens the browser for a sign-in and then drops the manager, as if the
  /// process had been killed. Only the store survives.
  Future<OidcAuthorizeRequest> interruptSignIn({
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
    managers.remove(manager);
    await manager.dispose();
    op.requests.clear();
    platform.lists = 0;
    return request;
  }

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
    platform.acknowledged.clear();
  }

  group('a redirect captured before init', () {
    for (final mode in OidcInitMode.values) {
      test('is finished by init in ${mode.name} mode', () async {
        final request = await interruptSignIn();
        op.issue('code-1', request);
        final redirect = answer(request);
        platform.redirects.add(redirect);

        final manager = newManager(initMode: mode);
        await manager.init();

        expect(manager.currentUser?.uid, 'user-1');
        expect(platform.acknowledged, [redirect]);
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
      expect(failures.whereType<OidcInterruptedSignInFailedEvent>(), isEmpty);
    });

    test('carries a JARM response through signature verification', () async {
      final request = await interruptSignIn(responseMode: 'query.jwt');
      op.issue('code-1', request);
      final redirect = _redirectUri.replace(
        queryParameters: {
          'response': _sign({
            'iss': _issuer,
            'aud': _clientId,
            'exp': _epoch(const Duration(minutes: 5)),
            'code': 'code-1',
            'state': request.state,
          }),
        },
      );
      platform.redirects.add(redirect);

      final manager = newManager(responseMode: 'query.jwt');
      await manager.init();

      expect(manager.currentUser?.uid, 'user-1');
      expect(platform.acknowledged, [redirect]);
    });

    test('is acknowledged only after the sign-in ended', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      final manager = newManager();
      String? signedInAtAcknowledge;
      platform.onAcknowledge = () async =>
          signedInAtAcknowledge = manager.currentUser?.uid;

      await manager.init();

      expect(platform.acknowledged, hasLength(1));
      expect(signedInAtAcknowledge, 'user-1');
    });

    test('does not fail init when the app was killed again while it was being '
        'finished', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      // The provider redeems the code, but the answer never reaches the app.
      op.hangAfterRedeeming = true;
      final killed = newManager();
      unawaited(killed.init().then((_) {}, onError: (_) {}));
      await op.redeemed.future;
      managers.remove(killed);
      expect(platform.redirects, hasLength(1));
      op.hangAfterRedeeming = false;

      final manager = newManager();
      final failures = <OidcEvent>[];
      manager.events().listen(failures.add);
      await manager.init();
      await pumpEventQueue();

      expect(manager.currentUser, isNull);
      expect(
        failures.whereType<OidcInterruptedSignInFailedEvent>(),
        hasLength(1),
      );
      expect(platform.redirects, isEmpty);
    });

    test('is finished once even if the platform cannot forget it', () async {
      final request = await interruptSignIn();
      op.issue('code-1', request);
      platform.redirects.add(answer(request));
      platform.onAcknowledge = () async => throw StateError('disk full');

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
      expect(failures.whereType<OidcInterruptedSignInFailedEvent>(), isEmpty);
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
      expect(failures.whereType<OidcInterruptedSignInFailedEvent>(), isEmpty);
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
        if (event is OidcInterruptedSignInFailedEvent) {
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

  group('a sign-in that cannot be finished', () {
    Future<(_Manager, List<OidcInterruptedSignInFailedEvent>)> start() async {
      final manager = newManager();
      final failures = <OidcInterruptedSignInFailedEvent>[];
      manager.events().listen((event) {
        if (event is OidcInterruptedSignInFailedEvent) {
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

    test('does not hide another one that can', () async {
      final failing = await interruptSignIn();
      final good = await interruptSignIn();
      op.issue('code-2', good);
      platform.redirects.addAll([
        answer(failing),
        answer(good, code: 'code-2'),
      ]);

      final (manager, failures) = await start();

      expect(manager.currentUser?.uid, 'user-1');
      expect(failures, hasLength(1));
    });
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
      expect(platform.acknowledged, [redirect]);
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

  test(
    'nothing in the log names the redirect, the code or the state',
    () async {
      final request = await interruptSignIn();
      platform.redirects.addAll([
        answer(request, code: 'secret-code'),
        Uri.parse('com.example.app://cb?code=secret-code'),
      ]);
      platform.onAcknowledge = () async => throw FormatException(
        'bad redirect',
        answer(request, code: 'secret-code').toString(),
      );
      final oldLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final log = StringBuffer();
      final subscription = Logger.root.onRecord.listen(
        (r) => log.writeln('${r.message} ${r.error}'),
      );
      try {
        await newManager().init();
        platform.onAcknowledge = null;
        await newManager().init();
      } finally {
        await subscription.cancel();
        Logger.root.level = oldLevel;
      }
      expect(log.toString(), isNotEmpty);
      expect(log.toString(), isNot(contains('secret-code')));
      expect(log.toString(), isNot(contains(request.state)));
    },
  );
}
