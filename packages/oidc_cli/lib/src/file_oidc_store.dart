import 'dart:convert';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:path/path.dart' as p;

/// A JSON-file-backed [OidcStore] for the CLI.
class FileOidcStore implements OidcStore {
  /// Creates a [FileOidcStore] backed by [file].
  FileOidcStore({required this.file, Logger? logger})
    : _logger = logger ?? Logger();

  /// Creates a [FileOidcStore] from a path.
  /// If the file does not exist, it will be created.
  factory FileOidcStore.fromPath(String path, {Logger? logger}) {
    return FileOidcStore(file: File(path), logger: logger);
  }

  /// Creates a [FileOidcStore] in the user's home directory.
  /// (~/.oidc_cli/store.json)
  factory FileOidcStore.userHome({Logger? logger}) {
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    final path = p.join(home, '.oidc_cli', 'store.json');
    return FileOidcStore.fromPath(path, logger: logger);
  }

  /// The JSON file used for persistence.
  final File file;

  final Logger _logger;

  Future<Map<String, dynamic>> _read() async {
    if (!file.existsSync()) {
      return {};
    }
    try {
      final content = file.readAsStringSync();
      if (content.isEmpty) {
        return {};
      }
      return jsonDecode(content) as Map<String, dynamic>;
    } on Exception catch (e) {
      _logger.err('Error reading store file: $e');
      return {};
    }
  }

  Future<void> _write(Map<String, dynamic> data) async {
    final parent = file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    final encoded = jsonEncode(data);
    // Atomic write: serialize to a sibling temp file, restrict its permissions
    // while it is still empty/owner-owned, then rename it over the target. A
    // crash mid-write therefore cannot truncate or expose a half-written store.
    final tmp = File('${file.path}.tmp')..writeAsStringSync(encoded);
    _restrictToOwner(tmp);
    tmp.renameSync(file.path);
    // The renamed inode already carries 0600 from the temp file on POSIX, but
    // re-assert in case the target pre-existed with looser permissions.
    _restrictToOwner(file);
  }

  /// Restricts [f] to owner-only read/write (`0600`) on POSIX platforms so the
  /// persisted tokens are not world-readable (RFC 9700 §4.9.3 — secrets must
  /// not be stored in plaintext readable by other users).
  ///
  /// `dart:io` exposes no `chmod`, so we shell out to `chmod` and guard it
  /// behind `!Platform.isWindows`. On Windows the store lives under the
  /// per-user profile directory (`%USERPROFILE%\.oidc_cli`) whose ACL already
  /// restricts access to the owning user.
  void _restrictToOwner(File f) {
    if (Platform.isWindows) {
      return;
    }
    try {
      Process.runSync('chmod', ['600', f.path]);
    } on Exception catch (e) {
      _logger.warn('Could not restrict permissions on ${f.path}: $e');
    }
  }

  /// Marks a named manager's entries: `<namespace>/@/<escaped id>/<key>`.
  ///
  /// The default manager (a `null` id) keeps `<namespace>/<key>`, byte for
  /// byte as released versions wrote it. The first segment after the
  /// namespace of a managed entry is always `@`, so no manager id can produce
  /// a string that is also a default-manager entry.
  static const _managedMarker = '@';

  /// Escapes a manager id so it is one segment: `%`, `.` and `/` become
  /// percent escapes (`%` first, so the escaping is reversible).
  static String _escapeSegment(String segment) => segment
      .replaceAll('%', '%25')
      .replaceAll('.', '%2E')
      .replaceAll('/', '%2F');

  String _getPrefix(OidcStoreNamespace namespace, String? managerId) {
    if (managerId == null) {
      return '${namespace.value}/';
    }
    return '${namespace.value}/$_managedMarker/${_escapeSegment(managerId)}/';
  }

  String _getFullKey(
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) {
    return '${_getPrefix(namespace, managerId)}$key';
  }

