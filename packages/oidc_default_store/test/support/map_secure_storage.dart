import 'package:oidc_default_store/oidc_default_store.dart';

/// The storage of an app, over a map, and what can go wrong with it.
class MapSecureStorage implements OidcSecureStorage {
  MapSecureStorage([Map<String, String>? values]) : values = values ?? {};

  final Map<String, String> values;

  /// What a call throws.
  Exception? readError;
  Exception? writeError;
  Exception? deleteError;

  /// Runs before each write.
  Future<void> Function()? beforeWrite;

  /// How often it was called.
  int calls = 0;

  @override
  Future<String?> read(String name) async {
    calls++;
    return readError == null ? values[name] : throw readError!;
  }

  @override
  Future<void> write(String name, String value) async {
    calls++;
    await beforeWrite?.call();
    writeError == null ? values[name] = value : throw writeError!;
  }

  @override
  Future<void> delete(String name) async {
    calls++;
    deleteError == null ? values.remove(name) : throw deleteError!;
  }
}
