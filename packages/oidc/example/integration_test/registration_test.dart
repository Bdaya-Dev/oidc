// The registration check of shared_registration.dart on its own, for the macOS
// build with CocoaPods only (.github/workflows/macos_integration.yaml): the
// app must start with the plugins from their podspecs, and the registrant must
// make OidcDarwin the OidcPlatform. It opens no browser and no store.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

import 'shared_registration.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final registered = OidcPlatform.instance;
  if (!registersOidcDarwin) {
    throw StateError('registration_test.dart is for iOS and macOS only.');
  }
  testWidgets(oidcDarwinRegistrationTest, (_) async {
    expectOidcDarwinRegistered(registered);
  });
}
