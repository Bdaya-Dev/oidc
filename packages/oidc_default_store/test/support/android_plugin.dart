import 'package:flutter/services.dart';

const secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

/// The plugin's file for storages without a namespace. An app's own
/// `FlutterSecureStorage()` uses it too.
const sharedFile = 'FlutterSecureStorage';

/// The file of a store that wasn't given a storage.
const ownFile = 'oidc_default_store';

/// The Android side of `flutter_secure_storage` 11.2, as far as errors go:
///
/// - The first call opens the file with its Keystore key. If that fails, the
///   plugin tries again at once. If it fails again, `resetOnError` deletes the
///   whole file and makes a new key. Without it the call throws, and the next
///   call tries to open the file again. Errors that don't come from the key
///   always throw.
/// - The options of the call that opened the file stay in force until the app
///   stops.
/// - A value that can't be decrypted is deleted with `resetOnError`, and throws
///   without it.
class AndroidPlugin {
  final files = <String, Map<String, String>>{};
  final damaged = <String>{};

  /// How often opening a file fails before it works again.
  int openFailures = 0;

  /// Whether those failures are about the key.
  bool keyFails = true;

  /// The Keystore key of these files is gone for good.
  final brokenKeys = <String>{};

  /// Fails every write to an open file.
  bool writesFail = false;

  /// Runs after each call.
  void Function(MethodCall call)? afterCall;

  final _resetOnError = <String, bool>{};
  final calls = <MethodCall>[];

  void restartApp() => _resetOnError.clear();

  bool _opens(String file) {
    if (openFailures > 0) {
      openFailures--;
      return false;
    }
    return !brokenKeys.contains(file);
  }

  Never _fail(String message) =>
      throw PlatformException(code: 'Exception encountered', message: message);

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final arguments = call.arguments as Map<Object?, Object?>;
    final options = arguments['options']! as Map<Object?, Object?>;
    final namespace = options['storageNamespace'] as String? ?? '';
    final file = namespace.isEmpty ? sharedFile : namespace;
    final values = files.putIfAbsent(file, () => {});
    if (!_resetOnError.containsKey(file)) {
      final reset = options['resetOnError'] == 'true';
      if (!_opens(file) && !(keyFails && _opens(file))) {
        if (!reset || !keyFails) {
          _fail('Migration failed after algorithm change');
        }
        values.clear();
        brokenKeys.remove(file);
      }
      _resetOnError[file] = reset;
    }
    try {
      if (call.method == 'readAll') {
        return {...values};
      }
      final key = arguments['key']! as String;
      switch (call.method) {
        case 'containsKey':
          return values.containsKey(key);
        case 'read':
          if (values.containsKey(key) && damaged.contains(key)) {
            if (!_resetOnError[file]!) {
              _fail('mac check in GCM failed');
            }
            values.remove(key);
          }
          return values[key];
        case 'write':
          if (writesFail) {
            _fail('write failed');
          }
          values[key] = arguments['value']! as String;
          damaged.remove(key);
        case 'delete':
          values.remove(key);
      }
      return null;
    } finally {
      afterCall?.call(call);
    }
  }
}
