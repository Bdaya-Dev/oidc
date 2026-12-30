/// One encrypted file with the tokens of every default store in the app.
///
/// The names in it are full storage keys, with the prefix and the manager id,
/// and a few marks that no storage key looks like.
abstract interface class TokenFile {
  /// A mark that the file has once unreadable content was replaced. Nobody
  /// knows then what else was in it.
  static const startedOver = 'started over';

  /// Every value in the file, or none if there is no file yet.
  ///
  /// Throws a [TokenFileException] if the file is there and can't be read or
  /// decrypted, and leaves it as it is. With [patient] it waits for another
  /// program as long as [change] does.
  Future<Map<String, String>> read({bool patient = false});

  /// Every value in the file that `flutter_secure_storage` keeps on this
  /// platform. Like [read], and never changes that file.
  Future<Map<String, String>> readPluginFile();

  /// Applies [changes] in one step; a `null` value removes the name. Does
  /// nothing if the file has a value for [unless] by then.
  ///
  /// Throws a [TokenFileException] if the change isn't stored. If the content
  /// can't be decrypted, that is so too, unless [startOver] is set: then the
  /// unreadable content is kept under another name and the file starts with
  /// nothing but [startedOver]. Returns whether that happened.
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  });
}

/// Why a token file can't be used. Never quotes what is in the file.
final class TokenFileException implements Exception {
  /// Describes the [problem], without any content of the file.
  const TokenFileException(this.problem, {this.unreadable = false});

  /// What went wrong.
  final String problem;

  /// Whether the file could be opened but its content can't be decrypted or
  /// isn't what the store writes. Otherwise the system refused the file itself,
  /// for example because another program has locked it.
  final bool unreadable;

  @override
  String toString() => 'TokenFileException: $problem';
}
