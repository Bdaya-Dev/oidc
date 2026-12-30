import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'token_file.dart';
import 'windows_dpapi.dart';

/// The [TokenFile] on Windows: JSON that DPAPI encrypts for the current user.
///
/// Used instead of `flutter_secure_storage`, whose Windows file loses every
/// token after one failed read. The rules here:
///
/// - Only a file that doesn't exist is empty. Everything else that goes wrong
///   throws, and a read never changes the file.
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

  /// How many unreadable files are kept.
  static const _keptUnreadable = 3;

  /// `ERROR_FILE_NOT_FOUND`. A `PathNotFoundException` is not enough: it also
  /// covers a network folder that can't be reached.
  static const _notFound = 2;

  /// The last call for each folder. The calls of one isolate run in the order in
  /// which they were made, which the lock doesn't promise.
  static final Map<String, Future<void>> _last = {};

  @override
  Future<Map<String, String>> read({bool patient = false}) =>
      _run(_readWithin(patient ? _writeLimit : _readLimit));

  @override
  Future<Map<String, String>> readPluginFile() => _run(_readPlugin);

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
      (folder) => _locked(
        folder,
        limit,
        (wait) => _load(File('$folder\\$fileName'), wait),
      );

  static Map<String, String> _readPlugin(String folder) => _load(
    File('$folder\\$pluginFileName'),
    _Wait(_readLimit),
    unreadableFor: _halfWrittenFor,
  );

  static bool Function(String folder) _changeWith(
    Map<String, String?> changes, {
    required String? unless,
    required bool startOver,
  }) =>
      (folder) => _locked(folder, _writeLimit, (wait) {
        final file = File('$folder\\$fileName');
        Map<String, String> current;
        var startedOver = false;
        try {
          current = _load(
            file,
            wait,
            // Starting over can't be undone, so it takes a second look.
            unreadableFor: startOver
                ? const Duration(milliseconds: 50)
                : Duration.zero,
          );
        } on TokenFileException catch (e) {
          if (!startOver || !e.unreadable) {
            rethrow;
          }
          _keepUnreadable(file, wait);
          current = {TokenFile.startedOver: ''};
          startedOver = true;
        }
        if (current.containsKey(unless)) {
          return false;
        }
        var changed = startedOver;
        for (final MapEntry(:key, :value) in changes.entries) {
          if (current[key] == value) {
            continue;
          }
          changed = true;
          if (value == null) {
            current.remove(key);
          } else {
            current[key] = value;
          }
        }
        if (changed) {
          _save(file, current, wait);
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

  /// Content that can't be decrypted is read again for [unreadableFor].
  static Map<String, String> _load(
    File file,
    _Wait wait, {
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
      return _decode(content);
    },
  );

  static Map<String, String> _decode(Uint8List content) {
    try {
      final values = jsonDecode(utf8.decode(dpapiUnprotect(content)));
      if (values is Map) {
        return {
          for (final MapEntry(:key, :value) in values.entries)
            if (key is String && value is String) key: value,
        };
      }
    } on DpapiException catch (e) {
      throw TokenFileException(
        'Windows could not decrypt the tokens ($e).',
        unreadable: true,
      );
    } on FormatException {
      // Not passed on: it quotes the decrypted text.
    }
    throw const TokenFileException(
      'The decrypted content is not a list of tokens.',
      unreadable: true,
    );
  }

  static void _save(File file, Map<String, String> values, _Wait wait) {
    final Uint8List content;
    try {
      content = dpapiProtect(utf8.encode(jsonEncode(values)));
    } on DpapiException catch (e) {
      throw TokenFileException('Windows could not encrypt the tokens ($e).');
    }
    _retry('write $fileName', wait, () {
      _temporary(file.parent.path)
        ..writeAsBytesSync(content, flush: true)
        ..renameSync(file.path);
    });
  }

  /// Copies the content of [file] to another name. A copy, not a rename: until
  /// the new content is in place, [file] must not be missing.
  static void _keepUnreadable(File file, _Wait wait) {
    _retry('copy $fileName', wait, () {
      final content = file.readAsBytesSync();
      if (content.isNotEmpty) {
        // The age of the content, so that trying again doesn't make a second
        // copy.
        final written = file.lastModifiedSync().millisecondsSinceEpoch;
        File(
          '${file.path}.unreadable-$written',
        ).writeAsBytesSync(content, flush: true);
      }
    });
    try {
      final kept = [
        for (final entry in file.parent.listSync())
          if (entry is File &&
              entry.path.startsWith('${file.path}.unreadable-'))
            entry,
      ]..sort((a, b) => b.path.compareTo(a.path));
      kept.skip(_keptUnreadable).forEach(_deleteQuietly);
    } on FileSystemException {
      // The user has to be able to sign in all the same.
    }
  }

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
