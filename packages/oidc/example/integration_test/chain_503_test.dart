// Repro/regression harness for Bdaya-Dev/oidc#503 (iOS only).
// Chains endSessionApple straight into authorizeApple against an in-process
// loopback stub that 302-redirects immediately to the custom scheme, so the
// ASWebAuthenticationSession completion handler fires while the previous
// SFAuthenticationViewController is still appearing/dismissing.
// FAIL (a call that never completes, reported as "hung") = bug present.
// Ephemeral sessions run unattended. Standard sessions (preferEphemeral=false,
// the configuration #503 was reported with) show the system consent alert before
// every flow, and nothing here taps it, so their chain rounds run only with
// --dart-define=CHAIN_STANDARD=true while someone taps Continue each time.
// _consentAlertTest covers standard sessions in unattended runs.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'shared_chain_503.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  registerChain503Tests(
    (name, body, timeout) =>
        testWidgets(name, (_) => body(), timeout: Timeout(timeout)),
  );
}