  /// Reads the file and upgrades entries written by oidc_cli 1.0.4 and
  /// earlier, which stored a named manager's entries as
  /// `<namespace>/<managerId>/<key>` and so were indistinguishable from the
  /// default manager's.
  ///
  /// Every namespace except `discoveryDocument` has keys without `/`, so the
  /// last `/` splits an old named entry into id and key. The new entry is
  /// added and the old one removed in the same atomic file replacement, so a
  /// failed write keeps the old entry on disk. A `discoveryDocument` key is a
  /// URL, so its old entries cannot be told from the default manager's;
  /// those are copied on read and the old entry stays (see
  /// [_copyLegacyDiscoveryEntry]).
  Future<Map<String, dynamic>> _readUpgraded() async {
    final data = await _read();
    final upgrades = <String, String>{}; // old key -> new key
    for (final namespace in OidcStoreNamespace.values) {
      if (namespace == OidcStoreNamespace.discoveryDocument) {
        continue;
      }
      final prefix = '${namespace.value}/';
      for (final oldKey in data.keys) {
        if (!oldKey.startsWith(prefix) || data[oldKey] is! String) {
          continue;
        }
        final rest = oldKey.substring(prefix.length);
        if (rest.startsWith('$_managedMarker/')) {
          continue; // already the current layout
        }
        final split = rest.lastIndexOf('/');
        if (split <= 0 || split == rest.length - 1) {
          continue; // a default entry, or not an old named entry
        }
        upgrades[oldKey] = _getFullKey(
          namespace,
          rest.substring(split + 1),
          rest.substring(0, split),
        );
      }
    }
    if (upgrades.isEmpty) {
      return data;
    }
    for (final entry in upgrades.entries) {
      final value = data.remove(entry.key);
      data.putIfAbsent(entry.value, () => value);
    }
    await _tryPersistUpgrade(data);
    return data;
  }

  Future<void> _tryPersistUpgrade(Map<String, dynamic> data) async {
    try {
      await _write(data);
    } on Exception catch (e) {
      // Keep serving the upgraded in-memory view. The file is untouched (the
      // write is atomic), so the old entries are still there next time.
      _logger.warn('Could not persist the store layout upgrade: $e');
    }
  }

  /// Copies `discoveryDocument/<managerId>/<url>` to the current layout.
  /// The old entry is kept: the default manager may own it.
  bool _copyLegacyDiscoveryEntry(
    Map<String, dynamic> data,
    OidcStoreNamespace namespace,
    String key,
    String managerId,
  ) {
    if (namespace != OidcStoreNamespace.discoveryDocument) {
      return false;
    }
    final newKey = _getFullKey(namespace, key, managerId);
    final oldValue = data['${namespace.value}/$managerId/$key'];
    if (data.containsKey(newKey) || oldValue is! String) {
      return false;
    }
    data[newKey] = oldValue;
    return true;
  }

  @override
  Future<void> init() async {}

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    final data = await _readUpgraded();
    final prefix = _getPrefix(namespace, managerId);
    final managedPrefix = '${namespace.value}/$_managedMarker/';
    return data.keys
        .where(
          (k) =>
              k.startsWith(prefix) &&
              // The default prefix is also a prefix of every managed entry.
              (managerId != null || !k.startsWith(managedPrefix)),
        )
        .map((k) => k.substring(prefix.length))
        .toSet();
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    final data = await _readUpgraded();
    if (managerId != null) {
      var copied = false;
      for (final key in keys) {
        copied |= _copyLegacyDiscoveryEntry(data, namespace, key, managerId);
      }
      if (copied) {
        await _tryPersistUpgrade(data);
      }
    }
    final result = <String, String>{};
    for (final key in keys) {
      final fullKey = _getFullKey(namespace, key, managerId);
      final value = data[fullKey];
      if (value != null) {
        result[key] = value.toString();
      }
    }
    return result;
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    final data = await _readUpgraded();
    for (final entry in values.entries) {
      final fullKey = _getFullKey(namespace, entry.key, managerId);
      data[fullKey] = entry.value;
    }
    await _write(data);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    final data = await _readUpgraded();
    for (final key in keys) {
      final fullKey = _getFullKey(namespace, key, managerId);
      data.remove(fullKey);
    }
    await _write(data);
  }

  /// Reads the CLI configuration from the store.
  Future<Map<String, dynamic>> getConfig() async {
    final data = await _read();
    return (data['config'] as Map<String, dynamic>?) ?? {};
  }

  /// Persists the CLI configuration to the store.
  Future<void> setConfig(Map<String, dynamic> config) async {
    final data = await _read();
    data['config'] = config;
    await _write(data);
  }
}
