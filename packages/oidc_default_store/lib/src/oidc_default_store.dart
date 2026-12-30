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
import 'keyring_value.dart';
import 'newer_token.dart';
import 'token_file.dart';
import 'web_secure_tokens.dart';
import 'web_secure_tokens_stub.dart'
    if (dart.library.js_interop) 'web_secure_tokens_web.dart'
    as web_tokens;
import 'windows_tokens_stub.dart'
    if (dart.library.io) 'windows_tokens_io.dart'
    as windows_tokens;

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
///       [OidcDefaultStore.secure]) we use [FlutterSecureStorage] on Android,
///       iOS, macOS and Linux, a file encrypted for the Windows user on Windows,
///       and AES-GCM encrypted `localStorage` (via `OidcWebStore` from
///       `package:oidc_web_core`) on web,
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
  /// - On Windows the tokens are in `oidc_default_store.dat` in the app's
  ///   support folder, which DPAPI encrypts for the current Windows user. If the
  ///   file can't be read, for example because another program has locked it,
  ///   reads and removals throw and the file stays as it is. If its content
  ///   can't be decrypted, the next write starts a new file, so that the user can
  ///   sign in again, and keeps the old one next to it as
  ///   `oidc_default_store.dat.unreadable-<number>` (at most three). In
  ///   `flutter test` the store uses [FlutterSecureStorage] on Windows too, so
  ///   that mocks work.
  /// - On Linux the store writes values in a form of its own, also into a
  ///   [secureStorageInstance]. Values that 2.x wrote there are read as before.
  ///   The reason is that GNOME Keyring can't read a quote, a backslash or a
  ///   control character back from a keyring without a password. All values of
  ///   the app are lost then, or can't be read any more. So if your app keeps
  ///   values of its own in `FlutterSecureStorage`, encode them and their names
  ///   too. If you pass a [secureStorageInstance], use none of these characters
  ///   in [storagePrefix] or in the `id` of a manager.
  /// - If your app passed a [secureStorageInstance] in 2.x, keep passing it.
  ///   Without it the store looks in a different place on Android and web, so
  ///   users there are signed out once and the old encrypted tokens stay on the
  ///   device.
  /// - Plaintext migration: when a read finds no value in secure storage but a
  ///   plaintext (`shared_preferences`) value exists for the same key, the value
  ///   is written to secure storage and read back, and only then is the
  ///   plaintext copy deleted. If that fails the plaintext is left intact and an
  ///   [OidcException] is thrown, so upgrading never logs users out, and the
  ///   next read tries again. In the store's own file on Windows, the write is
  ///   enough. The key registry (key names only, no secrets) stays in
  ///   `shared_preferences` and needs no migration. Later reads and writes also
  ///   try to delete a plaintext copy of the key, and only log it when that
  ///   fails. A removal throws an [OidcException] instead, because the next read
  ///   could migrate a copy that is left behind and bring a removed token back.
  ///   Remove the keys again in that case: they stay in [getAllKeys] until a
  ///   removal succeeds.
  /// - When a user signed out in 2.x, a plaintext copy of the tokens could stay
  ///   in the legacy [SharedPreferences] store. [init] deletes it, also with
  ///   [OidcDefaultStore.insecure]. The copy of a listed key stays until the
  ///   migration, or with [OidcDefaultStore.insecure] until a removal. If you
  ///   pass [sharedPreferencesAsync] or no [storagePrefix], [init] deletes none.
  /// - On iOS, macOS, Linux and Windows, a token that 0.x left in secure storage
  ///   is used only if its key is in [getAllKeys]. Otherwise it is removed, or
  ///   on Windows left where it is and never used. On Android and web it is
  ///   always ignored.
  ///
  /// On web, unless you pass [secureStorageInstance] explicitly, the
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
  /// first [init]. If that fails, each later call tries again until it has
  /// worked. Nothing is copied when [storagePrefix] is null or empty.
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
  WebSecureTokensStore? _webSecureTokens;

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
  /// (plaintext on most platforms and `localStorage` on web). It is also `null`
  /// for the default constructor on web, which encrypts through an internal
  /// `OidcWebStore` instead, and on Windows, where the store has its own
  /// encrypted file. When it is set, every secureTokens operation goes through
  /// it and a failure throws an [OidcException].
  ///
  /// On web `localStorage` is readable by any injected script (Browser-Based
  /// Apps BCP §8), and `flutter_secure_storage` there only obfuscates. Prefer a
  /// BFF (tokens behind HttpOnly cookies) for high-value apps.
  ///
  /// Read-only: pass a storage to the constructor instead. A setter would let
  /// code turn a secure store into a plaintext one after construction.
  FlutterSecureStorage? get secureStorage =>
      _windowsTokens == null ? _secureStorage : null;
  FlutterSecureStorage? _secureStorage;

  /// The default constructor's token file on Windows, used instead of
  /// [_secureStorage].
  TokenFile? get _windowsTokens =>
      testUsesWindowsTokenFile && _strictSecure && !_explicitSecureStorage
      ? testTokenFile
      : null;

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
  _OidcTolerantPrefsBackend? _backend;
  _OidcTolerantPrefsBackend get _prefs => _backend!;

  /// prefix to put before the keys.
  ///
  /// by default this is `oidc`
  ///
  /// Use no quotes, backslashes or control characters if you pass a
  /// `secureStorageInstance` on Linux. See [OidcDefaultStore.new].
  final String? storagePrefix;

  /// checks if the current platform is web.
  @visibleForTesting
  bool testIsWeb = kIsWeb;

  /// Whether the host OS (Windows/Linux) shares one `shared_preferences.json`
  /// between the legacy and async APIs. Defaults to the real OS; never derived
  /// from `defaultTargetPlatform`, which debug builds can override.
  @visibleForTesting
  bool testHostSharesPrefsFile = host_os.hostSharesPrefsFile;

  /// Whether the default constructor keeps tokens in its own file on Windows.
  /// False in `flutter test`, where a test has to ask for the real file.
  @visibleForTesting
  bool testUsesWindowsTokenFile = windows_tokens.usesWindowsTokenFile;

  /// The file that [testUsesWindowsTokenFile] is about.
  @visibleForTesting
  late TokenFile testTokenFile = windows_tokens.openWindowsTokenFile();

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

  /// Whether the store's own storage can hold tokens that 3.0 didn't write: 0.x
  /// used it too, and so did apps that passed a plain storage in 2.x. On Android
  /// and Windows it has a file of its own.
  bool get _storageIsOlder =>
      _strictSecure &&
      !_explicitSecureStorage &&
      _windowsTokens == null &&
      defaultTargetPlatform != TargetPlatform.android;

  /// The name of a token in secure storage.
  ///
  /// With [_storageIsOlder], 3.0 writes under a new name. A token found there is
  /// always the current one, and [_oldSecureValue] decides about a token under
  /// the old name.
  String _secureName(
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) {
    if (!_storageIsOlder) {
      return _getKey(namespace, key, managerId);
    }
    final name = _getKey(namespace, 'v3.$key', managerId);
    return _usesKeyring ? toKeyringName(name) : name;
  }

  Set<String> _getKeys(
    OidcStoreNamespace namespace,
    Iterable<String> keys,
    String? managerId,
  ) => {
    for (final key in keys) _getKey(namespace, key, managerId),
    // An import on Windows is about every key of the manager.
    if (namespace == OidcStoreNamespace.secureTokens && _windowsTokens != null)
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
        });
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
    final prev = await _listedKeys(namespace, managerId);
    final newKeys = prev.difference(keys).toList();
    await _setAllKeys(namespace, newKeys, managerId, removed: keys);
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
      internalException: _withoutStoredText(error),
      internalStackTrace: stackTrace,
    );
  }

  /// If the Linux plugin can't parse what the keyring holds, its message ends
  /// with the text it stopped at (`last read: '...'`), which can be a token.
  static Object _withoutStoredText(Object error) {
    if (error is! PlatformException) {
      return error;
    }
    final message = error.message;
    final quote = message?.indexOf('last read:') ?? -1;
    return quote < 0
        ? error
        : PlatformException(
            code: error.code,
            message: '${message!.substring(0, quote)}(text left out)',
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

  /// Whether secure storage is a Linux keyring, which needs [toKeyringValue]. A
  /// browser on Linux has the same [defaultTargetPlatform].
  bool get _usesKeyring =>
      !testIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  String _toStored(String value) =>
      _usesKeyring ? toKeyringValue(value) : value;

  String? _fromStored(String? stored) {
    if (!_usesKeyring || stored == null) {
      return stored;
    }
    final value = fromKeyringValue(stored);
    if (value == null) {
      _warnDamaged();
    }
    return value;
  }

  static void _warnDamaged() => _logger.warning(
    'OidcDefaultStore: a value in secure storage is damaged and counts as '
    'missing.',
  );

  Future<String?> _readSecure(FlutterSecureStorage storage, String key) async {
    try {
      return _fromStored(
        await _callSecure(storage, () => storage.read(key: key)),
      );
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
      _warnDamaged();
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
        () => storage.write(key: key, value: _toStored(value)),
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
    await _keepNewerCopy(storage, namespace, managerId);
    var res = <String, String>{};
    final moved = <String>{};
    // Sequential on purpose, see flutter_secure_storage issue #381.
    for (final k in keys) {
      final name = _secureName(namespace, k, managerId);
      String? value;
      try {
        value = await _readSecure(storage, name);
      } catch (e, st) {
        throw _secureStorageFailure('read', e, st);
      }
      if (value == null) {
        value = await _moveToSecure(
          namespace,
          k,
          managerId,
          olderStorage: storage,
          write: (value) async {
            try {
              await _callSecure(
                storage,
                () => storage.write(key: name, value: _toStored(value)),
              );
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
      await _removeOldSecureBestEffort(storage, namespace, {k}, managerId);
      if (moved.contains(k) || await _hasPlaintext(namespace, k, managerId)) {
        await _removePlaintextBestEffort(namespace, {k}, managerId);
      }
    }
    return res;
  }

  /// [values] as they are in secure storage after the last write, before any
  /// older copy is deleted. Throws if one is missing.
  ///
  /// All of them, because a Linux keyring keeps the values of an app in one
  /// entry: writing one can lose the others. A different one is newer: another
  /// copy of the app has saved it meanwhile.
  ///
  /// Within the second of the write, a keyring can answer from memory. What the
  /// store writes is safe then too, see [toKeyringValue], but a value of the
  /// app's own can still cost the entry later.
  Future<Map<String, String>> _readBack(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final res = <String, String>{};
    for (final MapEntry(:key, :value) in values.entries) {
      final String? stored;
      try {
        stored = await _readSecure(
          storage,
          _secureName(namespace, key, managerId),
        );
      } catch (e, st) {
        throw _secureStorageFailure('read a value back from', e, st);
      }
      // Some plugins return null for an empty value.
      if (stored == null && value.isNotEmpty) {
        throw const OidcException(
          'OidcDefaultStore: secure storage did not keep a value that was '
          'written to it.',
        );
      }
      res[key] = stored ?? value;
    }
    return res;
  }

  /// The keys that a manager writes together for one session. The others, such
  /// as a client registration, are written once and outlive a session.
  static const _sessionKeys = {
    OidcConstants_Store.currentToken,
    OidcConstants_Store.currentUserInfo,
    OidcConstants_Store.currentUserAttributes,
  };

  /// If the session of a manager isn't where 3.0 keeps it and has two stored
  /// copies, one in plaintext and one under the old names in secure storage,
  /// this keeps the newer one and deletes the other. [_moveToSecure] moves what
  /// is left.
  ///
  /// Only the token has a date, so it decides for every key of the manager. A
  /// token must not get the user info of the other copy, not even if its own
  /// copy has none. A value outside [_sessionKeys] stays if the newer copy has
  /// none, because it can't be replaced.
  ///
  /// The other copy is gone before anything is moved. Its token goes last, so if
  /// the app stops in between or a delete fails, the next read decides the same
  /// again. The newer copy stays where it is until then.
  ///
  /// Without a date on both, the plaintext copy stays: it is what 2.x used last.
  Future<void> _keepNewerCopy(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    String? managerId,
  ) async {
    const token = OidcConstants_Store.currentToken;
    if (!_storageIsOlder ||
        _oldNamesGone.contains(_getKey(namespace, token, managerId))) {
      return;
    }
    try {
      final name = _secureName(namespace, token, managerId);
      if (await _readSecure(storage, name) != null) {
        return;
      }
    } catch (e, st) {
      throw _secureStorageFailure('read', e, st);
    }
    final old = await _oldSecureValue(storage, namespace, token, managerId);
    if (old == null) {
      return;
    }
    final values = await _defaultGetMany(namespace, {token}, managerId);
    final plaintext = values[token];
    // An unlisted value is never used, so the listed keys are all there is.
    final listed = await _listedKeys(namespace, managerId);
    if (plaintext == null || !listed.remove(token)) {
      return;
    }
    final keepsOld = isNewerToken(old, plaintext) ?? false;
    final loses = [
      for (final key in listed)
        if (_sessionKeys.contains(key) ||
            // [_moveToSecure] prefers plaintext, so only the old value needs
            // the plaintext one out of its way.
            (keepsOld &&
                await _oldSecureValue(storage, namespace, key, managerId) !=
                    null))
          key,
      token,
    ];
    await _removeOlderCopy([
      for (final key in loses)
        () => keepsOld
            ? _removePlaintext(namespace, {key}, managerId)
            : _removeOldSecure(storage, namespace, key, managerId),
    ]);
  }

  /// Runs [removals] one after the other, up to the first that fails.
  Future<void> _removeOlderCopy(List<Future<void> Function()> removals) async {
    try {
      for (final remove in removals) {
        await remove();
      }
    } catch (e, st) {
      throw OidcException(
        'OidcDefaultStore: the older of two stored copies of the secureTokens '
        'namespace could not be deleted. The newer one is unchanged, and the '
        'next read tries again.',
        internalException: _withoutStoredText(e),
        internalStackTrace: st,
      );
    }
  }

  /// Moves one key to where 3.0 keeps it: from plaintext prefs, or else from
  /// its old name in secure storage. The caller deletes the old copies of a
  /// value that this returns.
  ///
  /// Only a listed key counts: every version lists the keys that it stores, and
  /// a sign-out takes them off the list. An unlisted value was left behind, for
  /// example by a user who signed out after the app had changed its storage, so
  /// it is deleted. While [_maybeUnread], only a listed plaintext value is used,
  /// and nothing else is used or deleted.
  ///
  /// The token file on Windows has no [olderStorage]: see [_import].
  Future<String?> _moveToSecure(
    OidcStoreNamespace namespace,
    String key,
    String? managerId, {
    required Future<void> Function(String value) write,
    FlutterSecureStorage? olderStorage,
  }) async {
    // Plaintext goes first: it is what 2.x used last.
    final plaintext = (await _defaultGetMany(namespace, {key}, managerId))[key];
    var value = plaintext;
    if (value == null && olderStorage != null) {
      value = await _oldSecureValue(olderStorage, namespace, key, managerId);
    }
    if (value == null) {
      return null;
    }
    final keys = await _listedKeys(namespace, managerId);
    final listed = keys.contains(key);
    if (_maybeUnread) {
      if (!listed || plaintext == null) {
        return null;
      }
      // With an old token still there, [_keepNewerCopy] had no plaintext token
      // to compare it with, so this value can belong to the older copy. Outside
      // [_sessionKeys] that matters only if both have one.
      Future<bool> hasOld(String key) async =>
          olderStorage != null &&
          await _oldSecureValue(olderStorage, namespace, key, managerId) !=
              null;
      if (await hasOld(OidcConstants_Store.currentToken) &&
          (_sessionKeys.contains(key) || await hasOld(key))) {
        return null;
      }
    }
    if (listed) {
      await write(value);
      return value;
    }
    if (olderStorage != null) {
      await _removeOldSecureBestEffort(olderStorage, namespace, {
        key,
      }, managerId);
    }
    await _removePlaintextBestEffort(namespace, {key}, managerId);
    return null;
  }

  /// The value of [key] under its old name in secure storage.
  Future<String?> _oldSecureValue(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) async {
    final name = _getKey(namespace, key, managerId);
    if (!_storageIsOlder || _oldNamesGone.contains(name)) {
      return null;
    }
    try {
      final stored = await storage.read(key: name);
      if (stored == null) {
        _oldNamesGone.add(name);
      }
      // An app that passed a storage to 3.0 has the new form there.
      return _fromStored(stored);
    } catch (e, st) {
      throw _secureStorageFailure('read', e, st);
    }
  }

  /// Old names in secure storage that have no value any more, so that each is
  /// looked up only once per run.
  final _oldNamesGone = <String>{};

  Future<void> _removeOldSecure(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    String key,
    String? managerId,
  ) async {
    final name = _getKey(namespace, key, managerId);
    if (!_storageIsOlder || _oldNamesGone.contains(name)) {
      return;
    }
    if (await storage.read(key: name) != null) {
      await storage.delete(key: name);
    }
    _oldNamesGone.add(name);
  }

  /// For values that count no more. The next start tries again.
  Future<void> _removeOldSecureBestEffort(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      for (final key in keys) {
        await _removeOldSecure(storage, namespace, key, managerId);
      }
    } catch (e) {
      _logger.warning(
        'OidcDefaultStore: could not delete an older value from secure storage '
        '(${e.runtimeType}).',
      );
    }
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
    final storage = _secureStorage;
    if (storage == null && _strictSecure) {
      return false;
    }
    final listed = await _listedKeys(namespace, managerId);
    // Without the list from the legacy store, a session looks unlisted. If it
    // went here and saving the new one failed, the next start would find only
    // the still older copy in that store.
    if (_legacyCopyFailed || (!_strictSecure && _maybeUnread)) {
      return false;
    }
    for (final key in keys.difference(listed)) {
      if (storage != null) {
        try {
          await _removeOldSecure(storage, namespace, key, managerId);
        } catch (e, st) {
          throw _secureStorageFailure('write', e, st);
        }
      }
      if ((await _defaultGetMany(namespace, {key}, managerId)).isNotEmpty) {
        await _removePlaintext(namespace, {key}, managerId);
      }
    }
    // The plugin's file on Windows is never changed. What is in it still counts
    // until the import.
    return _windowsTokens == null ||
        _imported.contains(_getKey(namespace, '', managerId));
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
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    final keys = values.keys.toSet();
    final replacesOlder = await _hasOlderCopy(
      storage,
      namespace,
      keys,
      managerId,
    );
    try {
      try {
        for (final entry in values.entries) {
          await _writeSecure(
            storage,
            _secureName(namespace, entry.key, managerId),
            entry.value,
          );
        }
      } catch (e, st) {
        throw _secureStorageFailure('write', e, st);
      }
      if (replacesOlder) {
        await _readBack(storage, namespace, values, managerId);
      }
    } catch (_) {
      if (replacesOlder) {
        await _keepOneSession(storage, namespace, values, managerId);
      }
      rethrow;
    }
    await _removeOldSecureBestEffort(storage, namespace, keys, managerId);
    await _removePlaintextBestEffort(namespace, keys, managerId);
  }

  /// Whether one of [keys] has, or may have, an older copy that is still in
  /// use. Next to a current value it is only a leftover.
  Future<bool> _hasOlderCopy(
    FlutterSecureStorage storage,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    try {
      for (final key in keys) {
        final hasOlder =
            await _oldSecureValue(storage, namespace, key, managerId) != null ||
            await _hasPlaintext(namespace, key, managerId);
        if (hasOlder &&
            await _readSecure(
                  storage,
                  _secureName(namespace, key, managerId),
                ) ==
                null) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return true;
    }
  }

  /// After saving [values] over an older copy has failed, the stored token
  /// decides whose session is left, because a token must not get the user info
  /// of another user.
  ///
  /// If the new token is there, it stays: a refresh can't be repeated with the
  /// older one. The older copies of its session go. If no token is there, the
  /// older session stays, and what was written for the new one goes. While that
  /// can't be read, nothing is deleted.
  Future<void> _keepOneSession(
    FlutterSecureStorage storage,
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
        _readSecure(storage, _secureName(namespace, key, managerId));
    try {
      final current = await stored(OidcConstants_Store.currentToken);
      if (current == token) {
        await _removeOldSecureBestEffort(
          storage,
          namespace,
          session,
          managerId,
        );
        await _removePlaintextBestEffort(namespace, session, managerId);
      } else if (current == null) {
        for (final key in session) {
          // A different one is the older session's, or newer than this call.
          if (await stored(key) == values[key]) {
            await _callSecure(
              storage,
              () => storage.delete(key: _secureName(namespace, key, managerId)),
            );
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

  /// The copies of a key go from the oldest to the current one, each only once
  /// the one before is gone. If the app stops in between or a copy can't be
  /// deleted, the current one is still there and the removal can be repeated.
  /// Without it, the next read would move an older copy and bring that token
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
          await _removeOldSecure(storage, namespace, key, managerId);
        } catch (e, st) {
          throw _secureStorageFailure('remove', e, st);
        }
        await _removePlaintextFully(namespace, key, managerId);
        final name = _secureName(namespace, key, managerId);
        try {
          await _callSecure(storage, () => storage.delete(key: name));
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
    "OidcDefaultStore: could not $operation in the app's support folder, and no "
    'plaintext fallback is used. Another program may have the file open, or '
    'Windows cannot decrypt it at the moment. Trying again later can work.',
    internalException: error,
    internalStackTrace: stackTrace,
  );

  Future<Map<String, String>> _readTokenFile(TokenFile file) async {
    try {
      return await file.read();
    } catch (e, st) {
      throw _tokenFileFailure('read the encrypted token file', e, st);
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
    if (!_isImported(stored, session)) {
      final listed = await _listedKeys(namespace, managerId);
      if (keys.any(listed.contains)) {
        if (_goesWithoutImport.contains(session)) {
          return found();
        }
        final Map<String, String> pluginFile;
        try {
          pluginFile = await file.readPluginFile();
        } catch (e, st) {
          throw _tokenFileFailure(
            'read the tokens that an older version of the app stored in '
            'flutter_secure_storage.dat',
            e,
            st,
          );
        }
        if (!await _import(file, stored, pluginFile, namespace, managerId)) {
          return found();
        }
        stored = await _readTokenFile(file);
      }
    }

    if (stored[_importMark(session)] == _ended) {
      return found();
    }

    // Left behind by an import or a write, or stored by 2.x after a downgrade.
    final plaintext = await _defaultGetMany(namespace, keys, managerId);
    var isChanged = false;
    for (final key in plaintext.keys) {
      final name = _getKey(namespace, key, managerId);
      if (stored.containsKey(name)) {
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
    return found();
  }

  Future<void> _fileSetMany(
    TokenFile file,
    OidcStoreNamespace namespace,
    Map<String, String> values,
    String? managerId,
  ) async {
    await _changeFile(file, {
      for (final MapEntry(:key, :value) in values.entries)
        _getKey(namespace, key, managerId): value,
    }, startOver: true);
    await _removePlaintextBestEffort(namespace, values.keys.toSet(), managerId);
  }

  /// As in [_strictRemoveMany], a key keeps its secure value until its plaintext
  /// copies are gone. The rest goes in one step.
  Future<void> _fileRemoveMany(
    TokenFile file,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final endsSession = keys.contains(OidcConstants_Store.currentToken);
    if (endsSession) {
      // Or an older copy would count if only the newer one can be removed.
      await _importBeforeChange(file, namespace, keys, managerId);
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
          changes[_importMark(_getKey(namespace, '', managerId))] = '';
        }
        try {
          await file.change(changes);
        } catch (e, st) {
          throw _tokenFileFailure(
            'remove tokens from the encrypted token file',
            e,
            st,
          );
        }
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
      throw _tokenFileFailure('write the encrypted token file', e, st);
    }
    if (startedOver) {
      _logger.warning(
        'OidcDefaultStore: Windows cannot decrypt the token file, so a new one '
        'was started. The sessions in the old file are lost to the app, and the '
        'file is kept next to the new one.',
      );
    }
  }

  /// The mark in the token file that a session has been imported. A [session] is
  /// what the names of its values start with: the prefix, the manager's id and
  /// the namespace.
  static String _importMark(String session) => 'imported: $session';

  /// The mark of a session that a sign-in or sign-out has ended while the
  /// plugin's file could not be read. The plaintext copy doesn't count any more
  /// either, until a sign-out has deleted it: nobody knows which one was newer,
  /// and what is left of it must not get into a new session.
  static const _ended = 'ended';

  /// After the file was started over, nobody knows what had been imported, and
  /// an older copy could be of somebody who has signed out since.
  static bool _isImported(Map<String, String> stored, String session) =>
      stored.containsKey(_importMark(session)) ||
      stored.containsKey(TokenFile.startedOver);

  /// Sessions that [_importBeforeChange] is done with.
  final _imported = <String>{};

  /// Sessions that were written to while the plugin's file could not be read.
  /// Their import has to wait for the next start: until then it could replace
  /// what a sign-in under way has stored.
  final _goesWithoutImport = <String>{};

  /// Copies the session of one manager from where older versions kept it into
  /// the token file, and marks it there in the same step. Returns `false`,
  /// without any change, while it isn't known which old values are current.
  ///
  /// Up to 0.4.0+3 the default store used `flutter_secure_storage`. From 0.5.0
  /// to 2.0.0 it did so only if the app passed one, and kept plaintext
  /// otherwise, without touching what was there. So the plugin's file can hold
  /// the current session or a much older one. The rules are those of
  /// [_moveToSecure] and [_keepNewerCopy].
  ///
  /// The plugin's file is never changed, so an old value in it can't be deleted.
  /// Instead the mark ends its use for this session: a token that is removed
  /// from the token file can't come back.
  Future<bool> _import(
    TokenFile file,
    Map<String, String> stored,
    Map<String, String> pluginFile,
    OidcStoreNamespace namespace,
    String? managerId,
  ) async {
    const token = OidcConstants_Store.currentToken;
    final session = _getKey(namespace, '', managerId);
    // Before the list is read, because another call can finish the copy.
    final copyFailed = _legacyCopyFailed;
    final listed = await _listedKeys(namespace, managerId);
    final old = {
      for (final key in listed)
        if (pluginFile['$session$key'] case final value?) key: value,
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
    if (maybeUnread && pluginFile.keys.any((k) => k.startsWith(session))) {
      return false;
    }
    final Map<String, String> values;
    if ((old[token], plaintext[token]) case (
      final oldToken?,
      final plaintextToken?,
    )) {
      final keepsOld = isNewerToken(oldToken, plaintextToken) ?? false;
      if (keepsOld) {
        final loses = [
          for (final key in listed.difference({token}))
            if (_sessionKeys.contains(key) || old.containsKey(key)) key,
          token,
        ];
        await _removeOlderCopy([
          for (final key in loses)
            () => _removePlaintext(namespace, {key}, managerId),
        ]);
      }
      final (newer, older) = keepsOld ? (old, plaintext) : (plaintext, old);
      values = {
        for (final MapEntry(:key, :value) in older.entries)
          if (!_sessionKeys.contains(key)) key: value,
        ...newer,
      };
    } else {
      values = {...old, ...plaintext};
    }
    // A write that went ahead without the import can have stored something
    // since. It stays, unless there is a session: its values belong together.
    final isSession = values.containsKey(token);
    final mark = _importMark(session);
    await _changeFile(file, {
      for (final MapEntry(:key, :value) in values.entries)
        if (isSession || !stored.containsKey('$session$key'))
          '$session$key': value,
      mark: '',
    }, unless: mark);
    await _removePlaintextBestEffort(
      namespace,
      plaintext.keys.toSet(),
      managerId,
    );
    return true;
  }

  /// Runs [_import] before [keys] are written or removed, and before new ones
  /// are listed: it takes the old value of a listed key for a current one, and
  /// the app can stop before the new value is written.
  ///
  /// A plugin's file that can't be read doesn't stop the change, or nobody could
  /// sign in or out. The session isn't marked then, so the next start tries
  /// again, unless the token is one of [keys]: then the old session is over.
  Future<void> _importBeforeChange(
    TokenFile file,
    OidcStoreNamespace namespace,
    Set<String> keys,
    String? managerId,
  ) async {
    final session = _getKey(namespace, '', managerId);
    if (_imported.contains(session)) {
      return;
    }
    final Map<String, String> stored;
    try {
      stored = await file.read(patient: true);
    } catch (e, st) {
      if (e is TokenFileException && e.unreadable) {
        // A write starts the file over, and a removal fails.
        return;
      }
      throw _tokenFileFailure('write the encrypted token file', e, st);
    }
    var isImported = _isImported(stored, session);
    if (!isImported && !_goesWithoutImport.contains(session)) {
      Map<String, String>? pluginFile;
      try {
        pluginFile = await file.readPluginFile();
      } catch (e) {
        _logger.warning(
          'OidcDefaultStore: tokens that an older version stored cannot be read '
          // ignore: invalid_use_of_internal_member
          'at the moment. Error: ${OidcInternalUtilities.errorForLog(e)}',
        );
      }
      isImported =
          pluginFile != null &&
          await _import(file, stored, pluginFile, namespace, managerId);
    }
    if (!isImported && keys.contains(OidcConstants_Store.currentToken)) {
      final mark = _importMark(session);
      await _changeFile(file, {mark: _ended}, unless: mark);
      isImported = true;
    }
    (isImported ? _imported : _goesWithoutImport).add(session);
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
          if (_windowsTokens case final file?) {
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
        if (_windowsTokens case final file?) {
          await _importBeforeChange(file, namespace, keys, managerId);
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
        } else if (_windowsTokens case final file?) {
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
        } else if (_windowsTokens case final file?) {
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
