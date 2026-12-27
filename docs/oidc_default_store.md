---
description: "OidcDefaultStore is the OidcStore for Flutter apps: secure storage for tokens, shared_preferences and web storage for the rest."
---

# [![package:oidc_default_store][package_image]][package_link]

`OidcDefaultStore` is the `OidcStore` to use in Flutter apps. It works on every platform `package:oidc` supports.

## Where data goes

| Namespace | Mobile and desktop | Web |
| --- | --- | --- |
| `secureTokens` (access, refresh and ID tokens, PKCE verifier) | [flutter_secure_storage][flutter_secure_storage_link] by default; `shared_preferences` with `.insecure()` | AES-GCM encrypted `localStorage` by default; plaintext `localStorage` with `.insecure()` |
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
| `OidcDefaultStore()` | Native: platform secure storage with the options of `createHardenedSecureStorage()`, unless you pass `secureStorageInstance`. On Android it has a file and a Keystore key of its own. Web: AES-GCM encrypted `localStorage`. If encryption or secure storage fails it throws an `OidcException`; it never falls back to plaintext. `OidcDefaultStore.secure()` is the same constructor under an explicit name. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |

Other constructor options:

- `sharedPreferencesAsync`: share a `SharedPreferencesAsync` with the rest of your app. By default the store creates one and migrates its own keys once from the legacy `SharedPreferences`.
- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives on web, `sessionStorage` by default.

### Migrating from 2.x

In 3.0.0, `OidcDefaultStore()` keeps tokens in secure storage. In 2.x it wrote them in plaintext unless you passed `secureStorageInstance`, and fell back to plaintext when secure storage failed. Users stay signed in: the first read moves each plaintext token into secure storage (see below). Where secure storage isn't available, the store now throws an `OidcException` instead of writing plaintext. That happens on Linux without an unlocked default keyring, on macOS without the Keychain Sharing entitlement (or the legacy-keychain option below), and on web outside a secure origin or without IndexedDB. Fix the platform setup, or switch to `OidcDefaultStore.insecure()` to keep the 2.x behavior on purpose.

The `sharedPreferences` parameter, which took the legacy synchronous `SharedPreferences`, is gone. Remove the argument, or pass a `SharedPreferencesAsync` as `sharedPreferencesAsync` if the rest of your app shares one:

```dart
// before
OidcDefaultStore(sharedPreferences: await SharedPreferences.getInstance());
// after
OidcDefaultStore();
// or
OidcDefaultStore(sharedPreferencesAsync: SharedPreferencesAsync());
```

Without `sharedPreferencesAsync`, the first `init()` copies this store's keys (the ones under `storagePrefix`) from the legacy `SharedPreferences` into `SharedPreferencesAsync`, which is where the removed parameter had written them. If you pass your own `SharedPreferencesAsync`, the store doesn't migrate anything, so copy the keys yourself first.

Nothing is copied either if `storagePrefix` is `null` or `''`. Without a prefix the store can't tell whether the old data is current or belongs to a session the user has signed out of since, so it leaves the data alone. If you passed `sharedPreferences` with such a prefix, your users have to sign in again unless you copy the keys before `init()`. The names are `keys.<namespace>` (string lists) and `<namespace>.<key>` (strings), with the manager's ID and a dot in front for a manager that has one. With `''`, each name also starts with a dot.

The `secureStorage` field is read-only. Pass the storage as `secureStorageInstance` instead of assigning it after construction.

If you already passed `secureStorageInstance` in 2.x, for example `OidcDefaultStore.createHardenedSecureStorage()`, keep passing it. `OidcDefaultStore()` without it looks in a different place on Android and on web. If you drop it, your users there are signed out once, and the old encrypted tokens stay on the device until you delete them:

```dart
// Only on Android and web. On the other platforms the place is the same, so
// this would delete the current session.
if (kIsWeb || defaultTargetPlatform == TargetPlatform.android) {
  final old = OidcDefaultStore.createHardenedSecureStorage(); // what you passed
  for (final key in (await old.readAll()).keys.where((key) => key.startsWith('oidc.'))) {
    await old.delete(key: key);
  }
}
```

Run it once after the update and catch its errors: it throws if the Keystore fails, and each run on a device without old tokens creates an empty file and a key. `oidc` is the default `storagePrefix`; use yours if you set one. The snippet leaves other values in that storage alone. If you passed a storage with options of your own, such as another `accountName`, dropping it can sign users out on the other platforms too.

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

The default store migrates on read. If a key has no value in secure storage but a plaintext copy exists, the value is written to secure storage first, and the plaintext copy is deleted only after that write succeeds. If the write fails the plaintext stays and an `OidcException` is thrown, so an upgrade does not log users out.

Writes also try to delete a plaintext copy that is still there, including the one the pre-async `shared_preferences` API left under a `flutter.` prefix. If that fails, the store logs a warning and the call still succeeds, so the plaintext copy stays on the device until a later write or removal deletes it.

Removals are stricter, because a copy that is left behind could be migrated by the next read and sign the user in again. If any copy can't be deleted, the removal throws an `OidcException`. The newest token stays until the older copies are gone, so the user can still be signed in at the next start. The keys stay listed, so calling `forgetUser()` again removes what is left.

There are two cases the store can't handle for you, both on Windows and Linux:

- If you pass a `SharedPreferencesAsync` with a custom `fileName`, the `flutter.` copy sits in the default file, where the store can't reach it. Delete it yourself once you have copied your data.
- `shared_preferences` doesn't report a failed write to its file, so the store can't tell that a plaintext copy wasn't deleted.

