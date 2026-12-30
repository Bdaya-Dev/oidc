import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:oidc_web_core/src/oidc_web_lock.dart';
import 'package:web/web.dart';

/// where to store the values when using the [OidcStoreNamespace.session] namespace.
enum OidcWebStoreSessionManagementLocation {
  /// sessionStorage
  sessionStorage,

  /// localStorage
  localStorage,
}

/// Whether [raw] (a value read straight from `localStorage`) is an
/// [OidcWebStore] `secureTokens` ciphertext envelope rather than legacy
/// plaintext.
///
/// Any value starting with `oidcenc.` counts, including envelope versions
/// this release can't decrypt. [OidcWebStore] reads those as a miss and
/// leaves them in place, so they survive a rollback to an older release.
///
/// Lets wrappers such as `OidcDefaultStore` find plaintext values. It is a
/// prefix check only: it does not prove the value decrypts.
bool isOidcWebEncryptedEnvelope(String raw) =>
    OidcWebCrypto.isEncryptedEnvelope(raw);

/// controls how [OidcWebStore] handles encrypting the
/// [OidcStoreNamespace.secureTokens] namespace at rest.
///
/// See [OidcWebStore] for the full threat model: this is defense-in-depth
/// against disk/backup scraping and casual inspection, **not** protection
/// against XSS.
enum OidcWebStoreEncryption {
  /// Encrypt `secureTokens` (AES-GCM via WebCrypto, key in IndexedDB) when
  /// possible.
  ///
  /// If WebCrypto or IndexedDB are unavailable (a non-secure-context origin,
  /// or IndexedDB disabled/ephemeral in some private-browsing modes), falls
  /// back to the previous plaintext-in-`localStorage` behavior, logging a
  /// one-shot warning naming exactly what is insecure and why. This is the
  /// default, and preserves backward compatibility: the package keeps
  /// working in every context it worked in before.
  preferred,

  /// Encrypt `secureTokens`, or throw an [OidcException] instead of ever
  /// writing plaintext.
  ///
  /// Reading an encrypted value throws too while its key can't be loaded, and
  /// leaves the value in place. With [preferred] such a value counts as
  /// missing.
  ///
  /// Opt-in, for deployments that would rather fail loudly than persist an
  /// unencrypted token.
  required,
}

/// {@template oidc_web_store}
/// an implementation of OidcStore for web that doesn't depend on flutter
///
/// ## Encryption at rest (`secureTokens`)
///
/// The [OidcStoreNamespace.secureTokens] namespace (access/refresh/id
/// tokens and the OIDC nonce) is encrypted at rest by default: AES-GCM via
/// WebCrypto, with a non-extractable key persisted in IndexedDB and a fresh
/// random IV per write. See [OidcWebStoreEncryption] to opt into a hard
/// failure instead of the default plaintext fallback when WebCrypto/
/// IndexedDB are unavailable.
///
/// **This is defense-in-depth against disk/backup scraping and casual
/// inspection (e.g. DevTools, a copied browser profile) -- it is NOT
/// protection against XSS.** A script running in this page's own origin can
/// call the exact same `crypto.subtle.decrypt`, or more simply just read
/// tokens back out through the `OidcStore` API after this code decrypts
/// them; a non-extractable key stops the raw key bytes from ever leaving
/// the browser, but doesn't stop same-origin `decrypt()` calls. Harden
/// against XSS itself (CSP, trusted types, dependency hygiene) and prefer a
/// BFF (tokens behind HttpOnly cookies) for high-value applications.
///
/// Each encrypted value belongs to the name it is stored under. A copy of it
/// under the name of another key or another manager doesn't decrypt and counts
/// as missing.
///
/// The first [getMany] converts what earlier versions stored: plaintext, also
/// from the [OidcWebStoreEncryption.preferred] fallback, and values that
/// 1.2.2 encrypted without their name. If a value can't be converted, it stays
/// as it is and is still used. Only plaintext with
/// [OidcWebStoreEncryption.required] throws. There is no way back: 1.2.2 counts
/// the converted values as missing, so after a downgrade users sign in again.
///
/// ## Several tabs
///
/// Tabs take turns to write, remove and convert `secureTokens`, with a
/// [lock of the browser](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API).
/// A tab that hangs with the lock holds up the others for about a second. The
/// browser has no locks on an origin that isn't secure (plain `http` other than
/// `localhost`), so there two tabs can still get in each other's way.
/// {@endtemplate}
class OidcWebStore implements OidcStore {
  /// {@macro oidc_web_store}

