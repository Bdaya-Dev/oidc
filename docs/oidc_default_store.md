---
description: "OidcDefaultStore is the OidcStore for Flutter apps: secure storage for tokens, shared_preferences and web storage for the rest."
---

# [![package:oidc_default_store][package_image]][package_link]

`OidcDefaultStore` is the `OidcStore` to use in Flutter apps. It works on every platform `package:oidc` supports.

## Where data goes

| Namespace | Mobile and desktop | Web |
| --- | --- | --- |
| `secureTokens` (access, refresh and ID tokens, PKCE verifier) | [flutter_secure_storage][flutter_secure_storage_link] by default, on Windows an encrypted file; `shared_preferences` with `.insecure()` | AES-GCM encrypted `localStorage` by default; plaintext `localStorage` with `.insecure()` |
| `session` | `shared_preferences` | `sessionStorage` by default, or `localStorage` |
| `state` | `shared_preferences` | `localStorage` (required for `samePage` navigation) |
| everything else | `shared_preferences` | `shared_preferences` (`localStorage`) |

## Pick a constructor

```dart
import 'package:oidc_default_store/oidc_default_store.dart';

// Tokens in platform secure storage; throws an OidcException if it is unavailable.
final store = OidcDefaultStore();

// Tokens in plaintext shared_preferences (localStorage on web).
final plain = OidcDefaultStore.insecure();
```

| Constructor | `secureTokens` |
| --- | --- |
| `OidcDefaultStore()` | Native: platform secure storage with the options of `createHardenedSecureStorage()`, unless you pass `secureStorageInstance`. On Android it has a file and a Keystore key of its own, on Windows an encrypted file of its own. Web: AES-GCM encrypted `localStorage`. If encryption or secure storage fails it throws an `OidcException`; it never falls back to plaintext. `OidcDefaultStore.secure()` is the same constructor under an explicit name. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |

Other constructor options:

- `secureStorageInstance`: the `FlutterSecureStorage` used for tokens, if you don't want the store's own. `OidcDefaultStore.insecure()` doesn't have it.
- `sharedPreferencesAsync`: share a `SharedPreferencesAsync` with the rest of your app. By default the store creates one and migrates its own keys once from the legacy `SharedPreferences`.
- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives on web, `sessionStorage` by default.

### Migrating from 2.x

In 3.0.0, `OidcDefaultStore()` keeps tokens in secure storage. In 2.x it wrote them in plaintext unless you passed `secureStorageInstance`, and fell back to plaintext when secure storage failed. Users stay signed in: the first read moves each plaintext token into secure storage (see below). Where secure storage isn't available, the store now throws an `OidcException` instead of writing plaintext. That happens on Linux without an unlocked default keyring, on macOS without the Keychain Sharing entitlement (or the legacy-keychain option below), and on web outside a secure origin or without IndexedDB. Fix the platform setup, or switch to `OidcDefaultStore.insecure()` to keep the 2.x behavior on purpose.

On iOS, macOS, Linux and Windows, a token that 0.x left in secure storage is used only if its key is on the store's list of keys. Otherwise it is removed, or on Windows left where it is and never used. On Android and web it is always ignored. After an update straight from 0.4 or older, users may have to sign in again, and on Android and web they have to.

The `sharedPreferences` parameter, which took the legacy synchronous `SharedPreferences`, is gone. Remove the argument, or pass a `SharedPreferencesAsync` as `sharedPreferencesAsync` if the rest of your app shares one:

```dart
// before
OidcDefaultStore(sharedPreferences: await SharedPreferences.getInstance());
// after
OidcDefaultStore();
// or
OidcDefaultStore(sharedPreferencesAsync: SharedPreferencesAsync());
```

Without `sharedPreferencesAsync`, signed-in users stay signed in: the first `init()` copies this store's keys (the ones under `storagePrefix`) from the legacy `SharedPreferences`, where the removed parameter had written them, into `SharedPreferencesAsync`. If that fails, the store tries again before each call until it has worked. Three setups skip that copy, so copy the keys yourself before the first `init()` or users have to sign in again:

