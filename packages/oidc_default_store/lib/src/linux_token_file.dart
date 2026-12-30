import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:path_provider/path_provider.dart';

import 'file_lock.dart';
import 'linux_libsecret.dart';
import 'token_file.dart';

final _logger = Logger('Oidc.DefaultStore');

/// The tokens on Linux.
TokenFile openLinuxTokenFile() =>
    LinuxTokenFile(() async => (await getApplicationSupportDirectory()).path);

/// The [TokenFile] on Linux: one entry in the keyring of the user, which holds
/// all tokens of the app.
///
/// - Only a keyring that is open and has no entry is empty. Everything else
///   throws, and a read never changes the entry.
/// - A new entry never replaces another one. If there are several, the one with
///   the highest number counts, and the others are set aside, see
///   [withSetAside]: they couldn't be read, or couldn't be found because their
///   keyring was locked.
/// - A keyring can't write only if nothing has changed since the read. So
///   whoever uses the entry holds a lock, in the folder that [_folder] returns.
///   With it, the user is also asked by one isolate at a time.
/// - The calls run in a background isolate, because they block while the user is
///   asked for the password of the keyring. [removePluginValues] is the
///   exception.
final class LinuxTokenFile implements TokenFile {
  /// Without [applicationId], the app is the one that `GApplication` names.
  LinuxTokenFile(this._folder, {String? applicationId})
    : _givenId = applicationId;

  final Future<String> Function() _folder;
  final String? _givenId;

  late final String? _applicationId = _givenId ?? Libsecret.applicationId;

  /// The name of the program is what `shared_preferences` goes by as well if
  /// there is no `GApplication`.
  late final String _app =
      _applicationId ?? Platform.resolvedExecutable.split('/').last;

  /// How long a call waits for others. They can be waiting for the user, who has
  /// to enter the password of the keyring.
  static const _lockLimit = Duration(minutes: 1);

  /// The last call. The calls of one isolate run in the order in which they were
  /// made, which the lock doesn't promise.
  static Future<void> _last = Future.value();

  Future<T> _inOrder<T>(Future<T> Function(String folder) job) {
    final result = _last.then((_) async => job(await _folder()));
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  static Future<T> _withKeyring<T>(
    String folder,
    T Function(Libsecret keyring) job,
  ) => withFileLock(
    '$folder/oidc_default_store.lock',
    _lockLimit,
    () async => using((arena) => job(Libsecret(arena))),
  );

  // The jobs are static so that nothing but their arguments is sent to the other
  // isolate.

  @override
  Future<Map<String, String>> read({bool patient = false}) =>
      _inOrder((folder) => _readInBackground(folder, _app));

  static Future<Map<String, String>> _readInBackground(
    String folder,
    String app,
  ) => Isolate.run(
    () => _withKeyring(folder, (keyring) {
      final (tokens, _) = _load(_find(keyring, app), _lastNumber(folder));
      if (tokens[TokenFile.startedOver] == '$_nothingMissing') {
        tokens.remove(TokenFile.startedOver);
      }
      return tokens;
    }),
  );

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) => _inOrder(
    (folder) => _changeInBackground(
      folder,
      _app,
      changes,
      unless: unless,
      startOver: startOver,
    ),
  );

  static Future<bool> _changeInBackground(
    String folder,
    String app,
    Map<String, String?> changes, {
    required String? unless,
    required bool startOver,
  }) => Isolate.run(
    () => _withKeyring(folder, (keyring) {
      final entries = _find(keyring, app);
      final lastNumber = _lastNumber(folder);
      var number = max(
        entries.isEmpty ? 0 : _number(entries.first),
        lastNumber,
      );
      var startedOver = false;
      Map<String, String> current;
      List<KeyringEntry> merged;
      try {
        (current, merged) = _load(entries, lastNumber);
      } on TokenFileException catch (e) {
        if (!startOver || !e.unreadable) {
          rethrow;
        }
        startedOver = true;
        current = {TokenFile.startedOver: '$number'};
        merged = [];
      }
      final changed = changedTokens(current, changes, unless: unless);
      if (changed != null || startedOver) {
        final content = _encode(changed ?? current);
        if (startedOver || entries.isEmpty) {
          _create(keyring, app, ++number, content);
        } else {
          entries.first.write(content);
        }
        if (number != lastNumber) {
          _noteNumber(folder, number);
        }
        [
          ...merged,
          if (startedOver) ...entries.skip(_keptAside),
        ].forEach(_deleteQuietly);
      }
      return startedOver;
    }),
  );

