@TestOn('vm')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../integration_test/conformance/api.dart';
import '../integration_test/conformance/browser.dart';
import '../integration_test/conformance/devtools_browser.dart';
import '../integration_test/conformance/lifecycle.dart';
import '../integration_test/conformance/macos_browser_guard.dart';
import '../integration_test/conformance/manager.dart';
import '../integration_test/helpers.dart';

/// Records the requests a [Dio] makes and answers each `/json/new` with a
/// fresh tab id, like Chrome's DevTools HTTP endpoint.
class _DevtoolsStub implements HttpClientAdapter {
  final requests = <String>[];
  var _next = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add('${options.method} ${options.uri}');
    final body = options.uri.path == '/json/new'
        ? jsonEncode({'id': 'tab${_next++}'})
        : '';
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final devtools = ConformanceBrowser.parse(
    'devtools:http://127.0.0.1:9333',
    platform: 'macos',
    ci: true,
  );

  group('ConformanceBrowser.parse', () {
    test('a CI run on macOS must choose; an empty value is refused', () {
      expect(
        () => ConformanceBrowser.parse('', platform: 'macos', ci: true),
        throwsArgumentError,
      );
    });

    test('outside CI an empty value means the native sheet', () {
      expect(
        ConformanceBrowser.parse('', platform: 'macos', ci: false),
        ConformanceBrowser.native,
      );
    });

    test('native and devtools:<loopback url> are accepted on macOS', () {
      expect(
        ConformanceBrowser.parse('native', platform: 'macos', ci: true),
        ConformanceBrowser.native,
      );
      expect(devtools.usesDevtools, isTrue);
      expect(devtools.devtools, Uri.parse('http://127.0.0.1:9333'));
    });

    test('a devtools endpoint off loopback, without a port, or not http is '
        'refused', () {
      for (final bad in [
        'devtools:http://example.com:9333',
        'devtools:http://127.0.0.1',
        'devtools:https://127.0.0.1:9333',
        'devtools:',
        'chrome',
      ]) {
        expect(
          () => ConformanceBrowser.parse(bad, platform: 'macos', ci: true),
          throwsArgumentError,
          reason: bad,
        );
      }
    });

    test('every other platform ignores the define', () {
      for (final p in ['linux', 'windows', 'ios', 'android', 'Web']) {
        for (final v in ['', 'devtools:http://127.0.0.1:9333', 'junk']) {
          expect(
            ConformanceBrowser.parse(v, platform: p, ci: true),
            ConformanceBrowser.native,
            reason: '$p / $v',
          );
        }
      }
    });
  });

