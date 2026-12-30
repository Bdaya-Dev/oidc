// The loopback-stub tests of shared_chain_503.dart on macOS: an end-session,
// a sign-in and a refused sign-in round trip, additionalHeaderFields, cookies,
// a programmatic cancel, flowTimeoutSeconds and the ephemeral #503 chains, each
// through real ASWebAuthenticationSessions with their native events checked.
//
// The session opens the machine's default browser, so this file runs only
// where that browser is CI's own: the hosted macOS runners
// (CONFORMANCE_BROWSER=native, Safari). On the self-hosted Mac the default
// browser is the owner's, and macos_integration.yaml does not run this file
// there. Any other CONFORMANCE_BROWSER fails the run before a session opens.
// iOS runs the same tests through patrol_test/chain_503_test.dart.
import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'shared_chain_503.dart';

const _browser = String.fromEnvironment('CONFORMANCE_BROWSER');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS || _browser != 'native') {
    throw StateError(
      'native_stub_test.dart runs only on macOS with '
      'CONFORMANCE_BROWSER=native (got "$_browser" on '
      '${Platform.operatingSystem}): it opens the default browser.',
    );
  }
  void register(String name, Future<void> Function() body, Duration timeout) =>
      testWidgets(name, (_) => body(), timeout: Timeout(timeout));
  registerNativeStubTests(register);
  registerEphemeralChainTests(register);
}
