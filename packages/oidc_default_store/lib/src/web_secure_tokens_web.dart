import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:web/web.dart' as web;

import 'web_secure_tokens.dart';

/// Creates the encrypted `secureTokens` delegate used by
/// `OidcDefaultStore` (secure by default) on web.
///
/// It wraps an [OidcWebStore] with [OidcWebStoreEncryption.required] (AES-GCM,
/// non-extractable key in IndexedDB, never plaintext), which also converts the
/// values of earlier versions, and deletes what 2.x can have left behind.
WebSecureTokensStore? createWebSecureTokensStore({
  required String? storagePrefix,
}) => _WebSecureTokensStore(
  storagePrefix,
  OidcWebStore(
    storagePrefix: storagePrefix,
    encryption: OidcWebStoreEncryption.required,
  ),
);

class _WebSecureTokensStore implements WebSecureTokensStore {
  _WebSecureTokensStore(this._storagePrefix, this._inner);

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
    final found = {
      for (final key in keys)
        if (_plaintext(key, managerId) case final value?) key: value,
    };
    if (found.isEmpty) {
      return;
    }
    final listed = await getAllKeys(namespace, managerId: managerId);
    for (final MapEntry(:key, :value) in found.entries) {
      // A tab that still runs 2.x can have saved a new token since.
      if (!listed.contains(key) && _plaintext(key, managerId) == value) {
        web.window.localStorage.removeItem(_rawKey(key, managerId));
      }
    }
  }

  String? _plaintext(String key, String? managerId) {
    final raw = web.window.localStorage.getItem(_rawKey(key, managerId));
    return raw == null || isOidcWebEncryptedEnvelope(raw) ? null : raw;
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await removeUnlisted(namespace, keys: keys, managerId: managerId);
    return _inner.getMany(namespace, keys: keys, managerId: managerId);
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
