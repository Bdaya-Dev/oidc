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
      final data = jsonDecode(content);
      if (data is Map<String, dynamic>) {
        return data;
      }
      _logger.err('Ignoring the store file: it is not a JSON object.');
      return {};
    } on Exception catch (e) {
      // Only the type: a FormatException quotes the file, tokens included.
      _logger.err('Error reading store file: ${e.runtimeType}');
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

  /// Reads the file. For a named manager, first upgrades that manager's
  /// entries written by oidc_cli 1.0.4 and earlier.
  ///
  /// 1.0.4 stored them as `<namespace>/<managerId>/<key>`, the same shape as a
  /// default entry whose key starts with `<managerId>/`. The manager id is
  /// never inferred from a stored key (keys such as
  /// `client_registration.<issuer URL>` contain `/`). Only the id the caller
  /// passes is used: every `<namespace>/<managerId>/...` entry for exactly that
  /// id moves to the current layout. The new entries are added and the old
  /// ones removed in one atomic file replacement, so a failed write keeps the
  /// old entries on disk. `discoveryDocument` entries are copied and the old
  /// entry stays, because the default manager's URL keys can have the same
  /// shape. A `null` id never moves anything.
  ///
  /// Until a named manager has run once, its old entries are still in the file
  /// in the default shape. [getAllKeys] leaves them out of the default
  /// manager's listing, so a sweep cannot delete them.
  Future<Map<String, dynamic>> _readUpgraded(String? managerId) async {
    final data = await _read();
    // An id of `@` would make the old prefix the current managed prefix.
    if (managerId == null || managerId == _managedMarker) {
      return data;
    }
    final upgrades = <String, String>{}; // old key -> new key
    for (final namespace in OidcStoreNamespace.values) {
      final oldPrefix = '${namespace.value}/$managerId/';
      final newPrefix = _getPrefix(namespace, managerId);
      for (final oldKey in data.keys) {
        if (oldKey.startsWith(oldPrefix) && data[oldKey] is String) {
          upgrades[oldKey] = '$newPrefix${oldKey.substring(oldPrefix.length)}';
        }
      }
    }
    var changed = false;
    for (final entry in upgrades.entries) {
      final isDiscovery = entry.key.startsWith(
        '${OidcStoreNamespace.discoveryDocument.value}/',
      );
      final value = isDiscovery ? data[entry.key] : data.remove(entry.key);
      if (!isDiscovery) {
        changed = true;
      }
      if (!data.containsKey(entry.value)) {
        data[entry.value] = value;
        changed = true;
      }
    }
    if (changed) {
      await _tryPersistUpgrade(data);
    }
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

  @override
  Future<void> init() async {}

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    final data = await _readUpgraded(managerId);
    final prefix = _getPrefix(namespace, managerId);
    final managedPrefix = '${namespace.value}/$_managedMarker/';
    final keys = data.keys
        .where(
          (k) =>
              k.startsWith(prefix) &&
              // The default prefix is also a prefix of every managed entry.
              (managerId != null || !k.startsWith(managedPrefix)),
        )
        .map((k) => k.substring(prefix.length));
    if (managerId != null ||
        namespace == OidcStoreNamespace.discoveryDocument) {
      return keys.toSet();
    }
    // Outside discoveryDocument, a default key only holds `/` when it is a
    // client registration. Anything else with a `/` may be a named manager's
    // old entry, so it is not listed. Exact-key get, set and remove still work.
    return keys
        .where(
          (k) =>
              !k.contains('/') ||
              k.startsWith(OidcUserManagerBase.clientRegistrationKeyPrefix),
        )
        .toSet();
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    final data = await _readUpgraded(managerId);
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
    final data = await _readUpgraded(managerId);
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
    final data = await _readUpgraded(managerId);
    for (final key in keys) {
      final fullKey = _getFullKey(namespace, key, managerId);
      data.remove(fullKey);
    }
    await _write(data);
  }

  /// Removes the stored tokens of the default manager. The configuration and
  /// the client registration stay.
  ///
  /// Unlike the [OidcStore] methods, which treat a file that can't be read as
  /// empty, this throws when the file can't be read, parsed or replaced, so
  /// that a session which is still stored is never taken for a removed one.
  Future<void> removeSession() async {
    if (!file.existsSync()) {
      return;
    }
    final content = file.readAsStringSync();
    if (content.isEmpty) {
      return;
    }
    final data = jsonDecode(content);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('The store file is not a JSON object.');
    }
    final prefix = _getPrefix(OidcStoreNamespace.secureTokens, null);
    final before = data.length;
    data.removeWhere(
      (key, _) =>
          key.startsWith(prefix) &&
          !key
              .substring(prefix.length)
              .startsWith(OidcUserManagerBase.clientRegistrationKeyPrefix),
    );
    if (data.length != before) {
      await _write(data);
    }
  }

  /// Reads the CLI configuration from the store.
  Future<Map<String, dynamic>> getConfig() async {
    final config = (await _read())['config'];
    if (config is Map<String, dynamic>) {
      return config;
    }
    if (config != null) {
      _logger.err('Ignoring the stored config: it is not a JSON object.');
    }
    return {};
  }

  /// Persists the CLI configuration to the store.
  Future<void> setConfig(Map<String, dynamic> config) async {
    final data = await _read();
    data['config'] = config;
    await _write(data);
  }
}
