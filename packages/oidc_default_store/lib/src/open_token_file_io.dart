import 'dart:io' show Platform;

import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'android_token_file.dart';
import 'apple_token_file.dart';
import 'linux_token_file.dart';
import 'memory_token_file.dart';
import 'token_file.dart';
import 'windows_token_file.dart';

/// The place where the default store keeps the tokens of this app.
///
/// Goes by the real operating system, not by `defaultTargetPlatform`, which a
/// debug build can override. An integration test runs the real app, so only unit
/// and widget tests get the place in memory.
TokenFile openTokenFile({required bool macOsDataProtectionKeychain}) {
  TokenFile? inTest;
  // Only in an assert, so that nothing can switch a release build to it.
  assert(() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      Logger('Oidc.DefaultStore').info(
        'OidcDefaultStore: `flutter test` has no secure storage, so this store '
        'keeps its tokens in memory. OidcMemoryStore does that for all values.',
      );
      inTest = MemoryTokenFile();
    }
    return true;
  }(), '');
  return inTest ??
      switch (Platform.operatingSystem) {
        'android' => openAndroidTokenFile(),
        'ios' => openAppleTokenFile(dataProtectionKeychain: true),
        'macos' => openAppleTokenFile(
          dataProtectionKeychain: macOsDataProtectionKeychain,
        ),
        'linux' => openLinuxTokenFile(),
        'windows' => openWindowsTokenFile(),
        final other => throw UnsupportedError('No secure storage on $other.'),
      };
}

/// The tokens on Windows, in the app's support folder.
TokenFile openWindowsTokenFile() =>
    WindowsTokenFile(() async => (await getApplicationSupportDirectory()).path);
