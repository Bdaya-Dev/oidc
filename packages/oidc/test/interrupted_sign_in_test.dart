import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_android/oidc_android.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

// Android can kill the app while the user signs in in the browser. The platform
// then has the redirect, the store has the sign-in it answers, and
// OidcUserManager has to bring the two together, whether the redirect is
// already there when init() runs or comes later.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';
final JsonWebKey _opKey = JsonWebKey.generate('RS256');
final Uri _redirectUri = Uri.parse('com.example.app://cb');

int _epoch(Duration fromNow) =>
    DateTime.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_opKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

/// A platform whose sign-ins never return, and which hands over the redirects
/// it captured meanwhile.
class _Platform extends OidcPlatform with MockPlatformInterfaceMixin {
  OidcAuthorizeRequest? request;
  final redirects = <Uri>[];
  final arrivals = StreamController<void>.broadcast();

  static String? _stateOf(Uri redirect) => redirect.queryParameters['state'];

  @override
  Future<Map<String, Uri>> pendingRedirects() async => {
    for (final redirect in redirects) _stateOf(redirect)!: redirect,
  };

  @override
  Future<Set<String>> forgetSignIns(Set<String> states) async {
    final had = {
      for (final redirect in redirects) ?_stateOf(redirect),
    }.intersection(states);
    redirects.removeWhere((redirect) => had.contains(_stateOf(redirect)));
    return had;
  }

  @override
  Stream<void> pendingRedirectArrivals() => arrivals.stream;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    this.request = request;
    return Completer<OidcAuthorizeResponse?>().future;
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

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

/// The Android side for a sign-in that ends with the error [code]. It listed
/// the sign-in when it began and took it off that list when it ended, so it
/// refuses the redirect of the tab that is still open.
class _AndroidHost extends OidcAndroidHostApi {
  _AndroidHost(this.code);

  final String code;
  Uri? authorizeUrl;
  int lists = 0;

  @override
  Future<String?> authorize(
    String url,
    String? redirectUri,
    String? callbackScheme,
    Map<String, Object?> options,
  ) async {
    authorizeUrl = Uri.parse(url);
    throw PlatformException(code: code);
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<Map<String, String>> listPendingRedirects() async {
    lists++;
    return const {};
  }

  @override
  Future<List<String>> forgetSignIns(List<String> states) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Platform platform;
  late OidcMemoryStore store;
  late OidcPlatform previous;
  late int tokenRequests;
  // The nonce that the token endpoint puts into the ID token.
  late String? Function() nonce;

  setUp(() {
    previous = OidcPlatform.instance;
    OidcPlatform.instance = platform = _Platform();
    store = OidcMemoryStore();
    tokenRequests = 0;
    nonce = () => platform.request?.nonce;
  });

  tearDown(() => OidcPlatform.instance = previous);

  OidcUserManager newManager() {
    final manager = OidcUserManager(
      discoveryDocument: OidcProviderMetadata.fromJson(const {
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'id_token_signing_alg_values_supported': ['RS256'],
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: _clientId,
      ),
      store: store,
      keyStore: JsonWebKeyStore()..addKey(_opKey),
      httpClient: MockClient((request) async {
        tokenRequests++;
        return http.Response(
          jsonEncode({
            'access_token': 'at',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'id_token': _sign({
              'iss': _issuer,
              'sub': 'user-1',
              'aud': _clientId,
              'exp': _epoch(const Duration(hours: 1)),
              'iat': _epoch(Duration.zero),
              'nonce': nonce(),
            }),
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
      settings: OidcUserManagerSettings(
        redirectUri: _redirectUri,
        userInfoSettings: const OidcUserInfoSettings(
          sendUserInfoRequest: false,
        ),
      ),
    );
    addTearDown(manager.dispose);
    return manager;
  }

  /// Leaves a started sign-in in the store and returns the answer to it.
  Future<Uri> interruptSignIn() async {
    final manager = newManager();
    await manager.init();
    unawaited(
      manager.loginAuthorizationCodeFlow().then((_) {}, onError: (_) {}),
    );
    await pumpEventQueue();
    // It ends with the process of the app.
    await manager.dispose();
    return _redirectUri.replace(
      queryParameters: {'code': 'c', 'state': platform.request!.state},
    );
  }

  test('init finishes the sign-in of a redirect the platform kept', () async {
    platform.redirects.add(await interruptSignIn());

    final manager = newManager();
    await manager.init();

    expect(manager.currentUser?.uid, 'user-1');
    expect(platform.redirects, isEmpty);
  });

  test('a redirect that comes after init signs the user in at once', () async {
    final redirect = await interruptSignIn();
    final manager = newManager();
    await manager.init();
    expect(manager.currentUser, isNull);

    final signedIn = manager.userChanges().firstWhere((user) => user != null);
    platform.redirects.add(redirect);
    platform.arrivals.add(null);

    expect((await signedIn)?.uid, 'user-1');
    await pumpEventQueue();
    expect(platform.redirects, isEmpty);
  });

  // The manager keeps the state of a sign-in that the app ended (it can't tell
  // why the call returned), so it would accept the redirect of a tab that is
  // still open. The Android side is what refuses that redirect, and
  // InterruptedSignInTest.kt tests the refusal. These tests cover the rest of
  // the way: nothing else in Dart resumes such a sign-in.
  group('a sign-in on Android that ended before the app was killed', () {
    Future<void> expectNotResumed(_AndroidHost host) async {
      // So that a sign-in that is resumed all the same would succeed.
      nonce = () => host.authorizeUrl?.queryParameters['nonce'];
      expect(await store.getStatesWithResponses(), isEmpty);
      final lists = host.lists;

      final manager = newManager();
      final events = <OidcEvent>[];
      manager.events().listen(events.add);
      await manager.init();
      await pumpEventQueue();

      expect(manager.currentUser, isNull);
      expect(tokenRequests, 0);
      expect(await store.getStatesWithResponses(), isEmpty);
      expect(events.whereType<OidcInterruptedSignInFailedEvent>(), isEmpty);
      expect(host.lists, greaterThan(lists), reason: 'init asks the platform');
    }

    test('because the app cancelled it is not resumed', () async {
      final host = _AndroidHost(OidcNativeErrorCodes.userCancelled);
      OidcPlatform.instance = OidcAndroid(hostApi: host);
      final manager = newManager();
      await manager.init();
      expect(await manager.loginAuthorizationCodeFlow(), isNull);
      expect(host.authorizeUrl?.queryParameters['state'], isNotEmpty);

      await expectNotResumed(host);
    });

    test('because it timed out is not resumed', () async {
      final host = _AndroidHost(OidcNativeErrorCodes.timeout);
      OidcPlatform.instance = OidcAndroid(hostApi: host);
      final manager = newManager();
      await manager.init();
      await expectLater(
        manager.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcFlowTimeoutException>()),
      );

      await expectNotResumed(host);
    });
  });
}
