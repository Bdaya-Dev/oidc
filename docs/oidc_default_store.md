---
description: "OidcDefaultStore is the OidcStore for Flutter apps: secure storage for tokens, shared_preferences and web storage for the rest."
---

# [![package:oidc_default_store][package_image]][package_link]

`OidcDefaultStore` is the `OidcStore` to use in Flutter apps. It works on every platform `package:oidc` supports.

## Where data goes

| Namespace | Mobile and desktop | Web |
| --- | --- | --- |
| `secureTokens` (access, refresh and ID tokens, PKCE verifier) | [secure storage](#platform-notes) by default; `shared_preferences` with `.insecure()` | AES-GCM encrypted `localStorage` by default; plaintext `localStorage` with `.insecure()` |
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
| `OidcDefaultStore()` | Mobile and desktop: the secure storage of the platform. Web: AES-GCM encrypted `localStorage`. If encryption or secure storage fails it throws an `OidcException`; it never falls back to plaintext. `OidcDefaultStore.secure()` is the same constructor under an explicit name. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |

Other constructor options:

- `secureStorageInstance`: [a storage of your own](#a-storage-of-your-own) for the tokens. `OidcDefaultStore.insecure()` doesn't have it.
- `macOsDataProtectionKeychain`: which keychain to use on [macOS](#macos), `true` by default. `OidcDefaultStore.insecure()` doesn't have it.
- `sharedPreferencesAsync`: share a `SharedPreferencesAsync` with the rest of your app. By default the store creates one and migrates its own keys once from the legacy `SharedPreferences`.
- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives on web, `sessionStorage` by default.

### Migrating from 2.x

In 3.0.0, `OidcDefaultStore()` keeps tokens in secure storage. In 2.x it wrote them in plaintext unless you passed `secureStorageInstance`, and fell back to plaintext when secure storage failed. Users stay signed in: the store [takes the old tokens over](#tokens-from-earlier-versions). Where secure storage isn't available, the store now throws an `OidcException` instead of writing plaintext. That happens on Linux without an unlocked default keyring, on macOS without the Keychain Sharing entitlement (or `macOsDataProtectionKeychain: false`), and on web outside a secure origin or without IndexedDB. Fix the platform setup, or switch to `OidcDefaultStore.insecure()` to keep the 2.x behavior on purpose.

If you passed a `secureStorageInstance` to 2.x, [Migrating to 6.0](oidc-migrating-to-6.md#securestorageinstance-takes-an-oidcsecurestorage) says whether to remove it or how to keep it. In unit and widget tests, `OidcDefaultStore()` keeps the tokens in memory: see [Tests](#tests).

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

### Who signs in once more

Users stay signed in when they update, except in these cases:

- They update straight from 0.4 or older. On web they always have to sign in again, elsewhere sometimes.
- The app gives its managers an `id`, and they signed in with 0.4.0 to 0.6.0. This affects some of them.
- The app passed a `CachedSimpleSecureStorage` to 0.5.
- The app passed a `FlutterSecureStorage` to 2.x and doesn't [keep it](oidc-migrating-to-6.md#securestorageinstance-takes-an-oidcsecurestorage), and it was on web, or had options that decide where or how values are stored. The one option you can pass to the store instead is `usesDataProtectionKeychain: false` for [macOS](#macos).
- They use several of your apps that share a keychain group on [iOS](#ios) or macOS, and the apps shared the tokens there.
- Their login keychain on [macOS](#macos) has a newer token with the same name, and the store uses the data protection keychain.
- The stored tokens can't be decrypted any more, for example after moving to a new phone.
- They delete the app on iOS and install the new version, instead of updating it.
- They go back to an older version of the app.

### Tokens from earlier versions

`OidcDefaultStore()` takes over the session of each manager the first time it reads or writes that manager's tokens. It looks in two places:

- the plaintext in `shared_preferences`, which is what 2.x wrote by default,
- `flutter_secure_storage` with its default options, which is what 2.x used if you passed `FlutterSecureStorage()` or `createHardenedSecureStorage()`.

If both have a session, the store keeps the newer one. If it can't tell which one is newer, it keeps the plaintext one. The sections on [macOS](#macos) and [web](#web) name what isn't taken over there.

The old copies are deleted only after the session is stored and the store has read it back. If an old copy can't be read, or the session can't be stored, the call throws an `OidcException` and nothing is lost, so an update doesn't log users out. The next read tries again. The same goes for an older plaintext copy that can't be deleted while `flutter_secure_storage` has the newer session. As long as only the old copies cause trouble, the user can also sign in, and the new session replaces them. If the user cancels, the store looks at the old copies again at the next start. There is one exception: while the copy from the older `shared_preferences` API fails, the store may not have the list of keys yet. A read then finds nothing, and the user looks signed out until a later start. A new sign-in or client registration in that time can replace the old session.

Only a value whose key is on the store's list of keys counts. The others were left behind after a sign-out. They are never used, and the store deletes them. While the list can't be read, nothing is moved or deleted. `OidcDefaultStore.insecure()` goes by the list in the same way.

Except on web, the old values in `flutter_secure_storage` are deleted as well. Values of your app stay there. If deleting fails, the store logs a warning and tries again at every start. It doesn't use them again in any case.

Several of your apps can share a keychain group, and then the old values in it too. If an app is new on the device and has no list of its own yet, its store leaves these values alone. Once an app has had a list, also if its user has signed out since, its store deletes them at the next sign-in or sign-out. Another app that still needs them has to sign its user in again.

Sometimes the list names a token that is in none of these places, for example because a locked keychain or keyring hides it, because it is damaged, or because a backup was restored without the tokens, as on a new phone. The store doesn't take that for a sign-out: reads throw an `OidcException`, and nothing is changed. The session is back as soon as the token can be found again. Otherwise a sign-in or `forgetUser()` ends that state. If your app used version 0.4.0 to 0.6.0 of the store and gives its managers an `id`, a list can also name a token that its manager never had. Your app then sees a kept session of a manager that nobody has signed in to, until one of the two ends it.

If the app stops before a plaintext copy is deleted, or the delete fails, the next read of that key deletes it. Writes delete a plaintext copy as well, including the one the pre-async `shared_preferences` API left under a `flutter.` prefix. If a read or write can't delete an old copy, the store logs a warning and the call still succeeds, so the copy stays on the device until a later call deletes it.

When a user signed out in 2.x, the plaintext tokens could stay under that `flutter.` prefix. `init()` deletes them, with `OidcDefaultStore()` and with `.insecure()`. It goes by the store's lists of keys: the copy of a token that is still listed stays until the session has been taken over, or with `.insecure()` until the token is removed. If the list of a manager is missing or can't be read, nothing of that manager is deleted and the next start tries again. Once everything is checked, the store saves `<storagePrefix>.__oidc_legacy_tokens_removed` and doesn't look again. If you pass your own `SharedPreferencesAsync` or no `storagePrefix`, the store leaves these tokens to you.

Removals are stricter, because a plaintext copy that is left behind could be used by the next read and sign the user in again. If one can't be deleted, the removal throws an `OidcException`. The newest token stays until the older copies are gone, so the user can still be signed in at the next start. The keys stay listed, so calling `forgetUser()` again removes what is left. Old values in `flutter_secure_storage` don't stop a removal.

There are four cases the store can't handle for you, all on Windows and Linux:

- If you pass a `SharedPreferencesAsync` with a custom `fileName`, the `flutter.` copy sits in the default file, where the store can't reach it. Delete it yourself once you have copied your data.
- If your app calls `SharedPreferences.setPrefix()`, an old plaintext copy of the tokens can stay in `shared_preferences.json` under your prefix. The store never uses it again, but [you have to delete it](#old-tokens-under-a-prefix-of-your-app).
- `shared_preferences` doesn't report a failed write to its file, so the store can't tell that a plaintext copy wasn't deleted.
- Until the first start after the update has moved the tokens, only one copy of the app should be running, because `shared_preferences` answers from memory and doesn't see what another copy changed.

#### Old tokens under a prefix of your app

This is only for apps on Windows and Linux that call `SharedPreferences.setPrefix()`. Delete the old tokens with the API that wrote them:

```dart
SharedPreferences.setPrefix('app.'); // the one you use already
final legacy = await SharedPreferences.getInstance();
for (final name in legacy.getKeys()) {
  // Such as oidc.secureTokens.currentToken, or for a manager with an ID
  // oidc.<manager id>.secureTokens.currentToken.
  if (name.startsWith('oidc.') && name.contains('secureTokens.')) {
    await legacy.remove(name);
  }
}
```

If you set a `storagePrefix`, use that one instead of `oidc.`.

- If you pass `''` to `setPrefix()`, leave these tokens alone. The old names are then the current ones, and `.insecure()` keeps its tokens under them.
- Do it in a release after the one that brings version 3.0 of the store. The first start with 3.0 may still need these tokens, so users who skip that release, or whose tokens the store couldn't copy in it, have to sign in again.
- Do it as the first thing when the app starts, before `init()` and before anything uses `SharedPreferencesAsync`. Both APIs keep the whole file in memory and write all of it, so later the tokens would come back, or other values would be lost.

### Changing the storage later

This section is for apps that already shipped with 3.0. If you come from the 2.x default, you can choose `OidcDefaultStore()` or `.insecure()` and your users stay signed in: both read the plaintext tokens that 2.x wrote.

Each kind of storage keeps its own copy: the secure storage of `OidcDefaultStore()`, a storage you pass, and the plaintext that `.insecure()` and the 2.x default use. If you change the kind, sign the user out first, or the store starts from what that storage last held. After a change from `OidcDefaultStore()` to another kind, or back to 2.x, users have to sign in again, and an app with dynamic client registration registers a new client. If you return to `OidcDefaultStore()` later, it finds the session from before, even if the user has signed out since.

## A storage of your own

Pass an `OidcSecureStorage` as `secureStorageInstance` if the tokens have to be in another place, for example in a keychain group that your apps share. The store then uses it on every platform, web included. [Migrating to 6.0](oidc-migrating-to-6.md#securestorageinstance-takes-an-oidcsecurestorage) has the class for a `FlutterSecureStorage` with options of your own.

- `read` returns `null` only if nothing is stored under that name. If the storage is locked or broken it has to throw. The store takes `null` for "nobody is signed in".
- Each value has a name such as `oidc.secureTokens.<key>`, or `oidc.<manager id>.secureTokens.<key>` for a manager that has an `id`. These are the names of 2.x.
- The store doesn't repeat a call that fails. It throws an `OidcException`, and never writes plaintext instead.
- Plaintext tokens of 2.x are written to your storage and read back, and only then deleted. Nothing else is taken over.
- Names and values are passed on as they are. If your class wraps `flutter_secure_storage`, a [Linux keyring without a password](#linux) can lose values that contain quotes. The tokens are saved as JSON, so they do.

## When secure storage can't be read

Secure storage can fail for a moment: the device hasn't been unlocked yet, the keyring is locked, or another program is using a file. The call then throws an `OidcException`, and what is stored stays as it is. `init()` of the manager still completes, with nobody signed in. `keptSession` then has the reason `storeUnavailable`, and `restoreSession()` tries again. Until a read works or the user signs in, the manager writes no tokens and no client registration.

The sections below say what happens on each platform when the tokens are lost for good. All managers of an app are affected then, because the store keeps their sessions together.

## Platform notes

### Android

Needs `minSdk` 24 and a working Keystore. The tokens are in `oidc_default_store.dat`, a file of the store's own, encrypted with AES-256-GCM. The key is made in the Android Keystore and never leaves it.

- If the Keystore fails, the store tries again for up to two seconds. After that the call throws and nothing is changed, so the session is there again once the Keystore works.
- If the key is gone for good or the file is damaged, the user can sign in again. That sign-in starts a new file with a new key. The store keeps the last three files that it couldn't read, and uses their sessions again if Android finds the key later. A session that was saved or ended since then stays as it is. For the other managers of your app, reads throw until the file can be read or their user signs in again.
- The store takes over what `flutter_secure_storage` 9 to 11 has stored for it, and then deletes those values. It never touches your app's own values there. If your app loses its values in `FlutterSecureStorage()`, the tokens aren't affected.

The file is in the folder that [Android never backs up](https://developer.android.com/identity/data/autobackup#Files), so users sign in again on a new phone. The files of `flutter_secure_storage` are backed up by default, and they hold the old tokens until the first start after the update. [Getting started](oidc-getting-started.md#secure-storage-disable-backup) shows how to exclude them.

### iOS

No extra setup. The tokens of all managers are one item in the keychain, and every change replaces it in one step. They can be read after the first unlock following a reboot, are never synced to iCloud and never move to another device.

Keychain items outlive an uninstall, which `shared_preferences` doesn't. If somebody deletes the app without signing out and installs it again, the first start signs that user in. To prevent that, keep a flag in `shared_preferences` and call `forgetUser()` when it is missing. People who update from a version of your app without the flag don't have it either, so set it in one release before you act on it.

Tokens of 2.x are only taken over by an update. Somebody who deletes the old app first and then installs the new one signs in again.

If the item is damaged, the system deletes it. Reading a token then throws an `OidcException` until the user signs in again or `forgetUser()` is called.

Several apps of yours can share the tokens that `flutter_secure_storage` holds, if they have a keychain access group in common and their stores have the same `storagePrefix`. The first of them that updates to 3.0 takes the tokens over for itself and deletes the old ones, so users have to sign in again in the others. If your apps are meant to share a session, or if they can't be updated together, [pass a storage of your own](#a-storage-of-your-own) with that group.

### macOS

By default the tokens are in the data protection keychain, with the same rules as on iOS. It binds them to the app's signature, and needs the Keychain Sharing entitlement and a provisioning profile. An unsigned build (CI, `flutter run` without a team) or an app that can't ship the entitlement can use the login keychain instead, which needs neither:

```dart
final store = OidcDefaultStore(macOsDataProtectionKeychain: false);
```

The login keychain is still encrypted and per app, but it doesn't give you the guarantees of the data protection keychain. Prefer the default for a signed release build. If you change the setting later, users have to sign in again. If you ever change it back, the store finds the session from before the first change, so [sign the user out first](#changing-the-storage-later).

macOS remembers which program stored an item in the login keychain. If you build your app again without a team, macOS can ask for permission before the new build reads the tokens. `flutter_secure_storage` has the same effect.

If your app passed a storage with `usesDataProtectionKeychain: false` to an earlier version, pass `macOsDataProtectionKeychain: false` in the same release that updates to 3.0. The store then takes over what `flutter_secure_storage` holds in either keychain. Without the parameter your users have to sign in again: all apps of a user share the login keychain, so the store doesn't take tokens from there unless you say that they are yours. If it finds a token with a fitting name there, it logs a warning. If both keychains have one, the store uses the one in the data protection keychain, but neither of them if the one in the login keychain is newer.

If you add the parameter in a later release, only users who haven't signed in or out since the update get that session back. Everybody else who is signed in has to sign in once more. The old session isn't used for them, because it can be another user's: reading a token throws an `OidcException` until they sign in or `forgetUser()` is called.

If the store's item in the login keychain is damaged, reading a token throws an `OidcException` until the user signs in again or `forgetUser()` is called. The store keeps the damaged item aside if the keychain lets it, and uses the other sessions in it again once they can be read. Otherwise it deletes the item and logs a warning.

Keychain items stay when the app is moved to the trash, so an app that is installed again finds the old session.

### Linux

Needs `libsecret` and a keyring service such as GNOME Keyring or KWallet. The store loads `libsecret-1.so.0` only when it needs it, so a tool that looks at linked libraries, such as `dpkg-shlibdeps`, doesn't find it. Name it as a dependency of your package yourself (`libsecret-1-0` on Debian and Ubuntu).

The tokens are in one entry in the default keyring of the user. The store finds it by the id of your app's `GApplication`, which Flutter's template sets, or else by the name of the program. Other programs of the same user can read it. In Flatpak and Snap, `libsecret` can keep the entry in an encrypted file of the app instead.

- If the keyring is locked, the system asks the user for its password, and your app's window goes on working meanwhile. If the user closes the question, the call throws an `OidcException`, and the tokens stay as they are. The store doesn't ask again until the next start of the app, but it finds the tokens if the keyring is unlocked in another way.
- While there is no keyring service, every call throws as well. So does a call that is waiting for the password when the service ends.
- If there is no default keyring yet, a write asks the user to create one. It throws if the user doesn't.
- If the entry is damaged, or a later version of the store wrote it, reads throw. The next write starts a new entry, so that the user can sign in again, and the old one stays in the keyring. Once it can be read again, for example by that later version, the sessions of the other managers are back. Until then their reads throw. The store keeps the last three such entries.
- If the current entry is gone while an older one is there, reads throw as well until the next sign-in. The older one can have the session of another user in it, so nothing in it counts until the missing entry is back.
- The store remembers only one current entry for the app. If the user switches between two keyring services, for example GNOME Keyring and KWallet on two desktops, each has an entry of its own. The one that wasn't used last then counts as an older one, and the user has to sign in again after each switch.
- KeePassXC doesn't show what is in a locked database. The store notices that if it is the default one. If the tokens are in another one, the store can't find them until the user opens that database. It also asks whether your app may use the entry. The user has to let it remember the answer: access for one time isn't enough to change the entry. KeePassXC also asks before the store deletes an old entry whose sessions it has taken over. If the user says no, that entry stays in the database, but it doesn't count any more. The store then asks for it again only if it has had to start a new entry three times since.
- Tokens from `flutter_secure_storage` are only found if your app has a `GApplication` with an id. Without one the store logs a warning, and users have to sign in again. It has to be the `APPLICATION_ID` in `linux/CMakeLists.txt` of the earlier version, which the plugin goes by. With another id the old tokens aren't found, and there is no warning.

A desktop session starts and unlocks the keyring at login. On a headless machine (CI, a container, a server) nothing does, and `gnome-keyring` 50 won't create one for you: unlocking an absent keyring does nothing, and the first write opens a graphical password prompt that can't be answered. Seed a login keyring without a password before starting the daemon, inside a D-Bus session:

```sh
mkdir -p ~/.local/share/keyrings && chmod 700 ~/.local/share/keyrings
printf '[keyring]\ndisplay-name=login\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > ~/.local/share/keyrings/login.keyring
printf login > ~/.local/share/keyrings/default
chmod 600 ~/.local/share/keyrings/*
eval "$(printf '' | gnome-keyring-daemon --unlock --components=secrets)"
export GNOME_KEYRING_CONTROL
```

Run that and your app under `dbus-run-session`. Without a password the keyring is a plain text file, so anyone who can read that home directory can read the tokens. The example's CI job uses this recipe.

A storage of your own that uses `flutter_secure_storage` keeps all values of your app in one entry, also those that have nothing to do with sign-in.

GNOME Keyring can't read a quote, a backslash or a control character back from a keyring without a password. One value or name with such a character affects all values of your app, because they are in one entry. After a quote, all of them are gone. After a value such as `C:\x` or one with a line break, every read and every save fails, also after a restart of the app. Neither needs a restart of the keyring: it can happen right after the value was saved.

The store's own entry has none of those characters. A storage of your own gets every value as it is, and tokens have quotes in them. So encode the values there, for example with `base64Url`, and also the names if your `storagePrefix` or the `id` of a manager has such a character. Do the same with the values that your app keeps in `FlutterSecureStorage` itself. Desktop users can have such a keyring as well, if they chose an empty password for it.

If that has happened, call `deleteAll()` on your `FlutterSecureStorage` once, before anything else uses it. It works because it doesn't read the entry. It deletes all values of your app, and users have to sign in again.

With a storage of your own that uses `flutter_secure_storage`, saving throws an `OidcException` if there is no keyring that can be used. So does reading, unless the keyring service runs but has no default keyring yet: then the store looks empty. If the keyring is locked, the `internalException` of the `OidcException` is a `PlatformException` with the `code` `KeyringLocked`. Calls that your app makes on a `FlutterSecureStorage` itself throw the `PlatformException`.

Flutter 3.50 and 3.51 have [a bug](https://github.com/flutter/flutter/issues/196402) that ends the app at such an error, and also when the entry can't be read, before Dart sees it. Apps that use `package:oidc` get a workaround through `oidc_linux`. If your app uses `flutter_secure_storage` without `package:oidc`, add the workaround to `linux/CMakeLists.txt` or `linux/runner/CMakeLists.txt`, after `add_executable`:

```cmake
target_link_options(${BINARY_NAME} PRIVATE
  "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
```

If your app uses `flutter_secure_storage`, let only one copy of it run at a time. Two copies that save at the same moment can undo each other's changes. The store's own entry doesn't have this problem.

### Windows

No extra setup. The tokens are in `oidc_default_store.dat` in the app's support folder. Windows encrypts the file for the current user (DPAPI): other users can't read it, but other programs of the same user can. A write replaces the file in one step. If the app is closed in the middle of it, the old content is still there.

If another program, such as a backup, locks the file for a moment, a read tries again for half a second, a write or removal for four seconds.

Windows can't decrypt the file if it is damaged, if it comes from another PC or another user, or after an administrator has reset the password of a local account. The next write then starts a new file, so that the user can sign in again. A sign-in writes before it opens the browser, so this happens even if the user then cancels. The old file stays in the folder as `oidc_default_store.dat.unreadable-<number>`. The newest one has the highest number, and the store keeps the last three.

If your app has several managers, the sessions of the others are in the old file. Reading their tokens throws an `OidcException` until their user signs in again or `forgetUser()` is called. If Windows can decrypt the old file again, for example because the user has changed the password back, these sessions are back as well. The next write then moves them into the new file and deletes the old one.

After an update, the store takes its old tokens out of the file of `flutter_secure_storage` and leaves your app's values in it. Only one copy of the app should be running then: if another one uses the plugin in the same milliseconds, the value that it saves can be lost, and in rare cases all values in that file.

A storage of your own that uses `flutter_secure_storage` is less safe on Windows. The plugin keeps all values in one file, and no option changes how it deals with errors:

- If Windows can't decrypt the file, or the app is closed while it is being written, the plugin deletes it.
- If another process locks the file for a moment, the plugin takes it for empty, and the next write drops the other values.
- If the file can't be written, saving never ends.

After a lost file the user has to sign in again, and `restoreSession()` can't bring the session back, even where `keptSession` reports `storeUnavailable`.

### Web

The default store hands `secureTokens` to a private `OidcWebStore(encryption: OidcWebStoreEncryption.required)` from `oidc_web_core`. It encrypts with AES-GCM using a non-extractable key stored in IndexedDB, so `localStorage` only holds `oidcenc.v1.` ciphertext. Each value only decrypts under the name it is stored under. The first read converts what earlier versions stored, and tabs [take turns](oidc_web_store.md#several-tabs) to change tokens, so a sign-out in one tab isn't undone by another that is converting. For tabs that still run an older version of your app, see [Web: tokens are stored in a new format](oidc-migrating-to-6.md#web-tokens-are-stored-in-a-new-format).

If WebCrypto or IndexedDB is unavailable (plain `http` outside `localhost`, some private-browsing modes), writing a token throws an `OidcException`, and so does reading a stored one, encrypted or not. The stored token stays where it was. The store's `init()` itself doesn't throw. The next page load signs the user in once the browser gives the key out again. Use `.insecure()` if you accept plaintext there.

This protects against disk, profile and backup scraping only. Script running in your origin can still ask the browser to decrypt, so for high-value apps prefer a backend-for-frontend with tokens in HttpOnly cookies.

The store doesn't take over what `flutter_secure_storage` holds on web. If your app passed one to 2.x, users sign in again once and the old values stay in `localStorage`, unless you [keep that storage](oidc-migrating-to-6.md#securestorageinstance-takes-an-oidcsecurestorage). It only obfuscates on web: the AES key is in the same `localStorage` as the data. Don't treat it as encryption at rest.

## Tests

`flutter test` has no secure storage, so in unit and widget tests `OidcDefaultStore()` keeps the tokens in memory and logs that. Each store starts with none. The other values still go to `shared_preferences`, which needs its own test setup. `OidcMemoryStore` from `oidc_core` keeps everything in memory and needs no setup. Integration tests run the real app and use the real storage.

Browser tests have the real storage as well, but web widget tests that build `OidcDefaultStore()` can hang. On web the default store's `init()` opens IndexedDB, and its token reads and writes go through WebCrypto. Those browser callbacks arrive on the real event loop, but `testWidgets` runs its body in a fake-async zone, so an `await` on them never resumes and the test sits until it times out. If the test needs the secure store itself, run `init()` and every call that reads or writes tokens inside `tester.runAsync`:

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

Native setup is in the [getting started guide](oidc-getting-started.md). For a store that doesn't need Flutter, see [OidcWebStore](oidc_web_store.md) (web) and [OidcMemoryStore](oidc_memory_store.md) (tests and CLIs).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white
