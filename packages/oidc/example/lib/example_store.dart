import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_example/host_os_stub.dart'
    if (dart.library.io) 'package:oidc_example/host_os_io.dart';

/// The store used by the example app and the conformance harness: always
/// [OidcDefaultStore.secure], so every platform the e2e suite runs on exercises
/// the secure path.
///
/// macOS is the one platform that needs a different key chain setting. The
/// hardened default uses the data protection keychain, which needs the app
/// signed with Keychain Sharing and a provisioning profile; the example is
/// built unsigned (CI, `flutter run`), so it uses the legacy keychain, which
/// needs neither. A signed production app should keep the default.
OidcDefaultStore createExampleStore() {
  final store = isMacOSHost
      ? OidcDefaultStore.secure(
          secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
            mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
          ),
        )
      : OidcDefaultStore.secure();
  debugPrint(
    'OIDC example store: OidcDefaultStore.secure() '
    '(secureStorage=${store.secureStorage.runtimeType}, '
    'macOSLegacyKeychain=$isMacOSHost)',
  );
  return store;
}
