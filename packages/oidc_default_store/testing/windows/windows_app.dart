import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// An app on this Windows machine: the real DPAPI, the real file system and the
/// real `flutter_secure_storage` plugin, in a temp folder instead of the app's
/// support folder. Only `shared_preferences` is in memory.
class WindowsApp {
  /// Points the plugins to a new temp folder until the test ends.
  WindowsApp() {
    TestWidgetsFlutterBinding.ensureInitialized();
    PathProviderPlatform.instance = _TempFolder(folder.path);
    FlutterSecureStoragePlatform.instance = FlutterSecureStorageWindows();
    // The entries that the plugin kept in the Credential Manager long ago.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferences.setMockInitialValues({});
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      folder.deleteSync(recursive: true);
    });
  }

  /// Stands in for the app's support folder.
  final Directory folder = Directory.systemTemp.createTempSync('oidc_windows');

  final FaultyPrefs prefs = FaultyPrefs();

  /// The file of the store.
  late final File tokenFile = File('${folder.path}\\oidc_default_store.dat');

  /// The file of `flutter_secure_storage`.
  late final File pluginFile = File(
    '${folder.path}\\flutter_secure_storage.dat',
  );

  /// The store at the next start of the app: the default one, or one that uses
  /// the plugin because the app passes a [storage].
  Future<OidcDefaultStore> start({
    String prefix = 'oidc',
    FlutterSecureStorage? storage,
  }) async {
    final store = OidcDefaultStore(
      storagePrefix: prefix,
      secureStorageInstance: storage,
    )..testUsesWindowsTokenFile = true;
    await store.init();
    return store;
  }
}

/// `shared_preferences` in memory.
base class FaultyPrefs extends InMemorySharedPreferencesAsync {
  FaultyPrefs() : super.empty();

  /// Whether the file can't be parsed.
  bool damaged = false;

  /// Whether the app is stopped right after the next key list is written.
  bool stopsAfterList = false;

  /// How many removals still work, or `null` if all do.
  int? removalsLeft;

  /// What another copy of the app does right after a string is read, once
  /// [readsBefore] more of them have been.
  Future<void> Function()? afterRead;
  int readsBefore = 0;

  void _check() {
    if (damaged) {
      throw const FormatException('Unexpected character');
    }
  }

  // SharedPreferencesAsync.remove() ends up here.
  @override
  Future<bool> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) {
    if (removalsLeft case final left?) {
      if (left == 0) {
        throw PlatformException(code: 'io', message: 'read-only');
      }
      removalsLeft = left - 1;
    }
    return super.clear(parameters, options);
  }

  @override
  Future<String?> getString(
    String key,
    SharedPreferencesOptions options,
  ) async {
    _check();
    final result = await super.getString(key, options);
    if (afterRead case final other? when readsBefore-- == 0) {
      afterRead = null;
      await other();
    }
    return result;
  }

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) {
    _check();
    return super.getStringList(key, options);
  }

  @override
  Future<bool> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) async {
    final result = await super.setStringList(key, value, options);
    if (stopsAfterList) {
      stopsAfterList = false;
      throw const ProcessException('app', [], 'stopped');
    }
    return result;
  }
}

class _TempFolder extends PathProviderWindows {
  _TempFolder(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