  /// How many entries are kept that can't be read.
  static const _keptAside = 3;

  /// In the place of a number, after everything older was merged. [read] leaves
  /// it out.
  static const _nothingMissing = -1;

  static Map<String, String> _ownEntry(String app) => {
    'xdg:schema': 'oidc_default_store',
    'application': app,
  };

  /// Our entries, the current one first.
  static List<KeyringEntry> _find(Libsecret keyring, String app) =>
      _findOpen(keyring, _ownEntry(app))..sort((a, b) {
        final byNumber = _number(b).compareTo(_number(a));
        // The number is the same if one was hidden when the other was made.
        // Nothing but the time tells them apart then.
        return byNumber != 0 ? byNumber : b.modified.compareTo(a.modified);
      });

  /// A running number, because the clock can be set back.
  static int _number(KeyringEntry entry) =>
      int.tryParse(entry.attribute('number') ?? '') ?? 0;

  /// The number of the current entry when the last change was stored, or 0 if
  /// that isn't known.
  static int _lastNumber(String folder) {
    try {
      return int.tryParse(_numberFile(folder).readAsStringSync()) ?? 0;
    } on FileSystemException {
      return 0;
    }
  }

  static void _noteNumber(String folder, int number) {
    try {
      _numberFile(folder).writeAsStringSync('$number', flush: true);
    } on FileSystemException {
      // The change is stored. Without the file nothing is compared.
    }
  }

  static File _numberFile(String folder) =>
      File('$folder/oidc_default_store.number');

  /// Makes a new entry with the highest [number], so that it is the current one.
  /// The random `id` keeps it from replacing one that couldn't be found.
  static void _create(
    Libsecret keyring,
    String app,
    int number,
    List<int> content,
  ) {
    final attributes = {
      ..._ownEntry(app),
      'number': '$number',
      'id': '${Random.secure().nextInt(1 << 32)}',
    };
    keyring.store(attributes, '$app/oidc_default_store', content);
    // KeePassXC asks the user first, and libsecret reports no error if the user
    // refuses.
    final text = String.fromCharCodes(content);
    if (!keyring
        .search(attributes, ask: false)
        .any((entry) => String.fromCharCodes(entry.read()) == text)) {
      throw const TokenFileException('The keyring did not store the tokens.');
    }
  }

  /// What the [entries] of [_find] hold together, and those behind the first
  /// that are in it, so that they aren't needed any more.
  ///
  /// The current one can be missing: the user has deleted it, or it is in a
  /// second database of KeePassXC, which is locked. Then the first one here is
  /// older than [lastNumber], and maybe the session of somebody else.
  ///
  /// After a change has started over, that is still so. So the mark
  /// [TokenFile.startedOver] has the number of the entry that couldn't be read
  /// or found, and until that one is back, nothing older counts. When it is
  /// merged, its own mark takes the place of this one, or [_nothingMissing].
  ///
  /// So whatever is between the current one and the one in the mark was merged
  /// before. It is only still there because it could not be deleted.
  static (Map<String, String>, List<KeyringEntry>) _load(
    List<KeyringEntry> entries,
    int lastNumber,
  ) {
    if (entries.isEmpty) {
      // Not an error, the caller knows whether somebody was signed in.
      return ({if (lastNumber > 0) TokenFile.startedOver: '$lastNumber'}, []);
    }
    if (_number(entries.first) < lastNumber) {
      throw const TokenFileException(
        'The current entry in the keyring is missing. There is an older one.',
        unreadable: true,
      );
    }
    final current = _decode(entries.first.read());
    int? missingIn(Map<String, String> content) =>
        int.tryParse(content[TokenFile.startedOver] ?? '');
    final older = <Map<String, String>>[];
    final merged = <KeyringEntry>[];
    var missing = missingIn(current);
    for (final entry in entries.skip(1)) {
      final number = _number(entry);
      if (missing != null && number > missing) {
        continue;
      }
      final content = missing == null || missing == number
          ? _decodeOrNull(entry)
          : null;
      if (content == null) {
        missing ??= number;
        break;
      }
      older.add(content);
      merged.add(entry);
      missing = missingIn(content);
    }
    if (merged.isNotEmpty) {
      missing ??= _nothingMissing;
    }
    return (
      {
        ...withSetAside(current, older),
        if (missing != null) TokenFile.startedOver: '$missing',
      },
      merged,
    );
  }

