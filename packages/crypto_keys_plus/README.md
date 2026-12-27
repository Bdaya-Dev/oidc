# crypto_keys_plus

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

A Dart library for signing and verifying data, and for encrypting and decrypting it. It exposes a smaller, more convenient API than the lower-level primitives it builds on.

`crypto_keys_plus` is a maintained fork of [`crypto_keys`](https://pub.dev/packages/crypto_keys) by Rik Bellens, kept in the [Bdaya-Dev/oidc](https://github.com/Bdaya-Dev/oidc/tree/main/packages/crypto_keys_plus) monorepo because [`jose_plus`](https://pub.dev/packages/jose_plus), and through it [`oidc`](https://pub.dev/packages/oidc), depend on it. The original BSD license and copyright notice are kept in [LICENSE](LICENSE). Thank you to the original author for the library this builds on.

It builds on [`pointycastle_plus`](https://pub.dev/packages/pointycastle_plus), a maintained, WASM-ready fork of `pointycastle`.

If you are building an app that signs users in with OpenID Connect, depend on `oidc` instead. You don't need this package directly.

## Install

```sh
dart pub add crypto_keys_plus
```

Then import it:

```dart
import 'package:crypto_keys_plus/crypto_keys.dart';
```

`package:crypto_keys_plus/crypto_keys_plus.dart` exports the same API.

## Usage

Both snippets are trimmed from the runnable files in [example/](example/).

### Sign and verify

```dart
import 'dart:typed_data';

import 'package:crypto_keys_plus/crypto_keys.dart';

void main() {
  // Build a key pair from a JWK. It returns null for an unknown `kty`.
  final keyPair = KeyPair.fromJwk({
    'kty': 'oct',
    'k': 'AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75'
        'aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow',
  })!;

  // Either half of the pair can be null if the JWK didn't include that part.
  final signer =
      keyPair.privateKey!.createSigner(algorithms.signing.hmac.sha256);
  final content = Uint8List.fromList("It's me, really me".codeUnits);
  final signature = signer.sign(content);

  final verifier =
      keyPair.publicKey!.createVerifier(algorithms.signing.hmac.sha256);
  print(verifier.verify(content, signature)); // true
}
```

### Encrypt and decrypt

```dart
import 'dart:typed_data';

import 'package:crypto_keys_plus/crypto_keys.dart';

void main() {
  final keyPair = KeyPair.generateSymmetric(128);

  final encrypter =
      keyPair.publicKey!.createEncrypter(algorithms.encryption.aes.gcm);
  final encrypted = encrypter.encrypt(
    Uint8List.fromList('A very secret text'.codeUnits),
    additionalAuthenticatedData: Uint8List.fromList('It is me'.codeUnits),
  );

  // Decrypting checks the authentication tag as well.
  final decrypter =
      keyPair.privateKey!.createEncrypter(algorithms.encryption.aes.gcm);
  print(String.fromCharCodes(decrypter.decrypt(encrypted)));
}
```

## Upgrading from 1.x

The deprecated `algorithms.encrypting_aes_cbc` getter is gone. Use `algorithms.encryption.aes.cbc`, which is the same
identifier.

## Issues

File bugs and feature requests on the [oidc issue tracker](https://github.com/Bdaya-Dev/oidc/issues). If a bug is in the original package too, say so and we will consider sending a fix upstream.
