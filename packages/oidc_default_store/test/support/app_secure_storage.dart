import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

// Word for word as in docs/oidc-migrating-to-6.md. A test compares the two.
class AppSecureStorage implements OidcSecureStorage {
  const AppSecureStorage(this._storage);

  final FlutterSecureStorage _storage; // with the options you use today

  @override
  Future<String?> read(String name) => _storage.read(key: name);

  @override
  Future<void> write(String name, String value) =>
      _storage.write(key: name, value: value);

  @override
  Future<void> delete(String name) => _storage.delete(key: name);
}
