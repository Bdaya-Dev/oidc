// When integration_test/shared_apple_keychain.dart may touch a real keychain.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/shared_apple_keychain.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('the login keychain of a Mac is only tested on a runner of GitHub, and '
      'only if the run asks for it', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    for (final (isAsked, runner, expected) in [
      (true, 'github-hosted', true),
      (true, 'self-hosted', false),
      // Started by hand.
      (true, null, false),
      (false, 'github-hosted', false),
    ]) {
      expect(
        testsAppleKeychain(isAsked: isAsked, runner: () => runner),
        expected,
        reason: '$isAsked, $runner',
      );
    }
    expect(testsAppleKeychain(runner: () => 'github-hosted'), isFalse);
  });

  test('the keychain of iOS is only tested if the run asks for it', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(testsAppleKeychain(), isFalse);
    expect(testsAppleKeychain(isAsked: true), isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(testsAppleKeychain(isAsked: true), isFalse);
  });
}