  group('the mode the harness picks', () {
    test('loopback on linux and windows always, on macOS only with the '
        'CI-owned browser', () {
      for (final b in [ConformanceBrowser.native, devtools]) {
        expect(usesLoopbackRedirect('linux', browser: b), isTrue);
        expect(usesLoopbackRedirect('windows', browser: b), isTrue);
        expect(usesLoopbackRedirect('ios', browser: b), isFalse);
        expect(usesLoopbackRedirect('android', browser: b), isFalse);
        expect(usesLoopbackRedirect('Web', browser: b), isFalse);
      }
      expect(
        usesLoopbackRedirect('macos', browser: ConformanceBrowser.native),
        isFalse,
      );
      expect(usesLoopbackRedirect('macos', browser: devtools), isTrue);
    });

    test('macOS registers the loopback redirect only with the CI-owned '
        'browser', () {
      expect(
        nativeConformanceRedirectUri('macos', browser: devtools),
        Uri.parse('http://localhost:22434'),
      );
      expect(
        nativeConformanceRedirectUri(
          'macos',
          browser: ConformanceBrowser.native,
        ),
        Uri.parse('com.bdayadev.oidc.example:/oauth2redirect'),
      );
      expect(
        nativeConformanceRedirectUri(
          'linux',
          browser: ConformanceBrowser.native,
        ),
        Uri.parse('http://localhost:22434'),
      );
    });

    test('the logout plans keep the scheme and path but add an authority, '
        'so the suite can compute session_state', () {
      const withAuthority =
          'com.bdayadev.oidc.example://oidc-conformance/oauth2redirect';
      for (final p in ['ios', 'android', 'macos']) {
        final plain = nativeConformanceRedirectUri(
          p,
          browser: ConformanceBrowser.native,
        );
        final logout = nativeConformanceRedirectUri(
          p,
          browser: ConformanceBrowser.native,
          needsSessionState: true,
        );
        expect(logout, Uri.parse(withAuthority), reason: p);
        // Same scheme and path, so the redirect still reaches the app: each
        // platform's capture matches the scheme, and Android also checks the
        // host the flow's redirect URI names. The declared registrations are
        // checked in redirect_scheme_registration_test.dart.
        expect(logout.scheme, plain.scheme, reason: p);
        expect(logout.path, plain.path, reason: p);
        expect(plain.host, isEmpty, reason: p);
        expect(logout.host, 'oidc-conformance', reason: p);
      }
      // Loopback redirects already have a host; nothing changes there.
      for (final (p, b) in [
        ('linux', ConformanceBrowser.native),
        ('windows', ConformanceBrowser.native),
        ('macos', devtools),
      ]) {
        expect(
          nativeConformanceRedirectUri(p, browser: b, needsSessionState: true),
          nativeConformanceRedirectUri(p, browser: b),
          reason: p,
        );
      }
    });

    test('the CI-owned browser selects the loopback mode with a launchUrl, so '
        'no macOS sign-in can reach the default browser', () {
      final options = conformancePlatformOptionsFor(devtools).macos;
      expect(
        options.navigationMode,
        OidcAppleNavigationMode.loopbackSystemBrowser,
      );
      expect(options.launchUrl, isNotNull);
      expect(options.flowTimeoutSeconds, desktopConformanceFlowTimeoutSeconds);

      final lifecycle = conformanceOptionsWithFlowTimeout(
        8,
        browser: devtools,
      ).macos;
      expect(
        lifecycle.navigationMode,
        OidcAppleNavigationMode.loopbackSystemBrowser,
      );
      expect(lifecycle.launchUrl, isNotNull);
      expect(lifecycle.flowTimeoutSeconds, 8);
    });

    test('the native sheet keeps ASWebAuthenticationSession', () {
      final options = conformancePlatformOptionsFor(
        ConformanceBrowser.native,
      ).macos;
      expect(
        options.navigationMode,
        isNot(OidcAppleNavigationMode.loopbackSystemBrowser),
      );
      expect(options.launchUrl, isNull);
      expect(options.prefersEphemeralWebBrowserSession, isTrue);
      expect(options.flowTimeoutSeconds, 30);
    });

    test('lifecycle and logout expectations follow the mode on macOS', () {
      expect(
        platformHasNativeFlowQueue('macos', browser: ConformanceBrowser.native),
        isTrue,
      );
      expect(platformHasNativeFlowQueue('macos', browser: devtools), isFalse);
      expect(platformCancelsRunningFlow('macos', browser: devtools), isTrue);
      expect(
        expectedLogoutStateOutcome(
          'oidcc-client-test-rp-init-logout-other-state',
          platform: 'macos',
        ),
        expectedLogoutStateOutcome(
          'oidcc-client-test-rp-init-logout-other-state',
          platform: 'linux',
        ),
      );
      expect(
        expectedLogoutStateOutcome(
          'oidcc-client-test-rp-init-logout-other-state',
          platform: 'macos',
        ),
        LogoutStateOutcome.stateMismatch,
      );
    });
  });

  group('devtoolsLauncher', () {
    test('opens each URL in a new tab of the CI-owned browser, query and '
        'fragment intact, and closes the oldest beyond keepTabs', () async {
      final stub = _DevtoolsStub();
      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9333'))
        ..httpClientAdapter = stub;
      final launch = devtoolsLauncher(
        Uri.parse('http://127.0.0.1:9333'),
        dio: dio,
        keepTabs: 2,
      );
      final url = Uri.parse(
        'https://op.example/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A22434'
        '&state=a%2Fb#frag',
      );
      for (var i = 0; i < 3; i++) {
        expect(await launch(url), isTrue);
      }
      final puts = stub.requests.where((r) => r.startsWith('PUT ')).toList();
      expect(puts, hasLength(3));
      final sent = Uri.parse(puts.first.substring(4));
      expect(sent.path, '/json/new');
      expect(Uri.decodeComponent(sent.query), url.toString());
      expect(
        stub.requests,
        contains('GET http://127.0.0.1:9333/json/close/tab0'),
      );
      expect(
        stub.requests.where((r) => r.contains('/json/close/')),
        hasLength(1),
      );
    });
  });

