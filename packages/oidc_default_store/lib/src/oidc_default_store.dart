// ignore_for_file: lines_longer_than_80_chars

import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
///     - by default ([OidcDefaultStore.new], or its alias
///       [OidcDefaultStore.secure]) we use [FlutterSecureStorage] on native
///       platforms and AES-GCM encrypted `localStorage` (via `OidcWebStore`
///       from `package:oidc_web_core`) on web,
///     - with [OidcDefaultStore.insecure] the values are stored UNENCRYPTED
///       via `shared_preferences`.
/// - for the [OidcStoreNamespace.session] namespace
///     - we use `dart:html` for web,
///         - if [webSessionManagementLocation] is set to [OidcDefaultStoreWebSessionManagementLocation.sessionStorage]
///           we use [html.Window.sessionStorage].
///         - if it's set to [OidcDefaultStoreWebSessionManagementLocation.localStorage] we use [html.Window.localStorage].
///     - we use `shared_preferences` for other platforms
/// - for the [OidcStoreNamespace.state] namespace
///     - we use `package:universal_html` + `localStorage` for web.
///       this is a MUST and other implementations can't change this behavior, for the `samePage` navigation mode to work.
/// - `shared_preferences` for all other operations.
///
/// The non-secure `shared_preferences` persistence uses the modern
/// [SharedPreferencesAsync] API by default. You can inject your own
/// instance via the `sharedPreferencesAsync` constructor parameter to share it
/// with the rest of your app. On the default path, this store performs a
/// one-time, best-effort migration of its own keys from the legacy synchronous
/// [SharedPreferences] store into [SharedPreferencesAsync] (see
/// [OidcDefaultStore.new]).
/// {@endtemplate}
class OidcDefaultStore implements OidcStore {
  /// {@macro oidc_default_store}
  ///
  /// Keeps the [OidcStoreNamespace.secureTokens] namespace (access, refresh
  /// and id tokens, the PKCE `code_verifier`) in platform secure storage, via
  /// [createHardenedSecureStorage] unless [secureStorageInstance] is supplied.
  /// [OidcDefaultStore.secure] is the same constructor under an explicit name.
  /// Use [OidcDefaultStore.insecure] to keep tokens in plaintext on purpose.
  ///
  /// - If secure storage throws on read/write/remove, an [OidcException] is
  ///   thrown. There is NO fallback to plaintext. Typical causes: an unsigned
  ///   macOS build using the data protection keychain (see
  ///   [recommendedMacOsOptions]), or Linux without `libsecret` and a running,
  ///   unlocked keyring daemon with a default keyring.
  /// - On Android the tokens have a file and a Keystore key of their own, apart
  ///   from any other `FlutterSecureStorage` in the app. See
  ///   [recommendedAndroidOptions] for what happens when the key doesn't work.
  /// - If your app passed a [secureStorageInstance] in 2.x, keep passing it.
  ///   Without it the store looks in a different place on Android and web, so
  ///   users there are signed out once and the old encrypted tokens stay on the
  ///   device.
  /// - Plaintext migration: when a read finds no value in secure storage but a
  ///   plaintext (`shared_preferences`) value exists for the same key, the value
  ///   is written to secure storage and only after that write succeeds is the
  ///   plaintext copy deleted. If the write fails the plaintext is left intact
  ///   and an [OidcException] is thrown, so upgrading never logs users out. The
  ///   key registry (key names only, no secrets) stays in `shared_preferences`
  ///   and needs no migration. Reads that migrate and writes also try to delete
  ///   any plaintext copy of the key, and only log it when that fails. A removal
  ///   throws an [OidcException] instead, because the next read could migrate a
  ///   copy that is left behind and bring a removed token back. Remove the keys
  ///   again in that case: they stay in [getAllKeys] until a removal succeeds.
  ///
  /// On web, unless you pass [secureStorageInstance] explicitly, the
  /// [OidcStoreNamespace.secureTokens] namespace is encrypted at rest with
  /// AES-GCM through `OidcWebStore(encryption: OidcWebStoreEncryption.required)`
  /// from `package:oidc_web_core`. The key is non-extractable and lives in
  /// IndexedDB, so the `localStorage` values are ciphertext
  /// (`oidcenc.v1.<iv>.<ciphertext>`). Existing plaintext values are
  /// re-written encrypted the first time they are read. This never falls back
  /// to plaintext either: it throws an [OidcException] on a non-secure origin
  /// (plain `http` other than `localhost`) or when IndexedDB is unavailable.
  ///
  /// In web widget tests, [init] and every token read or write wait on
  /// IndexedDB and WebCrypto callbacks from the real event loop, which never
  /// resume an `await` inside `testWidgets`' fake-async zone, so the test
  /// hangs. Use `OidcMemoryStore` or [OidcDefaultStore.insecure] there, or run
  /// those calls inside `tester.runAsync`.
  ///
  /// This is defense in depth against profile, disk and backup scraping. It is
  /// NOT protection against XSS: script running in your origin can ask the
  /// browser to decrypt. Prefer a BFF (tokens behind HttpOnly cookies) for
  /// high-value apps. Passing a `FlutterSecureStorage` on web instead gives
  /// you only obfuscation, because `flutter_secure_storage_web` keeps its AES
  /// key in the same `localStorage` as the data.
  ///
  /// [sharedPreferencesAsync] lets you inject a [SharedPreferencesAsync]
  /// instance so this store shares the same async preferences as the rest of
  /// your app. When omitted, [init] creates a default [SharedPreferencesAsync]
  /// and runs a one-time, best-effort migration of this store's own keys from
  /// the legacy synchronous [SharedPreferences] store (see
  /// `_migrateLegacyPrefsToAsyncIfNeeded`). That migration is also the upgrade
  /// path for apps that passed the `sharedPreferences` parameter removed in
  /// 3.0.0: their keys live in the legacy store and are copied over on the
  /// first [init]. Nothing is copied when [storagePrefix] is null or empty.
  OidcDefaultStore({
    FlutterSecureStorage? secureStorageInstance,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this._(
         // On web, flutter_secure_storage only obfuscates, so the default
         // store has no secure backend until init() sets up the encrypted
         // OidcWebStore. Creating one here would let an operation that runs
         // before init() use it.
         secureStorage:
             secureStorageInstance ??
             (kIsWeb
                 ? null
                 : const FlutterSecureStorage(
                     aOptions: _ownFileAndroidOptions,
                     iOptions: recommendedIOSOptions,
                     mOptions: recommendedMacOsOptions,
                   )),
         explicitSecureStorage: secureStorageInstance != null,
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
         strictSecure: true,
       );

  /// The default constructor under an explicit name: tokens go to platform
  /// secure storage (AES-GCM encrypted `localStorage` on web), and failures
  /// throw instead of falling back to plaintext. See [OidcDefaultStore.new].
  OidcDefaultStore.secure({
    FlutterSecureStorage? secureStorageInstance,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this(
         secureStorageInstance: secureStorageInstance,
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
       );

  /// Creates a store that persists the [OidcStoreNamespace.secureTokens]
  /// namespace UNENCRYPTED in `shared_preferences` (`localStorage` on web).
  ///
  /// This is what the unnamed constructor did in 2.x when no secure storage
  /// was passed. Choose it only when you accept plaintext tokens at rest, for
  /// example on a platform where secure storage isn't available.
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
       );

  OidcDefaultStore._({
    required this.storagePrefix,
    required this.webSessionManagementLocation,
    required bool strictSecure,
    FlutterSecureStorage? secureStorage,
    bool explicitSecureStorage = true,
    SharedPreferencesAsync? sharedPreferencesAsync,
  }) : _strictSecure = strictSecure,
       _secureStorage = secureStorage,
       _explicitSecureStorage = explicitSecureStorage,
       _injectedSharedPreferencesAsync = sharedPreferencesAsync;

  /// False only for [OidcDefaultStore.insecure]. When true, every
  /// secureTokens operation goes to secure storage or the encrypted web store,
  /// or throws: nothing can switch a strict store to plaintext.
  final bool _strictSecure;

  /// False when the constructor created its own hardened storage.
  final bool _explicitSecureStorage;

  /// Encrypted delegate for the secureTokens namespace on web, set by [init]
  /// for the default constructor without an injected [FlutterSecureStorage].
  OidcStore? _webSecureTokens;

  /// Recommended hardened [AndroidOptions] for storing OIDC tokens at rest.
  ///
  /// This is the `flutter_secure_storage` default (an Android-Keystore-backed
  /// RSA key wrapping an AES-GCM payload key), unchanged since v10. The
  /// `encryptedSharedPreferences` (Jetpack Security) backend was removed in
  /// v11, after v10 migrated data away from it. (RFC 9700 §4.9.3/§4.14.)
  ///
  /// `resetOnError` is off. With it, one temporary Keystore error while the app
  /// starts makes the plugin delete every value in its file. A store with these
  /// options handles errors itself:
  ///
  /// - A call that fails is tried once more after a short wait.
  /// - If the file still can't be opened, the call throws an [OidcException]
  ///   and nothing is deleted.
  /// - A write is the exception, because a key that is gone for good must not
  ///   block the next sign-in: it deletes the file, creates a new key and then
  ///   writes. That ends the sessions of every manager that uses the file.
  /// - A single value that can't be decrypted reads as missing.
  ///
  /// The options use the plugin's default file, as they did in 2.x. An app that
  /// also uses a plain `FlutterSecureStorage()` shares that file: starting over
  /// deletes the app's values too, and the app's storage, which has
  /// `resetOnError` on, can delete the tokens. [OidcDefaultStore.new] without a
  /// storage uses a file of its own.
  static const AndroidOptions recommendedAndroidOptions = AndroidOptions(
    resetOnError: false,
  );

  /// [recommendedAndroidOptions] with a file and a Keystore key that no other
  /// storage in the app uses.
  ///
  /// Only for the storage the constructor creates. The public options can't
  /// have it: apps that passed them in 2.x have their tokens in the plugin's
  /// default file.
  static const _ownFileAndroidOptions = AndroidOptions(
    resetOnError: false,
    storageNamespace: 'oidc_default_store',
  );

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
  /// OidcDefaultStore(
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
  /// Pass it to [OidcDefaultStore.new] to change [mOptions] (see
  /// [recommendedMacOsOptions]), or to keep the users of an app signed in that
  /// passed it in 2.x. [OidcDefaultStore.new] uses the same options without it,
  /// except that it has its own file on Android (see
  /// [recommendedAndroidOptions]) and uses `OidcWebStore` on web.
  static FlutterSecureStorage createHardenedSecureStorage({
    MacOsOptions mOptions = recommendedMacOsOptions,
  }) => FlutterSecureStorage(
    aOptions: recommendedAndroidOptions,
    iOptions: recommendedIOSOptions,
    mOptions: mOptions,
  );

  /// instance of [FlutterSecureStorage] to use for the
  /// [OidcStoreNamespace.secureTokens] namespace.
  ///
  /// It is `null` for [OidcDefaultStore.insecure], which keeps the
  /// [OidcStoreNamespace.secureTokens] namespace in `package:shared_preferences`
  /// (plaintext on most platforms and `localStorage` on web), and on web for
  /// the default constructor, which encrypts through an internal
  /// `OidcWebStore` instead. When it is set, every secureTokens operation goes
  /// through it and a failure throws an [OidcException].
  ///
  /// On web `localStorage` is readable by any injected script (Browser-Based
  /// Apps BCP §8), and `flutter_secure_storage` there only obfuscates. Prefer a
  /// BFF (tokens behind HttpOnly cookies) for high-value apps.
  ///
  /// Read-only: pass a storage to the constructor instead. A setter would let
  /// code turn a secure store into a plaintext one after construction.
  FlutterSecureStorage? get secureStorage => _secureStorage;
  FlutterSecureStorage? _secureStorage;

  /// The tail of the last operation on each storage key; see [_inOrder].
  final Map<String, Future<void>> _tails = {};

  /// Runs [op] after every earlier operation that touches one of [storageKeys]
  /// has finished, and makes later ones wait for it.
  ///
  /// A secureTokens read can migrate a value (plaintext into secure storage, or
  /// plaintext into an encrypted web entry). Without this, a write that overlaps
  /// that migration can finish first and then be overwritten by the migrated,
  /// older value. A write that overlaps a removal could likewise end up stored
  /// but missing from the key index. The tails only ever complete normally, so
  /// one caller's error never reaches another; [op]'s own error goes to its
  /// caller.
  Future<T> _inOrder<T>(
    Set<String> storageKeys,
    Future<T> Function() op,
  ) async {
    final previous = <Future<void>>[
      for (final key in storageKeys)
        if (_tails[key] case final tail?) tail,
    ];
    final done = Completer<void>();
    for (final key in storageKeys) {
      _tails[key] = done.future;
    }
    try {
      await Future.wait(previous);
      return await op();
    } finally {
      done.complete();
      // Drop the tails this call still owns, so the map doesn't grow; a later
      // call that queued behind it has already replaced them.
      _tails.removeWhere((key, tail) => identical(tail, done.future));
    }
  }

  /// Thrown when a strict store has neither secure storage nor the encrypted
  /// web store. [init] refuses that state. On web the default constructor
  /// has no secure backend until [init] creates the encrypted store, so this
  /// is what an operation that runs before [init] gets there.
  OidcException _noSecureBackend() => const OidcException(
    'OidcDefaultStore: neither a FlutterSecureStorage nor an encrypted web '
    'store is available, so secure tokens cannot be stored without writing '
    'them in plaintext.',
  );

  /// One-shot guard so the plaintext note is logged once, not per op.
  bool _notedInsecureSecureTokens = false;

  /// Logs (once) that [OidcDefaultStore.insecure] keeps `secureTokens`
  /// UNENCRYPTED, as requested.
  void _noteInsecureSecureTokens() {
    if (_notedInsecureSecureTokens) {
      return;
    }
    _notedInsecureSecureTokens = true;
    _logger.info(
      'OidcDefaultStore.insecure(): the secureTokens namespace (access, '
      'refresh and id tokens, PKCE code_verifier) is stored UNENCRYPTED, as '
      'requested.',
    );
  }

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

  Set<String> _getKeys(
    OidcStoreNamespace namespace,
    Iterable<String> keys,
    String? managerId,
  ) => {for (final key in keys) _getKey(namespace, key, managerId)};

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
        _secureStorage = null;
        _webSecureTokens = web_tokens.createWebSecureTokensStore(
          storagePrefix: storagePrefix,
        );
        await _webSecureTokens?.init();
      }
      if (_strictSecure && _secureStorage == null && _webSecureTokens == null) {
        throw _noSecureBackend();
      }
      _backend ??= await _resolveBackend();
    });
  }

  /// Resolves which non-secure persistence backend [OidcDefaultStore] uses.
  ///
  /// Precedence:
  /// 1. An explicitly injected [SharedPreferencesAsync] (the caller owns its
  ///    lifecycle and any data migration).
  /// 2. The default: a fresh [SharedPreferencesAsync], after a one-time
  ///    best-effort migration of this store's keys from the legacy store.
  Future<_OidcPrefsBackend> _resolveBackend() async {
    if (_injectedSharedPreferencesAsync case final injected?) {
      return _OidcAsyncPrefsBackend(injected);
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
  /// "SharedPreferences vs SharedPreferencesAsync vs SharedPreferencesWithCache".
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
    // Going by the key lists in the legacy store is no way out: 2.x skipped
    // these stores too and left no marker, so a session found there may be one
    // the user has signed out of since.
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
      for (final key in [
        // The key lists go first: if the copy fails halfway, a sign-out in this
        // run still finds every value that made it across.
        ...ownedKeys.where((key) => legacy.get(key) is List),
        ...ownedKeys.where((key) => legacy.get(key) is! List),
      ]) {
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
  ) => _inOrder({_getNamespaceKeys(namespace, managerId)}, () async {
    // Read from the SAME per-manager bucket we write to below: `_setAllKeys`
    // is keyed by `managerId`, so reading the default (null) bucket here made
    // register/unregister operate on a different key set than the writes,
    // corrupting per-manager key cleanup in multi-manager apps.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.union(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  });

  Future<void> _unRegisterKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) => _inOrder({_getNamespaceKeys(namespace, managerId)}, () async {
    // Read from the SAME per-manager bucket we write to below: `_setAllKeys`
    // is keyed by `managerId`, so reading the default (null) bucket here made
    // register/unregister operate on a different key set than the writes,
    // corrupting per-manager key cleanup in multi-manager apps.
    final prev = await getAllKeys(namespace, managerId: managerId);
    final newKeys = prev.difference(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  });

  /// Whether the key index of [namespace] lives in `sessionStorage`, next to
  /// the values it lists.
  ///
  /// The [OidcStoreNamespace.session] values are per tab when they are kept in
  /// `sessionStorage`, so their index must be per tab too. In `localStorage`
  /// the index is shared by every tab, so a tab removing its own keys dropped
  /// the keys the other tabs still held, and keys of closed tabs stayed in it
  /// forever.
  bool _indexInSessionStorage(OidcStoreNamespace namespace) =>
      testIsWeb &&
      namespace == OidcStoreNamespace.session &&
      webSessionManagementLocation ==
          OidcDefaultStoreWebSessionManagementLocation.sessionStorage;

  html.Storage _indexStorage(OidcStoreNamespace namespace) =>
      _indexInSessionStorage(namespace)
      ? html.window.sessionStorage
      : html.window.localStorage;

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
    final session = html.window.sessionStorage;
    // A tab that has an index of its own and sees no shared entry has nothing
    // to migrate. A tab without one has not been migrated yet, even when
    // another tab already dropped the shared entry.
    if (session.getItem(indexKey) != null &&
        html.window.localStorage.getItem(indexKey) == null) {
      return;
    }
    final valuePrefix = _getKey(namespace, '', managerId);
    final owned = <String>{};
    for (var i = 0; i < session.length; i++) {
      final storedKey = session.key(i);
      if (storedKey != null &&
          storedKey.length > valuePrefix.length &&
          storedKey.startsWith(valuePrefix)) {
        owned.add(storedKey.substring(valuePrefix.length));
      }
    }
    final merged = {..._readIndex(session, indexKey), ...owned};
    session.setItem(indexKey, jsonEncode(merged.toList()));
    html.window.localStorage.removeItem(indexKey);
  }

  Set<String> _readIndex(html.Storage storage, String indexKey) {
    final raw = storage.getItem(indexKey) ?? '[]';
    return (jsonDecode(raw) as List).cast<String>().toSet();
  }

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (testIsWeb) {
      if (_indexInSessionStorage(namespace)) {
        _migrateLegacySessionIndex(namespace, managerId);
      }
      return _readIndex(
        _indexStorage(namespace),
        _getNamespaceKeys(namespace, managerId),
      );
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
      _indexStorage(
        namespace,
      ).setItem(_getNamespaceKeys(namespace, managerId), jsonEncode(keys));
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
      'OidcDefaultStore: secure storage failed to $operation the '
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

  /// Whether [storage] leaves its data alone when Android reports an error, and
  /// this store decides what happens. An app's own options stay the app's
  /// decision.
  static bool _handlesAndroidErrors(FlutterSecureStorage storage) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      (identical(storage.aOptions, recommendedAndroidOptions) ||
          identical(storage.aOptions, _ownFileAndroidOptions));

  /// Runs [call], and once more if the Android plugin reports an error. The
  /// Keystore can be busy or restarting for a moment, and the plugin's own
  /// second attempt follows the first without a pause.
  static Future<T> _callSecure<T>(
    FlutterSecureStorage storage,
    Future<T> Function() call,
  ) async {
    if (!_handlesAndroidErrors(storage)) {
      return call();
    }
    try {
      return await call();
    } on PlatformException {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return call();
    }
  }

  /// Whether the Android plugin can open its file. It opens it once for each
  /// start of the app, for whichever call comes first, and this one doesn't
  /// decrypt a value.
  static Future<bool> _canOpen(FlutterSecureStorage storage, String key) async {
    try {
      await storage.containsKey(key: key);
      return true;
    } on PlatformException {
      return false;
    }
  }

  Future<String?> _readSecure(FlutterSecureStorage storage, String key) async {
    try {
      return await _callSecure(storage, () => storage.read(key: key));
    } on PlatformException {
      if (!_handlesAndroidErrors(storage) || !await _canOpen(storage, key)) {
        rethrow;
      }
    }
    // The file is open and its key is in memory now, so if this fails too, the
    // value itself is damaged.
    try {
      return await storage.read(key: key);
    } on PlatformException {
      _logger.warning(
        'OidcDefaultStore: a value in secure storage is damaged and counts as '
        'missing.',
      );
      return null;
    }
  }

  /// Writes a value even if the key of the Android file is gone, by starting
  /// the file over. Only for values the app asks to store: a read that moves an
  /// old value here must not delete a session.
  Future<void> _writeSecure(
    FlutterSecureStorage storage,
    String key,
    String value,
  ) async {
    final AndroidOptions options;
    try {
      return await _callSecure(
        storage,
        () => storage.write(key: key, value: value),
      );
    } on PlatformException {
      if (!_handlesAndroidErrors(storage)) {
        rethrow;
      }
      if (await _canOpen(storage, key)) {
        options = storage.aOptions;
      } else {
        _logger.warning(
          'OidcDefaultStore: the Android Keystore key does not work, so the '
          'secure storage file is started over. Sessions stored in it are lost.',
        );
        options = storage.aOptions.copyWith(resetOnError: true);
      }
    }
    await storage.write(key: key, value: value, aOptions: options);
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
        value = await _readSecure(storage, _getKey(namespace, k, managerId));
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
    // 2.x took a key off the index before it deleted the value, so the value
    // can be here without its key. Sign-out only removes the keys it finds
    // there.
    if (!(await getAllKeys(namespace, managerId: managerId)).contains(key)) {
      await _registerKeyForNamespace(namespace, {key}, managerId);
    }
    try {
      await _callSecure(
        storage,
        () => storage.write(
          key: _getKey(namespace, key, managerId),
          value: plaintext,
        ),
      );
    } catch (e, st) {
      throw _secureStorageFailure('migrate a plaintext value into', e, st);
    }
    await _removePlaintextBestEffort(namespace, {key}, managerId);
    return plaintext;
  }

  /// Runs every step, even after one has failed, then throws the first error.
  static Future<void> _tryAll(Iterable<Future<void> Function()> steps) async {
    (Object, StackTrace)? failure;
    for (final step in steps) {
      try {
        await step();
      } catch (e, st) {
        failure ??= (e, st);
      }
    }
    if (failure case (final e, final st)?) {
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Deletes every plaintext copy of [keys].
  ///
  /// The legacy copy of a key is the older one, and [init] can copy it again.
  /// So it goes first, and if it can't be deleted the newer one stays.
  Future<void> _removePlaintext(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) => _tryAll([
    for (final key in keys)
      () async {
        if (!testIsWeb) {
          await _removeLegacyCopy(_getKey(namespace, key, managerId));
        }
        await _defaultRemoveMany(namespace, {key}, managerId);
      },
  ]);

  /// Installs from before the async API may still hold a plaintext copy under
  /// the legacy `flutter.` key prefix, and the one-time migration copies but
  /// never removes.
  Future<void> _removeLegacyCopy(String storageKey) async {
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
      await _prefs.remove('flutter.$storageKey');
      return;
    }
    // Separate native stores (Android) or an atomic per-key native remove
    // (iOS/macOS), so the legacy remove cannot clobber async data.
    final legacy = await SharedPreferences.getInstance();
    if (!await legacy.remove(storageKey)) {
      throw StateError('SharedPreferences did not save the removal.');
    }
  }

  /// For reads and writes: the value is in secure storage by now and wins over
  /// a plaintext copy, so failing the call would report a loss that did not
  /// happen. The next write tries again, and a removal insists.
  Future<void> _removePlaintextBestEffort(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      await _removePlaintext(namespace, keys, managerId);
    } catch (e) {
      // Only the type: the text of an error about a file that cannot be parsed
      // quotes the file.
      _logger.warning(
        'OidcDefaultStore: could not delete a plaintext copy of secure tokens '
        '(${e.runtimeType}).',
      );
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
        await _writeSecure(
          storage,
          _getKey(namespace, entry.key, managerId),
          entry.value,
        );
      }
    } catch (e, st) {
      throw _secureStorageFailure('write', e, st);
    }
    await _removePlaintextBestEffort(namespace, values.keys.toSet(), managerId);
  }

  /// The plaintext copies of a key go first, and the secure value only once they
  /// are gone. If the app stops in between or a copy can't be deleted, the
  /// secure value is still there and the removal can be repeated. Without it,
  /// the next read would migrate the plaintext copy and bring an older token
  /// back.
  Future<void> _strictRemoveMany(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) => _tryAll([
    for (final key in keys)
      () async {
        try {
          await _removePlaintext(namespace, {key}, managerId);
        } catch (e, st) {
          throw OidcException(
            'OidcDefaultStore: a plaintext copy of the secureTokens namespace '
            'could not be deleted from shared_preferences, so the removal is not '
            'complete. Remove the keys again.',
            internalException: e,
            internalStackTrace: st,
          );
        }
        final storageKey = _getKey(namespace, key, managerId);
        try {
          await _callSecure(storage, () => storage.delete(key: storageKey));
        } catch (e, st) {
          throw _secureStorageFailure('remove', e, st);
        }
      },
  ]);

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        return _inOrder(_getKeys(namespace, keys, managerId), () {
          if (!_strictSecure) {
            _noteInsecureSecureTokens();
            return _defaultGetMany(namespace, keys, managerId);
          }
          if (_webSecureTokens case final web?) {
            return web.getMany(namespace, keys: keys, managerId: managerId);
          }
          if (_secureStorage case final storage?) {
            return _strictGetMany(storage, namespace, keys, managerId);
          }
          throw _noSecureBackend();
        });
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
  }) => _inOrder(_getKeys(namespace, values.keys, managerId), () async {
    // The index goes first, so that no value is ever stored without its key.
    await _registerKeyForNamespace(namespace, values.keys.toSet(), managerId);
    await _setValues(namespace, values, managerId);
  });

  Future<void> _setValues(
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        if (!_strictSecure) {
          _noteInsecureSecureTokens();
          await _defaultSetMany(namespace, values, managerId);
        } else if (_webSecureTokens case final web?) {
          await web.setMany(namespace, values: values, managerId: managerId);
        } else if (_secureStorage case final storage?) {
          await _strictSetMany(storage, namespace, values, managerId);
        } else {
          throw _noSecureBackend();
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
  }) => _inOrder(_getKeys(namespace, keys, managerId), () async {
    await _removeValues(namespace, keys, managerId);
    // Only after every value is gone: a caller that cleans up by the index
    // finds the keys again after a removal that failed or was cut off.
    await _unRegisterKeyForNamespace(namespace, keys, managerId);
  });

  Future<void> _removeValues(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        if (!_strictSecure) {
          _noteInsecureSecureTokens();
          // The legacy copy too: [init] copies it again after a migration that
          // could not write its marker.
          await _removePlaintext(namespace, keys, managerId);
        } else if (_webSecureTokens case final web?) {
          await web.removeMany(namespace, keys: keys, managerId: managerId);
        } else if (_secureStorage case final storage?) {
          await _strictRemoveMany(storage, namespace, keys, managerId);
        } else {
          throw _noSecureBackend();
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

/// Minimal async persistence surface over [SharedPreferencesAsync], so the rest
/// of [OidcDefaultStore] can stay backend-agnostic.
abstract class _OidcPrefsBackend {
  Future<List<String>?> getStringList(String key);
  Future<void> setStringList(String key, List<String> value);
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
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
