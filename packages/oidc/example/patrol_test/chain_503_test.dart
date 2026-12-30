// Patrol entrypoint for the #503 chain tests (end-session chained into
// authorize on real ASWebAuthenticationSession sheets) and the checks on
// their native events. Runs in the iOS CI job
// only: CHAIN_503=true is passed there. Everywhere else patrol_test/ is run
// (android, linux, windows, and the iOS heavy shard) the scenarios are NOT
// registered as skipped: the patrol desktop backend requests each test by name
// and waits 10 minutes for a result a skipped test never reports. One
// placeholder test passes at once instead (same pattern as
// desktop_shared_port_test.dart).
//
// CI runs the ephemeral sessions (prefersEphemeralWebBrowserSession = true).
// iOS shows the "<app> Wants to Use <host> to Sign In" consent alert only for
// non-ephemeral sessions, so the ephemeral rounds need no one to tap Continue
// and still cover the sheet present/dismiss race that #503 is about. The
// standard-session rounds stay behind CHAIN_STANDARD=true (see
// ../integration_test/shared_chain_503.dart). In the tests of
// registerSignInTapTests, Patrol taps that alert and the sheet's own button.
import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart' show Timeout;
import 'package:patrol_plus/patrol.dart';

import '../integration_test/shared_chain_503.dart';

const _enabled = bool.fromEnvironment('CHAIN_503');

/// iOS shows the consent alert from SpringBoard.
const _springboard = 'com.apple.springboard';

/// Runs the web page of the sheet.
const _safariViewService = 'com.apple.SafariViewService';

/// How long one app is searched for a button.
const _tapWait = Duration(seconds: 30);

/// Taps the first element labelled with one of [labels], searching [apps] one
/// after another (null is the app under test). Every app in the list must be
/// running: XCTest fails the whole test for a query on one that isn't.
Future<void> _tapLabel(
  PatrolIntegrationTester $,
  List<String> labels, {
  required List<String?> apps,
}) async {
  final ios = $.platform.ios;
  for (final app in apps) {
    final waited = Stopwatch()..start();
    do {
      for (final label in labels) {
        final selector = IOSSelector(label: label);
        final found = await ios.getNativeViews(selector, appId: app);
        if (found.roots.isEmpty) continue;
        await ios.tap(selector, appId: app);
        return;
      }
    } while (waited.elapsed < _tapWait);
  }
  final shown = <String>{};
  for (final app in apps) {
    for (final type in [IOSElementType.alert, IOSElementType.button]) {
      final views = await ios.getNativeViews(
        IOSSelector(elementType: type),
        appId: app,
      );
      shown.addAll([
        for (final v in views.roots)
          '${app ?? 'app'}/${type.name} "${v.label}" ${v.identifier}',
      ]);
    }
  }
  throw StateError(
    'nothing labelled ${labels.join(' or ')}; on screen: ${shown.join(', ')}',
  );
}

SignInUiTaps _taps(PatrolIntegrationTester $) => SignInUiTaps(
  continueAlert: () => _tapLabel($, ['Continue'], apps: [_springboard]),
  cancelAlert: () => _tapLabel($, ['Cancel'], apps: [_springboard]),
  cancelSheet: () => _tapLabel(
    $,
    ['Cancel', 'Close', 'Done'],
    apps: [null, _safariViewService],
  ),
);

void main() {
  if (!(_enabled && Platform.isIOS)) {
    patrolTest('#503 chain tests: not run on this platform or shard', (
      $,
    ) async {
      // Nothing to do: see the file comment.
    });
    return;
  }
  registerChain503Tests((name, body, timeout) {
    patrolTest(name, timeout: Timeout(timeout), ($) async => body());
  });
  registerSignInTapTests((name, body, timeout) {
    patrolTest(name, timeout: Timeout(timeout), ($) => body(_taps($)));
  });
}
