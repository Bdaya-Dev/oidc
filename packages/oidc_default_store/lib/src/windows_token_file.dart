import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';

import 'token_file.dart';
import 'windows_dpapi.dart';

/// The [TokenFile] on Windows: JSON that DPAPI encrypts for the current user.
///
/// Used instead of `flutter_secure_storage`, whose Windows file loses every
/// token after one failed read. The rules here:
///
/// - Only a file that doesn't exist is empty, and only if nothing was set aside.
///   Everything else that goes wrong throws, and a read never changes anything.
/// - A write goes to a temporary file, which then replaces the old one, so the
///   file always has either the old or the new content.
/// - Every call holds a lock that also counts for other processes, because two
///   copies of an app share the file.
///
/// The work runs in a background isolate, so that a slow disk, a wait for the
/// lock or a slow answer from Windows doesn't freeze the app. This file doesn't
/// import Flutter, so that tests can run it in a second process.
final class WindowsTokenFile implements TokenFile {
  /// Keeps the file in the folder that [_folder] returns.
  WindowsTokenFile(this._folder);

  final Future<String> Function() _folder;

  /// The name of the file.
  static const fileName = 'oidc_default_store.dat';

  /// The names of files that were set aside have a number after this. The newest
  /// one has the highest. Early builds used the time in milliseconds, which is
  /// just a high number.
  static const setAsideName = '$fileName.unreadable-';

  /// The file of `flutter_secure_storage_windows`.
  static const pluginFileName = 'flutter_secure_storage.dat';

  /// How long a call waits for another program that has a file open, such as a
  /// virus scanner or a backup. A write waits longer: if a new refresh token
  /// isn't stored, the session is lost.
  static const _readLimit = Duration(milliseconds: 500);
  static const _writeLimit = Duration(seconds: 4);

  /// How long to wait for another process that holds the lock. Longer than any
  /// call holds it.
  static const _lockTimeout = Duration(seconds: 10);

  /// The plugin writes its file in place, so a read can find half of it.
  static const _halfWrittenFor = Duration(milliseconds: 500);

  /// How long to wait before a second look at a file that can't be decrypted,
  /// where the longer wait isn't worth it.
  static const _secondLook = Duration(milliseconds: 50);

  /// How many files are kept aside.
  static const _keptAside = 3;

  /// `ERROR_FILE_NOT_FOUND`. A `PathNotFoundException` is not enough: it also
  /// covers a network folder that can't be reached.
  static const _notFound = 2;

  /// The last call for each folder. The calls of one isolate run in the order in
  /// which they were made, which the lock doesn't promise.
  static final Map<String, Future<void>> _last = {};

  static final _logger = Logger('Oidc.DefaultStore');

  @override
  Future<Map<String, String>> read({bool patient = false}) =>
      _run(_readWithin(patient ? _writeLimit : _readLimit));

