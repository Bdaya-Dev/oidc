// integration_test (testWidgets) entrypoint for the shared loopback port
// scenarios on macOS, where they run against the opt-in
// `OidcAppleNavigationMode.loopbackSystemBrowser`. linux and windows run the
// same scenarios through Patrol (../patrol_test/desktop_shared_port_test.dart).

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'conformance/macos_browser_guard.dart';
import 'conformance/manager.dart';
import 'desktop_shared_port_e2e.dart';
import 'helpers.dart';
import 'shared_e2e.dart' show ensureLoggingConfigured, oidcConformanceToken;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  ensureLoggingConfigured();

  final run = canRunDesktopSharedPort(
    platformName: getPlatformName(),
    token: oidcConformanceToken,
  );

  group('Desktop shared loopback port', () {
    // Before any sign-in: on macOS, refuse anything that would open the
    // machine's default browser when this run uses the CI-owned one.
    setUpAll(
      () => conformanceBrowserPreflight(
        macosOptions: conformancePlatformOptions.macos,
      ),
    );
    if (!run) {
      testWidgets('not run without a conformance token', (tester) async {});
      return;
    }
    for (final scenario in DesktopSharedPortScenario.values) {
      testWidgets(
        scenario.title,
        (tester) async => runDesktopSharedPortScenario(scenario),
        timeout: const Timeout(Duration(minutes: 5)),
      );
    }
  });
}
