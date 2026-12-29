// What a user sees when Android's Keystore fails: a manager over the default
// store, from one app start to the next. A fake stands in for the plugin.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/android_plugin.dart';

class _Manager extends OidcUserManagerBase {
  _Manager(
    this.app, {
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

  final _App app;

  @override
  bool get isWeb => false;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    app.nonce = request.nonce;
    final answer = {'code': 'code', 'state': request.state!};
    if (app.interruptsSignIn) {
      app.redirects[request.state!] = request.redirectUri.replace(
        queryParameters: answer,
      );
      throw const _Interrupted();
    }
    return OidcAuthorizeResponse.fromJson(answer);
  }

  @override
  Future<Map<String, Uri>> interruptedRedirects() async => {...app.redirects};

  @override
  Future<Set<String>> forgetInterruptedSignIns(Set<String> states) async => {
    for (final state in states)
      if (app.redirects.remove(state) != null) state,
  };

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

/// Stands in for the end of the process while the browser is open.
class _Interrupted implements Exception {
  const _Interrupted();
}

var _issuerCount = 0;

/// An app, its device and its provider.
class _App {
  _App(this.mode, {required this.registersClient});

  final OidcInitMode mode;

  /// Whether the client is registered dynamically: `client-1` first, then
  /// `client-2`.
  final bool registersClient;

  final plugin = AndroidPlugin();
  late _Manager manager;

  /// New per app, because the limit on key requests is per issuer.
  final String _issuer = 'https://op-${_issuerCount++}.example.com';
  final JsonWebKey _key = JsonWebKey.generate('ES256');
  int registrations = 0;
  int _signIns = 0;

  /// The nonce of the last sign-in.
  String? nonce;

  /// Whether Android ends the app while the browser is open.
  bool interruptsSignIn = false;

  /// The redirects that arrived after that, by `state`.
  final redirects = <String, Uri>{};
  final events = <OidcEvent>[];

  /// What is in the encrypted file.
  Map<String, String> get stored => {...?plugin.files[ownFile]};

  Future<void> start() async {
    plugin.restartApp();
    manager = _Manager(
      this,
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'registration_endpoint': '$_issuer/register',
        'jwks_uri': '$_issuer/jwks',
        'id_token_signing_alg_values_supported': ['ES256'],
      }),
      clientCredentials: OidcClientAuthentication.none(
        clientId: registersClient ? 'not-registered' : 'client-1',
      ),
      store: OidcDefaultStore(),
      httpClient: MockClient(_answer),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('app://cb'),
        initMode: mode,
        dynamicClientRegistration: registersClient
            ? OidcDynamicClientRegistrationSettings(
                buildRequest: (_) => OidcClientRegistrationRequest(
                  redirectUris: [Uri.parse('app://cb')],
                ),
              )
            : null,
      ),
    );
    events.clear();
    manager.events().listen(events.add);
    await manager.init();
  }

  Future<void> restart() async {
    await manager.dispose();
    await start();
  }

  /// Starts a sign-in that Android interrupts.
  Future<void> signInInterrupted() async {
    interruptsSignIn = true;
    await expectLater(
      manager.loginAuthorizationCodeFlow(),
      throwsA(isA<_Interrupted>()),
    );
    interruptsSignIn = false;
    expect(redirects, hasLength(1));
  }

  /// The refresh token of the user that the start signed in, once a check in
  /// the background is through. The n-th sign-in gets `rt-n`.
  Future<String?> signedInWith() async => manager.currentUser == null
      ? null
      : (await manager.restoreSession())?.token.refreshToken;

  Future<http.Response> _answer(http.Request request) async {
    final body = switch (request.url.path) {
      '/jwks' => {
        'keys': [_key.toJson()],
      },
      '/register' => {
        'client_id': 'client-${++registrations}',
        'token_endpoint_auth_method': 'none',
      },
      '/token' => {
        'access_token': 'at',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt-${++_signIns}',
        'id_token': _idToken(request.bodyFields['client_id']!),
      },
      final path => throw StateError('Unexpected request to $path'),
    };
    return http.Response(
      jsonEncode(body),
      request.url.path == '/register' ? 201 : 200,
      headers: {'content-type': 'application/json'},
    );
  }

  String _idToken(String client) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': _issuer,
        'sub': 'user',
        'aud': client,
        'exp': now + 3600,
        'iat': now,
        'nonce': nonce,
      }
      ..addRecipient(_key, algorithm: 'ES256');
    return builder.build().toCompactSerialization();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(secureStorageChannel, null);
  });

  for (final mode in OidcInitMode.values) {
    for (final registersClient in [false, true]) {
      final variant =
          '${mode.name}${registersClient ? ', registered client' : ''}';

      /// An app whose user is signed in and whose tokens can't be read at the
      /// next start, which has run.
      Future<_App> startUnreadable(void Function(AndroidPlugin) fail) async {
        final app = _App(mode, registersClient: registersClient);
        messenger.setMockMethodCallHandler(
          secureStorageChannel,
          app.plugin.handle,
        );
        await app.start();
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        final before = app.stored;
        expect(before, isNotEmpty);

        fail(app.plugin);
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.stored, before);
        return app;
      }

      test('tokens that can be read again later sign the user in, '
          '$variant', () async {
        final app = await startUnreadable((p) => p.openFailures = 1 << 30);

        app.plugin.openFailures = 0;
        final user = await app.manager.restoreSession();
        expect(user?.token.refreshToken, 'rt-1');
        expect(app.manager.keptSession, isNull);

        await app.restart();
        expect(await app.signedInWith(), 'rt-1');
        expect(app.manager.clientCredentials.clientId, 'client-1');
        expect(app.registrations, registersClient ? 1 : 0);
        await app.manager.dispose();
      });

      test('after the key is lost, the user signs in once, '
          '$variant', () async {
        final app = await startUnreadable((p) => p.brokenKeys.add(ownFile));
        expect(await app.manager.restoreSession(), isNull);

        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        expect(app.manager.keptSession, isNull);

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(
          app.manager.clientCredentials.clientId,
          registersClient ? 'client-2' : 'client-1',
        );
        expect(app.registrations, registersClient ? 2 : 0);
        await app.manager.dispose();
      });

      test('after the key is lost, a sign-in that Android interrupts is '
          'finished at the next start, $variant', () async {
        final app = await startUnreadable((p) => p.brokenKeys.add(ownFile));
        await app.signInInterrupted();

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.redirects, isEmpty);

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.registrations, registersClient ? 2 : 0);
        await app.manager.dispose();
      });

      test('an interrupted sign-in whose secrets cannot be read costs no '
          'session, $variant', () async {
        final app = await startUnreadable((p) => p.openFailures = 1 << 30);
        app.plugin.openFailures = 0;
        await app.restart();
        await app.signInInterrupted();
        final before = app.stored;

        app.plugin.openFailures = 1 << 30;
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.stored, before);
        // Without a client there is nothing to finish it with, so it waits.
        expect(
          app.events.whereType<OidcInterruptedSignInFailedEvent>(),
          hasLength(registersClient ? 0 : 1),
        );
        expect(app.redirects, hasLength(registersClient ? 1 : 0));

        app.plugin.openFailures = 0;
        await app.restart();
        expect(await app.signedInWith(), registersClient ? 'rt-2' : 'rt-1');
        await app.manager.dispose();
      });
    }
  }
}