  static Map<String, String>? _decodeOrNull(KeyringEntry entry) {
    try {
      return _decode(entry.read());
    } on TokenFileException {
      return null;
    }
  }

  static void _deleteQuietly(KeyringEntry entry) {
    try {
      entry.delete();
    } on TokenFileException {
      // The change is stored, and the entry doesn't count any more. Nobody tries
      // again: KeePassXC asks the user first, and would do so at every change.
    }
  }

  /// The entries with these [attributes], after the default keyring and those
  /// that have such an entry are open. The user is asked for their passwords,
  /// unless [ask] is `false`.
  ///
  /// Throws if one stays locked, also if there is an entry in an open one:
  /// nobody knows then which entry is the current one. The default keyring always
  /// counts, because KeePassXC hides what is in a locked database.
  static List<KeyringEntry> _findOpen(
    Libsecret keyring,
    Map<String, String> attributes, {
    bool needsDefaultKeyring = false,
    bool ask = true,
  }) {
    final hasDefault = keyring.openDefaultKeyring(ask: ask);
    final found = keyring.search(attributes, ask: ask);
    if (found.isEmpty && needsDefaultKeyring && !hasDefault) {
      throw const TokenFileException('There is no default keyring.');
    }
    return found;
  }

  static KeyringEntry? _newest(Iterable<KeyringEntry> entries) =>
      entries.fold(null, (newest, entry) {
        return newest == null || entry.modified > newest.modified
            ? entry
            : newest;
      });

  /// In front of the content, for a later version that stores it differently.
  static const _version = 'v1.';

  /// GNOME Keyring keeps a keyring without a password as a text file, and can't
  /// read back every quote, backslash and control character in it. So the
  /// content is one text without them.
  static List<int> _encode(Map<String, String> tokens) =>
      ascii.encode('$_version${base64Url.encode(encodeTokens(tokens))}');

  static Map<String, String> _decode(List<int> content) {
    try {
      final text = ascii.decode(content);
      if (text.startsWith(_version)) {
        return decodeTokens(base64Url.decode(text.substring(_version.length)));
      }
    } on FormatException {
      // Not passed on: it quotes the content.
    }
    throw const TokenFileException(
      'The entry in the keyring is damaged, or from a later version.',
      unreadable: true,
    );
  }

  // flutter_secure_storage_linux keeps all values of the app in one entry, as a
  // JSON object. An app without a GApplication id can't be matched with it.

  static Map<String, String> _pluginEntry(String applicationId) => {
    'account': '$applicationId.secureStorage',
  };

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async {
    final id = _applicationId;
    if (id == null) {
      _logger.warning(
        'OidcDefaultStore: the app has no GApplication with an id, so tokens '
        'that an older version stored with flutter_secure_storage cannot be '
        'found.',
      );
      return {};
    }
    final Map<String, String?> values;
    try {
      values = await _inOrder(
        (folder) => _readPluginInBackground(folder, id, prefix),
      );
    } on TokenFileException catch (e) {
      if (!e.unreadable) {
        rethrow;
      }
      // Trying again doesn't help, so this must not stop anybody.
      _warnOfPluginEntry();
      return {};
    }
    final damaged = [
      for (final MapEntry(:key, :value) in values.entries)
        if (value == null) key,
    ];
    if (damaged.contains('$prefix${OidcConstants_Store.currentToken}')) {
      throw const TokenFileException(
        'The token that flutter_secure_storage has for this session is damaged '
        'for good.',
        unreadable: true,
      );
    }
    if (damaged.isNotEmpty) {
      _logger.warning(
        'OidcDefaultStore: ${damaged.length} of the values that '
        'flutter_secure_storage has for this session are damaged for good. They '
        'count as missing.',
      );
    }
    return {for (final MapEntry(:key, :value) in values.entries) key: ?value};
  }