- A default `OidcDefaultStore()` already ran once on this install, before your app started passing `sharedPreferences` or next to it. The copy happens only once, so what was written to the legacy store afterwards stays there.
- You pass your own `SharedPreferencesAsync`. The store leaves its contents to you.
- You set `storagePrefix` to `null` or `''`. Without a prefix the store can't tell its keys from the rest of your app's, or a current session from one the user has signed out of since, so it doesn't copy anything. With `null` its keys look like `<namespace>.<key>` (strings) and `keys.<namespace>` (string lists), with the manager's ID and a dot in front for a manager that has one. With `''` they also start with a dot.

The copy is a few lines. `isOidcStoreKey` stands for your own check of the key format above:

```dart
final legacy = await SharedPreferences.getInstance();
final prefs = SharedPreferencesAsync();
for (final key in legacy.getKeys().where(isOidcStoreKey)) {
  final value = legacy.get(key);
  if (value is String) await prefs.setString(key, value);
  if (value is List) await prefs.setStringList(key, value.cast<String>());
}
```

Copy the `keys.` lists too: a token whose key isn't on the list counts as left behind after a sign-out, and the store deletes it. Tokens copied this way are plaintext until the first read moves them into secure storage. On web there is nothing to copy: the store reads and writes `window.localStorage` itself there, and never used the instance you passed.

The `secureStorage` field is read-only. Pass the storage as `secureStorageInstance` instead of assigning it after construction.

If you already passed `secureStorageInstance` in 2.x, for example `OidcDefaultStore.createHardenedSecureStorage()`, keep passing it. `OidcDefaultStore()` without it looks in a different place on Android and on web. On iOS, macOS, Linux and Windows users stay signed in without it, and on Windows the store's own file is [safer](#when-the-token-file-on-windows-cant-be-read) than a storage you pass. If you drop it, your users on Android and web are signed out once, and the old encrypted tokens stay on the device until you delete them. If your app used the default before it passed a storage, an older plaintext token can still be there, and it can win over the current one. On iOS, macOS, Linux and Windows the store keeps the newer of the two. This deletes the old encrypted tokens:

```dart
// Only on Android and web. On Windows the store copies these tokens itself, and
// on the other platforms the place is the same, so this would delete the
// current session.
if (kIsWeb || defaultTargetPlatform == TargetPlatform.android) {
  final old = OidcDefaultStore.createHardenedSecureStorage(); // what you passed
  for (final key in (await old.readAll()).keys.where((key) => key.startsWith('oidc.'))) {
    await old.delete(key: key);
  }
}
```

Run it once after the update and catch its errors: it throws if the Keystore fails, and each run on a device without old tokens creates an empty file and a key. `oidc` is the default `storagePrefix`; use yours if you set one. The snippet leaves other values in that storage alone. If you passed a storage with options of your own, such as another `accountName`, dropping it can sign users out on the other platforms too.

