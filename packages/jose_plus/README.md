# jose_plus

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

A Dart library for JSON Object Signing and Encryption (JOSE): JSON Web Signature (JWS), JSON Web Encryption (JWE), JSON Web Key (JWK) and JSON Web Token (JWT).

`jose_plus` is a maintained fork of [`jose`](https://pub.dev/packages/jose) by Rik Bellens, kept in the [Bdaya-Dev/oidc](https://github.com/Bdaya-Dev/oidc/tree/main/packages/jose_plus) monorepo because [`oidc`](https://pub.dev/packages/oidc) depends on it. The original BSD license and copyright notice are kept in [LICENSE](LICENSE). Thank you to the original author for the library this builds on.

If you are building an app that signs users in with OpenID Connect, depend on `oidc` instead. It uses this package for you.

## Install

```sh
dart pub add jose_plus
```

Then import it:

```dart
import 'package:jose_plus/jose.dart';
```

`package:jose_plus/jose_plus.dart` exports the same API.

## Supported JSON Web Algorithms

This package supports a lot of the algorithms defined in the standards.

### Signing algorithms for JWS

* *HS256* HMAC using SHA-256
* *HS384* HMAC using SHA-384
* *HS512* HMAC using SHA-512
* *RS256* RSASSA-PKCS1-v1_5 using SHA-256
* *RS384* RSASSA-PKCS1-v1_5 using SHA-384
* *RS512* RSASSA-PKCS1-v1_5 using SHA-512
* *ES256* ECDSA using P-256 and SHA-256
* *ES256K* ECDSA using P-256K and SHA-256
* *ES384* ECDSA using P-384 and SHA-384
* *ES512* ECDSA using P-521 and SHA-512
* *none* No digital signature or MAC

### Key wrapping algorithms for JWE

* *RSA1_5* RSAES-PKCS1-v1_5
* *RSA-OAEP* RSAES OAEP using default parameters
* *RSA-OAEP-256* RSAES OAEP using SHA-256 and MGF1 with SHA-256
* *A128KW* AES Key Wrap with default initial value using 128-bit key
* *A192KW* AES Key Wrap with default initial value using 192-bit key
* *A256KW* AES Key Wrap with default initial value using 256-bit key
* *dir* Direct use of a shared symmetric key as the CEK

### Content encryption algorithms for JWE

* *A128CBC-HS256* AES_128_CBC_HMAC_SHA_256 authenticated encryption algorithm
* *A192CBC-HS384* AES_192_CBC_HMAC_SHA_384 authenticated encryption algorithm
* *A256CBC-HS512* AES_256_CBC_HMAC_SHA_512 authenticated encryption algorithm
* *A128GCM* AES GCM using 128-bit key
* *A192GCM* AES GCM using 192-bit key
* *A256GCM* AES GCM using 256-bit key

## Usage

The snippets below are trimmed from [example/jose_example.dart](example/jose_example.dart), which has runnable versions of each.

### Verify a JWS

```dart
final jws = JsonWebSignature.fromCompactSerialization(encoded);

// The payload is readable before you verify it. Don't trust it yet.
print(jws.unverifiedPayload.stringContent);

final keyStore = JsonWebKeyStore()..addKey(JsonWebKey.fromJson(publicJwk));
final verified = await jws.verify(keyStore);
```

### Create a JWS

```dart
final builder = JsonWebSignatureBuilder()
  ..stringContent = 'It is me'
  ..setProtectedHeader('createdAt', DateTime.now().toIso8601String())
  ..addRecipient(JsonWebKey.fromJson(signingJwk), algorithm: 'HS256');

final jws = builder.build();
print(jws.toCompactSerialization());
```

### Decrypt a JWE

```dart
final jwe = JsonWebEncryption.fromCompactSerialization(encoded);
final keyStore = JsonWebKeyStore()..addKey(JsonWebKey.fromJson(privateJwk));

final payload = await jwe.getPayload(keyStore);
print(payload.stringContent);
```

### Create a JWE

```dart
final builder = JsonWebEncryptionBuilder()
  ..stringContent = 'This is my biggest secret'
  ..encryptionAlgorithm = 'A128CBC-HS256'
  ..addRecipient(JsonWebKey.fromJson(rsaJwk), algorithm: 'RSA1_5');

final jwe = builder.build();
print(jwe.toCompactSerialization());
```

### Verify and validate a JWT

```dart
// Verifies a JWT inside a JWS or JWE. Fails if the signature or key doesn't match.
final jwt = await JsonWebToken.decodeAndVerify(encoded, keyStore);

// Checks exp, iss and so on. An empty result means the claims are valid.
final violations = jwt.claims.validate(issuer: Uri.parse('alice'));
```

`JsonWebToken.unverified(encoded)` decodes a JWT inside a JWS without checking the signature.

### Create a JWT

```dart
final expiry = DateTime.now().add(const Duration(hours: 4));
final claims = JsonWebTokenClaims.fromJson({
  'exp': expiry.millisecondsSinceEpoch ~/ 1000,
  'iss': 'alice',
});

final builder = JsonWebSignatureBuilder()
  ..jsonContent = claims.toJson()
  ..addRecipient(JsonWebKey.fromJson(signingJwk), algorithm: 'HS256');

print(builder.build().toCompactSerialization());
```

A JWT can only have one signing recipient.

### Key sets from a URL

`JsonWebKeyStore.addKeySetUrl` downloads the key set when it needs a key. The default loader, `DefaultJsonWebKeySetLoader`:

* requires `https`. `http` is accepted only for a loopback host (`localhost`, `127.0.0.0/8` or `::1`). `data:` URLs work as before.
* follows up to 5 redirects, each of which must use `https` (an `http` loopback URL may redirect to another). A browser follows redirects itself, up to its own limit, so there only the URL the key set came from is checked.
* gives a fetch, redirects included, 10 seconds. Change it with `timeout`, or pass `null` if your `http.Client` already limits its requests.
* refuses a body larger than 1 MiB. Change it with `maxBytes`.

```dart
JsonWebKeySetLoader.global = DefaultJsonWebKeySetLoader(
  timeout: const Duration(seconds: 30),
);
```

Upgrading: earlier versions fetched an `http` URL from any host, directly or through a redirect, with no time or size limit. Serve your key set over `https`, or raise the limits as shown above.

## Related packages

- [`crypto_keys_plus`](https://pub.dev/packages/crypto_keys_plus) provides the key and algorithm primitives.
- [`x509_plus`](https://pub.dev/packages/x509_plus) parses X.509 certificates for `x5c` keys.

## Issues

File bugs and feature requests on the [oidc issue tracker](https://github.com/Bdaya-Dev/oidc/issues). If a bug is in the original package too, say so and we will consider sending a fix upstream.