  /// A damaged value is `null`.
  static Future<Map<String, String?>> _readPluginInBackground(
    String folder,
    String id,
    String prefix,
  ) => Isolate.run(
    () => _withKeyring(folder, (keyring) {
      final entries = _findOpen(
        keyring,
        _pluginEntry(id),
        // KeePassXC has no default keyring while no database is loaded, and the
        // caller knows that there were tokens.
        needsDefaultKeyring: true,
      );
      // Up to 3.0.3 the plugin stores a wrong name for the kind of entry. Later
      // versions copy the values to an entry with the right one, which is the
      // label, and leave the first behind.
      final copied = entries.where((entry) => entry.schema == entry.label);
      final entry = _newest(copied.isEmpty ? entries : copied);
      return {
        if (entry != null)
          for (final MapEntry(:key, :value) in _decodePlugin(
            entry.read(),
          ).entries)
            if (isNameOf(prefix, key)) key: value is String ? value : null,
      };
    }),
  );

  static Map<String, Object?> _decodePlugin(List<int> content) {
    try {
      final text = utf8.decode(content);
      // Old versions of the plugin store `null` if there is nothing to store.
      final values = text.isEmpty ? null : jsonDecode(text);
      if (values is Map<String, Object?>?) {
        return values ?? {};
      }
    } on FormatException {
      // Not passed on: it quotes the content.
    }
    throw const TokenFileException(
      'The entry of flutter_secure_storage in the keyring is damaged.',
      unreadable: true,
    );
  }

  /// Takes the values out of the entry that the app's own values are in, too.
  ///
  /// libsecret can't write only if nothing has changed. A value that somebody
  /// stores between the read and the write here, which are about ten
  /// milliseconds apart, would be lost. So this runs in the isolate of the
  /// caller, not in the background: since Flutter 3.41 that is the thread of the
  /// plugin, which has to wait then. Another running copy of the app doesn't
  /// wait. Two copies have the same gap at every write of the plugin.
  @override
  Future<bool> removePluginValues(String prefix) async {
    final id = _applicationId;
    if (id == null) {
      // Nothing can be looked up. `false` would mean a try at every start.
      return true;
    }
    return await _inOrder((folder) => _hasPluginEntry(folder, id))
        ? _inOrder(
            (folder) => _withKeyring(
              folder,
              (keyring) => [
                // To wait for a password would freeze the app here.
                for (final entry in _findOpen(
                  keyring,
                  _pluginEntry(id),
                  ask: false,
                ))
                  _removeFrom(entry, prefix),
              ].every((hadNone) => hadNone),
            ),
          )
        : true;
  }

  /// Whether the plugin has an entry. Asks the user for the password of its
  /// keyring.
  static Future<bool> _hasPluginEntry(String folder, String id) => Isolate.run(
    () => _withKeyring(
      folder,
      (keyring) => _findOpen(
        keyring,
        _pluginEntry(id),
        needsDefaultKeyring: true,
      ).isNotEmpty,
    ),
  );

  /// Returns whether there was nothing to remove.
  static bool _removeFrom(KeyringEntry entry, String prefix) {
    final Map<String, Object?> values;
    try {
      values = _decodePlugin(entry.read());
    } on TokenFileException catch (e) {
      if (!e.unreadable) {
        rethrow;
      }
      _warnOfPluginEntry();
      return false;
    }
    final count = values.length;
    values.removeWhere((name, _) => isNameOf(prefix, name));
    if (values.values.any((value) => value is! String)) {
      // The plugin stores nothing but texts, so this isn't what it wrote.
      _warnOfPluginEntry();
      return false;
    }
    if (values.length == count) {
      return true;
    }
    entry.write(utf8.encode(jsonEncode(values)));
    return false;
  }

  static void _warnOfPluginEntry() => _logger.warning(
    'OidcDefaultStore: the entry of flutter_secure_storage in the keyring is '
    'damaged. The store leaves it as it is. It can have old tokens in it.',
  );
}
