// The takeover of what flutter_secure_storage left in the keychain, on a real
// iOS and macOS: a unit test has neither the plugin nor a keychain. Registered
// by both app_test entrypoints (patrol_test/ for iOS, integration_test/ for
// macOS). The conformance tests show that the app's own tokens are kept.
//
// shared_preferences comes with oidc_default_store, which has the key list there.
// ignore_for_file: depend_on_referenced_packages
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apple_foreign_item_stub.dart'
    if (dart.library.io) 'apple_foreign_item.dart';
import 'shared_registration.dart';

/// Whether this run tests the real keychain: only if it [isAsked] to with
/// `--dart-define=TEST_APPLE_KEYCHAIN=true`, as in CI.
///
/// On macOS that is the login keychain of the person who is logged in. So there
/// it also takes a [runner] of GitHub's, which is thrown away after the job. The
/// app reads that itself, so the define alone can't make it touch the keychain
/// of a self-hosted Mac or of a developer.
bool testsAppleKeychain({
  bool isAsked = const bool.fromEnvironment('TEST_APPLE_KEYCHAIN'),
  String? Function() runner = _runnerOfThisJob,
}) =>
    isAsked &&
    registersOidcDarwin &&
    (defaultTargetPlatform != TargetPlatform.macOS ||
        runner() == 'github-hosted');

String? _runnerOfThisJob() => Platform.environment['RUNNER_ENVIRONMENT'];

/// The test's name, as the iOS xcresult gate requires it.
const appleKeychainTest =
    'the store takes over what flutter_secure_storage left in the keychain';

/// Signs in the way 2.x did with a FlutterSecureStorage, one access level for
/// each value, then starts the store twice and signs out.
Future<void> expectPluginTokensTakenOver() async {
  // A new one in every run: the keychain outlives the app, and a session is
  // taken over only once.
  final prefix = 'keychain_test_${clock.now().microsecondsSinceEpoch}';
  const namespace = OidcStoreNamespace.secureTokens;
  final isMacOS = defaultTargetPlatform == TargetPlatform.macOS;
  final levels = {
    for (final level in KeychainAccessibility.values)
      level == KeychainAccessibility.unlocked
              ? OidcConstants_Store.currentToken
              : level.name:
          level,
  };
  final values = {for (final key in levels.keys) key: '{"$key": "ä"}'};

  FlutterSecureStorage plugin(String key) => FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: levels[key]),
    // The example app isn't signed for the other keychain of macOS.
    mOptions: MacOsOptions(
      accessibility: levels[key],
      usesDataProtectionKeychain: false,
    ),
  );
  Future<Map<String, String?>> inPlugin() async => {
    for (final key in values.keys)
      key: await plugin(key).read(key: '$prefix.${namespace.value}.$key'),
  };
  Future<OidcDefaultStore> start() async {
    final store = OidcDefaultStore(
      storagePrefix: prefix,
      macOsDataProtectionKeychain: !isMacOS,
    );
    await store.init();
    return store;
  }

  if (!isMacOS) {
    // The store looks through the names, and has to get past this one.
    addTearDown(addItemWithoutTextName(prefix));
  }
  await SharedPreferencesAsync().setStringList(
    '$prefix.keys.${namespace.value}',
    [...values.keys],
  );
  for (final MapEntry(:key, :value) in values.entries) {
    await plugin(
      key,
    ).write(key: '$prefix.${namespace.value}.$key', value: value);
  }
  expect(await inPlugin(), values);

  for (var run = 0; run < 2; run++) {
    final store = await start();
    expect(
      await store.getMany(namespace, keys: values.keys.toSet()),
      values,
      reason: 'start $run',
    );
    expect((await inPlugin()).values, everyElement(isNull));
  }

  final store = await start();
  await store.removeMany(namespace, keys: await store.getAllKeys(namespace));
  expect(
    await (await start()).getMany(namespace, keys: values.keys.toSet()),
    isEmpty,
  );
}
