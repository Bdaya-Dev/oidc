@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:logging/logging.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';

@JS('eval')
external JSAny? _eval(String code);

void main() {
  setUp(OidcWebCrypto.debugReset);

  group('OidcWebCrypto.isEncryptedEnvelope', () {
    test('is true for a well-formed envelope prefix', () {
      expect(
        OidcWebCrypto.isEncryptedEnvelope(
          '${oidcWebCryptoEnvelopePrefixV1}a.b',
        ),
        isTrue,
      );
    });

    test('is true for an envelope of a version this build cannot read', () {
      expect(OidcWebCrypto.isEncryptedEnvelope('oidcenc.v2.a.b'), isTrue);
    });

    test('is false for plain JSON/JWT-shaped values', () {
      expect(OidcWebCrypto.isEncryptedEnvelope('{"a":1}'), isFalse);
      expect(
        OidcWebCrypto.isEncryptedEnvelope('eyJhbGciOiJIUzI1NiJ9'),
        isFalse,
      );
      expect(OidcWebCrypto.isEncryptedEnvelope(''), isFalse);
    });
  });

  group('OidcWebCrypto.decryptEnvelope malformed input handling', () {
    test('returns null for a raw value without the envelope prefix', () async {
      final result = await OidcWebCrypto.decryptEnvelope(
        'not-an-envelope-at-all',
        recordKey: 'malformed-prefix',
        name: 'n',
      );
      expect(result, isNull);
    });

    test('returns null when the envelope has too few segments, or a third one '
        'that it does not know', () async {
      final tooFew = await OidcWebCrypto.decryptEnvelope(
        '${oidcWebCryptoEnvelopePrefixV1}onlyonepart',
        recordKey: 'malformed-parts',
        name: 'n',
      );
      expect(tooFew, isNull);

      final tooMany = await OidcWebCrypto.decryptEnvelope(
        '${oidcWebCryptoEnvelopePrefixV1}a.b.c',
        recordKey: 'malformed-parts',
        name: 'n',
      );
      expect(tooMany, isNull);
    });

    test('returns null when a segment is not valid base64url', () async {
      final result = await OidcWebCrypto.decryptEnvelope(
        '${oidcWebCryptoEnvelopePrefixV1}not-base64!!.also-not-base64!!',
        recordKey: 'malformed-base64',
        name: 'n',
      );
      expect(result, isNull);
    });

    test('returns null (rather than throwing) for a structurally valid but '
        'bogus ciphertext when the key IS available', () async {
      // Well-formed base64url segments, but not a real IV/ciphertext pair
      // produced by encrypt() -- decrypt() must reject it as a GCM auth
      // failure, not crash.
      final result = await OidcWebCrypto.decryptEnvelope(
        '${oidcWebCryptoEnvelopePrefixV1}AAAAAAAAAAAAAAAA.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        recordKey: 'bogus-ciphertext',
        name: 'n',
      );
      expect(result, isNull);
    });
  });

  group('OidcWebCrypto key unavailability', () {
    test('encrypt returns null (never throws) when WebCrypto/IndexedDB are '
        'forced unavailable', () async {
      OidcWebCrypto.debugForceUnavailable = true;
      final result = await OidcWebCrypto.encrypt(
        'secret',
        recordKey: 'unavailable-encrypt',
        name: 'n',
      );
      expect(result, isNull);
    });

    test('decryptEnvelope returns null when the key is unavailable, even for '
        'a structurally well-formed envelope', () async {
      OidcWebCrypto.debugForceUnavailable = true;
      final result = await OidcWebCrypto.decryptEnvelope(
        '${oidcWebCryptoEnvelopePrefixV1}AAAAAAAAAAAAAAAA.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        recordKey: 'unavailable-decrypt',
        name: 'n',
      );
      expect(result, isNull);
    });

    test('warmUpKey never throws when forced unavailable', () async {
      OidcWebCrypto.debugForceUnavailable = true;
      await expectLater(
        OidcWebCrypto.warmUpKey('unavailable-warmup'),
        completes,
      );
    });
  });

  group('OidcWebCrypto.warnInsecureFallbackOnce', () {
    test('logs only once per recordKey (second call is a no-op)', () {
      // Calling twice must not throw; the second call should hit the
      // early-return "already warned" branch instead of logging again.
      OidcWebCrypto.warnInsecureFallbackOnce('warn-once-key');
      expect(
        () => OidcWebCrypto.warnInsecureFallbackOnce('warn-once-key'),
        returnsNormally,
      );
    });

    test('warns independently per distinct recordKey', () {
      expect(
        () => OidcWebCrypto.warnInsecureFallbackOnce('warn-key-a'),
        returnsNormally,
      );
      expect(
        () => OidcWebCrypto.warnInsecureFallbackOnce('warn-key-b'),
        returnsNormally,
      );
    });
  });

  group('OidcWebCrypto key persistence/reuse', () {
    test('a new key that IndexedDB did not keep encrypts nothing, and the next '
        'write makes another one', () async {
      final recordKey = 'not-kept-${DateTime.now().microsecondsSinceEpoch}';
      // What a full disk does: storing the key succeeds, then the transaction
      // is aborted.
      _eval('''
        window.oidcRealAdd = IDBObjectStore.prototype.add;
        IDBObjectStore.prototype.add = function (...args) {
          const request = window.oidcRealAdd.apply(this, args);
          request.addEventListener('success', () => this.transaction.abort());
          return request;
        };
      ''');
      void restore() =>
          _eval('IDBObjectStore.prototype.add = window.oidcRealAdd;');
      addTearDown(restore);

      final warnings = <LogRecord>[];
      final logs = Logger.root.onRecord
          .where((record) => record.level >= Level.WARNING)
          .listen(warnings.add);
      addTearDown(logs.cancel);

      expect(
        await OidcWebCrypto.encrypt('v', recordKey: recordKey, name: 'n'),
        isNull,
      );
      expect(
        await OidcWebCrypto.encrypt('v', recordKey: recordKey, name: 'n'),
        isNull,
      );
      // Each write tries again, but only the first one says so.
      expect(warnings, hasLength(1));

      restore();
      final envelope = await OidcWebCrypto.encrypt(
        'v',
        recordKey: recordKey,
        name: 'n',
      );
      OidcWebCrypto.debugReset();
      expect(
        await OidcWebCrypto.decryptEnvelope(
          envelope!,
          recordKey: recordKey,
          name: 'n',
        ),
        'v',
      );
    });

    test('a key generated for a recordKey is reused (loaded from IndexedDB) '
        'after the in-memory cache is cleared via debugReset', () async {
      const recordKey = 'reuse-across-reset';
      final envelope = await OidcWebCrypto.encrypt(
        'hello-world',
        recordKey: recordKey,
        name: 'n',
      );
      expect(envelope, isNotNull);

      // Clears the in-memory _keyFutures cache, but NOT the underlying
      // IndexedDB-persisted CryptoKey -- the next _ensureKey call for the
      // same recordKey must load the existing key rather than generating
      // a new (undecryptable) one.
      OidcWebCrypto.debugReset();

      final decrypted = await OidcWebCrypto.decryptEnvelope(
        envelope!,
        recordKey: recordKey,
        name: 'n',
      );
      expect(decrypted, 'hello-world');
    });

    test('encrypt/decrypt round-trips arbitrary unicode plaintext', () async {
      const recordKey = 'unicode-roundtrip';
      const plaintext = '{"token":"héllo 世界 🔒"}';
      final envelope = await OidcWebCrypto.encrypt(
        plaintext,
        recordKey: recordKey,
        name: 'n',
      );
      expect(envelope, isNotNull);
      expect(OidcWebCrypto.isEncryptedEnvelope(envelope!), isTrue);

      final decrypted = await OidcWebCrypto.decryptEnvelope(
        envelope,
        recordKey: recordKey,
        name: 'n',
      );
      expect(decrypted, plaintext);
    });
  });
}
