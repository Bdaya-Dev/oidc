// The registration check from the oidc_darwin verification checklist: on iOS
// and macOS, the plugin registrant that Flutter generates must make
// OidcDarwin the OidcPlatform. Registered by both app_test entrypoints
// (patrol_test/ for iOS, integration_test/ for macOS) on Apple platforms only.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// Whether this platform's endorsed implementation is oidc_darwin.
bool get registersOidcDarwin =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// The test's name, as the iOS xcresult gate requires it.
const oidcDarwinRegistrationTest = 'oidc_darwin is the registered OidcPlatform';

/// Fails unless [registered] is an `OidcDarwin`, told by its type's name: an
/// import of oidc_darwin here would compile it into every platform's harness,
/// and CI would then run them all for a change to it (tool/ci/job_select.py).
/// Pass the instance read at the
/// top of `main()`: later code may replace it (on the self-hosted Mac the
/// conformance preflight installs an OidcDarwin of its own), and that one
/// would pass this check whatever the registrant did.
void expectOidcDarwinRegistered(OidcPlatform registered) => expect(
  // ignore: no_runtimetype_tostring
  registered.runtimeType.toString(),
  'OidcDarwin',
  reason:
      'the generated plugin registrant did not make OidcDarwin the '
      'OidcPlatform on ${defaultTargetPlatform.name}',
);
