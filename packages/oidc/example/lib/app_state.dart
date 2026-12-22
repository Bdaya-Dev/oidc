// ignore_for_file: avoid_redundant_argument_values

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:async/async.dart';
import 'package:bdaya_shared_value/bdaya_shared_value.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http;
import 'package:logging/logging.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_example/mock.dart';
import 'package:oidc_example/web_redirect_uri.dart';

//This file represents a global state, which is bad
//in a production app (since you can't test it).

const kIsCI = bool.fromEnvironment('CI');
final http.Client client = kIsCI ? http.MockClient(ciHandler) : http.Client();

const _envOidcIssuer = String.fromEnvironment(
  'OIDC_ISSUER',
  defaultValue: 'https://demo.duendesoftware.com',
);
const _envOidcClientId = String.fromEnvironment(
  'OIDC_CLIENT_ID',
  defaultValue: 'interactive.public.short',
);
const _envOidcScopes = String.fromEnvironment(
  'OIDC_SCOPES',
  defaultValue: 'openid,profile,email,offline_access',
);
// OIDC_REDIRECT_URI / OIDC_POST_LOGOUT_REDIRECT_URI live in
// web_redirect_uri.dart, so the conformance harness reads the same settings
// this app does and cannot register a redirect_uri the app will not send.

List<String> _parseScopes(String scopes) {
  return scopes
      .trim()
      .split(RegExp(r'[\s,]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList(growable: false);
}

Uri _toAbsoluteWebUri(
  String configuredUri, {
  Map<String, String>? queryParameters,
}) => resolveWebRedirectUri(
  configuredUri,
  base: Uri.base,
  queryParameters: queryParameters,
);

Future<http.Response> ciHandler(http.Request request) async {
  // intercept requests to duende to avoid flaky tests.
  switch (request) {
    case http.Request(
      method: 'GET',
      url: Uri(
        host: 'demo.duendesoftware.com',
        pathSegments: ['.well-known', 'openid-configuration'],
      ),
    ):
      return http.Response.bytes(
        utf8.encode(duendeDiscoveryDocument),
        HttpStatus.ok,
      );
    default:
      exampleLogger.warning(
        'sending out ${request.method} request to ${request.url}',
      );
      final client = http.Client();
      try {
        return await http.Response.fromStream(await client.send(request));
      } finally {
        client.close();
      }
  }
}

//usually you would use a dependency injection library
//and put these in a service.
final exampleLogger = Logger('oidc.example');

/// Gets the current manager used in the example.
// OidcUserManager currentManager = duendeManager;
final currentManagerRx = SharedValue<OidcUserManager>(value: duendeManager);
final managersRx = SharedValue<List<OidcUserManager>>(value: [duendeManager]);

const duendeManagerId = 'duende';
final duendeManager = createDuendeManager(id: duendeManagerId);

/// A manager for the Duende demo provider. The managers page creates extra
/// ones with distinct [id]s to show several managers sharing the native
/// browser: their flows queue ([interactiveFlowMode]), a short
/// [flowTimeoutSeconds] shows the distinct timeout error, and
/// [allowVisiblePromptNoneOnNative] opts signInSilent() back into the visible
/// prompt=none probe.
OidcUserManager createDuendeManager({
  required String id,
  OidcInteractiveFlowMode interactiveFlowMode = OidcInteractiveFlowMode.queue,
  Duration? interactiveFlowMaxWait,
  int? flowTimeoutSeconds,
  bool allowVisiblePromptNoneOnNative = false,
}) => OidcUserManager.lazy(
  id: id,
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse(_envOidcIssuer),
  ),
  // this is a public client,
  // so we use [OidcClientAuthentication.none] constructor.
  clientCredentials: const OidcClientAuthentication.none(
    clientId: _envOidcClientId,
  ),
  store: OidcDefaultStore(),
  httpClient: client,
  // keyStore: JsonWebKeyStore(),
  settings: OidcUserManagerSettings(
    frontChannelLogoutUri: kIsWeb
        ? _toAbsoluteWebUri(
            'redirect.html',
            queryParameters: {OidcConstants_Store.managerId: id},
          )
        : Uri(
            path: 'redirect.html',
            queryParameters: {OidcConstants_Store.managerId: id},
          ),
    uiLocales: ['ar'],
    interactiveFlowMode: interactiveFlowMode,
    interactiveFlowMaxWait: interactiveFlowMaxWait,
    allowVisiblePromptNoneOnNative: allowVisiblePromptNoneOnNative,
    options: flowTimeoutSeconds == null
        ? null
        : OidcPlatformSpecificOptions(
            android: OidcNativeOptionsAndroid(
              flowTimeoutSeconds: flowTimeoutSeconds,
            ),
            ios: OidcNativeOptionsApple(flowTimeoutSeconds: flowTimeoutSeconds),
            macos: OidcNativeOptionsApple(
              flowTimeoutSeconds: flowTimeoutSeconds,
            ),
            linux: OidcPlatformSpecificOptions_Native(
              flowTimeoutSeconds: flowTimeoutSeconds,
            ),
            windows: OidcPlatformSpecificOptions_Native(
              flowTimeoutSeconds: flowTimeoutSeconds,
            ),
            web: OidcPlatformSpecificOptions_Web(
              flowTimeoutSeconds: flowTimeoutSeconds,
            ),
          ),
    refreshBefore: (token) {
      return const Duration(seconds: 5);
    },
    // set to true to enable offline auth
    supportOfflineAuth: true,
    // Scopes supported by the provider and needed by the client.
    // Configure via: --dart-define=OIDC_SCOPES=openid,profile,email,offline_access
    scope: _parseScopes(_envOidcScopes),
    postLogoutRedirectUri: kIsWeb
        ? _toAbsoluteWebUri(webPostLogoutRedirectUriSetting)
        : Platform.isAndroid || Platform.isIOS || Platform.isMacOS
        ? Uri.parse('com.bdayadev.oidc.example:/endsessionredirect')
        : Platform.isWindows || Platform.isLinux
        ? Uri.parse('http://localhost:0')
        : null,
    redirectUri: kIsWeb
        // this url must be an actual html page.
        // see the file in /web/redirect.html for an example.
        //
        // Resolved against the origin the app is actually served from, so it
        // follows --web-hostname/--web-port without being told either.
        ? _toAbsoluteWebUri(webRedirectUriSetting)
        : Platform.isIOS || Platform.isMacOS || Platform.isAndroid
        // scheme: reverse domain name notation of your package name.
        // path: anything.
        ? Uri.parse('com.bdayadev.oidc.example:/oauth2redirect')
        : Platform.isWindows || Platform.isLinux
        // using port 0 means that we don't care which port is used,
        // and a random unused port will be assigned.
        //
        // this is safer than passing a port yourself.
        //
        // note that you can also pass a path like /redirect,
        // but it's completely optional.
        ? Uri.parse('http://localhost:0')
        : Uri(),
    hooks: OidcUserManagerHooks(
      token: OidcHookGroup(
        hooks: [
          OidcHook(
            modifyRequest: (request) {
              exampleLogger.info(
                'Modifying token request: ${request.request.toMap()}',
              );
              return Future.value(request);
            },
            modifyResponse: (response) {
              exampleLogger.info('Modifying token response: ${response.src}');
              return Future.value(response);
            },
          ),
        ],
        executionHook: OidcHook(
          modifyExecution: (request, defaultExecution) async {
            exampleLogger.info(
              'Executing token request: ${request.request.toMap()}',
            );
            final response = await defaultExecution(request);
            exampleLogger.info('Executed token request: ${response.src}');
            return response;
          },
        ),
      ),
    ),
  ),
);
// final certificationManager = OidcUserManager.lazy(
//   discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
//     Uri.parse('https://www.certification.openid.net/test/a/oidc_dart'),
//   ),
//   clientCredentials: const OidcClientAuthentication.clientSecretPost(
//     clientId: 'my_web_client',
//     clientSecret: 'my_web_client_secret',
//   ),
//   store: OidcDefaultStore(),
//   settings: OidcUserManagerSettings(
//     scope: ['profile', 'email'],
//     redirectUri: Uri.parse('http://localhost:22433/redirect.html'),
//     frontChannelLogoutUri: Uri.parse(
//       'http://localhost:22433/redirect.html?requestType=front-channel-logout',
//     ),
//     postLogoutRedirectUri: Uri.parse('http://localhost:22433/redirect.html'),
//     userInfoSettings: const OidcUserInfoSettings(
//       accessTokenLocation: OidcUserInfoAccessTokenLocations.formParameter,
//       requestMethod: OidcConstants_RequestMethod.post,
//       sendUserInfoRequest: true,
//       followDistributedClaims: true,
//     ),
//   ),
// );

///===========================

/// Points [manager]'s [OidcDefaultStore] at the platform secure storage.
void useSecureStorage(OidcUserManager manager) {
  try {
    (manager.store as OidcDefaultStore).secureStorage =
        const FlutterSecureStorage();
  } catch (e) {
    exampleLogger.severe('Failed to initialize secure storage', e);
  }
}

final initMemoizer = AsyncMemoizer<void>();
Future<void> initApp() {
  return initMemoizer.runOnce(() async {
    // Set up the secure storage for the default store.
    useSecureStorage(duendeManager);

    // Follow the active manager's user stream, switching to the new manager's
    // stream whenever the active manager changes (replaces rxdart's switchMap).
    StreamSubscription<OidcUser?>? userChangesSub;
    currentManagerRx.streamWithInitial.listen((manager) {
      unawaited(userChangesSub?.cancel());
      userChangesSub = manager.userChanges().listen((event) {
        cachedAuthedUser.$ = event;
        exampleLogger.info(
          'User changed: ${event?.claims.toJson()}, info: ${event?.userInfo}',
        );
      });
    });
  });
}

final cachedAuthedUser = SharedValue<OidcUser?>(value: null);
