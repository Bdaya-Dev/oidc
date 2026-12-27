import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

/// No log line or exception may carry a value that completes, replays or
/// correlates a sign-in or a sign-out.
const _state = 'secret-state-d81a';
const _nonce = 'secret-nonce-7b3c';
const _code = 'secret-code-09ee';
const _challenge = 'secret-challenge-55af';
const _idToken = 'secret-id-token-c2d4';
const _loginHint = 'secret-hint-e610';

const List<String> _secrets = [
  _state,
  _nonce,
  _code,
  _challenge,
  _idToken,
  _loginHint,
];

enum _Launch { opens, cannotTell, refuses, throws }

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
  _FakeLauncher(this.mode, {this.error});

  final _Launch mode;

  /// The `error` the provider redirects back with, instead of a code.
  final String? error;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => mode != _Launch.cannotTell;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    switch (mode) {
      case _Launch.refuses:
        return false;
      case _Launch.throws:
        // What the Linux implementation reports.
        throw PlatformException(
          code: 'Launch Error',
          message: 'Failed to open URL $url',
        );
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
              queryParameters: {
                'state': request['state'],
                if (error != null) 'error': error else 'code': _code,
              },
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

class _Desktop extends OidcPlatform with OidcDesktop {
  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) =>
      const OidcPlatformSpecificOptions_Native();

  @override
  Logger get logger => Logger('Oidc.Mock');
}

void main() {
  final records = <LogRecord>[];
  final printed = <String>[];
  late StreamSubscription<LogRecord> subscription;
  late UrlLauncherPlatform originalLauncher;
  late DebugPrintCallback originalDebugPrint;

  setUp(() {
    records.clear();
    printed.clear();
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen(records.add);
    originalLauncher = UrlLauncherPlatform.instance;
    originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
  });

  tearDown(() async {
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

  Future<Object?> signIn() => _Desktop().getAuthorizationResponse(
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
        const OidcPlatformSpecificOptions(),
        const {},
      );

  Future<Object?> signOut() => _Desktop().getEndSessionResponse(
        metadata,
        OidcEndSessionRequest(
          idTokenHint: _idToken,
          logoutHint: _loginHint,
          state: _state,
          postLogoutRedirectUri: redirectUri,
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      );

  for (final (name, flow, path) in [
    ('sign-in', signIn, '/authorize'),
    ('sign-out', signOut, '/logout'),
  ]) {
    for (final mode in _Launch.values) {
      test('$name, launcher ${mode.name}', () async {
        UrlLauncherPlatform.instance = _FakeLauncher(mode);

        Object? thrown;
        try {
          await flow();
        } on Object catch (e) {
          thrown = e;
        }

        expect(
          thrown,
          switch (mode) {
            _Launch.opens || _Launch.cannotTell => isNull,
            _ => isA<OidcBrowserLaunchException>(),
          },
        );
        // A launcher that throws is reported by the exception alone.
        if (mode != _Launch.throws) {
          expect(records.map((e) => e.message).join('\n'), contains(path));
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

  for (final (part, url, expected) in [
    (
      'a user name and password',
      'https://joe:secret-pass-41fd@op.example.com/a?x=1',
      'https://op.example.com/a',
    ),
    (
      'a port',
      'https://op.example.com:8443/a?x=1',
      'https://op.example.com:8443/a',
    ),
    ('a custom scheme', 'com.example.op:/a?x=1', 'com.example.op:/a'),
  ]) {
    test('the log line for a URL with $part', () async {
      UrlLauncherPlatform.instance = _FakeLauncher(_Launch.refuses);

      await _Desktop().launchAuthUrl(
        Uri.parse(url),
        logRequestDesc: 'authorization',
        platformOpts: const OidcPlatformSpecificOptions_Native(),
      );

      final text = records.map((e) => e.message).join('\n');
      expect(text, contains(expected));
      expect(text, isNot(contains('x=1')));
      expect(text, isNot(contains('joe')));
      expect(text, isNot(contains('secret-pass-41fd')));
    });
  }

  test('a sign-in the provider answers with an error', () async {
    UrlLauncherPlatform.instance = _FakeLauncher(
      _Launch.opens,
      error: 'access_denied',
    );

    Object? thrown;
    try {
      await signIn();
    } on OidcException catch (e) {
      thrown = e;
    }

    expect('$thrown', contains('access_denied'));
    final text = [
      for (final r in records) '${r.message} ${r.error} ${r.object}',
      '$thrown',
    ].join('\n');
    for (final secret in _secrets) {
      expect(text, isNot(contains(secret)));
    }
  });
}
