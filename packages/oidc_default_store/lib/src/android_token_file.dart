import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';

import 'android_keystore.g.dart';
import 'file_lock.dart';
import 'token_file.dart';

/// The tokens on Android.
TokenFile openAndroidTokenFile() => AndroidTokenFile(AndroidKeystoreApi());

/// The [TokenFile] on Android: JSON that a key from the Android Keystore
/// encrypts, in the folder that Android never backs up.
///
/// The content is `v1.<number of the key>.<Base64>`. The rules here:
///
/// - Only a file that doesn't exist is empty. Everything else that goes wrong
///   throws, and a read never changes anything.
/// - A write goes to a temporary file, which then replaces the old one, so the
///   file always has either the old or the new content.
/// - A key is only made for new content: the first one, and the one after
///   starting over. It gets a number that no other file has, so the key of a
///   file that was set aside is never replaced.
/// - Every call holds a lock, because a push message or a background task can
///   run in another isolate. It is taken first, also for a read: before the
///   first unlock after a restart, Android reports every file as missing, but
///   doesn't let the app create the lock file.
final class AndroidTokenFile implements TokenFile {
  /// Encrypts with [_keystore]. Tests can replace the [lock], which Windows
  /// doesn't have.
  AndroidTokenFile(
    this._keystore, {
    Future<T> Function<T>(
          String path,
          Duration limit,
          Future<T> Function() body,
        )
        lock =
        withFileLock,
  }) : _lock = lock;

  final AndroidKeystoreApi _keystore;
  final Future<T> Function<T>(String, Duration, Future<T> Function()) _lock;

  /// The name of the file.
  static const fileName = 'oidc_default_store.dat';

  /// The names of what was set aside, the newest first.
  static const setAsideNames = [
    '$fileName.old1',
    '$fileName.old2',
    '$fileName.old3',
  ];

  /// Longer than any call holds the lock.
  static const _lockLimit = Duration(seconds: 10);

  /// How long a call tries again when the Keystore fails or finds no key. Its
  /// service can be busy or restarting.
  static const _keystoreLimit = Duration(seconds: 2);

  /// What failed for so long the last time. A read doesn't wait for it again, or
  /// a start-up with several reads would take long.
  static final _waitedInVain = <String>{};

  /// `ENOENT`.
  static const _notFound = 2;

  static final _logger = Logger('Oidc.DefaultStore');

  /// The last call. The calls of one isolate run in the order in which they were
  /// made, which the lock doesn't promise.
  static Future<void> _last = Future.value();

  @override
  Future<Map<String, String>> read({bool patient = false}) =>
      _locked((folder) async {
        final content = await _contentOf(File('$folder/$fileName'));
        final current = content == null
            ? <String, String>{}
            : await _decode(content, patient: patient);
        return withSetAside(current, (await _readSetAside(folder)).values);
      });

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async {
    final values = await _try(
      'read the old values',
      () async => _keystore.readPluginValues(await _pluginNames(prefix)),
      patient: false,
    );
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

  @override
  Future<bool> removePluginValues(String prefix) => _try(
    'remove the old values',
    () async => _keystore.removePluginValues(await _pluginNames(prefix)),
  );

  Future<List<String>> _pluginNames(String prefix) async => [
    for (final name in await _keystore.pluginNames())
      if (isNameOf(prefix, name)) name,
  ];

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) => _locked((folder) async {
    final file = File('$folder/$fileName');
    final content = await _contentOf(file);
    var current = <String, String>{};
    var startedOver = false;
    if (content != null) {
      try {
        current = await _decode(content, patient: true);
      } on TokenFileException catch (e) {
        if (!startOver || !e.unreadable) {
          rethrow;
        }
        startedOver = true;
      }
    }
    // Nothing behind unreadable content counts, see [withSetAside].
    final setAside = startedOver
        ? const <File, Map<String, String>?>{}
        : await _readSetAside(folder);
    current = withSetAside(current, setAside.values);
    final changed = changedTokens(current, changes, unless: unless);
    if (changed == null && !startedOver) {
      return false;
    }
    final isNew = content == null || startedOver;
    final number = isNew
        ? await _freeNumber(folder, content)
        : _parse(content).number;
    final data = encodeTokens(changed ?? current);
    final encrypted = await _try(
      'encrypt the tokens',
      () => _keystore.encrypt(number, data, isNew),
    );
    if (content != null && startedOver) {
      await _setAside(folder, content);
    }
    await _save(file, ascii.encode('v1.$number.${base64.encode(encrypted)}'));
    for (final MapEntry(key: older, :value) in setAside.entries) {
      if (value != null) {
        try {
          await older.delete();
        } on FileSystemException {
          // Its sessions are in the file now, and the next change tries again.
        }
      }
    }
    return startedOver;
  });

