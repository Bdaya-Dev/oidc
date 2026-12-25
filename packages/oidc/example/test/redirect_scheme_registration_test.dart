@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/conformance/browser.dart';
import '../integration_test/helpers.dart';

// The logout plans and the lifecycle suite register a redirect with an
// authority (`<scheme>://oidc-conformance/oauth2redirect`) so the conformance
// suite can compute session_state. That only reaches the app if every place
// the app claims redirects matches on the scheme alone. These tests pin that:
// a host or path added to any registration would make the authority-bearing
// redirect stop reaching the app (or the plain one, used by every login plan).
void main() {
  final redirect = nativeConformanceRedirectUri(
    'ios',
    browser: ConformanceBrowser.native,
  );
  final logoutRedirect = nativeConformanceRedirectUri(
    'ios',
    browser: ConformanceBrowser.native,
    needsSessionState: true,
  );

  test('the plain and the logout redirect share one scheme', () {
    expect(logoutRedirect.scheme, redirect.scheme);
    expect(redirect.scheme, 'com.bdayadev.oidc.example');
  });

  // Regular expressions rather than an XML parser, to avoid a dependency for
  // two small, Xcode- and Gradle-generated shapes. Each helper fails loudly
  // when the shape is not what it expects.
  List<List<String>> plistUrlSchemes(String path) {
    final text = File(path).readAsStringSync();
    final keys = RegExp('<key>CFBundleURLSchemes</key>').allMatches(text);
    final arrays = RegExp(
      r'<key>CFBundleURLSchemes</key>\s*<array>(.*?)</array>',
      dotAll: true,
    ).allMatches(text).toList();
    expect(arrays.length, keys.length, reason: '$path: unexpected shape');
    return [
      for (final a in arrays)
        [
          for (final m in RegExp(
            r'<string>\s*([^<]*?)\s*</string>',
          ).allMatches(a.group(1)!))
            m.group(1)!,
        ],
    ];
  }

  test('macOS registers the scheme alone (CFBundleURLSchemes)', () {
    final schemes = plistUrlSchemes('macos/Runner/Info.plist');
    expect(schemes, [
      [redirect.scheme],
    ]);
  });

  test('iOS registers no URL scheme: ASWebAuthenticationSession matches '
      'callbackURLScheme without one', () {
    expect(plistUrlSchemes('ios/Runner/Info.plist'), isEmpty);
  });

  test('Android supplies the scheme alone to the plugin', () {
    final gradle = File('android/app/build.gradle').readAsStringSync();
    final placeholder = RegExp(
      r"""manifestPlaceholders\s*\+=\s*\[\s*'oidcRedirectScheme'\s*:\s*'([^']*)'\s*\]""",
    ).allMatches(gradle).map((m) => m.group(1)).toList();
    expect(placeholder, [redirect.scheme]);
  });

  test("oidc_android's redirect activity filters on the scheme alone", () {
    final manifest = File(
      '../../oidc_android/android/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final activity = RegExp(
      r'<activity\s[^>]*android:name="com\.bdayadev\.oidc\.OidcRedirectActivity"'
      r'.*?</activity>',
      dotAll: true,
    ).allMatches(manifest).toList();
    expect(activity, hasLength(1));
    final data = RegExp(
      r'<data\s([^>]*?)/?>',
    ).allMatches(activity.single.group(0)!).toList();
    expect(data, hasLength(1));
    final attrs = RegExp(
      r'([\w:]+)\s*=\s*"([^"]*)"',
    ).allMatches(data.single.group(1)!).map((m) => (m.group(1), m.group(2)));
    expect(attrs.toList(), [('android:scheme', r'${oidcRedirectScheme}')]);
  });

  test('the example app adds no intent filter of its own for the scheme', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, isNot(contains('android:scheme="${redirect.scheme}"')));
  });
}
