import 'dart:convert';

import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

// Re-encodes a compact JWE after mutating its protected header JSON.
// (Top-level so both the existing ECDH-ES group and the new decrypt-time
// header-tampering tests below can share it.)
String _withMutatedHeader(
  String compact,
  void Function(Map<String, dynamic>) mutate,
) {
  final parts = compact.split('.');
  final header =
      json.decode(utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))))
          as Map<String, dynamic>;
  mutate(header);
  parts[0] =
      base64Url.encode(utf8.encode(json.encode(header))).replaceAll('=', '');
  return parts.join('.');
}

void main() {
  final octKw = JsonWebKey.fromJson({
    'kty': 'oct',
    'alg': 'A128KW',
    'k': 'GawgguFyGrWKav7AX4VKUg',
  })!;

  group('JsonWebEncryption.fromCompactSerialization', () {
    test('throws when the serialization does not have five parts', () {
      expect(
        () => JsonWebEncryption.fromCompactSerialization('a.b.c'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('JsonWebEncryption.toCompactSerialization guards', () {
    test('throws when there are multiple recipients', () {
      final key2 = JsonWebKey.fromJson({
        'kty': 'oct',
        'alg': 'A128KW',
        'k': 'AAECAwQFBgcICQoLDA0ODw',
      })!;
      final jwe = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128CBC-HS256'
            ..content = 'multi'
            ..addRecipient(octKw, algorithm: 'A128KW')
            ..addRecipient(key2, algorithm: 'A128KW'))
          .build();
      expect(() => jwe.toCompactSerialization(), throwsStateError);
    });

    test('throws when a shared unprotected header is present', () {
      // Using additionalAuthenticatedData forces the non-compact build path,
      // which produces a shared unprotected header.
      final jwe = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128CBC-HS256'
            ..content = 'aad-forces-json'
            ..additionalAuthenticatedData = utf8.encode('extra')
            ..addRecipient(octKw, algorithm: 'A128KW'))
          .build();
      expect(() => jwe.toCompactSerialization(), throwsStateError);
    });

    test('throws when only a per-recipient unprotected header is present', () {
      // Build a valid compact JWE, then re-serialize it as flattened JSON with
      // a per-recipient `header` (and no shared `unprotected`).
      final dirKey = JsonWebKey.generate('A128CBC-HS256');
      final compact = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128CBC-HS256'
            ..content = 'hi'
            ..addRecipient(dirKey, algorithm: 'dir'))
          .build()
          .toCompactSerialization()
          .split('.');
      final flattened = JsonWebEncryption.fromJson({
        'protected': compact[0],
        'header': {'kid': 'x'},
        'iv': compact[2],
        'ciphertext': compact[3],
        'tag': compact[4],
      });
      expect(() => flattened.toCompactSerialization(), throwsStateError);
    });
  });

  group('JsonWebEncryptionBuilder.build guards', () {
    test('throws when the encryption algorithm is null', () {
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = null
        ..content = 'x'
        ..addRecipient(octKw, algorithm: 'A128KW');
      expect(() => builder.build(), throwsStateError);
    });

    test('throws when the encryption algorithm is `none`', () {
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'none'
        ..content = 'x'
        ..addRecipient(octKw, algorithm: 'A128KW');
      expect(() => builder.build(), throwsStateError);
    });

    test('throws when there are no recipients', () {
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128CBC-HS256'
        ..content = 'x';
      expect(() => builder.build(), throwsStateError);
    });

    test('throws when no payload has been set', () {
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128CBC-HS256'
        ..addRecipient(octKw, algorithm: 'A128KW');
      expect(() => builder.build(), throwsStateError);
    });

    test('throws when using `dir` with more than one recipient', () {
      final k1 = JsonWebKey.generate('A128CBC-HS256');
      final k2 = JsonWebKey.generate('A128CBC-HS256');
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128CBC-HS256'
        ..content = 'x'
        ..addRecipient(k1, algorithm: 'dir')
        ..addRecipient(k2, algorithm: 'dir');
      expect(() => builder.build(), throwsStateError);
    });

    test('throws when using ECDH-ES direct with more than one recipient', () {
      final k1 = JsonWebKey.generate('ECDH-ES');
      final k2 = JsonWebKey.generate('ECDH-ES');
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128GCM'
        ..content = 'x'
        ..addRecipient(k1, algorithm: 'ECDH-ES')
        ..addRecipient(k2, algorithm: 'ECDH-ES');
      expect(() => builder.build(), throwsStateError);
    });

    test('throws JoseException for a `zip` header parameter', () {
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128CBC-HS256'
        ..setProtectedHeader('zip', 'DEF')
        ..content = 'x'
        ..addRecipient(octKw, algorithm: 'A128KW');
      expect(() => builder.build(), throwsA(isA<JoseException>()));
    });
  });

  group('JsonWebEncryption with a `zip` header parameter', () {
    final refused = throwsA(
      isA<JoseException>().having((e) => e.message, 'message', contains('zip')),
    );

    String compact() => (JsonWebEncryptionBuilder()
          ..encryptionAlgorithm = 'A128CBC-HS256'
          ..content = 'x'
          ..addRecipient(octKw, algorithm: 'A128KW'))
        .build()
        .toCompactSerialization();

    test('is refused when it is in the protected header', () async {
      final jwe = JsonWebEncryption.fromCompactSerialization(
          _withMutatedHeader(compact(), (h) => h['zip'] = 'DEF'));
      // With an empty key store: no key is asked for.
      await expectLater(jwe.getPayload(JsonWebKeyStore()), refused);
    });

    test('is refused when it is in an unprotected header', () async {
      final parts = compact().split('.');
      for (final member in ['unprotected', 'header']) {
        final jwe = JsonWebEncryption.fromJson({
          'protected': parts[0],
          member: {'zip': 'DEF'},
          'encrypted_key': parts[1],
          'iv': parts[2],
          'ciphertext': parts[3],
          'tag': parts[4],
        });
        await expectLater(jwe.getPayload(JsonWebKeyStore()), refused);
      }
    });

    test('is refused when only the second recipient has it', () async {
      final other = JsonWebKey.fromJson({
        'kty': 'oct',
        'alg': 'A128KW',
        'k': 'AAECAwQFBgcICQoLDA0ODw',
      })!;
      final json = (JsonWebEncryptionBuilder()
            ..content = 'x'
            ..addRecipient(octKw, algorithm: 'A128KW')
            ..addRecipient(other, algorithm: 'A128KW'))
          .build()
          .toJson();
      final recipients = json['recipients'] as List;
      final second = recipients[1] as Map<String, dynamic>;
      second['header'] = <String, dynamic>{
        ...second['header'] as Map<String, dynamic>,
        'zip': 'DEF',
      };

      final jwe = JsonWebEncryption.fromJson(json);
      await expectLater(jwe.getPayload(JsonWebKeyStore()), refused);
    });

    test('is refused whatever its value', () async {
      for (final value in [null, 1, '']) {
        final jwe = JsonWebEncryption.fromCompactSerialization(
            _withMutatedHeader(compact(), (h) => h['zip'] = value));
        await expectLater(jwe.getPayload(JsonWebKeyStore()), refused);
      }
    });
  });

  group('ECDH-ES decryption error paths', () {
    test('fails when the ephemeral public key is missing from the header',
        () async {
      final ecKey = JsonWebKey.generate('ECDH-ES');
      final compact = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128GCM'
            ..content = 'secret'
            ..addRecipient(ecKey, algorithm: 'ECDH-ES'))
          .build()
          .toCompactSerialization();

      final tampered = _withMutatedHeader(compact, (h) => h.remove('epk'));
      final parsed = JsonWebEncryption.fromCompactSerialization(tampered);
      final keyStore = JsonWebKeyStore()..addKey(ecKey);
      // The missing-epk JoseException is swallowed per-recipient; the overall
      // decryption then fails.
      expect(parsed.getPayload(keyStore), throwsA(isA<JoseException>()));
    });

    test('processes apu/apv agreement info during key derivation', () async {
      final ecKey = JsonWebKey.generate('ECDH-ES');
      final compact = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128GCM'
            ..content = 'secret'
            ..addRecipient(ecKey, algorithm: 'ECDH-ES'))
          .build()
          .toCompactSerialization();

      // Inject apu/apv that the sender did not use; derivation will run the
      // apu/apv branches and produce a different key, so decryption ultimately
      // fails.
      final tampered = _withMutatedHeader(compact, (h) {
        h['apu'] = 'QWxpY2U'; // "Alice"
        h['apv'] = 'Qm9i'; // "Bob"
      });
      final parsed = JsonWebEncryption.fromCompactSerialization(tampered);
      final keyStore = JsonWebKeyStore()..addKey(ecKey);
      expect(parsed.getPayload(keyStore), throwsA(isA<JoseException>()));
    });
  });

  group('getPayloadFor decrypt-time header guards', () {
    // This guard is unreachable through the normal `getPayload` ->
    // `findJsonWebKeys` -> `getPayloadFor` pipeline:
    // `JsonWebKeyStore._isValidKeyFor` calls
    // `key.usableForAlgorithm(header.encryptionAlgorithm)` before any key
    // reaches `getPayloadFor`, and no real key's own `alg` is "none".
    //
    // `getPayloadFor` is `@protected` only as an analyzer hint (for
    // subclassers), so the guard is exercised directly with a hand-built
    // [JoseHeader].
    test('fails when the protected header declares enc="none"', () {
      final dirKey = JsonWebKey.generate('A128CBC-HS256');
      final jwe = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128CBC-HS256'
            ..content = 'hi'
            ..addRecipient(dirKey, algorithm: 'dir'))
          .build();
      final header = JoseHeader.fromJson({'alg': 'dir', 'enc': 'none'});
      expect(
        // ignore: invalid_use_of_protected_member
        () => jwe.getPayloadFor(dirKey, header, jwe.recipients.first),
        throwsA(isA<JoseException>().having(
          (e) => e.message,
          'message',
          contains('cannot be `none`'),
        )),
      );
    });
  });

  group('JsonWebEncryptionBuilder.build with a JWK of an unrecognized `kty`',
      () {
    test('throws UnimplementedError for direct encryption', () {
      // `JsonWebKey.fromKeyPair` (unlike `fromJson`) does not validate `kty`
      // against the known set, so this builds a JWK whose `toJson()` carries
      // a `kty` that `KeyPair.fromJwk` cannot recognize when the builder
      // re-parses it for the `dir` (direct encryption) code path.
      final normal = JsonWebKey.generate('A128GCM');
      final weirdKey = JsonWebKey.fromKeyPair(
        keyPair: normal.cryptoKeyPair,
        json: {'kty': 'weird', 'k': normal['k']},
      );
      final builder = JsonWebEncryptionBuilder()
        ..encryptionAlgorithm = 'A128GCM'
        ..content = 'hi'
        ..addRecipient(weirdKey, algorithm: 'dir');
      expect(() => builder.build(), throwsA(isA<UnimplementedError>()));
    });
  });

  group('JsonWebEncryption with additional authenticated data', () {
    test('toJson exposes aad and the payload round-trips via JSON', () async {
      final dirKey = JsonWebKey.generate('A128CBC-HS256');
      final payload = 'protected by aad';
      final jwe = (JsonWebEncryptionBuilder()
            ..encryptionAlgorithm = 'A128CBC-HS256'
            ..additionalAuthenticatedData = utf8.encode('bound-data')
            ..content = payload
            ..addRecipient(dirKey, algorithm: 'dir'))
          .build();

      final asJson = jwe.toJson();
      expect(asJson['aad'], isNotNull);

      final parsed = JsonWebEncryption.fromJson(asJson);
      final keyStore = JsonWebKeyStore()..addKey(dirKey);
      final result = await parsed.getPayload(keyStore);
      expect(result.stringContent, payload);
    });
  });
}