  /// {@macro oidc_default_store}
  const OidcWebStore({
    this.storagePrefix = 'oidc',
    this.webSessionManagementLocation =
        OidcWebStoreSessionManagementLocation.sessionStorage,
    this.encryption = OidcWebStoreEncryption.preferred,
  });

  /// prefix to put before the keys.
  ///
  /// by default this is `oidc`
  final String? storagePrefix;

  /// if true, we use the `sessionStorage` on web for the [OidcStoreNamespace.session] namespace.
  final OidcWebStoreSessionManagementLocation webSessionManagementLocation;

  /// controls how the [OidcStoreNamespace.secureTokens] namespace is
  /// encrypted at rest. Defaults to [OidcWebStoreEncryption.preferred].
  final OidcWebStoreEncryption encryption;

  /// the record key used to look up (and, if absent, generate) this store's
  /// `secureTokens` encryption key in [OidcWebCrypto].
  String get _cryptoRecordKey => storagePrefix ?? 'oidc';

  String _getKey(OidcStoreNamespace namespace, String key, String? managerId) {
    return [storagePrefix, managerId, namespace.value, key].nonNulls.join('.');
  }

  String _getNamespaceKeys(OidcStoreNamespace namespace, String? managerId) {
    return [
      storagePrefix,
      managerId,
      'keys',
      namespace.value,
    ].nonNulls.join('.');
  }

  @override
  Future<void> init() async {
    // Best-effort warm-up of the secureTokens encryption key so the
    // IndexedDB round trip doesn't land on the first token read/write.
    // Never throws: unavailability is handled lazily by getMany/setMany
    // (warn-once + plaintext fallback, or a required hard-fail).
    await OidcWebCrypto.warmUpKey(_cryptoRecordKey);
  }

  Future<void> _registerKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    // Read from the SAME per-manager bucket `_setAllKeys` writes to (keyed by
    // managerId); reading the default bucket corrupted per-manager key cleanup.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.union(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  }

  Future<void> _unRegisterKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    // Read from the SAME per-manager bucket `_setAllKeys` writes to (keyed by
    // managerId); reading the default bucket corrupted per-manager key cleanup.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.difference(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  }

  /// Whether the key index of [namespace] lives in `sessionStorage`, next to
  /// the values it lists.
  ///
  /// The [OidcStoreNamespace.session] values are per tab when they are kept in
  /// `sessionStorage`, so their index must be per tab too. In `localStorage`
  /// the index is shared by every tab, so a tab removing its own keys dropped
  /// the keys the other tabs still held, and keys of closed tabs stayed in it
  /// forever.
  bool _indexInSessionStorage(OidcStoreNamespace namespace) =>
      namespace == OidcStoreNamespace.session &&
      webSessionManagementLocation ==
          OidcWebStoreSessionManagementLocation.sessionStorage;

  Storage _indexStorage(OidcStoreNamespace namespace) =>
      _indexInSessionStorage(namespace)
      ? window.sessionStorage
      : window.localStorage;

  /// The keys that the index of [namespace] in [storage] lists. An index that
  /// cannot be read is rebuilt from the values stored there, so that damaged
  /// storage neither stops the app from starting nor hides a session from
  /// sign-out.
  Set<String> _readIndex(
    Storage storage,
    OidcStoreNamespace namespace,
    String? managerId,
  ) {
    final indexKey = _getNamespaceKeys(namespace, managerId);
    Object? decoded;
    try {
      decoded = jsonDecode(storage.getItem(indexKey) ?? '[]');
    } on FormatException {
      // Not JSON.
    }
    if (decoded is List && decoded.every((key) => key is String)) {
      return decoded.cast<String>().toSet();
    }
    final keys = {
      if (decoded is List) ...decoded.whereType<String>(),
      ..._storedKeys(storage, namespace, managerId),
    };
    storage.setItem(indexKey, jsonEncode(keys.toList()));
    return keys;
  }

