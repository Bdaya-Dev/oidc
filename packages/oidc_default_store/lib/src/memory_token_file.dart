import 'token_file.dart';

/// The [TokenFile] in `flutter test`, which has no secure storage: a map that is
/// gone with its store.
class MemoryTokenFile implements TokenFile {
  /// What is stored, with the marks of the store.
  Map<String, String> values = {};

  @override
  Future<Map<String, String>> read({bool patient = false}) async => {...values};

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async => const {};

  @override
  Future<bool> removePluginValues(String prefix) async => true;

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    values = changedTokens(values, changes, unless: unless) ?? values;
    return false;
  }
}
