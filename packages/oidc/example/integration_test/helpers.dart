import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:oidc_example/web_redirect_uri.dart';

import 'conformance/browser.dart';

/// The redirect URI this platform's conformance runs register.
///
/// [needsSessionState] is for the runs whose plan computes `session_state`
/// (the logout plans and the lifecycle suite); see
/// [nativeConformanceRedirectUri].
Uri getPlatformRedirectUri({bool needsSessionState = false}) {
  return kIsWeb
      // this url must be an actual html page.
      // see the file in /web/redirect.html for an example.
      //
      // Derived from the origin the app is actually served from, via the same
      // function app_state.dart uses. This is what gets registered with the
      // conformance test plan, so a hardcoded origin here would register a
      // redirect_uri the app does not send the moment it is served anywhere
      // else -- and OIDC Registration section 2 requires it to be served
      // somewhere else: https, and not localhost, for the implicit and hybrid
      // flows.
      ? harnessWebRedirectUri(base: Uri.base)
      : nativeConformanceRedirectUri(
          getPlatformName(),
          browser: conformanceBrowser,
          needsSessionState: needsSessionState,
        );
}

/// The private-use URI scheme the example app registers for redirects.
const conformanceRedirectScheme = 'com.bdayadev.oidc.example';

/// The redirect URI the conformance plans register for [platform] (any
/// non-web `getPlatformName()` value) with [browser].
///
/// On android, ios and macOS (native sheet) this is the RFC 8252 section 7.1
/// private-use form, `com.bdayadev.oidc.example:/oauth2redirect`, with no
/// authority. With [needsSessionState] it gains one:
/// `com.bdayadev.oidc.example://oidc-conformance/oauth2redirect`. The
/// conformance suite computes `session_state` for every logout plan from the
/// redirect's origin, `scheme://host` (GenerateSessionState), and fails before
/// redirecting when there is no host. The app registers, and
/// ASWebAuthenticationSession and Custom Tabs match, the scheme only, so the
/// same app receives both forms. Only these runs use it: RFC 8252's form stays
/// the recommendation for real apps, and every login plan keeps it.
Uri nativeConformanceRedirectUri(
  String platform, {
  required ConformanceBrowser browser,
  bool needsSessionState = false,
}) {
  if (usesLoopbackRedirect(platform, browser: browser)) {
    // using a fixed port the plan registers; the loopback listener binds it.
    return Uri.parse('http://localhost:22434');
  }
  if (platform == 'ios' || platform == 'macos' || platform == 'android') {
    // scheme: reverse domain name notation of your package name.
    // path: anything.
    return needsSessionState
        ? Uri.parse(
            '$conformanceRedirectScheme://oidc-conformance/oauth2redirect',
          )
        : Uri.parse('$conformanceRedirectScheme:/oauth2redirect');
  }
  return Uri();
}

/// The `frontchannel_logout_uri` registered with the conformance test plan.
///
/// Platform-branched for the same reason [getPlatformRedirectUri] is: only web
/// has an http(s) origin to derive from. `Uri.base` is a `file://` URI on every
/// other platform, and deriving a web URI from it throws before any test runs.
///
/// The non-web value is the fixed literal this harness has always sent. Front-
/// channel logout needs a browser-reachable page, which a private-use scheme
/// cannot provide, so there is no per-platform value to compute -- the logout
/// profiles that depend on it are gated out on those platforms anyway.
Uri getPlatformFrontChannelLogoutUri() => kIsWeb
    ? webFrontChannelLogoutUri(base: Uri.base)
    : Uri.parse(
        'http://localhost:22433/redirect.html?requestType=front-channel-logout',
      );

String getPlatformName() {
  return kIsWeb
      ? 'Web'
      : Platform.isAndroid
      ? 'android'
      : Platform.isIOS
      ? 'ios'
      : Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
      ? 'windows'
      : Platform.isLinux
      ? 'linux'
      : Platform.isFuchsia
      ? 'fuchsia'
      : Platform.operatingSystem;
}