On Linux the store writes values in a new form, also into a storage you pass (see [Platform notes](#platform-notes-for-secure-storage)). Values that 2.x wrote there are read as before and get the new form when they are saved again. If your code reads tokens from that storage directly, read them through the store instead.

Web widget tests that build `OidcDefaultStore()` can hang now. On web the default store's `init()` opens IndexedDB, and its token reads and writes go through WebCrypto. Those browser callbacks arrive on the real event loop, but `testWidgets` runs its body in a fake-async zone, so an `await` on them never resumes and the test sits until it times out. In widget tests, use `OidcMemoryStore` from `oidc_core` or `OidcDefaultStore.insecure()`. If the test needs the secure store itself, run `init()` and every call that reads or writes tokens inside `tester.runAsync`:

```dart
testWidgets('signs in', (tester) async {
  final store = OidcDefaultStore();
  await tester.runAsync(() async {
    await store.init();
    // ...and anything else that reads or writes tokens.
  });
});
```

Tests that don't build widgets can use `test()` instead, which runs on the real event loop.

### Migrating existing plaintext tokens

The default store migrates on read. If a key has no value in secure storage but a plaintext copy exists, and the key is on the store's list of keys, the value is written to secure storage first, and the plaintext copy is deleted only after the value could be read back (in the store's own file on Windows, after the write). If that fails, the plaintext stays and an `OidcException` is thrown, so an upgrade does not log users out. The next read tries again. A plaintext copy whose key isn't on the list was left behind after a sign-out, so it is deleted instead. While the list can't be read, nothing is moved or deleted. `OidcDefaultStore.insecure()` goes by the list in the same way.

If a session has two stored copies on iOS, macOS, Linux or Windows, one in plaintext and one that an earlier version put into secure storage, the store keeps the newer one and deletes the other. If it can't tell which one is newer, it keeps the plaintext copy. On Windows an older copy in the file of `flutter_secure_storage` isn't deleted, but the store [never uses it again](#when-the-token-file-on-windows-cant-be-read).

If the app stops before the plaintext copy is deleted, or the delete fails, the next read of that key deletes it. Writes delete a plaintext copy as well, including the one the pre-async `shared_preferences` API left under a `flutter.` prefix. If a read or write can't delete the copy, the store logs a warning and the call still succeeds, so the copy stays on the device until a later call deletes it.

When a user signed out in 2.x, the plaintext tokens could stay under that `flutter.` prefix. `init()` deletes them, with `OidcDefaultStore()` and with `.insecure()`. It goes by the store's lists of keys: the copy of a token that is still listed stays until the token has been moved, or with `.insecure()` until it is removed. If the list of a manager is missing or can't be read, nothing of that manager is deleted and the next start tries again. Once everything is checked, the store saves `<storagePrefix>.__oidc_legacy_tokens_removed` and doesn't look again. If you pass your own `SharedPreferencesAsync` or no `storagePrefix`, the store leaves these tokens to you.

Removals are stricter, because a copy that is left behind could be migrated by the next read and sign the user in again. If any copy can't be deleted, the removal throws an `OidcException`. The newest token stays until the older copies are gone, so the user can still be signed in at the next start. The keys stay listed, so calling `forgetUser()` again removes what is left.

There are three cases the store can't handle for you, all on Windows and Linux:

- If you pass a `SharedPreferencesAsync` with a custom `fileName`, the `flutter.` copy sits in the default file, where the store can't reach it. Delete it yourself once you have copied your data.
- `shared_preferences` doesn't report a failed write to its file, so the store can't tell that a plaintext copy wasn't deleted.
- Until the first start after the update has moved the tokens, only one copy of the app should be running, because `shared_preferences` answers from memory and doesn't see what another copy changed.

### Changing the storage later

This section is for apps that already shipped with 3.0. If you come from the 2.x default, you can choose `OidcDefaultStore()` or `.insecure()` and your users stay signed in: both read the plaintext tokens that 2.x wrote.

Each kind of storage keeps its own copy: the secure storage of `OidcDefaultStore()`, a storage you pass, and the plaintext that `.insecure()` and the 2.x default use. If you change the kind, sign the user out first, or the store starts from what that storage last held. After a change from `OidcDefaultStore()` to another kind, or back to 2.x, users have to sign in again. On Linux that is also true for going back to 2.x with a storage you pass, and dynamic client registration registers a new client then. If you return to `OidcDefaultStore()` later, it finds the session from before, even if the user has signed out since.

### Platform notes for secure storage

- **Android**: needs `minSdk` 24 and a working Keystore. See [When the Android Keystore fails](#when-the-android-keystore-fails).
- **iOS**: the hardened options use `first_unlock_this_device`: the item survives a reboot but is never synced to iCloud or moved to another device. Keychain items also outlive an uninstall, which `shared_preferences` doesn't. If somebody deletes the app without signing out and installs it again, the first start signs that user in. To prevent that, keep a flag in `shared_preferences` and call `forgetUser()` when it is missing. People who update from a version of your app without the flag don't have it either, so set it in one release before you act on it.
- **macOS**: the hardened options keep the data protection keychain, which binds items to the app's signature. It needs the Keychain Sharing entitlement and a provisioning profile. An unsigned build (CI, `flutter run` without a team) or an app that can't ship the entitlement can use the legacy keychain instead, which needs neither:

    ```dart
    final store = OidcDefaultStore(
      secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
        mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
      ),
    );
    ```

    The legacy keychain is still encrypted and per-app, but it doesn't give you the data protection class guarantees. Prefer the default for a signed release build.

    Keychain items stay when the app is moved to the trash, so an app that is installed again finds the old session.
- **Linux**: needs `libsecret` and a running, unlocked keyring daemon such as `gnome-keyring`, with a default keyring that already exists. A desktop session sets that up at login. On a headless machine (CI, a container, a server) nothing does, and `gnome-keyring` 50 won't create one for you: unlocking an absent keyring does nothing, and the first write opens a graphical password prompt that can't be answered. Seed a login keyring without a password before starting the daemon, inside a D-Bus session:

    ```sh
    mkdir -p ~/.local/share/keyrings && chmod 700 ~/.local/share/keyrings
    printf '[keyring]\ndisplay-name=login\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > ~/.local/share/keyrings/login.keyring
    printf login > ~/.local/share/keyrings/default
    chmod 600 ~/.local/share/keyrings/*
    eval "$(printf '' | gnome-keyring-daemon --unlock --components=secrets)"
    export GNOME_KEYRING_CONTROL
    ```

    Run that and your app under `dbus-run-session`. Without a password the keyring is a plain text file, so anyone who can read that home directory can read the tokens. The example's CI job uses this recipe.

    GNOME Keyring can't read a quote, a backslash or a control character back from a keyring without a password. One value or name with such a character affects all values of your app, because `flutter_secure_storage` keeps them in one entry. After a quote, all of them are gone. After a value such as `C:\x` or one with a line break, every read and every save fails, also after a restart of the app. Neither needs a restart of the keyring: it can happen right after the value was saved.

    The store writes its tokens in a form without those characters. If your app keeps values of its own in `FlutterSecureStorage`, encode them and their names too, for example with `base64Url`. If you pass a storage, use none of those characters in `storagePrefix` or in the `id` of a manager. Desktop users can have such a keyring as well, if they chose an empty password for it.

    If that has happened, call `deleteAll()` on your `FlutterSecureStorage` once, before anything else uses it. It works because it doesn't read the entry. It deletes all values of your app, and users have to sign in again.

    Without a keyring that can be used, saving throws an `OidcException`, also with a storage you pass. So does reading, unless the keyring service runs but has no default keyring yet: then the store looks empty. If the keyring is locked, the `internalException` of the `OidcException` is a `PlatformException` with the `code` `KeyringLocked`. Calls that your app makes on a `FlutterSecureStorage` itself throw the `PlatformException`.

    Flutter 3.50 and 3.51 have [a bug](https://github.com/flutter/flutter/issues/196402) that ends the app at such an error, and also when the entry can't be read, before Dart sees it. Apps that use `package:oidc` get a workaround through `oidc_linux`. If your app uses this store without `package:oidc`, add the workaround to `linux/CMakeLists.txt` or `linux/runner/CMakeLists.txt`, after `add_executable`:

    ```cmake
    target_link_options(${BINARY_NAME} PRIVATE
      "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
    ```

    Let only one copy of your app run at a time. All its values are in one entry, so two copies that save at the same moment can undo each other's changes.
- **Windows**: no extra setup. The tokens are in `oidc_default_store.dat` in the app's support folder. Windows encrypts the file for the current user (DPAPI): other users can't read it, but other programs of the same user can. See [When the token file on Windows can't be read](#when-the-token-file-on-windows-cant-be-read).

### When the Android Keystore fails

The tokens are encrypted with a key that the Android Keystore protects. The Keystore can fail for a moment, and the key can also be lost for good, for example when a backup is restored on a new phone. Android doesn't reliably say which of the two it is.

`flutter_secure_storage` has a `resetOnError` option for this. It is on by default and deletes every value in its file, so one temporary Keystore error while the app starts would sign the user out. The options of `OidcDefaultStore()` and `createHardenedSecureStorage()` turn it off, and the store does this instead:

- A call that fails is tried once more after a short wait.
- If the file still can't be opened, reads and removals throw an `OidcException`. Nothing is deleted, so the session is there again once the Keystore works. `init()` still completes, with nobody signed in. `keptSession` then has the reason `storeUnavailable`, and `restoreSession()` tries again. Until a read works or the user signs in, the manager writes no tokens and no client registration.
- If a write can't open the file because the key doesn't work, the store deletes the file, creates a new key and then writes the value. Without that, nobody could sign in again after the key is lost. All managers share the file, so their sessions are deleted too. A sign-in writes before it opens the browser, so the old session is gone even if the user then cancels.
- If the file opens but one value in it is damaged, only that value reads as missing.

A few cases remain:

- If Android briefly reports the key as missing, `flutter_secure_storage` replaces it, and every value in the file is lost. No option prevents that ([issue 1298](https://github.com/juliansteenbakker/flutter_secure_storage/issues/1298)).
- `createHardenedSecureStorage()` keeps the file it used in 2.x, which is the default file of `flutter_secure_storage`. If your app also uses a plain `FlutterSecureStorage()`, both share it: a write that starts the file over deletes your app's values, and your app's storage can delete the tokens, because `resetOnError` is on there. `OidcDefaultStore()` without a storage has its own file and doesn't have this problem.
- If you pass a storage with other Android options, those options apply and the store does none of the above.

Keep the files out of Android backups, so that a new phone starts without them. [Getting started](oidc-getting-started.md#secure-storage-disable-backup) lists them.

### When the token file on Windows can't be read

Windows can't decrypt the file if it comes from another PC or another user, or after an administrator has reset the password of a local account. Another program, such as a backup, can also lock the file for a moment. A read then tries again for half a second, a write or removal for four seconds.

If that doesn't help, the call throws an `OidcException`. The file stays as it is, so the session is there again once it can be read. `init()` still completes, with nobody signed in. `keptSession` then has the reason `storeUnavailable`, and `restoreSession()` tries again.

If the content can't be decrypted, the next write starts a new file, so that the user can sign in again. All managers share the file, so their sessions are lost too, and the store no longer copies sessions from `flutter_secure_storage` (see below). A sign-in writes before it opens the browser, so this happens even if the user then cancels. The old file stays in the folder as `oidc_default_store.dat.unreadable-<number>`, and the store keeps the last three of them.

A write replaces the file in one step. If the app is closed in the middle of it, the old content is still there.

If an older version of your app kept the tokens in `flutter_secure_storage`, the store copies the session of each manager the first time it needs it, unless the user has signed out. It doesn't change the old file, so the old tokens stay in it. If the old file can't be read at that point, reads throw an `OidcException` as described above. That also happens if the session has a plaintext copy, because that copy could be the older one.

The user can still sign in then, and the new session replaces both old copies. If the user cancels, the store looks at the old file again at the next start.

If you pass `secureStorageInstance`, the tokens go through `flutter_secure_storage` on Windows too. It keeps all values in one file, including the ones your app stores itself, and no option changes how it deals with errors:

- If Windows can't decrypt the file, or the app is closed while it is being written, the plugin deletes it.
- If another process locks the file for a moment, the plugin takes it for empty, and the next write drops the other values.
- If the file can't be written, saving never ends.

After a lost file the user has to sign in again, and `restoreSession()` can't bring the session back, even where `keptSession` reports `storeUnavailable`.

In `flutter test` the store uses `flutter_secure_storage` on Windows as well, so `FlutterSecureStorage.setMockInitialValues` works there.

### Web

Unless you pass `secureStorageInstance`, the default store on web hands `secureTokens` to a private `OidcWebStore(encryption: OidcWebStoreEncryption.required)` from `oidc_web_core`. It encrypts with AES-GCM using a non-extractable key stored in IndexedDB, so `localStorage` only holds `oidcenc.v1.` ciphertext. Each value only decrypts under the name it is stored under. The first read converts what earlier versions stored, and tabs [take turns](oidc_web_store.md#several-tabs) to change tokens, so a sign-out in one tab isn't undone by another that is converting. For tabs that still run an older version of your app, see [Web: tokens are stored in a new format](oidc-migrating-to-6.md#web-tokens-are-stored-in-a-new-format).

If WebCrypto or IndexedDB is unavailable (plain `http` outside `localhost`, some private-browsing modes), writing a token throws an `OidcException`, and so does reading a stored one, encrypted or not. The stored token stays where it was. The store's `init()` itself doesn't throw. A manager then starts with nobody signed in, `keptSession` has the reason `storeUnavailable`, and `restoreSession()` or the next page load signs the user in once the browser gives the key out again. Use `.insecure()` if you accept plaintext there.

This protects against disk, profile and backup scraping only. Script running in your origin can still ask the browser to decrypt, so for high-value apps prefer a backend-for-frontend with tokens in HttpOnly cookies.

An explicitly passed `FlutterSecureStorage` still wins on web, but `flutter_secure_storage_web` only obfuscates: it keeps its AES key in the same `localStorage` as the data. Don't treat it as encryption at rest.

Native setup for `flutter_secure_storage` is in the [getting started guide](oidc-getting-started.md). For a store that doesn't need Flutter, see [OidcWebStore](oidc_web_store.md) (web) and [OidcMemoryStore](oidc_memory_store.md) (tests and CLIs).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
