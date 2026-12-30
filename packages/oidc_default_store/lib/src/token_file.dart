import 'dart:convert';
import 'dart:typed_data';

/// The encrypted place that holds the tokens of every default store in the app:
/// a file, or an entry in the keyring or keychain of the system.
///
/// The names in it are full storage keys, with the prefix and the manager id,
/// and a few marks that no storage key looks like.
abstract interface class TokenFile {
  /// The mark that [read] adds while content that was set aside can't be read.
  /// A session without an [importMark] can be in there.
  static const startedOver = 'started over';

  /// Every value, or none if nothing was ever stored. What was set aside is
  /// merged in as [withSetAside] does it.
  ///
  /// Throws a [TokenFileException] if there is something that can't be read or
  /// decrypted, and leaves it as it is. With [patient] it waits for another
  /// program as long as [change] does.
  Future<Map<String, String>> read({bool patient = false});

  /// The values in the place where `flutter_secure_storage` keeps them by
  /// default whose names belong to [prefix], see [isNameOf]. If the list of keys
  /// doesn't name the token, [prefix] is the whole name of one listed value.
  ///
  /// Never changes these values, but can note in the store's own content what it
  /// has found: some systems delete a damaged value after the first read.
  ///
  /// What is damaged for good counts as missing, and is logged: a single value,
  /// or a whole entry or file whose names can't be read either. If it is the
  /// token of the session [prefix], this throws a [TokenFileException], so that
  /// an older session in plaintext doesn't take its place. It also throws if
  /// anything else fails, or if nobody can tell whether the damage is for good.
  Future<Map<String, String>> readPluginValues(String prefix);

  /// Deletes what [readPluginValues] is about, also values that can't be
  /// decrypted. Returns `true` only if there was nothing to delete, and `false`
  /// if that isn't known.
  ///
  /// Only called when the values don't count any more. Throws a
  /// [TokenFileException] if one of them can still be there.
  Future<bool> removePluginValues(String prefix);

  /// Applies [changes] in one step, in which no other isolate or copy of the app
  /// can get in between; a `null` value removes the name. Does nothing if there
  /// is a value for [unless] by then.
  ///
  /// Throws a [TokenFileException] if the change isn't stored. If the content is
  /// [TokenFileException.unreadable], that is so too, unless [startOver] is set:
  /// then the content is set aside untouched, and the changes go into a new one.
  /// Returns whether that happened. At most three contents are kept aside, also
  /// empty ones: a sign-out can have been in there. They are kept in the order
  /// in which they were stored, and not by a clock, which can be set back. Once
  /// one can be read, the next change stores what [read] returns and deletes the
  /// ones that were merged into it, and no others.
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  });
}

/// Why a [TokenFile] can't be used. Never quotes what is in it, and names no
/// folder, which can have the name of the user in it.
final class TokenFileException implements Exception {
  /// Describes the [problem], without any content or path.
  const TokenFileException(this.problem, {this.unreadable = false});

  /// What went wrong.
  final String problem;

  /// Whether the content or its key is damaged or gone, so that trying again
  /// doesn't help. Everything that can pass is `false`, for example a locked
  /// keychain or a file that another program has open.
  final bool unreadable;

  @override
  String toString() => 'TokenFileException: $problem';
}

/// Whether [name] is a value of the session whose names start with [prefix],
/// such as `oidc.<manager id>.secureTokens.`. The id of another manager can
/// contain `secureTokens` too, and then its names start with [prefix] as well.
bool isNameOf(String prefix, String name) =>
    name.startsWith(prefix) && !name.contains('secureTokens.', prefix.length);

const _imported = 'imported: ';

/// The mark that what older versions stored of a session has been taken over or
/// has ended. A [session] is what the names of its values start with, see
/// [isNameOf].
String importMark(String session) => '$_imported$session';

/// [current] with the sessions that are only in what [TokenFile.change] has
/// [setAside], the newest first. `null` is content that can't be read yet.
///
/// A session with an [importMark] was saved or ended since, so nothing older of
/// it counts. Any other one comes back whole, with its own client registration
/// and not with the one of an unfinished sign-in. Nothing behind unreadable
/// content is used, because a session can have ended in there.
Map<String, String> withSetAside(
  Map<String, String> current,
  Iterable<Map<String, String>?> setAside,
) {
  final merged = {...current}..remove(TokenFile.startedOver);
  for (final older in setAside) {
    if (older == null) {
      return merged..[TokenFile.startedOver] = '';
    }
    final known = [
      for (final name in merged.keys)
        if (name.startsWith(_imported)) name.substring(_imported.length),
    ];
    merged.addAll({
      for (final MapEntry(:key, :value) in older.entries)
        if (key != TokenFile.startedOver &&
            !known.any((s) => key == importMark(s) || isNameOf(s, key)))
          key: value,
    });
  }
  return merged;
}

/// The bytes to encrypt or store for [tokens].
Uint8List encodeTokens(Map<String, String> tokens) =>
    utf8.encode(jsonEncode(tokens));

/// The tokens that [encodeTokens] was given. Throws a [TokenFileException] that
/// is [TokenFileException.unreadable] if [content] is anything else.
Map<String, String> decodeTokens(List<int> content) {
  try {
    final values = jsonDecode(utf8.decode(content));
    if (values is Map) {
      return {
        for (final MapEntry(:key, :value) in values.entries)
          if (key is String && value is String) key: value,
      };
    }
  } on FormatException {
    // Not passed on: it quotes the tokens.
  }
  throw const TokenFileException(
    'The stored content is not a list of tokens.',
    unreadable: true,
  );
}

/// [current] after [TokenFile.change], or `null` if there is nothing to store.
Map<String, String>? changedTokens(
  Map<String, String> current,
  Map<String, String?> changes, {
  String? unless,
}) {
  if (current.containsKey(unless) ||
      changes.entries.every((change) => current[change.key] == change.value)) {
    return null;
  }
  return {
    for (final MapEntry(:key, :value) in {...current, ...changes}.entries)
      key: ?value,
  };
}