  /// What was set aside, for [withSetAside]. Ends with the first content that
  /// can't be read, and doesn't wait for it: the next call tries again.
  Future<Map<File, Map<String, String>?>> _readSetAside(String folder) async {
    final result = <File, Map<String, String>?>{};
    for (final name in setAsideNames) {
      final file = File('$folder/$name');
      try {
        if (await _contentOf(file) case final content?) {
          final (:number, :encrypted) = _parse(content);
          result[file] = decodeTokens(
            await _keystore.decrypt(number, encrypted),
          );
        }
      } on PlatformException {
        return result..[file] = null;
      } on TokenFileException {
        return result..[file] = null;
      }
    }
    return result;
  }

  /// Puts [content] before what was set aside earlier. At most three stay.
  static Future<void> _setAside(String folder, Uint8List content) async {
    final files = [for (final name in setAsideNames) File('$folder/$name')];
    if (listEquals(await _contentOf(files.first), content)) {
      // The app was stopped the last time, after this step.
      return;
    }
    var free = files.indexWhere((file) => !file.existsSync());
    if (free < 0) {
      free = files.length - 1;
    }
    try {
      for (var i = free; i > 0; i--) {
        await files[i - 1].rename(files[i].path);
      }
    } on FileSystemException catch (e) {
      throw _failure('set aside', e);
    }
    await _save(files.first, content);
  }

  Future<T> _locked<T>(Future<T> Function(String folder) body) async {
    final previous = _last;
    final done = Completer<void>();
    _last = done.future;
    try {
      await previous;
      final folder = await _try('name its folder', _keystore.folder);
      return await _lock(
        '$folder/$fileName.lock',
        _lockLimit,
        () => body(folder),
      );
    } finally {
      done.complete();
    }
  }

  static Future<Uint8List?> _contentOf(File file) async {
    try {
      return await file.readAsBytes();
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == _notFound) {
        return null;
      }
      throw _failure('read', e);
    }
  }

  Future<Map<String, String>> _decode(
    Uint8List content, {
    required bool patient,
  }) async {
    final (:number, :encrypted) = _parse(content);
    return decodeTokens(
      await _try(
        'decrypt the tokens',
        () => _keystore.decrypt(number, encrypted),
        patient: patient,
      ),
    );
  }

  static ({int number, Uint8List encrypted}) _parse(Uint8List content) {
    if (_format.firstMatch(latin1.decode(content)) case final match?) {
      try {
        return (
          number: int.parse(match[1]!),
          encrypted: base64.decode(match[2]!),
        );
      } on FormatException {
        // As below.
      }
    }
    throw const TokenFileException(
      'The token file is damaged.',
      unreadable: true,
    );
  }

  static final _format = RegExp(r'^v1\.(\d{1,17})\.([^.]*)$');

  /// A number for a new key that neither [content] nor anything set aside uses.
  /// The time stands for content that doesn't tell its number: it is far above
  /// all of them.
  static Future<int> _freeNumber(String folder, Uint8List? content) async {
    var highest = 0;
    for (final used in [
      content,
      for (final name in setAsideNames) await _contentOf(File('$folder/$name')),
    ]) {
      if (used != null) {
        final match = _numberFormat.firstMatch(latin1.decode(used));
        highest = max(
          highest,
          match == null
              ? DateTime.now().millisecondsSinceEpoch
              : int.parse(match[1]!),
        );
      }
    }
    return highest + 1;
  }

  /// Two digits less than in [_format], which has to take the number that
  /// follows.
  static final _numberFormat = RegExp(r'^v\d+\.(\d{1,15})\.');

  static Future<void> _save(File file, List<int> content) async {
    try {
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsBytes(content, flush: true);
      await temporary.rename(file.path);
    } on FileSystemException catch (e) {
      throw _failure('write', e);
    }
  }

  /// Repeats a [call] that fails, because most failures of the Keystore pass.
  /// If it isn't [patient], it gives up at once on what can't pass, or if the
  /// last call of this [action] waited in vain.
  static Future<T> _try<T>(
    String action,
    Future<T> Function() call, {
    bool patient = true,
  }) async {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        final result = await call();
        _waitedInVain.remove(action);
        return result;
      } on PlatformException catch (e) {
        final isOver = waited.elapsed >= _keystoreLimit;
        if (isOver) {
          _waitedInVain.add(action);
        }
        if (isOver ||
            !patient &&
                (e.code == 'unreadable' || _waitedInVain.contains(action))) {
          throw TokenFileException(
            'Android could not $action (${e.message}).',
            unreadable: e.code == 'unreadable' || e.code == 'keyMissing',
          );
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  static TokenFileException _failure(String action, FileSystemException e) =>
      TokenFileException(
        'Could not $action $fileName (${e.osError ?? e.message}).',
      );
}