  /// Throws if Windows can't decrypt the plugin's file, and doesn't count it as
  /// missing. That can pass, and Windows doesn't say whether it does: after an
  /// administrator has reset the user's password, it works again once the user
  /// has changed it back.
  @override
  Future<Map<String, String>> readPluginValues(String prefix) async {
    final values = await _run(_readPluginWith(prefix));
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

  /// Takes the values out of the file that the app's own values are in, too.
  ///
  /// The plugin reads and writes that file without a lock, in steps that each
  /// need its isolate. So every attempt runs in this isolate, without an `await`
  /// between the read and the write: no save of the plugin fits in between, and
  /// while one is under way, its open file can't be replaced. If the plugin had
  /// read the file before, it can put the values back. So this doesn't return
  /// `true` in a run that has removed any, and the next start looks again.
  ///
  /// Another running copy of the app is not held up. If it uses the plugin in
  /// the same milliseconds, the value that it saves can be lost, and in rare
  /// cases all values in the file: Windows doesn't open a file that is just
  /// being replaced, and the plugin takes that for an empty one.
  @override
  Future<bool> removePluginValues(String prefix) async {
    final folder = await _folder();
    final tried = Stopwatch()..start();
    var wasUnreadable = false;
    while (true) {
      try {
        if (_removePluginValuesOnce(folder, prefix)) {
          removedInThisRun.add((folder, prefix));
        }
        return !removedInThisRun.contains((folder, prefix));
      } on TokenFileException catch (e) {
        // Something has the file open, perhaps the plugin, or the plugin has
        // only written half of it. A file that is damaged for good comes up at
        // every start, so it gets no more than a second look. That one doesn't
        // depend on the time: on a busy PC the first look can take long.
        if (e.unreadable && wasUnreadable) {
          _logger.warning(
            'OidcDefaultStore: the file of flutter_secure_storage cannot be '
            'decrypted or is damaged. The store leaves it as it is. It can have '
            'old tokens in it, which are not used any more.',
          );
          return false;
        }
        if (!e.unreadable && tried.elapsed >= _readLimit) {
          rethrow;
        }
        wasUnreadable = e.unreadable;
      }
      await Future<void>.delayed(_secondLook);
    }
  }

  /// The folders and sessions for which [removePluginValues] has removed
  /// something, in all stores of this run. Public so that a test can begin the
  /// next run.
  static final removedInThisRun = <(String folder, String prefix)>{};

  /// Returns whether there was something to remove.
  static bool _removePluginValuesOnce(String folder, String prefix) {
    // A step that the plugin has already started goes on, on another thread. One
    // such step is all of `deleteAll()`: if the file was deleted after the read
    // here, the write would bring the app's values back. The pause lets the step
    // end, and no new one starts before this function returns. The step rarely
    // takes more than a millisecond, but a busy PC can need several.
    sleep(const Duration(milliseconds: 20));
    final file = File('$folder\\$pluginFileName');
    final once = _Wait(Duration.zero);
    final all = _load(file, once, _decodePlugin);
    final values = <String, String>{};
    for (final MapEntry(:key, :value) in all.entries) {
      if (isNameOf(prefix, key)) {
        continue;
      }
      if (value == null) {
        throw _pluginFileIsDamaged;
      }
      values[key] = value;
    }
    if (values.length == all.length) {
      return false;
    }
    final temporary = File('${file.path}.tmp');
    try {
      _replace(file, temporary, _encrypt(values), once);
    } finally {
      _deleteQuietly(temporary);
    }
    return true;
  }

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) => _run(_changeWith(changes, unless: unless, startOver: startOver));

  Future<T> _run<T>(T Function(String folder) job) async {
    final folder = await _folder();
    final previous = _last[folder];
    final done = Completer<void>();
    _last[folder] = done.future;
    try {
      await previous;
      return await _inBackground(job, folder);
    } finally {
      done.complete();
      if (identical(_last[folder], done.future)) {
        unawaited(_last.remove(folder));
      }
    }
  }

  // The jobs and this function are static so that nothing but their arguments
  // is sent to the other isolate.
  static Future<T> _inBackground<T>(
    T Function(String folder) job,
    String folder,
  ) => Isolate.run(() => job(folder));

  static Map<String, String> Function(String folder) _readWithin(
    Duration limit,
  ) =>
      (folder) => _locked(folder, limit, (wait) {
        final current = _load(File('$folder\\$fileName'), wait, decodeTokens);
        return withSetAside(current, _readSetAside(folder, wait).values);
      });

  /// A damaged value is `null`.
  static Map<String, String?> Function(String folder) _readPluginWith(
    String prefix,
  ) =>
      (folder) => _load(
        File('$folder\\$pluginFileName'),
        _Wait(_readLimit),
        _decodePlugin,
        unreadableFor: _halfWrittenFor,
      )..removeWhere((name, _) => !isNameOf(prefix, name));

  static Map<String, String?> _decodePlugin(List<int> content) {
    try {
      final values = jsonDecode(utf8.decode(content));
      if (values is Map<String, Object?>) {
        return {
          for (final MapEntry(:key, :value) in values.entries)
            key: value is String ? value : null,
        };
      }
    } on FormatException {
      // Not passed on: it quotes the values.
    }
    throw _pluginFileIsDamaged;
  }