### Platform notes for secure storage

- **Android**: needs `minSdk` 24 and a working Keystore. See [When the Android Keystore fails](#when-the-android-keystore-fails).
- **iOS**: the hardened options use `first_unlock_this_device`: the item survives a reboot but is never synced to iCloud or moved to another device.
- **macOS**: the hardened options keep the data protection keychain, which binds items to the app's signature. It needs the Keychain Sharing entitlement and a provisioning profile. An unsigned build (CI, `flutter run` without a team) or an app that can't ship the entitlement can use the legacy keychain instead, which needs neither:

    ```dart
    final store = OidcDefaultStore(
      secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
        mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
      ),
    );
    ```

    The legacy keychain is still encrypted and per-app, but it doesn't give you the data protection class guarantees. Prefer the default for a signed release build.
- **Linux**: needs `libsecret` and a running, unlocked keyring daemon such as `gnome-keyring`, with a default keyring that already exists. A desktop session sets that up at login. On a headless machine (CI, a container, a server) nothing does, and `gnome-keyring` 50 won't create one for you: unlocking an absent keyring does nothing, and the first write opens a graphical password prompt that can't be answered. Seed an unencrypted login keyring before starting the daemon, inside a D-Bus session:

    ```sh
    mkdir -p ~/.local/share/keyrings && chmod 700 ~/.local/share/keyrings
    printf '[keyring]\ndisplay-name=login\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > ~/.local/share/keyrings/login.keyring
    printf login > ~/.local/share/keyrings/default
    chmod 600 ~/.local/share/keyrings/*
    eval "$(printf '' | gnome-keyring-daemon --unlock --components=secrets)"
    export GNOME_KEYRING_CONTROL
    ```

    Run that and your app under `dbus-run-session`. The keyring file is unencrypted, so the Secret Service only protects tokens from other users and processes, not from anyone who can read that home directory. The example's CI job uses this recipe.
- **Windows**: no extra setup.

### When the Android Keystore fails

The tokens are encrypted with a key that the Android Keystore protects. The Keystore can fail for a moment, and the key can also be lost for good, for example when a backup is restored on a new phone. Android doesn't reliably say which of the two it is.

`flutter_secure_storage` has a `resetOnError` option for this. It is on by default and deletes every value in its file, so one temporary Keystore error while the app starts would sign the user out. The options of `OidcDefaultStore()` and `createHardenedSecureStorage()` turn it off, and the store does this instead:

- A call that fails is tried once more after a short wait.
- If the file still can't be opened, reads and removals throw an `OidcException`. Nothing is deleted, so the session is there again once the Keystore works.
- If a write can't open the file because the key doesn't work, the store deletes the file, creates a new key and then writes the value. Without that, nobody could sign in again after the key is lost. All managers share the file, so their sessions are deleted too. A sign-in writes before it opens the browser, so the old session is gone even if the user then cancels.
- If the file opens but one value in it is damaged, only that value reads as missing.

A few cases remain:

- An app with dynamic client registration also writes at start-up: when it can't read its stored registration, it registers again. If the Keystore error lasts until that write, the stored session is lost and the new registration replaces the old one.
- If Android briefly reports the key as missing, `flutter_secure_storage` replaces it, and every value in the file is lost. No option prevents that ([issue 1298](https://github.com/juliansteenbakker/flutter_secure_storage/issues/1298)).
- `createHardenedSecureStorage()` keeps the file it used in 2.x, which is the default file of `flutter_secure_storage`. If your app also uses a plain `FlutterSecureStorage()`, both share it: a write that starts the file over deletes your app's values, and your app's storage can delete the tokens, because `resetOnError` is on there. `OidcDefaultStore()` without a storage has its own file and doesn't have this problem.
- If you pass a storage with other Android options, those options apply and the store does none of the above.

Keep the files out of Android backups, so that a new phone starts without them. [Getting started](oidc-getting-started.md#secure-storage-disable-backup) lists them.

### Web

Unless you pass `secureStorageInstance`, the default store on web hands `secureTokens` to a private `OidcWebStore(encryption: OidcWebStoreEncryption.required)` from `oidc_web_core`. It encrypts with AES-GCM using a non-extractable key stored in IndexedDB, so `localStorage` only holds `oidcenc.v1.` ciphertext. Plaintext written earlier is re-written encrypted the first time it is read. Tabs don't wait for each other during that one rewrite: if another tab signs out at the same moment, the old token can be written back, and the next start can find the user signed in again. If WebCrypto or IndexedDB is unavailable (plain `http` outside `localhost`, some private-browsing modes), it throws an `OidcException` on the first token write, or on the first read of a token stored in plaintext, which stays where it was. `init()` itself doesn't throw. Use `.insecure()` if you accept plaintext there.

This protects against disk, profile and backup scraping only. Script running in your origin can still ask the browser to decrypt, so for high-value apps prefer a backend-for-frontend with tokens in HttpOnly cookies.

An explicitly passed `FlutterSecureStorage` still wins on web, but `flutter_secure_storage_web` only obfuscates: it keeps its AES key in the same `localStorage` as the data. Don't treat it as encryption at rest.

Native setup for `flutter_secure_storage` is in the [getting started guide](oidc-getting-started.md). For a store that doesn't need Flutter, see [OidcWebStore](oidc_web_store.md) (web) and [OidcMemoryStore](oidc_memory_store.md) (tests and CLIs).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
