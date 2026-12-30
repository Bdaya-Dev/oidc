import 'package:flutter/foundation.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_example/host_os_stub.dart'
    if (dart.library.io) 'package:oidc_example/host_os_io.dart';

/// The app has one, so that a new manager finds what an earlier one stored.
final _memoryStore = OidcMemoryStore();

/// The store used by the example app and the conformance harness: always the
/// default (secure) [OidcDefaultStore], so every platform the e2e suite runs on
/// exercises the secure path.
///
/// macOS is the one platform that needs a different key chain setting. The
/// hardened default uses the data protection keychain, which needs the app
/// signed with Keychain Sharing and a provisioning profile; the example is
/// built unsigned (CI, `flutter run`), so it uses the legacy keychain, which
/// needs neither. A signed production app should keep the default.
///
/// The one exception is `--dart-define=EXAMPLE_STORE=memory`: on a self-hosted
/// Mac, CI must not write to the keychain of the person who owns it.
OidcStore createExampleStore({
  @visibleForTesting
  String choice = const String.fromEnvironment('EXAMPLE_STORE'),
}) {
  if (choice == 'memory') {
    debugPrint('OIDC example store: OidcMemoryStore()');
    return _memoryStore;
  }
  if (choice.isNotEmpty) {
    throw ArgumentError.value(
      choice,
      'EXAMPLE_STORE',
      'must be memory or unset',
    );
  }
  final store = isMacOSHost
      ? OidcDefaultStore(
          secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
            mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
          ),
        )
      : OidcDefaultStore();
  debugPrint(
    'OIDC example store: OidcDefaultStore() '
    '(secureStorage=${store.secureStorage.runtimeType}, '
    'macOSLegacyKeychain=$isMacOSHost)',
  );
  return store;
}
