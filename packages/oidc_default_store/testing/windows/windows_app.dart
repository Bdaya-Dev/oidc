import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/open_token_file_io.dart';
import 'package:oidc_default_store/src/windows_token_file.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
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
    SharedPreferencesStorePlatform.instance = _LegacyPrefs(prefs);
    SharedPreferences.resetStatic();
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
  /// a [storage] of the app.
  Future<OidcDefaultStore> start({
    String prefix = 'oidc',
    OidcSecureStorage? storage,
  }) async {
    SharedPreferences.resetStatic();
    WindowsTokenFile.removedInThisRun.clear();
    final store = OidcDefaultStore(
      storagePrefix: prefix,
      secureStorageInstance: storage,
    )..testTokenFile = openWindowsTokenFile();
    await store.init();
    return store;
  }
}

/// How an app keeps using the plugin.
class PluginStorage implements OidcSecureStorage {
  const PluginStorage();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String name) => _storage.read(key: name);

  @override
  Future<void> write(String name, String value) =>
      _storage.write(key: name, value: value);

  @override
  Future<void> delete(String name) => _storage.delete(key: name);
}

/// `shared_preferences` in memory.
base class FaultyPrefs extends InMemorySharedPreferencesAsync {
  FaultyPrefs() : super.empty();

  /// Whether the file can't be parsed.
  bool damaged = false;

  /// Whether the app is stopped right after the next key list is written.
  bool stopsAfterList = false;

  /// Whether strings can't be stored, or bools. The only bool is the mark that
  /// the values of the older API are copied.
  bool refusesStrings = false;
  bool refusesBools = false;

  /// Whether the older API can't read its values.
  bool olderIsUnreadable = false;

  /// How many removals still work, or `null` if all do.
  int? removalsLeft;

  /// What another copy of the app does right after a string is read, once
  /// [readsBefore] more of them have been.
  Future<void> Function()? afterRead;
  int readsBefore = 0;

  /// What another call does right after the next key list is read.
  Future<void> Function()? afterList;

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
  ) async {
    _check();
    final result = await super.getStringList(key, options);
    if (afterList case final other?) {
      afterList = null;
      await other();
    }
    return result;
  }

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async => refusesStrings
      ? throw PlatformException(code: 'io', message: 'read-only')
      : await super.setString(key, value, options);

  @override
  Future<bool> setBool(
    String key,
    bool value,
    SharedPreferencesOptions options,
  ) async => refusesBools
      ? throw PlatformException(code: 'io', message: 'read-only')
      : await super.setBool(key, value, options);

  @override
  Future<bool> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) async {
    final result = await super.setStringList(key, value, options);
    if (stopsAfterList && key.contains('.keys.')) {
      stopsAfterList = false;
      throw const ProcessException('app', [], 'stopped');
    }
    return result;
  }
}

/// The older API of `shared_preferences`. On Windows it has the same file.
class _LegacyPrefs extends SharedPreferencesStorePlatform {
  _LegacyPrefs(this.prefs);

  final FaultyPrefs prefs;

  static const _options = SharedPreferencesOptions();

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: 'flutter.')),
  );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    if (prefs.olderIsUnreadable) {
      throw PlatformException(code: 'io', message: 'store unavailable');
    }
    final all = await prefs.getPreferences(
      const GetPreferencesParameters(filter: PreferencesFilters()),
      _options,
    );
    return {
      for (final MapEntry(:key, :value) in all.entries)
        if (key.startsWith(parameters.filter.prefix)) key: value,
    };
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      value is List<String>
      ? prefs.setStringList(key, value, _options)
      : prefs.setString(key, value as String, _options);

  // Removing through it would write its older copy of the whole file.
  @override
  Future<bool> remove(String key) => throw UnimplementedError();

  @override
  Future<bool> clear() => throw UnimplementedError();
}

class _TempFolder extends PathProviderWindows {
  _TempFolder(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
