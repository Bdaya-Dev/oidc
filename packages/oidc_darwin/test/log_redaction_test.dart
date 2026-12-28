import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

/// No log line, printed line or exception may carry a value that completes,
/// replays or correlates a sign-in or a sign-out.
const _state = 'secret-state-a1f9';
const _nonce = 'secret-nonce-3e70';
const _code = 'secret-code-b25d';
const _challenge = 'secret-challenge-0c48';
const _idToken = 'secret-id-token-9f13';
const _loginHint = 'secret-hint-4d6a';

const List<String> _secrets = [
  _state,
  _nonce,
  _code,
  _challenge,
  _idToken,
  _loginHint,
];

enum _Launch { opens, cannotTell, refuses, throws, throwsLate }

/// Throws an error that quotes nothing.
class _PlainThrowingLauncher extends UrlLauncherPlatform {
  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async =>
      throw PlatformException(code: 'open', message: 'no handler');
}

/// Opens no browser: it follows the redirect itself when [mode] allows it.
class _FakeLauncher extends UrlLauncherPlatform {
  _FakeLauncher(this.mode);

  final _Launch mode;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => mode != _Launch.cannotTell;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    switch (mode) {
      case _Launch.refuses:
        return false;
      case _Launch.throwsLate:
        // The loopback flow times out first, so it has an error of its own.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        throw PlatformException(code: 'late', message: 'Failed to open $url');
      case _Launch.throws:
        throw PlatformException(code: 'open', message: 'Failed to open $url');
      case _Launch.opens:
      case _Launch.cannotTell:
    }
    final request = Uri.parse(url).queryParameters;
    final redirect = Uri.parse(
      request['redirect_uri'] ?? request['post_logout_redirect_uri']!,
    );
    final client = HttpClient();
    try {
      final response = await client
          .getUrl(
            redirect.replace(
              queryParameters: {'state': request['state'], 'code': _code},
            ),
          )
          .then((r) => r.close());
      await response.drain<void>();
    } finally {
      client.close(force: true);
    }
    return true;
  }
}

void main() {
  // No widgets binding: it would fake the HttpClient the launcher uses.
  final records = <LogRecord>[];
  final printed = <String>[];
  late StreamSubscription<LogRecord> subscription;
  late UrlLauncherPlatform originalLauncher;
  late DebugPrintCallback originalDebugPrint;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    records.clear();
    printed.clear();
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen(records.add);
    originalLauncher = UrlLauncherPlatform.instance;
    originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    debugPrint = originalDebugPrint;
    UrlLauncherPlatform.instance = originalLauncher;
    await subscription.cancel();
  });

  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': 'https://op.example.com',
    'authorization_endpoint': 'https://op.example.com/authorize',
    'end_session_endpoint': 'https://op.example.com/logout',
  });
  final redirectUri = Uri.parse('http://127.0.0.1:0/cb');
  const options = OidcPlatformSpecificOptions(
    macos: OidcNativeOptionsApple(
      navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
      flowTimeoutSeconds: 1,
    ),
  );

  Future<Object?> signIn() => OidcDarwin().getAuthorizationResponse(
    metadata,
    OidcAuthorizeRequest(
      responseType: const ['code'],
      clientId: 'client-1',
      redirectUri: redirectUri,
      scope: const ['openid'],
      state: _state,
      nonce: _nonce,
      codeChallenge: _challenge,
      loginHint: _loginHint,
      idTokenHint: _idToken,
    ),
    options,
    const {},
  );

  Future<Object?> signOut() => OidcDarwin().getEndSessionResponse(
    metadata,
    OidcEndSessionRequest(
      idTokenHint: _idToken,
      logoutHint: _loginHint,
      state: _state,
      postLogoutRedirectUri: redirectUri,
    ),
    options,
    const {},
  );

  for (final (name, flow) in [('sign-in', signIn), ('sign-out', signOut)]) {
    for (final mode in _Launch.values) {
      test('$name, launcher ${mode.name}', () async {
        UrlLauncherPlatform.instance = _FakeLauncher(mode);

        Object? thrown;
        try {
          await flow();
        } on Object catch (e) {
          thrown = e;
        }

        final reportsByPrint =
            mode == _Launch.cannotTell || mode == _Launch.refuses;
        if (reportsByPrint) {
          expect(printed, isNotEmpty, reason: 'the path was not run');
        }
        if (mode == _Launch.throwsLate) {
          expect(printed.join(), contains('had already ended'));
        }
        final text = [
          for (final r in records) '${r.message} ${r.error} ${r.object}',
          ...printed,
          '$thrown',
          if (thrown is OidcException) thrown.message,
        ].join('\n');
        for (final secret in _secrets) {
          expect(text, isNot(contains(secret)));
        }
      });
    }

    test('$name, a launcher error that quotes no URL is wrapped too', () async {
      UrlLauncherPlatform.instance = _PlainThrowingLauncher();

      await expectLater(
        flow(),
        throwsA(
          isA<OidcBrowserLaunchException>()
              .having(
                (e) => e.internalException,
                'internalException',
                isA<PlatformException>(),
              )
              .having((e) => '$e', 'text', contains('no handler')),
        ),
      );
    });
  }
}
