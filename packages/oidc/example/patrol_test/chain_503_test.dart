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
// ../integration_test/shared_chain_503.dart).
import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart' show Timeout;
import 'package:patrol_plus/patrol.dart';

import '../integration_test/platform_semantics.dart';
import '../integration_test/shared_chain_503.dart';

const _enabled = bool.fromEnvironment('CHAIN_503');

void main() {
  guardPlatformSemantics();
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
}
