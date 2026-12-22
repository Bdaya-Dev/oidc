import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:oidc/oidc.dart';
import 'package:oidc_darwin/oidc_darwin.dart';

import 'browser.dart';

/// A `launchUrl` for the macOS loopback flow that opens each URL in the
/// CI-owned headless browser behind [devtools] (`PUT /json/new?<url>` on its
/// DevTools HTTP endpoint) instead of the default browser.
///
/// Tabs whose flow is long over are closed so a plan of ~50 logins doesn't
/// keep ~50 pages alive; the newest [keepTabs] stay open, which covers the
/// lifecycle suite's concurrent flows.
Future<bool> Function(Uri url) devtoolsLauncher(
  Uri devtools, {
  @visibleForTesting Dio? dio,
  int keepTabs = 8,
}) {
  final client =
      dio ??
      Dio(
        BaseOptions(
          baseUrl: devtools.toString(),
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
  final openTabs = <String>[];
  return (url) async {
    final res = await client.put<Map<String, dynamic>>(
      '/json/new?${Uri.encodeComponent(url.toString())}',
    );
    final id = res.data?['id'];
    if (id is String) {
      openTabs.add(id);
    }
    while (openTabs.length > keepTabs) {
      final old = openTabs.removeAt(0);
      try {
        await client.get<void>('/json/close/$old');
      } on DioException {
        // Already gone; nothing to close.
      }
    }
    return true;
  };
}

/// A host API that refuses to start `ASWebAuthenticationSession`.
///
/// Installed on macOS while sign-ins must go to the CI-owned browser: the
/// sheet would be handed to the machine's default browser, which on the
/// self-hosted Mac is the owner's personal one. Any flow that would reach it
/// fails at once and names the reason, rather than opening that browser.
@visibleForTesting
class NativeSheetForbiddenHostApi extends OidcAppleHostApi {
  /// Creates the guard.
  NativeSheetForbiddenHostApi();

  static Never _refuse(String what) => throw StateError(
    'conformance: $what would start ASWebAuthenticationSession, which opens '
    "the machine's default browser. This run uses the CI-owned browser "
    '(CONFORMANCE_BROWSER=$conformanceBrowser), so every flow must use the '
    'loopback navigation mode.',
  );

  @override
  Future<String?> authorizeApple(
    String url,
    String? redirectUri,
    String? callbackScheme,
    bool preferEphemeral,
    Map<String, Object?> options,
  ) async => _refuse('an authorization request');

  @override
  Future<String?> endSessionApple(
    String url,
    String? redirectUri,
    String? callbackScheme,
    bool preferEphemeral,
    Map<String, Object?> options,
  ) async => _refuse('an end-session request');

  @override
  Future<void> cancelApple() async {}
}

/// Checks, before any sign-in, that this run can't open the default browser.
///
/// On macOS with the CI-owned browser it installs [NativeSheetForbiddenHostApi],
/// asserts that [macosOptions] (the conformance managers' macOS options) select
/// the loopback mode with a `launchUrl`, and checks that the DevTools endpoint
/// answers. Anything else on macOS in CI is refused by
/// [ConformanceBrowser.parse] when [conformanceBrowser] is first read. Other
/// platforms are untouched.
Future<void> conformanceBrowserPreflight({
  required OidcNativeOptionsApple macosOptions,
}) async {
  if (kIsWeb || !Platform.isMacOS) {
    return;
  }
  final browser = conformanceBrowser;
  // ignore: avoid_print
  print('[conformance] macOS browser: $browser');
  if (!browser.usesDevtools) {
    return;
  }
  OidcPlatform.instance = OidcDarwin(hostApi: NativeSheetForbiddenHostApi());
  if (macosOptions.navigationMode !=
          OidcAppleNavigationMode.loopbackSystemBrowser ||
      macosOptions.launchUrl == null) {
    throw StateError(
      'conformance: CONFORMANCE_BROWSER=$browser but the macOS options use '
      'navigationMode=${macosOptions.navigationMode} '
      '(launchUrl ${macosOptions.launchUrl == null ? 'unset' : 'set'}); a '
      'sign-in would open the default browser.',
    );
  }
  final version = await Dio().get<Map<String, dynamic>>(
    browser.devtools!.resolve('/json/version').toString(),
  );
  // ignore: avoid_print
  print(
    '[conformance] CI-owned browser at ${browser.devtools}: '
    '${version.data?['Browser']}',
  );
}
