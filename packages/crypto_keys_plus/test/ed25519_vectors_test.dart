// Ed25519 (EdDSA, RFC 8037) known-answer and negative tests.
//
// Runs on the VM, dart2js and dart2wasm: the vectors are Dart constants, not
// files read at run time.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto_keys_plus/crypto_keys.dart';
import 'package:test/test.dart';

import 'vectors/rfc8032_ed25519.dart';
import 'vectors/wycheproof_ed25519.dart';

final _alg = algorithms.signing.eddsa.ed25519;

/// The Ed25519 group order L (RFC 8032 §5.1).
final _l = BigInt.two.pow(252) +
    BigInt.parse('27742317777372353535851937790883648493');

/// p = 2^255 - 19.
final _p = BigInt.two.pow(255) - BigInt.from(19);

Uint8List _hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16)
    ]);

Uint8List _b64url(String s) => base64Url.decode(base64Url.normalize(s));

BigInt _le(List<int> b) {
  var r = BigInt.zero;
  for (var i = b.length - 1; i >= 0; i--) {
    r = (r << 8) | BigInt.from(b[i]);
  }
  return r;
}

Uint8List _toLe(BigInt v, int n) {
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  if (v != BigInt.zero) throw StateError('$v does not fit in $n bytes');
  return out;
}

bool _verify(List<int> publicKey, List<int> message, List<int> signature) =>
    OkpPublicKey(rawBytes: Uint8List.fromList(publicKey), curve: curves.ed25519)
        .createVerifier(_alg)
        .verify(Uint8List.fromList(message),
            Signature(Uint8List.fromList(signature)));

Uint8List _sign(List<int> seed, List<int> message) =>
    OkpPrivateKey(rawBytes: Uint8List.fromList(seed), curve: curves.ed25519)
        .createSigner(_alg)
        .sign(message)
        .data;

/// Re-encodes [signature] with its scalar S replaced by S + k*L.
Uint8List _addMultipleOfL(List<int> signature, int k) {
  final s = _le(signature.sublist(32)) + _l * BigInt.from(k);
  return Uint8List.fromList([...signature.sublist(0, 32), ..._toLe(s, 32)]);
}

