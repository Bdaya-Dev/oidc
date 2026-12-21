// ignore_for_file: lines_longer_than_80_chars

import 'dart:convert';

import 'package:async/async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'host_os_stub.dart' if (dart.library.io) 'host_os_io.dart' as host_os;
import 'html_stub.dart' if (dart.library.js_interop) 'html_web.dart' as html;
import 'web_secure_tokens_stub.dart'
    if (dart.library.js_interop) 'web_secure_tokens_web.dart'
    as web_tokens;

// coverage:ignore-line
final _logger = Logger('Oidc.DefaultStore');

/// where to store the values when using the [OidcStoreNamespace.session] namespace.
enum OidcDefaultStoreWebSessionManagementLocation {
  /// sessionStorage
  sessionStorage,

  /// localStorage
  localStorage,
}

/// {@template oidc_default_store}
/// The default [OidcStore] implementation for `package:oidc`
/// this relies on:
/// - for the [OidcStoreNamespace.secureTokens] namespace:
///     - with [OidcDefaultStore.secure] we use [FlutterSecureStorage] on native
///       platforms and AES-GCM encrypted `localStorage` (via `OidcWebStore`
///       from `package:oidc_web_core`) on web,
///     - with [OidcDefaultStore.insecure] (and, unless a
///       [FlutterSecureStorage] is passed, the deprecated unnamed constructor)
///       the values are stored UNENCRYPTED via `shared_preferences`.
/// - for the [OidcStoreNamespace.session] namespace
///     - we use `dart:html` for web,
///         - if [webSessionManagementLocation] is set to [OidcDefaultStoreWebSessionManagementLocation.sessionStorage]
///           we use [html.Window.sessionStorage].
///         - if it's set to [OidcDefaultStoreWebSessionManagementLocation.sessionStorage] we use [html.Window.localStorage].
///     - we use `shared_preferences` for other platforms
/// - for the [OidcStoreNamespace.state] namespace
///     - we use `package:universal_html` + `localStorage` for web.
///       this is a MUST and other implementations can't change this behavior, for the `samePage` navigation mode to work.
/// - `shared_preferences` for all other operations.
///
/// The non-secure `shared_preferences` persistence uses the modern
/// [SharedPreferencesAsync] API by default (see #301). You can inject your own
/// instance via the `sharedPreferencesAsync` constructor parameter to share it
/// with the rest of your app. The legacy synchronous [SharedPreferences] path
/// is still supported through the deprecated `sharedPreferences` parameter for
/// backward compatibility. On the default path, this store performs a one-time,
/// best-effort migration of its own keys from the legacy store into
/// [SharedPreferencesAsync] (see [OidcDefaultStore.new]).
/// {@endtemplate}
class OidcDefaultStore implements OidcStore {
  /// {@macro oidc_default_store}
  ///
  /// [sharedPreferencesAsync] lets you inject a [SharedPreferencesAsync]
  /// instance so this store shares the same async preferences as the rest of
  /// your app. When omitted (and no legacy [sharedPreferences] is provided),
  /// [init] creates a default [SharedPreferencesAsync] and runs a one-time,
  /// best-effort migration of this store's own keys from the legacy store (see
  /// `_migrateLegacyPrefsToAsyncIfNeeded`).
  ///
  /// [sharedPreferences] is the deprecated synchronous backend; passing it keeps
  /// the legacy behavior end-to-end (no migration, same data location).
  ///
  /// When no [secureStorageInstance] is given, the
  /// [OidcStoreNamespace.secureTokens] namespace is stored UNENCRYPTED, and when
  /// one is given but fails, this silently falls back to plaintext. Prefer
  /// [OidcDefaultStore.secure] or [OidcDefaultStore.insecure].
  @Deprecated(
    'Use OidcDefaultStore.secure() or OidcDefaultStore.insecure(). '
    'The default will become secure in 3.0.0.',
  )
  OidcDefaultStore({
    FlutterSecureStorage? secureStorageInstance,
    @Deprecated(
      'The synchronous SharedPreferences API is now legacy. Pass '
      '`sharedPreferencesAsync` (a SharedPreferencesAsync instance) instead. '
      'See https://pub.dev/packages/shared_preferences and issue #301.',
    )
    SharedPreferences? sharedPreferences,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this._(
         secureStorage: secureStorageInstance,
         sharedPreferences: sharedPreferences,
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
         strictSecure: false,
       );

  /// Creates a store that keeps the [OidcStoreNamespace.secureTokens] namespace
  /// (access/refresh/id tokens, PKCE `code_verifier`) in platform secure
  /// storage, via [createHardenedSecureStorage] unless
  /// [secureStorageInstance] is supplied.
  ///
  /// Differences from the deprecated unnamed constructor:
  /// - If secure storage throws on read/write/remove, an [OidcException] is
  ///   thrown. There is NO silent fallback to plaintext. Typical causes: an
  ///   unsigned macOS build using the data protection keychain (see
  ///   [recommendedMacOsOptions]), or Linux without `libsecret` / a running,
  ///   unlocked keyring daemon.
  /// - One-time migration: when a read finds no value in secure storage but a
  ///   plaintext (`shared_preferences`) value exists for the same key, the value
  ///   is written to secure storage and only after that write succeeds is the
  ///   plaintext copy deleted. If the write fails the plaintext is left intact
  ///   and an [OidcException] is thrown, so upgrading never logs users out. The
  ///   key registry (key names only, no secrets) stays in `shared_preferences`
  ///   and needs no migration. Writes and removals also clear any stale
  ///   plaintext copy of the key.
  ///
  /// On web, unless you pass [secureStorageInstance] explicitly, the
  /// [OidcStoreNamespace.secureTokens] namespace is encrypted at rest with
  /// AES-GCM through `OidcWebStore(encryption: OidcWebStoreEncryption.required)`
  /// from `package:oidc_web_core`. The key is non-extractable and lives in
  /// IndexedDB, so the `localStorage` values are ciphertext
  /// (`oidcenc.v1.<iv>.<ciphertext>`). Existing plaintext values are
  /// re-written encrypted the first time they are read. Like native `.secure()`
  /// this never falls back to plaintext: it throws an [OidcException] on a
  /// non-secure origin (plain `http` other than `localhost`) or when IndexedDB
  /// is unavailable.
  ///
  /// This is defense in depth against profile, disk and backup scraping. It is
  /// NOT protection against XSS: script running in your origin can ask the
  /// browser to decrypt. Prefer a BFF (tokens behind HttpOnly cookies) for
  /// high-value apps. Passing a `FlutterSecureStorage` on web instead gives
  /// you only obfuscation, because `flutter_secure_storage_web` keeps its AES
  /// key in the same `localStorage` as the data.
  OidcDefaultStore.secure({
    FlutterSecureStorage? secureStorageInstance,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this._(
         secureStorage: secureStorageInstance ?? createHardenedSecureStorage(),
         explicitSecureStorage: secureStorageInstance != null,
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
         strictSecure: true,
       );

  /// Creates a store that persists the [OidcStoreNamespace.secureTokens]
  /// namespace UNENCRYPTED in `shared_preferences` (`localStorage` on web).
  ///
  /// This is exactly the behavior of the deprecated unnamed constructor without
  /// a secure storage. Choose it only when you accept plaintext tokens at rest.
  OidcDefaultStore.insecure({
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this._(
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
         strictSecure: false,
         explicitInsecure: true,
       );

  OidcDefaultStore._({
    required this.storagePrefix,
    required this.webSessionManagementLocation,
    required bool strictSecure,
    bool explicitInsecure = false,
    this.secureStorage,
    bool explicitSecureStorage = true,
    SharedPreferences? sharedPreferences,
    SharedPreferencesAsync? sharedPreferencesAsync,
  }) : _strictSecure = strictSecure,
       _explicitInsecure = explicitInsecure,
       _explicitSecureStorage = explicitSecureStorage,
       _legacySharedPreferences = sharedPreferences,
       _injectedSharedPreferencesAsync = sharedPreferencesAsync;

  /// When true ([OidcDefaultStore.secure]), secure storage failures throw and
  /// plaintext values are migrated into secure storage.
  final bool _strictSecure;

  /// False when [OidcDefaultStore.secure] created its own hardened storage.
  final bool _explicitSecureStorage;

  /// True for [OidcDefaultStore.insecure]: plaintext was chosen on purpose.
  final bool _explicitInsecure;

  /// Encrypted delegate for the secureTokens namespace on web, set by [init]
  /// for `.secure()` without an injected [FlutterSecureStorage].
  OidcStore? _webSecureTokens;

  /// Recommended hardened [AndroidOptions] for storing OIDC tokens at rest.
  ///
  /// This is the `flutter_secure_storage` default (an Android-Keystore-backed
  /// RSA key wrapping an AES-GCM payload key), unchanged since v10. The
  /// `encryptedSharedPreferences` (Jetpack Security) backend was removed in
  /// v11, after v10 migrated data away from it. (RFC 9700 §4.9.3/§4.14.)
  static const AndroidOptions recommendedAndroidOptions =
      AndroidOptions.defaultOptions;

  /// Recommended hardened [IOSOptions] for storing OIDC tokens at rest.
  ///
  /// `accessibility` is [KeychainAccessibility.first_unlock_this_device]
  /// (the MSAL posture): the item survives a reboot so a backgrounded app can
  /// still refresh tokens after first unlock, but it is never iCloud-synced and
  /// never migrated to another device. `synchronizable` stays at its `false`
  /// default so the item is never written to the iCloud keychain.
  static const IOSOptions recommendedIOSOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  /// Recommended hardened [MacOsOptions] for storing OIDC tokens at rest.
  ///
  /// Mirrors [recommendedIOSOptions], and keeps `usesDataProtectionKeychain`
  /// at its default of `true`. The data protection keychain is the stronger
  /// store: items are bound to the app's code signature and team, and its
  /// accessibility classes (such as `first_unlock_this_device`) are enforced.
  /// The price is that the app has to be signed with the `keychain-access-groups`
  /// entitlement (Keychain Sharing), which needs a provisioning profile.
  ///
  /// An unsigned build (CI runners, `flutter run` without a team) or an app that
  /// can't ship that entitlement can opt out, per the `flutter_secure_storage`
  /// README, which says `usesDataProtectionKeychain: false` needs neither the
  /// entitlement nor a profile:
  ///
  /// ```dart
  /// OidcDefaultStore.secure(
  ///   secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
  ///     mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
  ///   ),
  /// );
  /// ```
  ///
  /// That falls back to the legacy file-based keychain: still encrypted and
  /// per-app, but without the data protection class guarantees.
  static const MacOsOptions recommendedMacOsOptions = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  /// Builds a [FlutterSecureStorage] configured with the hardened OIDC defaults
  /// ([recommendedAndroidOptions], [recommendedIOSOptions] and, unless you pass
  /// [mOptions], [recommendedMacOsOptions]).
  ///
  /// This is the default of [OidcDefaultStore.secure], so you normally do not
  /// need to call it. It is only useful to give the deprecated unnamed
  /// constructor the same at-rest posture:
  ///
  /// ```dart
  /// final store = OidcDefaultStore(
  ///   secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
  /// );
  /// ```
  ///
  /// Android uses [recommendedAndroidOptions] (the package default), so it is not
  /// passed explicitly here.
  ///
  /// The deprecated unnamed constructor does not use it by default, to preserve backward
  /// compatibility: callers that pass their own [FlutterSecureStorage], or rely
  /// on the `shared_preferences` fallback, are unaffected.
  static FlutterSecureStorage createHardenedSecureStorage({
    MacOsOptions mOptions = recommendedMacOsOptions,
  }) =>
      FlutterSecureStorage(iOptions: recommendedIOSOptions, mOptions: mOptions);

  /// instance of [FlutterSecureStorage] to use for the
  /// [OidcStoreNamespace.secureTokens] namespace.
  ///
  /// When this is `null`, the [OidcStoreNamespace.secureTokens] namespace falls
  /// back to `package:shared_preferences`, which is **not** secure (it is
  /// plaintext on most platforms and `localStorage` on web), except for
  /// [OidcDefaultStore.secure] on web, which encrypts through an internal
  /// `OidcWebStore` instead. For the hardened at-rest posture use
  /// [OidcDefaultStore.secure].
  ///
  /// On web `localStorage` is readable by any injected script (Browser-Based
  /// Apps BCP §8), and `flutter_secure_storage` there only obfuscates. Prefer a
  /// BFF (tokens behind HttpOnly cookies) for high-value apps.
  FlutterSecureStorage? secureStorage;

  /// One-shot guard so the plaintext-fallback warning is logged once, not per op.
  bool _warnedInsecureSecureTokens = false;

  /// Logs (once) that `secureTokens` is being persisted UNENCRYPTED. A warning
  /// for the deprecated unnamed constructor, where plaintext is an unnoticed
  /// default; a single info note for [OidcDefaultStore.insecure], where it was
  /// chosen explicitly.
  void _warnInsecureSecureTokensFallback() {
    if (_warnedInsecureSecureTokens) {
      return;
    }
    _warnedInsecureSecureTokens = true;
    if (_explicitInsecure) {
      _logger.info(
        'OidcDefaultStore.insecure(): the secureTokens namespace (access, '
        'refresh and id tokens, PKCE code_verifier) is stored UNENCRYPTED, as '
        'requested.',
      );
      return;
    }
    _logger.warning(
      'OidcDefaultStore: the secureTokens namespace (access, refresh and id '
      'tokens, PKCE code_verifier) is persisted UNENCRYPTED. Use '
      'OidcDefaultStore.secure() to encrypt it (platform secure storage on '
      'native, AES-GCM via OidcWebStore on web).',
    );
  }

  /// Legacy (synchronous) `shared_preferences` instance, if one was injected
  /// through the deprecated `sharedPreferences` constructor parameter.
  final SharedPreferences? _legacySharedPreferences;

  /// A caller-supplied [SharedPreferencesAsync] instance, if one was injected
  /// through the `sharedPreferencesAsync` constructor parameter.
  final SharedPreferencesAsync? _injectedSharedPreferencesAsync;

  /// The resolved non-secure persistence backend, populated by [init].
  _OidcPrefsBackend? _backend;
  _OidcPrefsBackend get _prefs => _backend!;

  /// prefix to put before the keys.
  ///
  /// by default this is `oidc`
  final String? storagePrefix;

  /// checks if the current platform is web.
  @visibleForTesting
  bool testIsWeb = kIsWeb;

  /// Whether the host OS (Windows/Linux) shares one `shared_preferences.json`
  /// between the legacy and async APIs. Defaults to the real OS; never derived
  /// from `defaultTargetPlatform`, which debug builds can override.
  @visibleForTesting
  bool testHostSharesPrefsFile = host_os.hostSharesPrefsFile;

  /// if true, we use the `sessionStorage` on web for the [OidcStoreNamespace.session] namespace.
  final OidcDefaultStoreWebSessionManagementLocation
  webSessionManagementLocation;

  /// true if [init] has been called with no exceptions.
  bool get didInit => initMemoizer.hasRun;

  /// Memoizer for the initialization process.
  @protected
  AsyncMemoizer<void> initMemoizer = AsyncMemoizer<void>();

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
    await initMemoizer.runOnce(() async {
      html.initWeb();
      if (_strictSecure && !_explicitSecureStorage && testIsWeb) {
        // flutter_secure_storage on web only obfuscates (its key sits in the
        // same localStorage), so encrypt through OidcWebStore instead. The
        // factory returns null off the web (conditional import).
        secureStorage = null;
        _webSecureTokens = web_tokens.createWebSecureTokensStore(
          storagePrefix: storagePrefix,
        );
        await _webSecureTokens?.init();
      }
      if (_strictSecure && secureStorage == null && _webSecureTokens == null) {
        throw const OidcException(
          'OidcDefaultStore.secure(): neither a FlutterSecureStorage nor an '
          'encrypted web store is available, so secure tokens cannot be '
          'stored without writing them in plaintext.',
        );
      }
      _backend ??= await _resolveBackend();
    });
  }

  /// Resolves which non-secure persistence backend [OidcDefaultStore] uses.
  ///
  /// Precedence:
  /// 1. An explicitly injected [SharedPreferencesAsync] (the caller owns its
  ///    lifecycle and any data migration).
  /// 2. The deprecated synchronous [SharedPreferences] (kept end-to-end so its
  ///    data location never moves — full backward compatibility).
  /// 3. The default: a fresh [SharedPreferencesAsync], after a one-time
  ///    best-effort migration of this store's keys from the legacy store.
  Future<_OidcPrefsBackend> _resolveBackend() async {
    if (_injectedSharedPreferencesAsync case final injected?) {
      return _OidcAsyncPrefsBackend(injected);
    }
    if (_legacySharedPreferences case final legacy?) {
      return _OidcLegacyPrefsBackend(legacy);
    }
    final async = SharedPreferencesAsync();
    // On web the `shared_preferences` backend is never exercised (session/state
    // go through window.localStorage), and there the async API shares the same
    // localStorage as the legacy one, so there is nothing to migrate.
    if (!testIsWeb) {
      await _migrateLegacyPrefsToAsyncIfNeeded(async);
    }
    return _OidcAsyncPrefsBackend(async);
  }

  /// One-time, best-effort copy of this store's own keys from the legacy
  /// synchronous `shared_preferences` store into [async].
  ///
  /// The two APIs do not always share the same platform storage: on Android the
  /// legacy API is backed by `SharedPreferences` while [SharedPreferencesAsync]
  /// defaults to DataStore Preferences, so data written before this package
  /// adopted the async API would otherwise appear lost after an upgrade. (On
  /// iOS/macOS/Windows/Linux both APIs read the same underlying store, but the
  /// legacy API prefixes every key with `flutter.`, so the unprefixed async keys
  /// are still new entries and the copy still runs; the `flutter.` originals
  /// stay behind.) See the `shared_preferences` README section
  /// "SharedPreferences vs SharedPreferencesAsync vs SharedPreferencesWithCache"
  /// and issue #301.
  ///
  /// Only keys under [storagePrefix] are migrated (never the whole app store),
  /// the copy runs once (guarded by a marker written into [async]), and existing
  /// async values are never overwritten.
  Future<void> _migrateLegacyPrefsToAsyncIfNeeded(
    SharedPreferencesAsync async,
  ) async {
    final prefix = storagePrefix;
    // Without a prefix we cannot scope the migration to this package's keys, so
    // we skip it rather than copying the entire (potentially large) app store.
    if (prefix == null || prefix.isEmpty) {
      return;
    }
    final migrationMarkerKey = '$prefix.__oidc_async_migration_done';
    try {
      if (await async.getBool(migrationMarkerKey) ?? false) {
        return;
      }
      final legacy = await SharedPreferences.getInstance();
      final ownedKeys = legacy.getKeys().where(
        (key) => key.startsWith('$prefix.'),
      );
      for (final key in ownedKeys) {
        final value = legacy.get(key);
        if (value is String) {
          if (await async.getString(key) == null) {
            await async.setString(key, value);
          }
        } else if (value is List) {
          if (await async.getStringList(key) == null) {
            await async.setStringList(key, value.cast<String>());
          }
        }
      }
      await async.setBool(migrationMarkerKey, true);
    } catch (e) {
      // coverage:ignore-start
      _logger.warning(
        'OidcDefaultStore: failed to migrate legacy shared_preferences data to '
        'SharedPreferencesAsync; existing values under "$prefix" may need to be '
        're-established. Error: $e',
      );
      // coverage:ignore-end
    }
  }

  Future<void> _registerKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    // Read from the SAME per-manager bucket we write to below: `_setAllKeys`
    // is keyed by `managerId`, so reading the default (null) bucket here made
    // register/unregister operate on a different key set than the writes,
    // corrupting per-manager key cleanup in multi-manager apps.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.union(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  }

  Future<void> _unRegisterKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    // Read from the SAME per-manager bucket we write to below: `_setAllKeys`
    // is keyed by `managerId`, so reading the default (null) bucket here made
    // register/unregister operate on a different key set than the writes,
    // corrupting per-manager key cleanup in multi-manager apps.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.difference(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  }

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (testIsWeb) {
      final keysRaw =
          html.window.localStorage.getItem(
            _getNamespaceKeys(namespace, managerId),
          ) ??
          '[]';
      return (jsonDecode(keysRaw) as List).cast<String>().toSet();
    } else {
      return (await _prefs.getStringList(
            _getNamespaceKeys(namespace, managerId),
          ))?.toSet() ??
          {};
    }
  }

  Future<void> _setAllKeys(
    OidcStoreNamespace namespace,
    List<String> keys,
    String? managerId,
  ) async {
    if (testIsWeb) {
      html.window.localStorage.setItem(
        _getNamespaceKeys(namespace, managerId),
        jsonEncode(keys),
      );
    } else {
      await _prefs.setStringList(_getNamespaceKeys(namespace, managerId), keys);
    }
  }

  Future<Map<String, String>> _defaultGetMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    if (testIsWeb) {
      return keys
          .map(
            (key) => MapEntry(
              key,
              html.window.localStorage.getItem(
                _getKey(namespace, key, managerId),
              ),
            ),
          )
          .purify();
    } else {
      final entries = await Future.wait(
        keys.map(
          (key) async => MapEntry(
            key,
            await _prefs.getString(_getKey(namespace, key, managerId)),
          ),
        ),
      );
      return entries.purify();
    }
  }

  Future<void> _defaultSetMany(
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    if (testIsWeb) {
      for (final entry in values.entries) {
        html.window.localStorage.setItem(
          _getKey(namespace, entry.key, managerId),
          entry.value,
        );
      }
    } else {
      await Future.wait(
        values.entries.map(
          (entry) => _prefs.setString(
            _getKey(namespace, entry.key, managerId),
            entry.value,
          ),
        ),
      );
    }
  }

  Future<void> _defaultRemoveMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    if (testIsWeb) {
      for (final key in keys) {
        html.window.localStorage.removeItem(_getKey(namespace, key, managerId));
      }
    } else {
      await Future.wait(
        keys.map((key) => _prefs.remove(_getKey(namespace, key, managerId))),
      );
    }
  }

  OidcException _secureStorageFailure(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) {
    return OidcException(
      'OidcDefaultStore.secure(): secure storage failed to $operation the '
      'secureTokens namespace, and no plaintext fallback is used. Common '
      'platform causes: an unsigned macOS build using the data protection '
      'keychain (sign it with Keychain Sharing, or use '
      'OidcDefaultStore.createHardenedSecureStorage with '
      'MacOsOptions(usesDataProtectionKeychain: false)); Linux needs '
      'libsecret and a running, unlocked keyring daemon (e.g. gnome-keyring); '
      'Android needs minSdk 24 and a working Keystore. Fix the platform setup, '
      'or use OidcDefaultStore.insecure() to accept plaintext tokens at rest.',
      internalException: error,
      internalStackTrace: stackTrace,
    );
  }

  Future<Map<String, String>> _strictGetMany(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final res = <String, String>{};
    // Sequential on purpose, see flutter_secure_storage issue #381.
    for (final k in keys) {
      String? value;
      try {
        value = await storage.read(key: _getKey(namespace, k, managerId));
      } catch (e, st) {
        throw _secureStorageFailure('read', e, st);
      }
      value ??= await _migratePlaintextToSecure(
        storage,
        namespace,
        k,
        managerId,
      );
      if (value != null) {
        res[k] = value;
      }
    }
    return res;
  }

  /// Moves one key from plaintext prefs into secure storage. The plaintext copy
  /// is deleted only after the secure write succeeded.
  Future<String?> _migratePlaintextToSecure(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) async {
    final plaintext = (await _defaultGetMany(namespace, {key}, managerId))[key];
    if (plaintext == null) {
      return null;
    }
    try {
      await storage.write(
        key: _getKey(namespace, key, managerId),
        value: plaintext,
      );
    } catch (e, st) {
      throw _secureStorageFailure('migrate a plaintext value into', e, st);
    }
    await _removePlaintextBestEffort(namespace, {key}, managerId);
    return plaintext;
  }

  Future<void> _removePlaintextBestEffort(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      await _defaultRemoveMany(namespace, keys, managerId);
    } catch (e) {
      // coverage:ignore-start
      _logger.warning(
        'OidcDefaultStore.secure(): could not delete the plaintext copy of '
        'migrated secure tokens: $e',
      );
      // coverage:ignore-end
    }
    if (testIsWeb) {
      return;
    }
    // Installs from before the async API (#301) may still hold a plaintext
    // copy under the legacy `flutter.` key prefix, and the one-time migration
    // copies but never removes.
    try {
      if (testHostSharesPrefsFile) {
        // The legacy and async APIs share ONE shared_preferences.json here,
        // each with its own write-back cache loaded once. A legacy remove
        // would write its stale snapshot back and erase everything written
        // through the async API since init (app keys, the migration marker,
        // OIDC state). So delete the `flutter.`-prefixed entry through the
        // async instance and never touch the legacy one. (An injected
        // SharedPreferencesAsync with a custom `fileName` points at a
        // different file than the legacy copy, so that copy cannot be removed
        // from there; the caller owns data migration in that case.)
        for (final key in keys) {
          await _prefs.remove('flutter.${_getKey(namespace, key, managerId)}');
        }
      } else {
        // Separate native stores (Android) or an atomic per-key native remove
        // (iOS/macOS), so the legacy remove cannot clobber async data.
        final legacy = await SharedPreferences.getInstance();
        for (final key in keys) {
          await legacy.remove(_getKey(namespace, key, managerId));
        }
      }
    } catch (e) {
      // coverage:ignore-start
      _logger.warning(
        'OidcDefaultStore.secure(): could not delete the legacy '
        'shared_preferences copy of migrated secure tokens: $e',
      );
      // coverage:ignore-end
    }
  }

  Future<void> _strictSetMany(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    try {
      for (final entry in values.entries) {
        await storage.write(
          key: _getKey(namespace, entry.key, managerId),
          value: entry.value,
        );
      }
    } catch (e, st) {
      throw _secureStorageFailure('write', e, st);
    }
    await _removePlaintextBestEffort(namespace, values.keys.toSet(), managerId);
  }

  Future<void> _strictRemoveMany(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      for (final key in keys) {
        await storage.delete(key: _getKey(namespace, key, managerId));
      }
    } catch (e, st) {
      throw _secureStorageFailure('remove', e, st);
    }
    await _removePlaintextBestEffort(namespace, keys, managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        if (_webSecureTokens case final web?) {
          return web.getMany(namespace, keys: keys, managerId: managerId);
        }
        // secure storage might not be supported in all platforms,
        // so we fallback to normal storage if that's the case.
        if (secureStorage case final secureStorage?) {
          if (_strictSecure) {
            return _strictGetMany(secureStorage, namespace, keys, managerId);
          }
          // optimally we would make these operations concurrent, but due to this issue we can't.
          // see https://github.com/mogol/flutter_secure_storage/issues/381#issuecomment-1128636818
          try {
            final res = <String, String>{};
            for (final k in keys) {
              final v = await secureStorage.read(
                key: _getKey(namespace, k, managerId),
              );
              if (v != null) {
                res[k] = v;
              }
            }
            return res;
          } catch (e) {
            // coverage:ignore-start
            _logger.warning(
              'tried reading secure tokens using package:flutter_secure_storage,'
              ' but it failed, falling back to using package:shared_pereferences, which is not secure.',
            );
            return _defaultGetMany(namespace, keys, managerId);
            // coverage:ignore-end
          }
        } else {
          _warnInsecureSecureTokensFallback();
          return _defaultGetMany(namespace, keys, managerId);
        }
      case OidcStoreNamespace.session:
        if (testIsWeb &&
            webSessionManagementLocation ==
                OidcDefaultStoreWebSessionManagementLocation.sessionStorage) {
          return keys
              .map(
                (key) => MapEntry(
                  key,
                  html.window.sessionStorage.getItem(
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
    await _registerKeyForNamespace(namespace, values.keys.toSet(), managerId);

    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        if (_webSecureTokens case final web?) {
          await web.setMany(namespace, values: values, managerId: managerId);
          return;
        }
        if (secureStorage case final secureStorage?) {
          if (_strictSecure) {
            await _strictSetMany(secureStorage, namespace, values, managerId);
            return;
          }
          try {
            for (final entry in values.entries) {
              await secureStorage.write(
                key: _getKey(namespace, entry.key, managerId),
                value: entry.value,
              );
            }
          } catch (e) {
            // coverage:ignore-start
            _logger.warning(
              'tried writing secure tokens using package:flutter_secure_storage,'
              ' but it failed, falling back to using package:shared_pereferences, which is not secure.',
            );
            return _defaultSetMany(namespace, values, managerId);
            // coverage:ignore-end
          }
        } else {
          _warnInsecureSecureTokensFallback();
          return _defaultSetMany(namespace, values, managerId);
        }

      case OidcStoreNamespace.session:
        if (testIsWeb &&
            webSessionManagementLocation ==
                OidcDefaultStoreWebSessionManagementLocation.sessionStorage) {
          for (final element in values.entries) {
            html.window.sessionStorage.setItem(
              _getKey(namespace, element.key, managerId),
              element.value,
            );
          }
        } else {
          await _defaultSetMany(namespace, values, managerId);
        }
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.stateResponse:
      case OidcStoreNamespace.discoveryDocument:
        await _defaultSetMany(namespace, values, managerId);
    }
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await _unRegisterKeyForNamespace(namespace, keys, managerId);
    // final mappedKeys = keys.map((e) => _getKey(namespace, e)).toSet();
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        if (_webSecureTokens case final web?) {
          await web.removeMany(namespace, keys: keys, managerId: managerId);
          return;
        }
        if (_strictSecure && secureStorage != null) {
          await _strictRemoveMany(secureStorage!, namespace, keys, managerId);
          return;
        }
        try {
          if (secureStorage case final secureStorage?) {
            for (final key in keys) {
              await secureStorage.delete(
                key: _getKey(namespace, key, managerId),
              );
            }
          } else {
            _warnInsecureSecureTokensFallback();
            await _defaultRemoveMany(namespace, keys, managerId);
          }
        } catch (e) {
          // coverage:ignore-start
          _logger.warning(
            'tried removing secure tokens using package:flutter_secure_storage,'
            ' but it failed, falling back to reading using package:shared_pereferences, which is not secure.',
          );
          await _defaultRemoveMany(namespace, keys, managerId);
          // coverage:ignore-end
        }
      case OidcStoreNamespace.session:
        if (testIsWeb &&
            webSessionManagementLocation ==
                OidcDefaultStoreWebSessionManagementLocation.sessionStorage) {
          for (final element in keys) {
            html.window.sessionStorage.removeItem(
              _getKey(namespace, element, managerId),
            );
          }
        } else {
          await _defaultRemoveMany(namespace, keys, managerId);
        }
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.discoveryDocument:
      case OidcStoreNamespace.stateResponse:
        await _defaultRemoveMany(namespace, keys, managerId);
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

/// Minimal async persistence surface shared by the legacy [SharedPreferences]
/// and the modern [SharedPreferencesAsync] backends, so the rest of
/// [OidcDefaultStore] can stay backend-agnostic (see issue #301).
abstract class _OidcPrefsBackend {
  Future<List<String>?> getStringList(String key);
  Future<void> setStringList(String key, List<String> value);
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
}

/// Adapts the deprecated synchronous [SharedPreferences] to
/// [_OidcPrefsBackend]. Kept for backward compatibility with the deprecated
/// `sharedPreferences` constructor parameter.
class _OidcLegacyPrefsBackend implements _OidcPrefsBackend {
  _OidcLegacyPrefsBackend(this._prefs);

  final SharedPreferences _prefs;

  @override
  Future<List<String>?> getStringList(String key) async =>
      _prefs.getStringList(key);

  @override
  Future<void> setStringList(String key, List<String> value) =>
      _prefs.setStringList(key, value);

  @override
  Future<String?> getString(String key) async => _prefs.getString(key);

  @override
  Future<void> setString(String key, String value) =>
      _prefs.setString(key, value);

  @override
  Future<void> remove(String key) => _prefs.remove(key);
}

/// Adapts [SharedPreferencesAsync] (the default, non-legacy backend) to
/// [_OidcPrefsBackend].
class _OidcAsyncPrefsBackend implements _OidcPrefsBackend {
  _OidcAsyncPrefsBackend(this._prefs);

  final SharedPreferencesAsync _prefs;

  @override
  Future<List<String>?> getStringList(String key) => _prefs.getStringList(key);

  @override
  Future<void> setStringList(String key, List<String> value) =>
      _prefs.setStringList(key, value);

  @override
  Future<String?> getString(String key) => _prefs.getString(key);

  @override
  Future<void> setString(String key, String value) =>
      _prefs.setString(key, value);

  @override
  Future<void> remove(String key) => _prefs.remove(key);
}
