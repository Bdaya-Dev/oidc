import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

/// Covers the package's log lines only, not the text of a launch error.
const _secrets = [
  'secret-state-d81a',
  'secret-nonce-7b3c',
  'secret-code-09ee',
  'secret-id-token-c2d4',
  'secret-hint-e610',
];

enum _Launch { opens, cannotTell, refuses }

/// Opens no browser: it follows the redirect itself unless [mode] refuses.
class _FakeLauncher extends UrlLauncherPlatform {
  _FakeLauncher(this.mode);

  final _Launch mode;
  final launched = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => mode != _Launch.cannotTell;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    if (mode == _Launch.refuses) {
      return false;
    }
    final query = url.split('?').last.split('&');
    String? read(String name) {
      for (final pair in query) {
        if (pair.startsWith('$name=')) {
          return Uri.decodeQueryComponent(pair.substring(name.length + 1));
        }
      }
      return null;
    }

    final redirect = read('redirect_uri') ?? read('post_logout_redirect_uri');
    if (redirect == null) {
      return true;
    }
    final client = HttpClient();
    try {
      final response = await client
          .getUrl(
            Uri.parse(redirect).replace(
              queryParameters: {'state': read('state'), 'code': _secrets[2]},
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
      // A refused launch is only given up on through the flow timeout.
      const OidcPlatformSpecificOptions_Native(flowTimeoutSeconds: 1);

  @override
  Logger get logger => Logger('Oidc.Mock');
}

void main() {
  final records = <LogRecord>[];
  late StreamSubscription<LogRecord> subscription;
  late UrlLauncherPlatform originalLauncher;

  setUp(() {
    records.clear();
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen(records.add);
    originalLauncher = UrlLauncherPlatform.instance;
  });

  tearDown(() async {
    UrlLauncherPlatform.instance = originalLauncher;
    await subscription.cancel();
  });

  final redirectUri = Uri.parse('http://127.0.0.1:0/cb');

  Future<Object?> signIn(String endpoint) =>
      _Desktop().getAuthorizationResponse(
        OidcProviderMetadata.fromJson({'authorization_endpoint': endpoint}),
        OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: redirectUri,
          scope: const ['openid'],
          state: _secrets[0],
          nonce: _secrets[1],
          idTokenHint: _secrets[3],
          loginHint: _secrets[4],
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      );

  Future<Object?> signOut(String endpoint) => _Desktop().getEndSessionResponse(
        OidcProviderMetadata.fromJson({'end_session_endpoint': endpoint}),
        OidcEndSessionRequest(
          idTokenHint: _secrets[3],
          logoutHint: _secrets[4],
          state: _secrets[0],
          postLogoutRedirectUri: redirectUri,
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      );

  String logged() =>
      records.map((r) => '${r.message} ${r.error} ${r.object}').join('\n');

  void expectNoSecrets() {
    for (final secret in _secrets) {
      expect(logged(), isNot(contains(secret)));
    }
  }

  for (final (name, flow, desc) in [
    ('sign-in', signIn, 'authorization'),
    ('sign-out', signOut, 'end session'),
  ]) {
    const url = 'https://op.example.com/endpoint';
    for (final (mode, lines) in [
      (_Launch.opens, ['Launched the']),
      (_Launch.cannotTell, ['Might not be able to launch the', 'Launched the']),
      (_Launch.refuses, ['Failed to launch the']),
    ]) {
      test(
          '$name log lines, launcher ${mode.name} '
          '(launch error text not covered)', () async {
        UrlLauncherPlatform.instance = _FakeLauncher(mode);

        try {
          await flow(url);
        } on OidcException catch (_) {
          expect(mode, _Launch.refuses);
        }

        for (final line in lines) {
          expect(logged(), contains('$line $desc request url: $url'));
        }
        if (mode == _Launch.refuses) {
          // One line from launchAuthUrl, one from its caller.
          expect(
            records.where((r) => r.message.startsWith('Failed to launch')),
            hasLength(2),
          );
        }
        expectNoSecrets();
      });
    }

    test('$name launches a custom-scheme endpoint', () async {
      final launcher = _FakeLauncher(_Launch.opens);
      UrlLauncherPlatform.instance = launcher;

      await flow('com.example.op:/endpoint');

      expect(launcher.launched, hasLength(1));
      expect(logged(), contains('com.example.op:/endpoint'));
      expectNoSecrets();
    });

    test('$name launches an endpoint without a host', () async {
      final launcher = _FakeLauncher(_Launch.opens);
      UrlLauncherPlatform.instance = launcher;

      await flow('https:///endpoint');

      expect(launcher.launched, hasLength(1));
      expectNoSecrets();
    });
  }

  // A flow cannot get this far: it decodes the endpoint's query first and
  // throws there. `launchAuthUrl` is callable directly.
  test('a query that does not decode does not stop the launch', () async {
    final launcher = _FakeLauncher(_Launch.refuses);
    UrlLauncherPlatform.instance = launcher;

    for (final url in [
      'https://op.example.com/a?x=%FF&state=${_secrets[0]}',
      'endpoint?x=%FF',
      'a%3Ab?x=%FF',
    ]) {
      await _Desktop().launchAuthUrl(
        Uri.parse(url),
        logRequestDesc: 'authorization',
        platformOpts: const OidcPlatformSpecificOptions_Native(),
      );
    }

    expect(launcher.launched, hasLength(3));
    expectNoSecrets();
  });
}