  group('conformanceBrowserPreflight', () {
    late OidcPlatform savedPlatform;
    late UrlLauncherPlatform savedLauncher;
    setUp(() {
      savedPlatform = OidcPlatform.instance;
      savedLauncher = UrlLauncherPlatform.instance;
    });
    tearDown(() {
      OidcPlatform.instance = savedPlatform;
      UrlLauncherPlatform.instance = savedLauncher;
    });

    final loopback = conformancePlatformOptionsFor(devtools).macos;
    Future<Map<String, dynamic>?> fakeVersion(Uri url) async {
      expect(url, Uri.parse('http://127.0.0.1:9333/json/version'));
      return {'Browser': 'Chrome/159.0.8154.112'};
    }

    test(
      'installs both default-browser guards before the first sign-in',
      () async {
        await conformanceBrowserPreflight(
          macosOptions: loopback,
          isMacOS: true,
          browser: devtools,
          fetchVersion: fakeVersion,
        );
        expect(
          UrlLauncherPlatform.instance,
          isA<DefaultBrowserForbiddenUrlLauncher>(),
        );
        await expectLater(
          UrlLauncherPlatform.instance.canLaunch('https://op.example'),
          throwsStateError,
        );
        await expectLater(
          UrlLauncherPlatform.instance.launchUrl(
            'https://op.example',
            const LaunchOptions(),
          ),
          throwsStateError,
        );
        // The installed platform refuses the native sheet: an end-session that
        // would open ASWebAuthenticationSession fails instead.
        await expectLater(
          OidcPlatform.instance.getEndSessionResponse(
            OidcProviderMetadata.fromJson(const {
              'issuer': 'https://op.example',
              'end_session_endpoint': 'https://op.example/end',
            }),
            OidcEndSessionRequest(
              postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
            ),
            const OidcPlatformSpecificOptions(),
            const {},
          ),
          throwsStateError,
        );
      },
    );

    test('refuses loopback options without a launchUrl, which would fall back '
        'to url_launcher', () async {
      await expectLater(
        conformanceBrowserPreflight(
          macosOptions: const OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
          ),
          isMacOS: true,
          browser: devtools,
          fetchVersion: fakeVersion,
        ),
        throwsStateError,
      );
    });

    test(
      'refuses native-sheet options while the CI-owned browser is in use',
      () async {
        await expectLater(
          conformanceBrowserPreflight(
            macosOptions: conformancePlatformOptionsFor(
              ConformanceBrowser.native,
            ).macos,
            isMacOS: true,
            browser: devtools,
            fetchVersion: fakeVersion,
          ),
          throwsStateError,
        );
      },
    );

    test('changes nothing off macOS or with the native sheet', () async {
      for (final (isMacOS, browser) in [
        (false, devtools),
        (true, ConformanceBrowser.native),
      ]) {
        await conformanceBrowserPreflight(
          macosOptions: loopback,
          isMacOS: isMacOS,
          browser: browser,
          fetchVersion: (_) async => fail('must not contact a browser'),
        );
        expect(UrlLauncherPlatform.instance, same(savedLauncher));
        expect(OidcPlatform.instance, same(savedPlatform));
      }
    });
  });

  test('the guard refuses ASWebAuthenticationSession', () async {
    final guard = NativeSheetForbiddenHostApi();
    await expectLater(
      guard.authorizeApple('https://op.example', null, null, true, const {}),
      throwsStateError,
    );
    await expectLater(
      guard.endSessionApple('https://op.example', null, null, true, const {}),
      throwsStateError,
    );
  });
}
