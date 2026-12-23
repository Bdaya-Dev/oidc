import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// How this run's conformance sign-ins reach a browser on macOS.
///
/// Chosen by the `CONFORMANCE_BROWSER` dart-define:
///
/// * `native`: `ASWebAuthenticationSession`, the macOS default. Apple hands the
///   sheet to the machine's default browser when that browser supports it, so
///   CI uses this only where the default browser belongs to CI (hosted runners,
///   where it is Safari).
/// * `devtools:<http://127.0.0.1:port>`: the loopback flow
///   (`OidcAppleNavigationMode.loopbackSystemBrowser`), with each authorization
///   URL opened through the DevTools HTTP endpoint of a headless Chrome for
///   Testing that the CI step started with a throwaway profile. The default
///   browser is never involved. The self-hosted Mac uses this: its default
///   browser is the owner's.
///
/// Every other platform ignores the define and keeps its usual browser. On
/// macOS a CI run must choose explicitly; an empty value is only accepted
/// outside CI, where it means `native`.
final class ConformanceBrowser {
  const ConformanceBrowser._(this.devtools);

  /// The platform's own browser path.
  static const native = ConformanceBrowser._(null);

  /// The DevTools HTTP endpoint of the CI-owned browser, or null for [native].
  final Uri? devtools;

  /// Whether sign-ins go to the CI-owned browser through [devtools].
  bool get usesDevtools => devtools != null;

  /// Parses [value], the `CONFORMANCE_BROWSER` dart-define, for [platform]
  /// (`getPlatformName()`'s value). Throws [ArgumentError] for a value that
  /// can't be honoured, so a misconfigured run fails before its first login
  /// instead of falling back to the default browser.
  static ConformanceBrowser parse(
    String value, {
    required String platform,
    required bool ci,
  }) {
    if (platform != 'macos') {
      return native;
    }
    if (value == 'native' || (value.isEmpty && !ci)) {
      return native;
    }
    const prefix = 'devtools:';
    if (value.startsWith(prefix)) {
      final uri = Uri.tryParse(value.substring(prefix.length));
      final loopbackHosts = {'127.0.0.1', 'localhost', '::1'};
      if (uri == null ||
          !uri.isScheme('http') ||
          !loopbackHosts.contains(uri.host) ||
          !uri.hasPort) {
        throw ArgumentError.value(
          value,
          'CONFORMANCE_BROWSER',
          'devtools: needs an http loopback URL with a port, e.g. '
              'devtools:http://127.0.0.1:9333',
        );
      }
      return ConformanceBrowser._(uri);
    }
    throw ArgumentError.value(
      value,
      'CONFORMANCE_BROWSER',
      value.isEmpty
          ? 'a CI run on macOS must choose: "native" (the default browser '
                'opens the sign-in) or "devtools:<url>" (a CI-owned browser)'
          : 'expected "native" or "devtools:<url>"',
    );
  }

  @override
  String toString() => usesDevtools ? 'devtools:$devtools' : 'native';
}

/// The `CONFORMANCE_BROWSER` dart-define; see [ConformanceBrowser].
const conformanceBrowserDefine = String.fromEnvironment('CONFORMANCE_BROWSER');

/// This run's [ConformanceBrowser], from [conformanceBrowserDefine]. Reading it
/// throws on a value that can't be honoured.
final ConformanceBrowser conformanceBrowser = ConformanceBrowser.parse(
  conformanceBrowserDefine,
  platform: kIsWeb ? 'Web' : Platform.operatingSystem,
  ci: const bool.fromEnvironment('CI'),
);

/// Whether sign-ins on [platform] redirect to the loopback listener with
/// [browser]: always on linux and windows, and on macOS only when the
/// CI-owned browser is in use.
bool usesLoopbackRedirect(
  String platform, {
  required ConformanceBrowser browser,
}) =>
    platform == 'linux' ||
    platform == 'windows' ||
    (platform == 'macos' && browser.usesDevtools);