  static const _pluginFileIsDamaged = TokenFileException(
    'The file of flutter_secure_storage is damaged.',
    unreadable: true,
  );

  static bool Function(String folder) _changeWith(
    Map<String, String?> changes, {
    required String? unless,
    required bool startOver,
  }) =>
      (folder) => _locked(folder, _writeLimit, (wait) {
        final file = File('$folder\\$fileName');
        var current = <String, String>{};
        var startedOver = false;
        try {
          current = _load(
            file,
            wait,
            decodeTokens,
            // A session that is set aside can't be used for now, so this takes a
            // second look.
            unreadableFor: startOver ? _secondLook : Duration.zero,
          );
        } on TokenFileException catch (e) {
          if (!startOver || !e.unreadable) {
            rethrow;
          }
          _setAside(folder, file, wait);
          startedOver = true;
        }
        // After starting over, the first of these is what couldn't be read a
        // moment ago. So nothing older gets into the new file.
        final setAside = _readSetAside(folder, wait);
        current = withSetAside(current, setAside.values);
        final changed = changedTokens(current, changes, unless: unless);
        if (changed != null || startedOver) {
          final content = _encrypt(changed ?? current);
          _replace(file, _temporary(folder), content, wait);
          for (final MapEntry(key: older, :value) in setAside.entries) {
            if (value != null) {
              _deleteQuietly(older);
            }
          }
        }
        return startedOver;
      });

  /// Runs [body] while no other isolate or process is in here. [body] waits for
  /// other programs up to [limit].
  static T _locked<T>(
    String folder,
    Duration limit,
    T Function(_Wait wait) body,
  ) {
    final lock = _retry('open $fileName.lock', _Wait(limit), () {
      Directory(folder).createSync(recursive: true);
      return File('$folder\\$fileName.lock').openSync(mode: FileMode.append);
    });
    try {
      _acquire(lock);
      try {
        return body(_Wait(limit));
      } finally {
        // From a write that failed, or from a process that was stopped during
        // one.
        _deleteQuietly(_temporary(folder));
        lock.unlockSync();
      }
    } finally {
      lock.closeSync();
    }
  }

