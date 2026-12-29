import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

// In the macOS loopback mode the user signs in in the default browser, so
// when the redirect arrives the browser is the frontmost app. The app must ask
// macOS to come back, as oidc_desktop does on Windows and Linux, instead of
// leaving the user on the "return to the app" page.
//
// This file needs the binding for the mocked Pigeon channel. The binding
// replaces HttpClient with a fake, which would stop the fake browser below
// from reaching the real loopback server, so that override is removed.
const _channel =
    'dev.flutter.pigeon.oidc_platform_interface.OidcAppleHostApi.'
    'bringAppToFrontApple';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': 'https://op.example.com',
    'authorization_endpoint': 'https://op.example.com/authorize',
    'end_session_endpoint': 'https://op.example.com/logout',
  });

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Answers the native call with [reply], a list as Pigeon encodes it: one
  /// value for success, three for an error.
  void answerWith(Future<List<Object?>> Function() reply) =>
      messenger.setMockMessageHandler(
        _channel,
        (_) async =>
            OidcAppleHostApi.pigeonChannelCodec.encodeMessage(await reply()),
      );

  late List<String> events;

  setUp(() {
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    events = [];
    answerWith(() async {
      events.add('front');
      return [null];
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMessageHandler(_channel, null);
  });

  OidcPlatformSpecificOptions options(
    Future<bool> Function(Uri url) launchUrl,
  ) => OidcPlatformSpecificOptions(
    macos: OidcNativeOptionsApple(
      navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
      launchUrl: launchUrl,
    ),
  );

  OidcAuthorizeRequest request() => OidcAuthorizeRequest(
    clientId: 'client-1',
    redirectUri: Uri(scheme: 'http', host: '127.0.0.1', port: 0, path: '/cb'),
    responseType: const ['code'],
    scope: const ['openid'],
    state: 'state-1',
  );

  Future<bool> redirectBack(Uri uri, Map<String, String> query) async {
    final redirectUri = Uri.parse(
      uri.queryParameters['redirect_uri'] ??
          uri.queryParameters['post_logout_redirect_uri']!,
    );
    final client = HttpClient();
    try {
      await (await client.getUrl(
        redirectUri.replace(queryParameters: query),
      )).close();
    } finally {
      client.close(force: true);
    }
    events.add('redirect');
    return true;
  }

  test('the app is brought to the front once the authorization redirect '
      'arrives', () async {
    final response = await OidcDarwin().getAuthorizationResponse(
      metadata,
      request(),
      options((uri) => redirectBack(uri, {'code': 'c', 'state': 'state-1'})),
      const {},
    );
    expect(response!.code, 'c');
    expect(events, ['redirect', 'front']);
  });

  test(
    'the app is brought to the front after the end-session redirect',
    () async {
      final response = await OidcDarwin().getEndSessionResponse(
        metadata,
        OidcEndSessionRequest(
          postLogoutRedirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/logout-cb',
          ),
          state: 'st',
        ),
        options((uri) => redirectBack(uri, {'state': 'st'})),
        const {},
      );
      expect(response, isNotNull);
      expect(events, ['redirect', 'front']);
    },
  );

  test('a cancelled flow does not activate the app', () async {
    final response = await OidcDarwin().getAuthorizationResponse(
      metadata,
      request(),
      options((uri) async {
        await OidcDarwin().cancelAllInteractions();
        return true;
      }),
      const {},
    );
    expect(response, isNull);
    expect(events, isEmpty);
  });

  for (final (what, reply) in <(String, Future<List<Object?>> Function())>[
    ('a failed native call', () async => ['nope', 'no', null]),
    ('a native call that never returns', () => Completer<Never>().future),
  ]) {
    test('$what does not fail or hold up the sign-in', () async {
      answerWith(() {
        events.add('front');
        return reply();
      });
      final response = await OidcDarwin()
          .getAuthorizationResponse(
            metadata,
            request(),
            options(
              (uri) => redirectBack(uri, {'code': 'c', 'state': 'state-1'}),
            ),
            const {},
          )
          .timeout(const Duration(seconds: 10));
      await pumpEventQueue();
      expect(response!.code, 'c');
      expect(events, ['redirect', 'front']);
    });
  }
}
