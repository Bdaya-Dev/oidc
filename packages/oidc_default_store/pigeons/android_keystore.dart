// Pigeon schema for the token storage on Android.
//
// Codegen (from packages/oidc_default_store):
//   dart run pigeon --input pigeons/android_keystore.dart
//   dart format lib/src/android_keystore.g.dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/android_keystore.g.dart',
    dartPackageName: 'oidc_default_store',
    kotlinOut:
        'android/src/main/kotlin/com/bdayadev/oidc/store/AndroidKeystore.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.bdayadev.oidc.store',
      errorClassName: 'KeystoreError',
    ),
  ),
)
/// What the token file needs from Android itself. `android_token_file.dart` has
/// the rules.
///
/// Every error has one of these codes:
/// - `unreadable`: the key or the data is damaged or gone.
/// - `keyMissing`: the Keystore finds no key. Up to Android 11 it also says so
///   while its service can't be reached.
/// - `failed`: everything else, which can pass.
@HostApi()
abstract class AndroidKeystoreApi {
  /// The folder for files that Android never backs up.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  String folder();

  /// Encrypts [data] with the key that has the [number]. With [createKey] that
  /// is a new key, which replaces one with the same number.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Uint8List encrypt(int number, Uint8List data, bool createKey);

  /// The data that [encrypt] was given. Never creates a key.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Uint8List decrypt(int number, Uint8List encrypted);

  /// The names of all values that `flutter_secure_storage` 9 to 11 keeps in its
  /// default file.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  List<String> pluginNames();

  /// The plugin's values with these [names]. A damaged one is `null`, and a name
  /// that isn't there is left out. Changes nothing.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Map<String, String?> readPluginValues(List<String> names);

  /// Deletes the plugin's values with these [names], also damaged ones. Returns
  /// `true` only if there was nothing to delete.
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  bool removePluginValues(List<String> names);
}