  /// The keys of [namespace] that have a value in [storage].
  Set<String> _storedKeys(
    Storage storage,
    OidcStoreNamespace namespace,
    String? managerId,
  ) {
    final valuePrefix = _getKey(namespace, '', managerId);
    final ownList = _getNamespaceKeys(namespace, managerId);
    return {
      for (var i = 0; i < storage.length; i++)
        if (storage.key(i) case final name?
            when name.length > valuePrefix.length &&
                name.startsWith(valuePrefix) &&
                !_belongsToAnother(name, ownList))
          name.substring(valuePrefix.length),
    };
  }

  /// Whether [name] is a key list, or a value that another list than [ownList]
  /// names.
  ///
  /// A manager's id can contain the name of a namespace. Then its names begin
  /// like those of another manager, and only the lists say whose they are. A
  /// list that can't be read counts as naming the value if it is longer than
  /// [ownList], so if several can't be read, the value goes to the manager with
  /// the longest id, whichever list is rebuilt first.
  static bool _belongsToAnother(String name, String ownList) {
    for (final OidcStoreNamespace(value: namespace)
        in OidcStoreNamespace.values) {
      if ('.$name'.endsWith('.keys.$namespace')) {
        return true;
      }
      final inName = RegExp('(^|\\.)${RegExp.escape(namespace)}(?=\\..)');
      for (final match in inName.allMatches(name)) {
        final list =
            '${name.substring(0, match.start)}${match[1]}keys.$namespace';
        if (list != ownList &&
            _names(
              list,
              name.substring(match.end + 1),
              ifUnreadable: list.length > ownList.length,
            )) {
          return true;
        }
      }
    }
    return false;
  }

  /// Whether the key list stored under [list] names [key], or [ifUnreadable] if
  /// all or some of it can't be read.
  static bool _names(String list, String key, {required bool ifUnreadable}) {
    var isUnreadable = false;
    for (final storage in [window.localStorage, window.sessionStorage]) {
      if (storage.getItem(list) case final raw?) {
        Object? keys;
        try {
          keys = jsonDecode(raw);
        } on FormatException {
          // Not JSON.
        }
        if (keys is List && keys.contains(key)) {
          return true;
        }
        if (keys is! List || keys.any((key) => key is! String)) {
          isUnreadable = true;
        }
      }
    }
    return isUnreadable && ifUnreadable;
  }