void main() {
  group('RFC 8032 §7.1 test vectors', () {
    for (final v in rfc8032Section71Vectors) {
      group(v.name, () {
        final seed = _hex(v.secretKey);
        final pk = _hex(v.publicKey);
        final msg = _hex(v.message);
        final sig = _hex(v.signature);

        test('sign is deterministic and matches the RFC signature', () {
          expect(_sign(seed, msg), equals(sig));
        });

        test('verify accepts the RFC signature', () {
          expect(_verify(pk, msg, sig), isTrue);
        });

        test('verify rejects S + L (malleated signature)', () {
          expect(_verify(pk, msg, _addMultipleOfL(sig, 1)), isFalse);
        });

        test('verify rejects a modified message', () {
          final other = Uint8List.fromList([...msg, 0]);
          expect(_verify(pk, other, sig), isFalse);
        });

        test('verify rejects a flipped bit in R and in S', () {
          expect(_verify(pk, msg, Uint8List.fromList(sig)..[0] ^= 1), isFalse);
          expect(_verify(pk, msg, Uint8List.fromList(sig)..[32] ^= 1), isFalse);
        });
      });
    }
  });

  group('RFC 8037 Appendix A (Ed25519 JOSE)', () {
    // A.1 private key, as JWK and as the published hex dumps.
    const jwk = {
      'kty': 'OKP',
      'crv': 'Ed25519',
      'd': 'nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A',
      'x': '11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo',
    };
    final dHex = _hex(
        '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60');
    final xHex = _hex(
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a');
    // A.4 JWS signing input and signature.
    final signingInput = Uint8List.fromList(ascii
        .encode('eyJhbGciOiJFZERTQSJ9.RXhhbXBsZSBvZiBFZDI1NTE5IHNpZ25pbmc'));
    final sigHex = _hex('860c98d2297f3060a33f42739672d61b'
        '53cf3adefed3d3c672f320dc021b411e'
        '9d59b8628dc351e248b88b29468e0e41'
        '855b0fb7d83bb15be902bfccb8cd0a02');
    final sigB64 = _b64url(
        'hgyY0il_MGCjP0JzlnLWG1PPOt7-09PGcvMg3AIbQR6dWbhijcNR4ki4iylGjg5BhVsPt'
        '9g7sVvpAr_MuM0KAg');

    test('A.1/A.2: JWK d and x decode to the published hex', () {
      final kp = KeyPair.fromJwk(jwk)!;
      expect((kp.privateKey as OkpPrivateKey).rawBytes, equals(dHex));
      expect((kp.publicKey as OkpPublicKey).rawBytes, equals(xHex));
      expect(sigB64, equals(sigHex));
    });

    test('A.4: signing the JWS signing input yields the published signature',
        () {
      final kp = KeyPair.fromJwk(jwk)!;
      expect(kp.createSigner(_alg).sign(signingInput).data, equals(sigHex));
    });

    test('A.5: the signature validates with the A.2 public key', () {
      final kp = KeyPair.fromJwk({
        'kty': 'OKP',
        'crv': 'Ed25519',
        'x': '11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo',
      })!;
      expect(kp.createVerifier(_alg).verify(signingInput, Signature(sigHex)),
          isTrue);
    });

    test('A.5 negative: the S + L malleated signature does not validate', () {
      expect(_verify(xHex, signingInput, _addMultipleOfL(sigHex, 1)), isFalse);
    });
  });

  group('signature malleability (RFC 8032 §5.1.7 / §8.4: S must be < L)', () {
    final v = rfc8032Section71Vectors.first;
    final pk = _hex(v.publicKey);
    final msg = _hex(v.message);
    final sig = _hex(v.signature);
    final r = sig.sublist(0, 32);

    test('the unmodified signature verifies (control)', () {
      expect(_verify(pk, msg, sig), isTrue);
    });

    // S + k*L is the same scalar mod L, so a verifier that skips the range
    // check accepts all of these (raw pinenacl/TweetNaCl does).
    for (var k = 1; k <= 15; k++) {
      final s = _le(sig.sublist(32)) + _l * BigInt.from(k);
      if (s.bitLength > 256) continue;
      test('rejects S + ${k}L', () {
        expect(_verify(pk, msg, _addMultipleOfL(sig, k)), isFalse);
      });
    }

    test('rejects S = L', () {
      expect(_verify(pk, msg, [...r, ..._toLe(_l, 32)]), isFalse);
    });

    test('rejects S = L when the equation would otherwise hold', () {
      // Identity key A and R = identity: [L]B = O = R + [k]A, so only the
      // S < L range check can reject this signature.
      final identity = Uint8List(32)..[0] = 1;
      final m = utf8.encode('anything');
      // Control: S = 0 verifies for the identity key.
      expect(_verify(identity, m, [...identity, ...Uint8List(32)]), isTrue);
      expect(_verify(identity, m, [...identity, ..._toLe(_l, 32)]), isFalse);
    });

    test('rejects S = 2^256 - 1', () {
      expect(_verify(pk, msg, [...r, ...List.filled(32, 0xff)]), isFalse);
    });

    test('a fresh signature always has S < L', () {
      final kp = KeyPair.generateEd25519();
      for (var i = 0; i < 8; i++) {
        final m = utf8.encode('message $i');
        final s = kp.createSigner(_alg).sign(m).data;
        expect(_le(s.sublist(32)) < _l, isTrue);
        expect(
            kp.createVerifier(_alg).verify(Uint8List.fromList(m), Signature(s)),
            isTrue);
      }
    });
  });

  group('length checks return false instead of throwing', () {
    final v = rfc8032Section71Vectors.first;
    final pk = _hex(v.publicKey);
    final msg = _hex(v.message);
    final sig = _hex(v.signature);

    test('signature of 0, 63 and 65 bytes', () {
      expect(_verify(pk, msg, const []), isFalse);
      expect(_verify(pk, msg, sig.sublist(0, 63)), isFalse);
      expect(_verify(pk, msg, [...sig, 0]), isFalse);
    });

    test('public key of 0, 31 and 33 bytes', () {
      expect(_verify(const [], msg, sig), isFalse);
      expect(_verify(pk.sublist(0, 31), msg, sig), isFalse);
      expect(_verify([...pk, 0], msg, sig), isFalse);
    });

    test('private key (seed) of the wrong length throws ArgumentError', () {
      expect(() => _sign(Uint8List(31), [1]), throwsArgumentError);
      expect(() => _sign(Uint8List(64), [1]), throwsArgumentError);
    });
  });

  group('public key encoding (RFC 8032 §5.1.3)', () {
    // R = identity, S = 0 satisfies [S]B = R + [k]A whenever [k]A is the
    // identity, i.e. for any message when A is the identity, and when k is a
    // multiple of A's order for the other small-order points. The messages
    // below were chosen so that k(R, A, M) is such a multiple.
    final identity = _toLe(BigInt.one, 32);
    final sig = Uint8List.fromList([...identity, ...Uint8List(32)]);
    final anything = utf8.encode('anything');

    // Small-order keys with a canonical encoding: Wycheproof calls these
    // "acceptable"; we accept them, as ed25519_edwards (Go crypto/ed25519)
    // did. The key is the trust anchor, so this does not let an attacker
    // forge under a key they do not control.
    test('canonical identity key is accepted (pinned policy)', () {
      expect(_verify(identity, anything, sig), isTrue);
    });

    test('canonical order-2 key (0, -1) is accepted (pinned policy)', () {
      expect(_verify(_toLe(_p - BigInt.one, 32), utf8.encode('msg-0'), sig),
          isTrue);
    });

    test('canonical order-4 key (y = 0) is accepted (pinned policy)', () {
      expect(_verify(Uint8List(32), utf8.encode('msg-0'), sig), isTrue);
    });

    // Non-canonical encodings of the same points must not decode.
    test('rejects the identity with the x sign bit set (negative zero)', () {
      final a = Uint8List.fromList(identity)..[31] |= 0x80;
      expect(_verify(a, anything, sig), isFalse);
    });

    test('rejects (0, -1) with the x sign bit set (negative zero)', () {
      final a = _toLe(_p - BigInt.one, 32)..[31] |= 0x80;
      expect(_verify(a, utf8.encode('msg-4'), sig), isFalse);
    });

    test('rejects y = p + 1 (non-canonical identity)', () {
      expect(_verify(_toLe(_p + BigInt.one, 32), anything, sig), isFalse);
    });

    test('rejects y = p (non-canonical y = 0)', () {
      expect(_verify(_toLe(_p, 32), utf8.encode('msg-2'), sig), isFalse);
    });

    test('rejects a y that is not on the curve', () {
      final v = rfc8032Section71Vectors.first;
      expect(_verify(_toLe(BigInt.two, 32), _hex(v.message), _hex(v.signature)),
          isFalse);
    });
  });

  group('Wycheproof ed25519_test.json', () {
    final suite = jsonDecode(wycheproofEd25519TestJson) as Map<String, dynamic>;

    test('vector file is complete', () {
      final count = (suite['testGroups'] as List)
          .fold<int>(0, (n, g) => n + ((g as Map)['tests'] as List).length);
      expect(count, suite['numberOfTests']);
      expect(count, 210);
    });

    for (final g in suite['testGroups'] as List) {
      final group = g as Map<String, dynamic>;
      final pk = _hex((group['publicKey'] as Map)['pk'] as String);
      for (final t in group['tests'] as List) {
        final tc = t as Map<String, dynamic>;
        final result = tc['result'] as String;
        final flags = (tc['flags'] as List).join(',');
        test('tcId ${tc['tcId']} ($result, $flags) ${tc['comment']}', () {
          final ok =
              _verify(pk, _hex(tc['msg'] as String), _hex(tc['sig'] as String));
          switch (result) {
            case 'valid':
              expect(ok, isTrue);
            case 'invalid':
              expect(ok, isFalse);
            case 'acceptable':
              // Small-order / mixed-order public keys with signatures that
              // satisfy the verification equation. Pinned to "accept" (see
              // the public key encoding group above).
              expect(ok, isTrue);
            default:
              fail('unknown Wycheproof result $result');
          }
        });
      }
    }
  });
}
