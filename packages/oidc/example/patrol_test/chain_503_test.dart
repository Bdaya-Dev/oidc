// Patrol entrypoint for the #503 chain tests (end-session chained into
// authorize on real ASWebAuthenticationSession sheets). Runs in the iOS CI job
// only: CHAIN_503=true is passed there, and everywhere else patrol_test/ is
// executed (android, linux, windows) the tests are skipped because the plugin
// under test is the Darwin one.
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

import '../integration_test/shared_chain_503.dart';

const _enabled = bool.fromEnvironment('CHAIN_503');

void main() {
  registerChain503Tests((name, body, timeout) {
    patrolTest(
      name,
      skip: !(_enabled && Platform.isIOS),
      timeout: Timeout(timeout),
      ($) async => body(),
    );
  });
}