  /// Moves the session index an earlier version kept in the shared
  /// `localStorage` into this tab's `sessionStorage`, and drops the shared
  /// entry.
  ///
  /// The old index is not trusted: it lists keys of every tab. The tab's own
  /// keys are rebuilt from the values in its `sessionStorage`, so a tab that
  /// was open during the upgrade (or is reloaded later) keeps exactly the keys
  /// it holds. This also runs for a tab with no index of its own when another
  /// tab already dropped the shared entry.
  void _migrateLegacySessionIndex(
    OidcStoreNamespace namespace,
    String? managerId,
  ) {
    final indexKey = _getNamespaceKeys(namespace, managerId);
    final session = window.sessionStorage;
    // A tab that has an index of its own and sees no shared entry has nothing
    // to migrate.
    if (session.getItem(indexKey) != null &&
        window.localStorage.getItem(indexKey) == null) {
      return;
    }
    final merged = {
      ..._readIndex(session, namespace, managerId),
      ..._storedKeys(session, namespace, managerId),
    };
    session.setItem(indexKey, jsonEncode(merged.toList()));
    window.localStorage.removeItem(indexKey);
  }

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (_indexInSessionStorage(namespace)) {
      _migrateLegacySessionIndex(namespace, managerId);
    }
    return _readIndex(_indexStorage(namespace), namespace, managerId);
  }

  Future<void> _setAllKeys(
    OidcStoreNamespace namespace,
    List<String> keys,
    String? managerId,
  ) async {
    _indexStorage(
      namespace,
    ).setItem(_getNamespaceKeys(namespace, managerId), jsonEncode(keys));
  }

  Future<Map<String, String>> _defaultGetMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    return keys
        .map(
          (key) => MapEntry(
            key,
            window.localStorage.getItem(_getKey(namespace, key, managerId)),
          ),
        )
        .purify();
  }

  void _defaultSetMany(
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) {
    for (final entry in values.entries) {
      window.localStorage.setItem(
        _getKey(namespace, entry.key, managerId),
        entry.value,
      );
    }
  }

  void _defaultRemoveMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) {
    for (final key in keys) {
      window.localStorage.removeItem(_getKey(namespace, key, managerId));
    }
  }

  /// How long another tab may keep the lock of [_inTurn] before this one goes
  /// on.
  ///
  /// The work takes milliseconds, so this only runs out when a tab hangs. A
  /// manager may hold its own lock meanwhile. Other tabs take that one over after
  /// three seconds, and the manager reads again after half of that.
  static const _lockWait = Duration(seconds: 1);

  /// Runs [body], which changes `secureTokens`, while no other tab of the app
  /// and no other store with this [storagePrefix] does.
  ///
  /// [body] only uses the storage and the encryption key, and takes no other
  /// lock, not even this one again. Whoever holds a lock already may call this:
  /// the locks are always taken in that order, so no two tabs wait for each
  /// other.
  ///
  /// If the browser has no locks here, [body] runs without one.
  Future<T> _inTurn<T>(Future<T> Function() body) async {
    final lock = await OidcWebLock.wait(
      'oidc.tokens.$_cryptoRecordKey',
      takeOverAfter: _lockWait,
    );
    try {
      return await body();
    } finally {
      lock?.release();
    }
  }

  /// The values of [keys] in [OidcStoreNamespace.secureTokens], decrypted.
  ///
  /// A value that fails to decrypt (wrong/rotated key, corrupt data, stored
  /// under another name, or an envelope version this release doesn't know) is
  /// dropped from the result -- a miss, never a throw -- and stays in
  /// `localStorage`.
  ///
  /// If the key can't be loaded, [OidcWebStoreEncryption.required] throws an
  /// [OidcException], so the caller can tell a session it can't read from no
  /// session at all.
  Future<Map<String, String>> _secureGetMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final raw = await _defaultGetMany(namespace, keys, managerId);
    if (raw.values.every(OidcWebCrypto.isCurrentFormat)) {
      return _decryptAll(namespace, raw, managerId);
    }
    return _inTurn(
      () async => _decryptAll(
        namespace,
        // Another tab can have changed the values before it was this one's turn.
        await _defaultGetMany(namespace, keys, managerId),
        managerId,
      ),
    );
  }

  /// The plain values of [stored]. Converts those of an earlier version, so
  /// with any of them it has to run [_inTurn].
  Future<Map<String, String>> _decryptAll(
    OidcStoreNamespace namespace,
    Map<String, String> stored,
    String? managerId,
  ) async {
    final result = <String, String>{};
    for (final MapEntry(:key, value: raw) in stored.entries) {
      final name = _getKey(namespace, key, managerId);
      final plain = OidcWebCrypto.isEncryptedEnvelope(raw)
          ? await OidcWebCrypto.decryptEnvelope(
              raw,
              recordKey: _cryptoRecordKey,
              name: name,
              requireKey: encryption == OidcWebStoreEncryption.required,
            )
          : raw;
      if (plain == null) {
        continue;
      }
      if (!OidcWebCrypto.isCurrentFormat(raw) &&
          !await _convert(name, raw, plain) &&
          encryption == OidcWebStoreEncryption.required &&
          !OidcWebCrypto.isEncryptedEnvelope(raw)) {
        throw OidcException(
          'OidcWebStore: secureTokens encryption is required '
          '(OidcWebStoreEncryption.required), but a plaintext value of an '
          'earlier version could not be encrypted for storagePrefix '
          '"$_cryptoRecordKey". It is unchanged.',
        );
      }
      result[key] = plain;
    }
    return result;
  }

  /// Replaces [raw], which an earlier version stored under [name], with [plain]
  /// in the current format. Returns whether [raw] is gone: if it can't be
  /// replaced, it stays.
  Future<bool> _convert(String name, String raw, String plain) async {
    final envelope = await OidcWebCrypto.encrypt(
      plain,
      recordKey: _cryptoRecordKey,
      name: name,
    );
    if (envelope == null) {
      return false;
    }
    // Without a lock, another tab can have changed the value by now.
    if (window.localStorage.getItem(name) == raw) {
      try {
        window.localStorage.setItem(name, envelope);
      } catch (_) {
        // The storage is full.
        return false;
      }
    }
    return true;
  }

  /// [values] as they are to be stored: every one of them encrypted.
  ///
  /// If encryption is unavailable (WebCrypto/IndexedDB missing) or fails for
  /// one, they all stay plaintext -- unless [encryption] is
  /// [OidcWebStoreEncryption.required], in which case an [OidcException] is
  /// thrown.
  Future<Map<String, String>> _encryptAll(
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final encrypted = <String, String>{};
    for (final entry in values.entries) {
      final envelope = await OidcWebCrypto.encrypt(
        entry.value,
        recordKey: _cryptoRecordKey,
        name: _getKey(namespace, entry.key, managerId),
      );
      if (envelope == null) {
        if (encryption == OidcWebStoreEncryption.required) {
          throw OidcException(
            'OidcWebStore: secureTokens encryption is required '
            '(OidcWebStoreEncryption.required) but WebCrypto/IndexedDB are '
            'unavailable for storagePrefix "$_cryptoRecordKey".',
          );
        }
        OidcWebCrypto.warnInsecureFallbackOnce(_cryptoRecordKey);
        return values;
      }
      encrypted[entry.key] = envelope;
    }
    return encrypted;
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        return _secureGetMany(namespace, keys, managerId);
      case OidcStoreNamespace.session:
        if (webSessionManagementLocation ==
            OidcWebStoreSessionManagementLocation.sessionStorage) {
          return keys
              .map(
                (key) => MapEntry(
                  key,
                  window.sessionStorage.getItem(
                    _getKey(namespace, key, managerId),
                  ),
                ),
              )
              .purify();
        }
        return _defaultGetMany(namespace, keys, managerId);
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.discoveryDocument:
      case OidcStoreNamespace.stateResponse:
        return _defaultGetMany(namespace, keys, managerId);
    }
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      return _inTurn(() async {
        final stored = await _encryptAll(namespace, values, managerId);
        // The list goes first, so that no value is ever stored without its key.
        await _registerKeyForNamespace(
          namespace,
          values.keys.toSet(),
          managerId,
        );
        _defaultSetMany(namespace, stored, managerId);
      });
    }
    await _registerKeyForNamespace(namespace, values.keys.toSet(), managerId);

    switch (namespace) {
      case OidcStoreNamespace.session:
        if (webSessionManagementLocation ==
            OidcWebStoreSessionManagementLocation.sessionStorage) {
          for (final element in values.entries) {
            window.sessionStorage.setItem(
              _getKey(namespace, element.key, managerId),
              element.value,
            );
          }
        } else {
          _defaultSetMany(namespace, values, managerId);
        }
      case OidcStoreNamespace.secureTokens:
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.stateResponse:
      case OidcStoreNamespace.discoveryDocument:
        _defaultSetMany(namespace, values, managerId);
    }
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      return _inTurn(() async {
        // The list goes last, so that a removal that was cut off can be
        // repeated.
        _defaultRemoveMany(namespace, keys, managerId);
        await _unRegisterKeyForNamespace(namespace, keys, managerId);
      });
    }
    await _unRegisterKeyForNamespace(namespace, keys, managerId);
    switch (namespace) {
      case OidcStoreNamespace.session:
        if (webSessionManagementLocation ==
            OidcWebStoreSessionManagementLocation.sessionStorage) {
          for (final element in keys) {
            window.sessionStorage.removeItem(
              _getKey(namespace, element, managerId),
            );
          }
        } else {
          _defaultRemoveMany(namespace, keys, managerId);
        }
      case OidcStoreNamespace.secureTokens:
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.discoveryDocument:
      case OidcStoreNamespace.stateResponse:
        _defaultRemoveMany(namespace, keys, managerId);
    }
  }
}

extension on Iterable<MapEntry<String, String?>> {
  Map<String, String> purify() {
    return Map.fromEntries(
      where((element) => element.value != null),
    ).cast<String, String>();
  }
}
