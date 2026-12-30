// ignore_for_file: lines_longer_than_80_chars

import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'host_os_stub.dart' if (dart.library.io) 'host_os_io.dart' as host_os;
import 'html_stub.dart' if (dart.library.js_interop) 'html_web.dart' as html;
import 'memory_token_file.dart';
import 'newer_token.dart';
import 'open_token_file_stub.dart'
    if (dart.library.io) 'open_token_file_io.dart'
    as token_files;
import 'secure_storage.dart';
import 'storage_error.dart';
import 'token_file.dart';
import 'web_secure_tokens.dart';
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
///       [OidcDefaultStore.secure]) we use the secure storage of the system on
///       Android, iOS, macOS and Linux, a file encrypted for the Windows user on
///       Windows, and AES-GCM encrypted `localStorage` (via `OidcWebStore` from
///       `package:oidc_web_core`) on web,
///     - with an [OidcSecureStorage] of the app we use that on every platform,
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
  /// and id tokens, the PKCE `code_verifier`) in the secure storage of the
  /// platform, or in [secureStorageInstance] if you pass one.
  /// [OidcDefaultStore.secure] is the same constructor under an explicit name.
  /// Use [OidcDefaultStore.insecure] to keep tokens in plaintext on purpose.
  ///
  /// - If the storage can't be read or written, an [OidcException] is thrown and
  ///   what is stored stays as it is. There is NO fallback to plaintext. Typical
  ///   causes: an unsigned macOS build using the data protection keychain, or
  ///   Linux without `libsecret` and a running, unlocked keyring daemon with a
  ///   default keyring.
  /// - On iOS and macOS, the tokens can be read after the first unlock of the
  ///   device, are never synced to iCloud and never move to another device.
  /// - On macOS they are in the data protection keychain, which binds them to
  ///   the code signature and team of the app. The app has to be signed with the
  ///   `keychain-access-groups` entitlement (Keychain Sharing), which needs a
  ///   provisioning profile. For an app that can't have it, such as an unsigned
  ///   build (CI runners, `flutter run` without a team), set
  ///   [macOsDataProtectionKeychain] to `false`. That uses the login keychain:
  ///   still encrypted and per app, but without the guarantees above. It has no
  ///   effect on other platforms or with a [secureStorageInstance].
  /// - On Windows the tokens are in `oidc_default_store.dat` in the app's
  ///   support folder, which DPAPI encrypts for the current Windows user. If the
  ///   file can't be read, for example because another program has locked it,
  ///   reads and removals throw and the file stays as it is. If its content
  ///   can't be decrypted, the next write starts a new file, so that the user can
  ///   sign in again, and keeps the old one next to it as
  ///   `oidc_default_store.dat.unreadable-<number>` (at most three). Reads of a
  ///   session that can be in there throw until its user signs in again.
  /// - A unit or widget test has no secure storage. In debug mode the store keeps
  ///   the tokens in memory there, and logs that once. `OidcMemoryStore` does
  ///   that for all values. A browser test and an integration test have the real
  ///   storage.
  ///
  /// Users who are signed in with an earlier version stay signed in:
  ///
  /// - The first read or write of each manager takes its session over, from
  ///   `shared_preferences` (the default of 2.x) or from
  ///   `flutter_secure_storage` with default options (the default of 0.x, and
  ///   what many apps passed to 2.x). If both have a session, the newer one wins.
  /// - It deletes the old copies once the session is stored. If one can't be
  ///   deleted, it isn't used again, and each start tries again to delete it.
  /// - If the old copies can't be read, if the older of two can't be deleted, or
  ///   if the session can't be stored, an [OidcException] is thrown and the
  ///   current one stays, so that the next read tries again. A new sign-in goes
  ///   ahead and ends the old session. The same goes for a token that
  ///   [getAllKeys] names but that can't be found, for example because a locked
  ///   keychain hides it, or because a backup was restored without it.
  /// - Only a value whose key is in [getAllKeys] counts. Others were left behind
  ///   by a sign-out, and are deleted. If this installation never had such a list
  ///   for a manager, `flutter_secure_storage` isn't touched.
  /// - When a user signed out in 2.x, a plaintext copy of the tokens could stay
  ///   in the legacy [SharedPreferences] store. [init] deletes it, also with
  ///   [OidcDefaultStore.insecure]. The copy of a listed key stays until its
  ///   session is taken over, or with [OidcDefaultStore.insecure] until a
  ///   removal. If you pass [sharedPreferencesAsync] or no [storagePrefix],
  ///   [init] deletes none.
  /// - https://bdaya-dev.github.io/oidc/oidc_default_store/#platform-notes names
  ///   what isn't taken over on a platform.
  /// - If your app passed a storage with options of its own to 2.x, such as
  ///   another file or key, pass it on as a [secureStorageInstance]. Without it
  ///   the store looks in a different place, so users are signed out once and
  ///   the old encrypted tokens stay on the device.
  /// - A removal also deletes the plaintext copies. If one can't be deleted it
  ///   throws an [OidcException]. Remove the keys again then: they stay in
  ///   [getAllKeys] until a removal succeeds. A copy that is left in
  ///   `flutter_secure_storage` doesn't stop it.
  ///
  /// A [secureStorageInstance] gets one call for each value, under the names
  /// that 2.x used. The store doesn't repeat a call that fails, and throws an
  /// [OidcException]. Plaintext tokens of 2.x are written to it and read back,
  /// and only then deleted. Names and values are passed on as they are. If your
  /// class wraps `flutter_secure_storage`, a Linux keyring without a password can
  /// lose values that contain quotes, which tokens of this store do.
  ///
  /// On web, unless you pass a [secureStorageInstance], the
  /// [OidcStoreNamespace.secureTokens] namespace is encrypted at rest with
  /// AES-GCM through `OidcWebStore(encryption: OidcWebStoreEncryption.required)`
  /// from `package:oidc_web_core`. The key is non-extractable and lives in
  /// IndexedDB, so the `localStorage` values are ciphertext
  /// (`oidcenc.v1.<iv>.<ciphertext>.name`) and only decrypt under the name they
  /// are stored under. The first read converts what earlier versions stored,
  /// plaintext or encrypted, and tabs take turns to change tokens. This never
  /// falls back to plaintext either: it throws an [OidcException] on a
  /// non-secure origin (plain `http` other than `localhost`) or when IndexedDB
  /// is unavailable.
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
  /// high-value apps. A [secureStorageInstance] that uses
  /// `flutter_secure_storage` gives you only obfuscation on web, because it
  /// keeps its AES key in the same `localStorage` as the data.
  ///
  /// [sharedPreferencesAsync] lets you inject a [SharedPreferencesAsync]
  /// instance so this store shares the same async preferences as the rest of
  /// your app. When omitted, [init] creates a default [SharedPreferencesAsync]
  /// and runs a one-time, best-effort migration of this store's own keys from
  /// the legacy synchronous [SharedPreferences] store (see
  /// `_migrateLegacyPrefsToAsyncIfNeeded`). That migration is also the upgrade
  /// path for apps that passed the `sharedPreferences` parameter removed in
  /// 3.0.0: their keys live in the legacy store and are copied over on the
  /// first [init]. If that fails, each later call tries again until it has
  /// worked. Nothing is copied when [storagePrefix] is null or empty.
  OidcDefaultStore({
    OidcSecureStorage? secureStorageInstance,
    bool macOsDataProtectionKeychain = true,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this._(
         secureStorage: secureStorageInstance,
         macOsDataProtectionKeychain: macOsDataProtectionKeychain,
         sharedPreferencesAsync: sharedPreferencesAsync,
         storagePrefix: storagePrefix,
         webSessionManagementLocation: webSessionManagementLocation,
         strictSecure: true,
       );

  /// The default constructor under an explicit name: tokens go to platform
  /// secure storage (AES-GCM encrypted `localStorage` on web), and failures
  /// throw instead of falling back to plaintext. See [OidcDefaultStore.new].
  OidcDefaultStore.secure({
    OidcSecureStorage? secureStorageInstance,
    bool macOsDataProtectionKeychain = true,
    SharedPreferencesAsync? sharedPreferencesAsync,
    String? storagePrefix = 'oidc',
    OidcDefaultStoreWebSessionManagementLocation webSessionManagementLocation =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) : this(
         secureStorageInstance: secureStorageInstance,
         macOsDataProtectionKeychain: macOsDataProtectionKeychain,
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
  ///
  /// A token whose key isn't on the store's list of keys was left behind after a
  /// sign-out, so it is deleted and not used.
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
    bool macOsDataProtectionKeychain = true,
    OidcSecureStorage? secureStorage,
    SharedPreferencesAsync? sharedPreferencesAsync,
  }) : _strictSecure = strictSecure,
       _secureStorage = secureStorage,
       _macOsDataProtectionKeychain = macOsDataProtectionKeychain,
       _injectedSharedPreferencesAsync = sharedPreferencesAsync;

  /// False only for [OidcDefaultStore.insecure]. When true, every
  /// secureTokens operation goes to [_secureStorage], [_tokenFile] or
  /// [_webSecureTokens], or throws: nothing can switch a strict store to
  /// plaintext.
  final bool _strictSecure;

  /// The storage that the app passed, if any.
  final OidcSecureStorage? _secureStorage;

  final bool _macOsDataProtectionKeychain;

  /// Encrypted delegate for the secureTokens namespace on web, set by [init]
  /// unless the app passed a storage.
  WebSecureTokensStore? _webSecureTokens;

  /// Where the tokens are off the web, unless the app passed a storage.
  TokenFile? get _tokenFile =>
      _strictSecure && _secureStorage == null && !testIsWeb ? _ownFile : null;

  late final TokenFile _ownFile =
      testTokenFile ??
      token_files.openTokenFile(
        macOsDataProtectionKeychain: _macOsDataProtectionKeychain,
      );

  /// The tail of the last operation on each storage key; see [_inOrder].
  final Map<String, Future<void>> _tails = {};

  /// The same for the lists of keys. All stores of the app share it, because
  /// they share the lists. Not for values: an operation on those can wait for
  /// code of the app, which can use another store.
  static final Map<String, Future<void>> _sharedListTails = {};
  Map<String, Future<void>> _listTails = _sharedListTails;

  /// For a test in which this store stands for another copy of the app, or
  /// another tab: those share no memory, so they don't take turns.
  @visibleForTesting
  void testAsAnotherCopy() => _listTails = {};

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
    Future<T> Function() op, {
    bool isList = false,
  }) async {
    final tails = isList ? _listTails : _tails;
    final previous = <Future<void>>[
      for (final key in storageKeys)
        if (tails[key] case final tail?) tail,
    ];
    final done = Completer<void>();
    for (final key in storageKeys) {
      tails[key] = done.future;
    }
    try {
      await Future.wait(previous);
      return await op();
    } finally {
      done.complete();
      // Drop the tails this call still owns, so the map doesn't grow; a later
      // call that queued behind it has already replaced them.
      tails.removeWhere((key, tail) => identical(tail, done.future));
    }
  }

  /// Thrown on web if the app passed no storage and there is no encrypted store.
  /// [init] refuses that state, and creates the store, so this is what an
  /// operation that runs before [init] gets.
  OidcException _noSecureBackend() => const OidcException(
    'OidcDefaultStore: the encrypted web store that init() creates is not '
    'available, so secure tokens cannot be stored without writing them in '
    'plaintext.',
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
  _OidcTolerantPrefsBackend? _backend;
  _OidcTolerantPrefsBackend get _prefs => _backend!;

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

  /// Stands in for the secure storage of the platform. Set it before [init].
  @visibleForTesting
  TokenFile? testTokenFile;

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
  ) => {
    for (final key in keys) _getKey(namespace, key, managerId),
    // An import is about every key of the manager.
    if (namespace == OidcStoreNamespace.secureTokens && _tokenFile != null)
      _getKey(namespace, '', managerId),
  };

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
      if (_strictSecure && _secureStorage == null && testIsWeb) {
        // The factory returns null off the web (conditional import).
        _webSecureTokens = web_tokens.createWebSecureTokensStore(
          storagePrefix: storagePrefix,
        );
        await _webSecureTokens?.init();
        if (_webSecureTokens == null) {
          throw _noSecureBackend();
        }
      }
      _backend ??= await _resolveBackend();
      if (_wasCopiedBefore) {
        await _removeSignedOutLegacyTokens();
      }
    });
  }

  /// Resolves which non-secure persistence backend [OidcDefaultStore] uses.
  ///
  /// Precedence:
  /// 1. An explicitly injected [SharedPreferencesAsync] (the caller owns its
  ///    lifecycle and any data migration).
  /// 2. The default: a fresh [SharedPreferencesAsync], after a one-time
  ///    best-effort migration of this store's keys from the legacy store.
  Future<_OidcTolerantPrefsBackend> _resolveBackend() async {
    if (_injectedSharedPreferencesAsync case final injected?) {
      return _tolerant(injected);
    }
    final async = SharedPreferencesAsync();
    // On web the `shared_preferences` backend is never exercised (session/state
    // go through window.localStorage), and there the async API shares the same
    // localStorage as the legacy one, so there is nothing to migrate.
    if (!testIsWeb) {
      await _migrateLegacyPrefsToAsyncIfNeeded(async);
    }
    return _tolerant(async);
  }

  _OidcTolerantPrefsBackend _tolerant(SharedPreferencesAsync prefs) =>
      _OidcTolerantPrefsBackend(_OidcAsyncPrefsBackend(prefs));

  /// Whether that copy has not worked yet in this run, so that values may be
  /// missing.
  bool _legacyCopyFailed = false;

  /// Whether an earlier run has finished that copy.
  bool _wasCopiedBefore = false;

  /// The repeated copy that is running now. Calls that overlap share it, so
  /// they go on in the order they came.
  Future<void>? _legacyCopy;

  /// The keys that the copy is done with in this run. A repeated one leaves them
  /// out, so what the store has removed since stays removed.
  final _copiedLegacyKeys = <String>{};

  /// The name of the note next to a key list that began while the copy had
  /// failed. It holds what was removed from that list since. While it is there,
  /// the copy still adds the older list. A list without a note replaces the
  /// older one, because the user can have signed out since.
  static String _removedFrom(String listKey) => '$listKey.removed';

  /// Tries a copy that has failed again. Every call to the store does this
  /// first, so that a failure that passes costs nothing: without the older key
  /// list, a session looks like one that was left behind.
  Future<void> _repeatLegacyCopy() async {
    if (_legacyCopyFailed) {
      await (_legacyCopy ??= _migrateLegacyPrefsToAsyncIfNeeded(
        SharedPreferencesAsync(),
      ).whenComplete(() => _legacyCopy = null));
    }
  }

  /// Whether a key list or a plaintext value may be there that could not be
  /// read so far in this run. Before [init], on web, nothing was read yet.
  bool get _maybeUnread =>
      _legacyCopyFailed || (_backend?.hadUnreadable ?? false);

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
  /// async values are never overwritten. A key list with a note ([_removedFrom])
  /// gets the older keys added.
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
      // This waits if another process is halfway through writing the file.
      await _backend?.isFileReadable();
      if (await async.getBool(migrationMarkerKey) ?? false) {
        _legacyCopyFailed = false;
        _wasCopiedBefore = true;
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
        if (_copiedLegacyKeys.contains(key)) {
          continue;
        }
        // One key at a time, because a call that is running can hold one of them
        // and wait for another.
        await _inOrder({key}, () async {
          final value = legacy.get(key);
          final note = _removedFrom(key);
          final removed = value is List
              ? await async.getStringList(note)
              : null;
          if (removed == null && await async.containsKey(key)) {
            return;
          }
          // In a shared file, [legacy] doesn't see what was removed since it was
          // loaded. The app can have set another prefix than `flutter.`, so only
          // the end of a name is known. A manager whose id is [storagePrefix] has
          // names with the same end, and longer keys.
          final longer = ownedKeys.where(
            (other) => other != key && other.endsWith(key),
          );
          if (testHostSharesPrefsFile &&
              !(await async.getKeys()).any(
                (name) =>
                    name != key &&
                    name.endsWith(key) &&
                    !longer.any(name.endsWith),
              )) {
            return;
          }
          if (value is String) {
            await async.setString(key, value);
          } else if (value is List) {
            final newer = {
              if (removed != null) ...?await async.getStringList(key),
            };
            // The session that is stored now gets nothing from the older one.
            final replaced = newer.contains(OidcConstants_Store.currentToken)
                ? _sessionKeys
                : const <String>{};
            // A real list, not the view that `cast` returns: with a view in
            // memory, a later cast of a number can crash the Dart VM before 3.15
            // (dart-lang/sdk#64620).
            await async.setStringList(key, [
              ...newer.union(
                value.whereType<String>().toSet().difference({
                  ...?removed,
                  ...replaced,
                }),
              ),
            ]);
            if (removed != null) {
              await async.remove(note);
            }
          }
        }, isList: legacy.get(key) is List);
        _copiedLegacyKeys.add(key);
      }
      await async.setBool(migrationMarkerKey, true);
      _legacyCopyFailed = false;
    } catch (e) {
      if (!_legacyCopyFailed) {
        _logger.warning(
          'OidcDefaultStore: failed to migrate legacy shared_preferences data '
          'to SharedPreferencesAsync. The next call tries again. Error: '
          // ignore: invalid_use_of_internal_member
          '${OidcInternalUtilities.errorForLog(e)}',
        );
      }
      _legacyCopyFailed = true;
    }
  }

  /// Deletes the plaintext tokens that a sign-out in 2.x left in the legacy
  /// store, once.
  ///
  /// 2.x copied the values to the async API and deleted only the copy when the
  /// user signed out. Nobody reads the original of a key that isn't listed any
  /// more, so no read or write would come across it. The original of a listed
  /// key goes when that key is moved, written to secure storage or removed. With
  /// [OidcDefaultStore.insecure] only a removal deletes it.
  ///
  /// Not in the run that made the copy, which may still have to be repeated. If
  /// today's list of a manager is missing or can't be read, nothing of that
  /// manager is deleted and the next start tries again: a sign-out leaves an
  /// empty list, not none. The old lists stay, they only have names.
  Future<void> _removeSignedOutLegacyTokens() async {
    final doneKey = '$storagePrefix.__oidc_legacy_tokens_removed';
    const listEnd = '.keys.secureTokens';
    try {
      final async = SharedPreferencesAsync();
      if (await async.getBool(doneKey) ?? false) {
        return;
      }
      final legacy = await _readLegacy(async);
      // Not [_prefs]: after a list it can't read, it counts as damaged for every
      // manager in this run, see [_maybeUnread].
      final lists = _tolerant(async);
      var isComplete = true;
      final leftBehind = <String>[];
      for (final MapEntry(key: list, value: keys) in legacy.entries) {
        if (keys is! List ||
            !list.startsWith('$storagePrefix.') ||
            !list.endsWith(listEnd)) {
          continue;
        }
        final listed = await lists.getStringList(list);
        if (listed == null) {
          isComplete = false;
          continue;
        }
        final manager = list.substring(0, list.length - listEnd.length);
        leftBehind.addAll(
          keys
              .where((key) => !listed.contains(key))
              .map((key) => '$manager.secureTokens.$key')
              .where(legacy.containsKey),
        );
      }
      await _tryAll([
        for (final name in leftBehind) () => _removeLegacyCopy(name),
      ]);
      if (isComplete) {
        await async.setBool(doneKey, true);
      }
    } catch (e) {
      // Only the type, as in [_removePlaintextBestEffort].
      _logger.warning(
        'OidcDefaultStore: could not delete old plaintext tokens of users who '
        'signed out (${e.runtimeType}). The next start tries again.',
      );
    }
  }

  /// What the legacy store holds, by the names it is read under.
  Future<Map<String, Object?>> _readLegacy(SharedPreferencesAsync async) async {
    if (testHostSharesPrefsFile) {
      // Not through the legacy API: it would keep all of the file in memory, and
      // the app's next legacy write would undo what was stored since.
      const prefix = 'flutter.';
      return {
        for (final MapEntry(:key, :value) in (await async.getAll()).entries)
          if (key.startsWith(prefix)) key.substring(prefix.length): value,
      };
    }
    final legacy = await SharedPreferences.getInstance();
    return {for (final key in legacy.getKeys()) key: legacy.get(key)};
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
    final prev = await _listedKeys(namespace, managerId);
    final newKeys = prev.union(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId);
  }, isList: true);

  Future<void> _unRegisterKeyForNamespace(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) => _inOrder({_getNamespaceKeys(namespace, managerId)}, () async {
    // Read from the SAME per-manager bucket we write to below: `_setAllKeys`
    // is keyed by `managerId`, so reading the default (null) bucket here made
    // register/unregister operate on a different key set than the writes,
    // corrupting per-manager key cleanup in multi-manager apps.
    final prev = await _listedKeys(namespace, managerId);
    final newKeys = prev.difference(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId, removed: keys);
  }, isList: true);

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
    final merged = {
      ..._readIndex(session, namespace, managerId),
      ..._storedKeys(session, namespace, managerId),
    };
    session.setItem(indexKey, jsonEncode(merged.toList()));
    html.window.localStorage.removeItem(indexKey);
  }

  /// The keys that the index of [namespace] in [storage] lists. An index that
  /// cannot be read is rebuilt from the values stored there, so that damaged
  /// storage neither stops the app from starting nor hides a session from
  /// sign-out.
  Set<String> _readIndex(
    html.Storage storage,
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
    html.Storage storage,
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
    for (final storage in [
      html.window.localStorage,
      html.window.sessionStorage,
    ]) {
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

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    await _repeatLegacyCopy();
    return _listedKeys(namespace, managerId);
  }

  /// [getAllKeys], for the calls that the store makes itself while it holds the
  /// keys in [_inOrder].
  Future<Set<String>> _listedKeys(
    OidcStoreNamespace namespace,
    String? managerId,
  ) async {
    if (testIsWeb) {
      if (_indexInSessionStorage(namespace)) {
        _migrateLegacySessionIndex(namespace, managerId);
      }
      return _readIndex(_indexStorage(namespace), namespace, managerId);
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
    String? managerId, {
    Set<String> removed = const {},
  }) async {
    final listKey = _getNamespaceKeys(namespace, managerId);
    if (testIsWeb) {
      _indexStorage(namespace).setItem(listKey, jsonEncode(keys));
      return;
    }
    if (_legacyCopyFailed) {
      final note = _removedFrom(listKey);
      final noted = await _prefs.getStringList(note);
      // The note goes first: without it, the list would replace the older one.
      if (noted != null || await _prefs.getStringList(listKey) == null) {
        await _prefs.setStringList(note, [
          ...{...?noted, ...removed},
        ]);
      }
    }
    await _prefs.setStringList(listKey, keys);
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

  /// For [_secureStorage]: only the app knows what is behind it.
  OidcException _secureStorageFailure(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) => OidcException(
    'OidcDefaultStore: the secureStorageInstance of the app failed to '
    '$operation the secureTokens namespace, and no plaintext fallback is used.',
    internalException: errorWithoutText(error),
    internalStackTrace: stackTrace,
  );

  Future<Map<String, String>> _strictGetMany(
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    var res = <String, String>{};
    final moved = <String>{};
    // Sequential on purpose, see flutter_secure_storage issue #381.
    for (final k in keys) {
      final name = _getKey(namespace, k, managerId);
      String? value;
      try {
        value = await storage.read(name);
      } catch (e, st) {
        throw _secureStorageFailure('read', e, st);
      }
      if (value == null) {
        value = await _moveToSecure(
          namespace,
          k,
          managerId,
          write: (value) async {
            try {
              await storage.write(name, value);
            } catch (e, st) {
              throw _secureStorageFailure('move a value into', e, st);
            }
          },
        );
        if (value != null) {
          moved.add(k);
        }
      }
      if (value != null) {
        res[k] = value;
      }
    }
    if (moved.isNotEmpty) {
      res = await _readBack(storage, namespace, res, managerId);
    }
    for (final k in res.keys) {
      if (moved.contains(k) || await _hasPlaintext(namespace, k, managerId)) {
        await _removePlaintextBestEffort(namespace, {k}, managerId);
      }
    }
    return res;
  }

  /// [values] as they are in [storage] after the last write, before a plaintext
  /// copy is deleted. Throws if one is missing.
  ///
  /// All of them, because `flutter_secure_storage` keeps the values of an app in
  /// one entry of a Linux keyring: writing one can lose the others. Within the
  /// second of the write, a keyring can still answer from memory. A different
  /// value is newer: another copy of the app has saved it meanwhile.
  Future<Map<String, String>> _readBack(
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final res = <String, String>{};
    for (final MapEntry(:key, :value) in values.entries) {
      final String? stored;
      try {
        stored = await storage.read(_getKey(namespace, key, managerId));
      } catch (e, st) {
        throw _secureStorageFailure('read a value back from', e, st);
      }
      // Some plugins return null for an empty value.
      if (stored == null && value.isNotEmpty) {
        throw _notKept;
      }
      res[key] = stored ?? value;
    }
    return res;
  }

  static const _notKept = OidcException(
    'OidcDefaultStore: secure storage did not keep a value that was written to '
    'it.',
  );

  /// The keys that a manager writes together for one session. The others, such
  /// as a client registration, are written once and outlive a session.
  static const _sessionKeys = {
    OidcConstants_Store.currentToken,
    OidcConstants_Store.currentUserInfo,
    OidcConstants_Store.currentUserAttributes,
  };

  /// Moves one key from plaintext prefs to where 3.0 keeps it. The caller
  /// deletes the plaintext copy of a value that this returns.
  ///
  /// Only a listed key counts: every version lists the keys that it stores, and
  /// a sign-out takes them off the list. An unlisted value was left behind, for
  /// example by a user who signed out after the app had changed its storage, so
  /// it is deleted, unless [_maybeUnread].
  Future<String?> _moveToSecure(
    OidcStoreNamespace namespace,
    String key,
    String? managerId, {
    required Future<void> Function(String value) write,
  }) async {
    final value = (await _defaultGetMany(namespace, {key}, managerId))[key];
    if (value == null) {
      return null;
    }
    final listed = await _listedKeys(namespace, managerId);
    if (listed.contains(key)) {
      await write(value);
      return value;
    }
    if (!_maybeUnread) {
      await _removePlaintextBestEffort(namespace, {key}, managerId);
    }
    return null;
  }

  /// The secureTokens of [OidcDefaultStore.insecure]. As in [_moveToSecure],
  /// only a listed key counts, and nothing is deleted while the list could be
  /// there but can't be read.
  Future<Map<String, String>> _insecureGetMany(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final values = await _defaultGetMany(namespace, keys, managerId);
    if (values.isEmpty) {
      return values;
    }
    final listed = await _listedKeys(namespace, managerId);
    final unlisted = values.keys.toSet().difference(listed);
    if (unlisted.isNotEmpty && !_maybeUnread) {
      await _removePlaintextBestEffort(namespace, unlisted, managerId);
    }
    return values..removeWhere((key, _) => unlisted.contains(key));
  }

  /// Before [keys] are listed: every read takes the older value of a listed key
  /// for a current one, so the others must be gone by then. Returns whether they
  /// are.
  Future<bool> _removeUnlisted(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    if (_webSecureTokens case final web?) {
      await web.removeUnlisted(namespace, keys: keys, managerId: managerId);
      return true;
    }
    if (testIsWeb && _strictSecure && _secureStorage == null) {
      return false;
    }
    final listed = await _listedKeys(namespace, managerId);
    // Without the list from the legacy store, a session looks unlisted. If it
    // went here and saving the new one failed, the next start would find only
    // the still older copy in that store.
    if (_legacyCopyFailed || (!_strictSecure && _maybeUnread)) {
      return false;
    }
    final unlisted = await _defaultGetMany(
      namespace,
      keys.difference(listed),
      managerId,
    );
    try {
      await _removePlaintext(namespace, unlisted.keys.toSet(), managerId);
    } catch (_) {
      final file = _tokenFile;
      if (file == null) {
        rethrow;
      }
      // Nobody could sign in if this threw. After this mark no read uses them.
      final session = _getKey(namespace, '', managerId);
      if (_marks.containsKey(session)) {
        await _changeFile(file, {
          importMark(session): _marks[session] = _ended,
        }, startOver: true);
      }
    }
    // What the plugin holds is only deleted after the import. Until then it still
    // counts.
    return _tokenFile == null ||
        _marks.containsKey(_getKey(namespace, '', managerId));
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
    var isRemoved = false;
    try {
      isRemoved = await legacy.remove(storageKey);
    } finally {
      // It has forgotten the value all the same.
      if (!isRemoved) await legacy.reload();
    }
    if (!isRemoved) {
      throw StateError('SharedPreferences did not save the removal.');
    }
  }

  /// Whether a move into secure storage left the plaintext copy of [key] behind,
  /// because the app stopped before the delete or the delete failed. Some
  /// values, such as a client registration, are never written again, so a read
  /// has to notice.
  ///
  /// [_removePlaintext] deletes the legacy copy first, so while that one is
  /// left, this one is too.
  Future<bool> _hasPlaintext(
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) async {
    try {
      return (await _defaultGetMany(namespace, {key}, managerId)).isNotEmpty;
    } catch (_) {
      // The value was read from secure storage, so the read succeeds.
      return false;
    }
  }

  /// For reads and writes: the value is in secure storage by now and wins over
  /// a plaintext copy, so failing the call would report a loss that did not
  /// happen. The next read or write tries again, and a removal insists.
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
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final keys = values.keys.toSet();
    final replacesPlaintext = await _replacesPlaintext(
      storage,
      namespace,
      keys,
      managerId,
    );
    try {
      try {
        for (final MapEntry(:key, :value) in values.entries) {
          await storage.write(_getKey(namespace, key, managerId), value);
        }
      } catch (e, st) {
        throw _secureStorageFailure('write', e, st);
      }
      if (replacesPlaintext) {
        await _readBack(storage, namespace, values, managerId);
      }
    } catch (_) {
      if (replacesPlaintext) {
        await _keepOneSession(storage, namespace, values, managerId);
      }
      rethrow;
    }
    await _removePlaintextBestEffort(namespace, keys, managerId);
  }

  /// Whether one of [keys] has, or may have, a plaintext copy that is still in
  /// use. Next to a current value it is only a leftover.
  Future<bool> _replacesPlaintext(
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      for (final key in keys) {
        if (await _hasPlaintext(namespace, key, managerId) &&
            await storage.read(_getKey(namespace, key, managerId)) == null) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return true;
    }
  }

  /// After saving [values] over a plaintext copy has failed, the stored token
  /// decides whose session is left, because a token must not get the user info
  /// of another user.
  ///
  /// If the new token is there, it stays: a refresh can't be repeated with the
  /// older one. The plaintext copy of its session goes. If no token is there, the
  /// older session stays, and what was written for the new one goes. While that
  /// can't be read, nothing is deleted.
  Future<void> _keepOneSession(
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final token = values[OidcConstants_Store.currentToken];
    if (token == null) {
      return;
    }
    final session = values.keys.where(_sessionKeys.contains).toSet();
    Future<String?> stored(String key) =>
        storage.read(_getKey(namespace, key, managerId));
    try {
      final current = await stored(OidcConstants_Store.currentToken);
      if (current == token) {
        await _removePlaintextBestEffort(namespace, session, managerId);
      } else if (current == null) {
        for (final key in session) {
          // A different one is the older session's, or newer than this call.
          if (await stored(key) == values[key]) {
            await storage.delete(_getKey(namespace, key, managerId));
          }
        }
      }
    } catch (e) {
      _logger.warning(
        'OidcDefaultStore: could not delete a value after saving failed '
        '(${e.runtimeType}).',
      );
    }
  }

  /// The current copy of a key goes only once the plaintext ones are gone. If the
  /// app stops in between or a copy can't be deleted, the removal can be
  /// repeated. Without the current copy, the next read would move the plaintext
  /// one and bring that token back.
  Future<void> _strictRemoveMany(
    OidcSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) => _tryAll([
    for (final key in keys)
      () async {
        await _removePlaintextFully(namespace, key, managerId);
        try {
          await storage.delete(_getKey(namespace, key, managerId));
        } catch (e, st) {
          throw _secureStorageFailure('remove', e, st);
        }
      },
  ]);

  Future<void> _removePlaintextFully(
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) async {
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
  }

  OidcException _tokenFileFailure(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) => OidcException(
    'OidcDefaultStore: could not $operation, and no plaintext fallback is '
    'used. Secure storage can be locked or busy for a while, so trying again '
    'later can work. If it does not: macOS needs an app signed with Keychain '
    'Sharing, or else macOsDataProtectionKeychain: false; Linux needs '
    'libsecret and a running, unlocked keyring daemon with a default keyring '
    '(e.g. gnome-keyring); Android needs a working Keystore; on Windows, '
    'another program may have the token file open. If the platform has no '
    'secure storage, OidcDefaultStore.insecure() keeps tokens in plaintext.',
    internalException: error,
    internalStackTrace: stackTrace,
  );

  static const _pluginValues =
      'the tokens that an older version of the app stored with '
      'flutter_secure_storage';

  Future<Map<String, String>> _readTokenFile(TokenFile file) async {
    try {
      return await file.read();
    } catch (e, st) {
      throw _tokenFileFailure('read the tokens', e, st);
    }
  }

  /// Whether the key list of a session names its token, or may do so because the
  /// list could not be read or not be copied. [listed] is what was read of it,
  /// and [copyFailed] is [_legacyCopyFailed] from before.
  bool _mayNameToken(
    Set<String> listed,
    OidcStoreNamespace namespace,
    String? managerId, {
    required bool copyFailed,
  }) =>
      copyFailed ||
      listed.contains(OidcConstants_Store.currentToken) ||
      _prefs.failedToRead(_getNamespaceKeys(namespace, managerId));

  /// What the plugin holds of a session that has no mark in [stored]. A session
  /// that can be in a content that was set aside is in the same state as one
  /// whose values the plugin can't read.
  ///
  /// Only a listed key counts, so the plugin isn't asked while none is: that can
  /// fail, or show the user a prompt for a password. If the token isn't listed,
  /// it is asked for each listed name, because a damaged token would throw.
  ///
  /// It isn't asked either once the store has [_takenOver] the session.
  Future<Map<String, String>> _readPluginValues(
    TokenFile file,
    Map<String, String> stored,
    OidcStoreNamespace namespace,
    String? managerId,
  ) async {
    if (stored.containsKey(TokenFile.startedOver)) {
      throw _tokenFileFailure(
        'read the tokens',
        const TokenFileException(
          'The store has started over, and what it had stored before cannot be '
          'read yet.',
        ),
        StackTrace.current,
      );
    }
    final session = _getKey(namespace, '', managerId);
    // This flag first: the copy can end while the list is read.
    final copyFailed = _legacyCopyFailed;
    final listed = await _listedKeys(namespace, managerId);
    final isWhole = _mayNameToken(
      listed,
      namespace,
      managerId,
      copyFailed: copyFailed,
    );
    if ((isWhole || listed.isNotEmpty) &&
        await _prefs.getStringList(_takenOver(session)) != null) {
      if (!isWhole) {
        // Nobody was signed in, so nothing is lost that can't be replaced.
        return {};
      }
      throw _tokenFileFailure(
        'read the tokens',
        const TokenFileException('What the store had stored is missing.'),
        StackTrace.current,
      );
    }
    try {
      return {
        for (final key in isWhole ? {''} : listed)
          ...await file.readPluginValues('$session$key'),
      };
    } catch (e, st) {
      throw _tokenFileFailure('read $_pluginValues', e, st);
    }
  }

  Future<Map<String, String>> _fileGetMany(
    TokenFile file,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    var stored = await _readTokenFile(file);
    Map<String, String> found() => {
      for (final key in keys)
        if (stored[_getKey(namespace, key, managerId)] case final value?)
          key: value,
    };

    final session = _getKey(namespace, '', managerId);
    final mark = importMark(session);
    if (!stored.containsKey(mark)) {
      final listed = await _listedKeys(namespace, managerId);
      final current = keys.intersection(listed);
      if (current.isNotEmpty) {
        try {
          final imported = _goesWithoutImport.contains(session)
              ? null
              : await _import(
                  file,
                  stored,
                  await _readPluginValues(file, stored, namespace, managerId),
                  namespace,
                  managerId,
                );
          stored =
              imported ??
              (throw _tokenFileFailure(
                'read the tokens',
                const TokenFileException(
                  'An earlier session is listed, but it could not be found or '
                  'not be taken over yet.',
                ),
                StackTrace.current,
              ));
        } on OidcException {
          // Another copy of the app can have taken it over since the first read.
          stored = await _readTokenFile(file);
          if (!stored.containsKey(mark)) {
            // A sign-in under way can be finished with what it has stored.
            if (current.every(found().containsKey)) {
              return _remember(session, keys, found());
            }
            rethrow;
          }
        }
      }
    }
    await _cleanUp(file, stored, session);

    // Left behind by an import or a write, or stored by 2.x after a downgrade.
    final plaintext = await _defaultGetMany(namespace, keys, managerId);
    var isChanged = false;
    for (final key in plaintext.keys) {
      final name = _getKey(namespace, key, managerId);
      if (stored.containsKey(name) || stored[mark] == _ended) {
        await _removePlaintextBestEffort(namespace, {key}, managerId);
        continue;
      }
      // Another copy of the app can move it first, and store a newer value.
      isChanged = true;
      final moved = await _moveToSecure(
        namespace,
        key,
        managerId,
        write: (value) => _changeFile(file, {name: value}, unless: name),
      );
      if (moved != null) {
        await _removePlaintextBestEffort(namespace, {key}, managerId);
      }
    }
    if (isChanged) {
      stored = await _readTokenFile(file);
    }
    return _remember(session, keys, found());
  }

  /// What this run has last stored or read of a session besides [_sessionKeys],
  /// by name.
  final _others = <String, Map<String, String>>{};

  /// Puts what is known of [keys] by now into [_others]. Returns [values].
  Map<String, String> _remember(
    String session,
    Iterable<String> keys, [
    Map<String, String> values = const {},
  ]) {
    final others = _others[session] ??= {};
    for (final key in keys.where((key) => !_sessionKeys.contains(key))) {
      if (values[key] case final value?) {
        others['$session$key'] = value;
      } else {
        others.remove('$session$key');
      }
    }
    return values;
  }

  Future<void> _fileSetMany(
    TokenFile file,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final session = _getKey(namespace, '', managerId);
    final hasToken = values.containsKey(OidcConstants_Store.currentToken);
    final isUnmarked = hasToken && !_marks.containsKey(session);
    var mark = _marks[session];
    if (isUnmarked) {
      try {
        // Another copy of the app can have taken the session over meanwhile.
        mark = (await file.read())[importMark(session)];
      } catch (_) {
        // The change starts over or throws.
      }
    }
    await _changeFile(file, {
      // A token belongs to the client registration that the manager uses. That
      // one can be gone if the store has started over, or an earlier session can
      // have come back meanwhile with a registration of its own.
      if (hasToken) ...?_others[session],
      for (final MapEntry(:key, :value) in values.entries)
        '$session$key': value,
      // The storage may start over with this change, or another manager may have
      // done that. An older token must not come back then.
      if (hasToken)
        if (mark != null)
          importMark(session): mark
        else
          ...await _newMarks(namespace, managerId, _ended),
    }, startOver: true);
    _remember(session, values.keys, values);
    if (isUnmarked) {
      try {
        await _cleanUp(file, await file.read(), session, mayBeHidden: true);
      } catch (_) {
        // The token is stored. The next read does this.
      }
    }
    // Without a mark, the plaintext can belong to a session that the next start
    // takes over.
    if (hasToken || _marks.containsKey(session)) {
      await _removePlaintextBestEffort(
        namespace,
        values.keys.toSet(),
        managerId,
      );
    }
  }

  /// As in [_strictRemoveMany], a key keeps its secure value until its plaintext
  /// copies are gone. The rest goes in one step: if the app stops before it, the
  /// sign-out can be repeated.
  Future<void> _fileRemoveMany(
    TokenFile file,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final session = _getKey(namespace, '', managerId);
    final endsSession = keys.contains(OidcConstants_Store.currentToken);
    if (endsSession) {
      // Or an older copy would count if only the newer one can be removed.
      await _importBeforeChange(
        file,
        namespace,
        keys,
        managerId,
        isSave: false,
      );
    }
    final changes = <String, String?>{};
    await _tryAll([
      for (final key in keys)
        () async {
          await _removePlaintextFully(namespace, key, managerId);
          changes[_getKey(namespace, key, managerId)] = null;
        },
      () async {
        if (endsSession && changes.length == keys.length) {
          final mark = importMark(session);
          changes[mark] = _marks[session] = _ended;
          // A file that can't be read still has what it had.
          if (await _prefs.isFileReadable()) {
            changes[mark] = _marks[session] = '';
          }
        }
      },
      () async {
        try {
          await file.change(changes);
        } catch (e, st) {
          throw _tokenFileFailure('remove the tokens', e, st);
        }
        _remember(session, keys);
      },
    ]);
  }

  /// Only a write that the app asks for may [startOver]: moving an old value
  /// during a read must not end a session.
  Future<void> _changeFile(
    TokenFile file,
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    final bool startedOver;
    try {
      startedOver = await file.change(
        changes,
        unless: unless,
        startOver: startOver,
      );
    } catch (e, st) {
      throw _tokenFileFailure('write the tokens', e, st);
    }
    if (startedOver) {
      _logger.warning(
        'OidcDefaultStore: the stored tokens cannot be decrypted, so the store '
        'started over and kept them aside. The other sessions in them cannot be '
        'used until they can be read again.',
      );
    }
  }

  /// The value of the [importMark] of a session that a sign-in or sign-out has
  /// ended while the old values could not be read. The plaintext copy doesn't
  /// count any more either, and reads delete it: nobody knows which one was
  /// newer, and what is left of it must not get into a new session.
  static const _ended = 'ended';

  /// The mark that the plugin has nothing of a [session] that the store has to
  /// delete.
  static String _cleanMark(String session) => 'clean: $session';

  /// The name of the note that a [session] has an [importMark]. It is in the
  /// preferences, next to the list of keys: both stay if only the content of the
  /// store is lost, for example on a new phone. The list names the token of the
  /// last user then, and what the plugin still has is from an earlier one.
  static String _takenOver(String session) =>
      '${session.substring(0, session.length - 1)} taken over';

  /// The [importMark] with [value], and the [_cleanMark] if there is no list of
  /// keys at all. Every version writes one before its first value, so nothing
  /// under these names is from this installation, and another app can share the
  /// keychain. A sign-out leaves an empty list. Then the plugin's values are
  /// deleted.
  Future<Map<String, String>> _newMarks(
    OidcStoreNamespace namespace,
    String? managerId,
    String value,
  ) async {
    final session = _getKey(namespace, '', managerId);
    final list = _getNamespaceKeys(namespace, managerId);
    final hasNoList =
        !_legacyCopyFailed &&
        await _prefs.getStringList(list) == null &&
        !_prefs.failedToRead(list);
    return {importMark(session): value, if (hasNoList) _cleanMark(session): ''};
  }

  /// The [importMark]s that this run has found or made, by session.
  final _marks = <String, String>{};

  /// Sessions that were written to while the old values could not be read or
  /// found, or the older of two copies could not be deleted. Their import has to
  /// wait for the next start: until then it could replace what a sign-in under
  /// way has stored.
  final _goesWithoutImport = <String>{};

  /// Writes the [_takenOver] note of a [session] with a mark in [stored], which
  /// is what the store has read back, and deletes what the plugin holds of it.
  /// That never counts again, so a failure stops nothing.
  ///
  /// Runs once in each run, when the mark is found, and [again] at a sign-out,
  /// until there was nothing left to delete. While values [mayBeHidden], finding
  /// none proves nothing.
  Future<void> _cleanUp(
    TokenFile file,
    Map<String, String> stored,
    String session, {
    bool again = false,
    bool mayBeHidden = false,
  }) async {
    final mark = stored[importMark(session)];
    if (mark == null || (_marks.containsKey(session) && !again)) {
      return;
    }
    _marks[session] = mark;
    try {
      // Never before the mark: with the note alone, nothing could be taken over
      // any more. In `flutter test` the content is gone with the store.
      final note = _takenOver(session);
      if ((testTokenFile != null || file is! MemoryTokenFile) &&
          await _prefs.getStringList(note) == null) {
        await _prefs.setStringList(note, []);
      }
    } catch (_) {
      // It only matters if the store loses its content. The next start tries
      // again.
    }
    if (stored.containsKey(_cleanMark(session))) {
      return;
    }
    try {
      if (await file.removePluginValues(session) && !mayBeHidden) {
        await file.change({_cleanMark(session): ''});
      }
    } catch (e) {
      _logger.warning(
        'OidcDefaultStore: could not delete $_pluginValues. They are not used '
        'any more, and the next start tries again. '
        // ignore: invalid_use_of_internal_member
        'Error: ${OidcInternalUtilities.errorForLog(e)}',
      );
    }
  }

  /// Takes the session of one manager over from where older versions kept it,
  /// and marks it in the same step. Returns what the store has then, or `null`,
  /// without any change, while it isn't known which old values are current.
  ///
  /// That is also so if the list names a token that is nowhere, or can't be read:
  /// some systems hide what is in a locked keychain or keyring and report no
  /// error, and plaintext can have yet to be copied from the legacy store. Until
  /// a sign-in or a sign-out ends the session, it must not look signed out.
  ///
  /// Up to 0.4.0+3 the default store used `flutter_secure_storage`. From 0.5.0
  /// to 2.0.0 it did so only if the app passed one, and kept plaintext
  /// otherwise, without touching what was there. So [pluginValues] can be the
  /// current session or a much older one.
  ///
  /// As in [_moveToSecure], only a listed key counts. If both copies have a
  /// token, the newer one decides for every key: only the token has a date, and
  /// it must not get the user info of the other copy, not even if its own copy
  /// has none. A value outside [_sessionKeys] is taken from the older copy if
  /// the newer one has none, because it can't be replaced. Without a date on
  /// both, the plaintext copy wins: it is what 2.x used last. If only one copy
  /// has a token, all [_sessionKeys] come from that one.
  ///
  /// The mark ends the use of all older copies, also of one that can't be
  /// deleted: a token that is removed later can't come back.
  ///
  /// If the older of two copies can't be deleted, this throws, or returns `null`
  /// for a save ([isSave]), or nobody could sign in.
  Future<Map<String, String>?> _import(
    TokenFile file,
    Map<String, String> stored,
    Map<String, String> pluginValues,
    OidcStoreNamespace namespace,
    String? managerId, {
    bool isSave = false,
  }) async {
    const token = OidcConstants_Store.currentToken;
    final session = _getKey(namespace, '', managerId);
    // Before the list is read, because another call can finish the copy.
    final copyFailed = _legacyCopyFailed;
    final listed = await _listedKeys(namespace, managerId);
    final old = {
      for (final key in listed)
        if (pluginValues['$session$key'] case final value?) key: value,
    };
    final plaintext = {
      // The token first. Another copy of the app can be deleting this session,
      // and then the token goes last.
      for (final keys in [
        {token}.intersection(listed),
        listed,
      ])
        ...await _defaultGetMany(namespace, keys, managerId),
    };
    // What another manager stored doesn't matter here.
    final maybeUnread =
        copyFailed ||
        [
          _getNamespaceKeys(namespace, managerId),
          for (final key in listed) '$session$key',
        ].any(_prefs.failedToRead);
    if (maybeUnread && pluginValues.isNotEmpty) {
      return null;
    }
    final oldToken = old[token];
    final plaintextToken = plaintext[token];
    if (oldToken == null &&
        plaintextToken == null &&
        !stored.containsKey('$session$token') &&
        _mayNameToken(listed, namespace, managerId, copyFailed: copyFailed)) {
      return null;
    }
    final keepsOld =
        oldToken != null &&
        (plaintextToken == null ||
            (isNewerToken(oldToken, plaintextToken) ?? false));
    if (keepsOld) {
      final loses = plaintextToken == null
          ? plaintext.keys.where(_sessionKeys.contains).toList()
          : [
              for (final key in listed.difference({token}))
                if (_sessionKeys.contains(key) || old.containsKey(key)) key,
              token,
            ];
      // The token goes last, so that the next read decides the same again if
      // the app stops in between or a delete fails.
      try {
        for (final key in loses) {
          await _removePlaintext(namespace, {key}, managerId);
        }
      } catch (e, st) {
        if (isSave) {
          _logger.warning(
            'OidcDefaultStore: could not delete the older of two stored copies '
            'of secure tokens (${e.runtimeType}).',
          );
          return null;
        }
        throw OidcException(
          'OidcDefaultStore: one of two stored copies of the secureTokens '
          'namespace could not be deleted. The current one is unchanged, and '
          'the next read tries again.',
          internalException: e,
          internalStackTrace: st,
        );
      }
      loses.forEach(plaintext.remove);
    } else if (plaintextToken != null) {
      _sessionKeys.forEach(old.remove);
    }
    final values = {...old, ...plaintext};
    // The rest of the session, such as its client registration, is still in the
    // legacy store.
    if (copyFailed &&
        listed.difference(_sessionKeys).any((k) => !values.containsKey(k))) {
      return null;
    }
    // A write that went ahead without the import can have stored something
    // since. It stays, unless there is a session: its values belong together.
    final isSession = values.containsKey(token);
    final mark = importMark(session);
    await _changeFile(file, {
      for (final MapEntry(:key, :value) in values.entries)
        if (isSession || !stored.containsKey('$session$key'))
          '$session$key': value,
      ...await _newMarks(namespace, managerId, ''),
    }, unless: mark);
    if (!(await _readTokenFile(file)).containsKey(mark)) {
      throw _notKept;
    }
    // Also of values that came from the plugin: the legacy store can have one.
    await _removePlaintextBestEffort(namespace, values.keys.toSet(), managerId);
    // Another copy of the app can have stored a newer token meanwhile.
    return _readTokenFile(file);
  }

  /// Runs [_import] before [keys] are saved ([isSave]) or removed, and before new
  /// ones are listed: it takes the old value of a listed key for a current one,
  /// and the app can stop before the new value is written.
  ///
  /// If the old values can't be read or found, that doesn't stop the change, or
  /// nobody could sign in. The session isn't marked then, so the next start tries
  /// again, unless the token is one of [keys]: then the old session is over.
  ///
  /// Unreadable tokens of the store itself stop a removal here, before it deletes
  /// any copy. A save starts over then.
  Future<void> _importBeforeChange(
    TokenFile file,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId, {
    required bool isSave,
  }) async {
    final session = _getKey(namespace, '', managerId);
    if (isSave && _marks.containsKey(session)) {
      return;
    }
    Map<String, String> stored;
    try {
      stored = await file.read(patient: true);
    } catch (e, st) {
      if (isSave && e is TokenFileException && e.unreadable) {
        return;
      }
      throw _tokenFileFailure(
        '${isSave ? 'write' : 'remove'} the tokens',
        e,
        st,
      );
    }
    final mark = importMark(session);
    if (!stored.containsKey(mark) && !_goesWithoutImport.contains(session)) {
      Map<String, String>? pluginValues;
      try {
        pluginValues = await _readPluginValues(
          file,
          stored,
          namespace,
          managerId,
        );
      } catch (e) {
        _logger.warning(
          'OidcDefaultStore: could not read the earlier session of a manager. '
          // ignore: invalid_use_of_internal_member
          'Error: ${OidcInternalUtilities.errorForLog(e)}',
        );
      }
      if (pluginValues != null) {
        stored =
            await _import(
              file,
              stored,
              pluginValues,
              namespace,
              managerId,
              isSave: isSave,
            ) ??
            stored;
      }
    }
    final isImported = stored.containsKey(mark);
    if (!isImported) {
      if (isSave) {
        if (!keys.contains(OidcConstants_Store.currentToken)) {
          _goesWithoutImport.add(session);
          return;
        }
        final copyFailed = _legacyCopyFailed;
        final listed = await _listedKeys(namespace, managerId);
        if (_mayNameToken(
          listed,
          namespace,
          managerId,
          copyFailed: copyFailed,
        )) {
          // [_fileSetMany] ends the old session in the step that stores the new
          // one: if that fails, the old one is still there.
          return;
        }
      }
      await _changeFile(
        file,
        await _newMarks(namespace, managerId, _ended),
        unless: mark,
      );
      stored = await _readTokenFile(file);
    }
    await _cleanUp(
      file,
      stored,
      session,
      again: !isSave,
      mayBeHidden: !isImported,
    );
  }

  /// Removing from a `shared_preferences` file that cannot be read changes
  /// nothing on disk, so a plaintext token in it would be back once the file is
  /// repaired. The caller must not take that for a successful sign-out.
  Future<void> _throwIfTokensMayRemain() async {
    if (testIsWeb) {
      return;
    }
    if (!await _prefs.isFileReadable()) {
      throw const OidcException(
        'OidcDefaultStore: the shared_preferences file cannot be read, so '
        'tokens that may be stored in it could not be removed.',
      );
    }
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    await _repeatLegacyCopy();
    switch (namespace) {
      case OidcStoreNamespace.secureTokens:
        return _inOrder(_getKeys(namespace, keys, managerId), () {
          if (!_strictSecure) {
            _noteInsecureSecureTokens();
            return _insecureGetMany(namespace, keys, managerId);
          }
          if (_webSecureTokens case final web?) {
            return web.getMany(namespace, keys: keys, managerId: managerId);
          }
          if (_tokenFile case final file?) {
            return _fileGetMany(file, namespace, keys, managerId);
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
  }) async {
    await _repeatLegacyCopy();
    await _inOrder(_getKeys(namespace, values.keys, managerId), () async {
      final keys = values.keys.toSet();
      if (namespace == OidcStoreNamespace.secureTokens) {
        if (_tokenFile case final file?) {
          await _importBeforeChange(
            file,
            namespace,
            keys,
            managerId,
            isSave: true,
          );
        }
      }
      // The index goes first, so that no value is ever stored without its key.
      // Not while an unlisted older value may be left: the new one has to replace
      // it before the key is listed.
      final indexFirst =
          namespace != OidcStoreNamespace.secureTokens ||
          await _removeUnlisted(namespace, keys, managerId);
      final listsItself = _listsItself(namespace);
      if (indexFirst && !listsItself) {
        await _registerKeyForNamespace(namespace, keys, managerId);
      }
      await _setValues(namespace, values, managerId);
      if (!indexFirst && !listsItself) {
        await _registerKeyForNamespace(namespace, keys, managerId);
      }
    });
  }

  /// Whether the encrypted web store keeps the index of [namespace]. It does so
  /// in the same turn as the values, while no other tab changes them. A change
  /// from here could drop a key that another tab has just added.
  bool _listsItself(OidcStoreNamespace namespace) =>
      _webSecureTokens != null && namespace == OidcStoreNamespace.secureTokens;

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
        } else if (_tokenFile case final file?) {
          await _fileSetMany(file, namespace, values, managerId);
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
  }) async {
    await _repeatLegacyCopy();
    await _inOrder(_getKeys(namespace, keys, managerId), () async {
      await _removeValues(namespace, keys, managerId);
      // Only after every value is gone: a caller that cleans up by the index
      // finds the keys again after a removal that failed or was cut off.
      if (!_listsItself(namespace)) {
        await _unRegisterKeyForNamespace(namespace, keys, managerId);
      }
    });
  }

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
        } else if (_tokenFile case final file?) {
          await _fileRemoveMany(file, namespace, keys, managerId);
        } else if (_secureStorage case final storage?) {
          await _strictRemoveMany(storage, namespace, keys, managerId);
        } else {
          throw _noSecureBackend();
        }
        await _throwIfTokensMayRemain();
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
          await _removeNonSecure(namespace, keys, managerId);
        }
      case OidcStoreNamespace.request:
      case OidcStoreNamespace.state:
      case OidcStoreNamespace.discoveryDocument:
      case OidcStoreNamespace.stateResponse:
        await _removeNonSecure(namespace, keys, managerId);
    }
  }

  /// While the copy from the legacy store has not worked yet, the original goes
  /// too, or that copy would bring the value back.
  Future<void> _removeNonSecure(
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    if (_legacyCopyFailed) {
      try {
        await _tryAll([
          for (final key in keys)
            () => _removeLegacyCopy(_getKey(namespace, key, managerId)),
        ]);
      } catch (e) {
        // Often nothing older is there. A sign-in, which removes its state, has
        // to work also if the legacy store can't be read.
        _logger.warning(
          'OidcDefaultStore: could not delete the legacy copy of a removed '
          'value (${e.runtimeType}).',
        );
      }
    }
    await _defaultRemoveMany(namespace, keys, managerId);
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

/// Keeps a preferences file whose content cannot be read from stopping the app.
///
/// Values of a damaged file (not JSON, or holding a `null`) count as missing,
/// and changes are kept in memory for this run: the file belongs to the whole
/// app, so it is left exactly as it is. A value of the wrong type counts as
/// missing too, and the next write replaces it. Every other error is thrown on.
///
/// Do not add moving a damaged file aside: no public API gives its path, another
/// writer may be using it, and the moved file could keep plain-text tokens that
/// signing out no longer reaches.
class _OidcTolerantPrefsBackend implements _OidcPrefsBackend {
  _OidcTolerantPrefsBackend(this._inner);

  final _OidcPrefsBackend _inner;

  /// Changes not written to a damaged file; `null` marks a removed value.
  final _memory = <String, Object?>{};

  bool _warned = false;

  /// Whether anything in the file could not be read so far in this run.
  bool get hadUnreadable => _warned;

  /// Whether [key] could not be read at some point in this run.
  bool failedToRead(String key) => _failedToRead.contains(key);
  final _failedToRead = <String>{};

  /// Whether the last parse of the file failed even when tried again.
  bool _damaged = false;

  /// Another process can be caught halfway through writing the file, so a
  /// first failure to parse it is tried again after this long.
  static const _retryAfter = Duration(milliseconds: 100);

  @override
  Future<String?> getString(String key) async {
    if (_memory.containsKey(key)) {
      return _memory[key] as String?;
    }
    return (await _tryRead(key, () => _inner.getString(key))).value;
  }

  @override
  Future<List<String>?> getStringList(String key) async {
    if (_memory.containsKey(key)) {
      return _memory[key] as List<String>?;
    }
    return (await _tryRead(key, () => _inner.getStringList(key))).value;
  }

  @override
  Future<void> setString(String key, String value) =>
      _change(key, value, () => _inner.setString(key, value));

  @override
  Future<void> setStringList(String key, List<String> value) =>
      _change(key, value, () => _inner.setStringList(key, value));

  @override
  Future<void> remove(String key) =>
      _change(key, null, () => _inner.remove(key));

  /// Whether the file as a whole can be read: a key that is never written only
  /// fails to read when the file is damaged.
  Future<bool> isFileReadable() async =>
      (await _tryRead(_probeKey, () => _inner.getString(_probeKey))).readable;

  static const _probeKey = 'oidc.__readable_probe';

  // The plugins' setters report nothing, and some drop a write to a damaged
  // file without a word, so each change checks the file first.
  Future<void> _change(
    String key,
    Object? value,
    Future<void> Function() write,
  ) async {
    if (await isFileReadable()) {
      await write();
      _memory.remove(key);
    } else {
      _memory[key] = value;
    }
  }

  Future<({bool readable, T? value})> _tryRead<T>(
    String key,
    Future<T?> Function() read,
  ) async {
    try {
      final value = await _readAgainIfHalfWritten(read);
      _damaged = false;
      return (readable: true, value: value);
    } on FormatException {
      _damaged = true;
      // A `null` or a value of the wrong type surfaces as a failed cast.
      // ignore: avoid_catching_errors
    } on TypeError {
      // Only this value is damaged.
    }
    _failedToRead.add(key);
    _warn();
    return (readable: false, value: null);
  }

  Future<T?> _readAgainIfHalfWritten<T>(Future<T?> Function() read) async {
    try {
      return await read();
    } on FormatException {
      if (_damaged) {
        rethrow;
      }
      await Future<void>.delayed(_retryAfter);
      return read();
    }
  }

  void _warn() {
    if (_warned) {
      return;
    }
    _warned = true;
    // A fixed text: the error's own text quotes the file.
    _logger.warning(
      'OidcDefaultStore: the shared_preferences file holds something that '
      'cannot be read. It counts as missing; while the file is damaged, changes '
      'last only until the app closes, and the file is left as it is.',
    );
  }
}
