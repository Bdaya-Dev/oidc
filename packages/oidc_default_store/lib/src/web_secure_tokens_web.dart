import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:web/web.dart' as web;

import 'web_secure_tokens.dart';

/// Creates the encrypted `secureTokens` delegate used by
/// `OidcDefaultStore` (secure by default) on web.
///
/// It wraps an [OidcWebStore] with [OidcWebStoreEncryption.required] (AES-GCM,
/// non-extractable key in IndexedDB, never plaintext) and re-writes legacy
/// plaintext values encrypted when they are read.
WebSecureTokensStore? createWebSecureTokensStore({
  required String? storagePrefix,
}) => _MigratingWebSecureTokensStore(
  storagePrefix,
  OidcWebStore(
    storagePrefix: storagePrefix,
    encryption: OidcWebStoreEncryption.required,
  ),
);

class _MigratingWebSecureTokensStore implements WebSecureTokensStore {
  _MigratingWebSecureTokensStore(this._storagePrefix, this._inner);

  final String? _storagePrefix;
  final OidcWebStore _inner;

  // Same key scheme as OidcWebStore and OidcDefaultStore, so the raw lookup
  // hits the entry the encrypted store reads.
  String _rawKey(String key, String? managerId) => [
    _storagePrefix,
    managerId,
    OidcStoreNamespace.secureTokens.value,
    key,
  ].nonNulls.join('.');

  @override
  Future<void> init() => _inner.init();

  @override
  Future<void> removeUnlisted(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    final listed = await getAllKeys(namespace, managerId: managerId);
    for (final key in keys) {
      if (!listed.contains(key) && _hasPlaintext(key, managerId)) {
        web.window.localStorage.removeItem(_rawKey(key, managerId));
      }
    }
  }

  bool _hasPlaintext(String key, String? managerId) {
    final raw = web.window.localStorage.getItem(_rawKey(key, managerId));
    return raw != null && !isOidcWebEncryptedEnvelope(raw);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await removeUnlisted(namespace, keys: keys, managerId: managerId);
    final result = await _inner.getMany(
      namespace,
      keys: keys,
      managerId: managerId,
    );
    // OidcWebStore reads legacy plaintext through unchanged; encrypt it now so
    // the default store leaves nothing in the clear after the first read.
    //
    // Known limit: tabs do not wait for each other. If another tab removes or
    // replaces the token while this one encrypts it, the old value is written
    // back. That takes one WebCrypto call (init() has loaded the key) and
    // happens at most once per key. Checking the entry again before the write
    // would not close the gap, because localStorage gives tabs no ordering:
    // every token write and removal in every tab would have to share a lock.
    final legacy = {
      for (final MapEntry(:key, :value) in result.entries)
        if (_hasPlaintext(key, managerId)) key: value,
    };
    if (legacy.isNotEmpty) {
      await _inner.setMany(namespace, values: legacy, managerId: managerId);
    }
    return result;
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) => _inner.setMany(namespace, values: values, managerId: managerId);

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _inner.removeMany(namespace, keys: keys, managerId: managerId);

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) => _inner.getAllKeys(namespace, managerId: managerId);
}