  static void _acquire(RandomAccessFile lock) {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        lock.lockSync();
        return;
      } on FileSystemException catch (e) {
        if (waited.elapsed > _lockTimeout) {
          throw _failure('lock $fileName.lock', e);
        }
      }
      sleep(const Duration(milliseconds: 10));
    }
  }

  /// Decrypts [file] for [decode]. Content that can't be decrypted is read again
  /// for [unreadableFor].
  static Map<String, V> _load<V>(
    File file,
    _Wait wait,
    Map<String, V> Function(List<int> content) decode, {
    Duration unreadableFor = Duration.zero,
  }) => _retry(
    'read ${file.uri.pathSegments.last}',
    wait,
    unreadableFor: unreadableFor,
    () {
      final Uint8List content;
      try {
        content = file.readAsBytesSync();
      } on FileSystemException catch (e) {
        if (e.osError?.errorCode == _notFound) {
          return {};
        }
        rethrow;
      }
      try {
        return decode(dpapiUnprotect(content));
      } on DpapiException catch (e) {
        throw TokenFileException(
          'Windows could not decrypt the tokens ($e).',
          unreadable: true,
        );
      }
    },
  );

  static Uint8List _encrypt(Map<String, String> values) {
    try {
      return dpapiProtect(encodeTokens(values));
    } on DpapiException catch (e) {
      throw TokenFileException('Windows could not encrypt the tokens ($e).');
    }
  }

  static void _replace(
    File file,
    File temporary,
    Uint8List content,
    _Wait wait,
  ) => _retry('write ${file.uri.pathSegments.last}', wait, () {
    temporary
      ..writeAsBytesSync(content, flush: true)
      ..renameSync(file.path);
  });

  /// Copies [file] to a name with the next number, also if it is empty: a
  /// sign-out can have been in there. A copy, not a rename: until the new content
  /// is in place, [file] must not be missing.
  static void _setAside(String folder, File file, _Wait wait) {
    final numbers = _setAsideNumbers(folder, wait);
    final newest = numbers.firstOrNull ?? 0;
    final (content, isKept) = _retry('copy $fileName', wait, () {
      final content = file.readAsBytesSync();
      // If the app was stopped after this step the last time.
      final isKept =
          newest > 0 &&
          latin1.decode(_setAsideFile(folder, newest).readAsBytesSync()) ==
              latin1.decode(content);
      return (content, isKept);
    });
    if (!isKept) {
      final copy = _setAsideFile(folder, newest + 1);
      _replace(copy, _temporary(folder), content, wait);
      for (final number in numbers.skip(_keptAside - 1)) {
        _deleteQuietly(_setAsideFile(folder, number));
      }
    }
  }

  /// What was set aside, for [withSetAside]. Ends with the first file that can't
  /// be read, and doesn't wait for it: the next call tries again.
  static Map<File, Map<String, String>?> _readSetAside(
    String folder,
    _Wait wait,
  ) {
    final result = <File, Map<String, String>?>{};
    for (final number in _setAsideNumbers(folder, wait)) {
      final file = _setAsideFile(folder, number);
      try {
        result[file] = _load(file, _Wait(Duration.zero), decodeTokens);
      } on TokenFileException {
        return result..[file] = null;
      }
    }
    return result;
  }

  /// The numbers of what was set aside, the newest first.
  static List<int> _setAsideNumbers(String folder, _Wait wait) => _retry(
    'list the files next to $fileName',
    wait,
    () => [
      for (final entry in _listable(folder).listSync())
        // First, because `uri` is slow, and the app can have many files here.
        if (entry is File && entry.path.contains(setAsideName))
          if (entry.uri.pathSegments.last.split(setAsideName) case [
            '',
            final number,
          ])
            ?int.tryParse(number),
    ]..sort((a, b) => b - a),
  );

  static File _setAsideFile(String folder, int number) =>
      File('$folder\\$setAsideName$number');

  /// Dart opens files with a path of any length, but it lists a folder with a
  /// long one only if it is written like this.
  static Directory _listable(String folder) => Directory(
    folder.length < 250 || folder.startsWith(r'\\?\')
        ? folder
        : folder.startsWith(r'\\')
        ? '\\\\?\\UNC\\${folder.substring(2)}'
        : '\\\\?\\$folder',
  );

  static File _temporary(String folder) => File('$folder\\$fileName.tmp');

  static void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException {
      // In use. The next call or the next write gets it.
    }
  }

  static T _retry<T>(
    String action,
    _Wait wait,
    T Function() run, {
    Duration unreadableFor = Duration.zero,
  }) {
    final tried = Stopwatch()..start();
    while (true) {
      try {
        return run();
      } on FileSystemException catch (e) {
        if (!wait.next()) {
          throw _failure(action, e);
        }
      } on TokenFileException {
        if (tried.elapsed >= unreadableFor || !wait.next()) {
          rethrow;
        }
      }
    }
  }

  /// Leaves the path out, because it has the name of the user in it.
  static TokenFileException _failure(String action, FileSystemException e) =>
      TokenFileException('Could not $action (${e.osError ?? e.message}).');
}

/// The pauses of one call between its attempts. They get longer, and end after
/// [limit] in all.
class _Wait {
  _Wait(this.limit);

  final Duration limit;
  final Stopwatch _elapsed = Stopwatch()..start();
  Duration _pause = const Duration(milliseconds: 10);

  /// Waits before the next attempt. Returns `false` if there is none.
  bool next() {
    final left = limit - _elapsed.elapsed;
    if (left <= Duration.zero) {
      return false;
    }
    sleep(_pause < left ? _pause : left);
    if (_pause < const Duration(milliseconds: 100)) {
      _pause *= 2;
    }
    return true;
  }
}
