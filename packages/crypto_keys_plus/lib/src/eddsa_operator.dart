part of '../crypto_keys.dart';

void _assertEd25519(Identifier curve) {
  if (curve != curves.ed25519) {
    throw UnsupportedError(
        'Only the Ed25519 OKP curve is supported, got `${curve.name}`.');
  }
}

/// Signer for EdDSA (RFC 8037) using Ed25519.
///
/// pointycastle has no Ed25519 implementation, so this signer bypasses the
/// generic [_AsymmetricOperator] / pointycastle dispatch and uses
/// `package:pinenacl` (TweetNaCl) directly.
class _EddsaSigner extends Signer<PrivateKey> {
  _EddsaSigner(Identifier algorithm, PrivateKey key) : super._(algorithm, key);

  @override
  Signature sign(List<int> data) {
    final okp = key as OkpPrivateKey;
    _assertEd25519(okp.curve);
    final seed = okp.rawBytes;
    if (seed.length != _ed25519SeedLength) {
      throw ArgumentError.value(seed.length, 'rawBytes.length',
          'An Ed25519 private key (RFC 8037 `d`) must be $_ed25519SeedLength bytes');
    }
    // RFC 8037: `d` is the RFC 8032 seed; pinenacl expands it to the full
    // (seed || public key) signing key.
    final signingKey = nacl.SigningKey.fromSeed(Uint8List.fromList(seed));
    final message = data is Uint8List ? data : Uint8List.fromList(data);
    // PureEdDSA over the full message; no pre-hashing (RFC 8032 hashes
    // internally). The signed message is R || S || message.
    final signed = signingKey.sign(message);
    return Signature(Uint8List.fromList(signed.signature));
  }
}

/// Verifier for EdDSA (RFC 8037) using Ed25519.
///
/// pinenacl's `VerifyKey.verify` is TweetNaCl's `crypto_sign_open`, which
/// does not check that the scalar `S` is reduced (it accepts `S + L`, so a
/// signature is malleable) and throws instead of returning `false` on bad
/// lengths. [_ed25519StrictVerify] adds the RFC 8032 §5.1.7 checks in front of
/// it; see its documentation for the exact rules.
class _EddsaVerifier extends Verifier<PublicKey> {
  _EddsaVerifier(Identifier algorithm, PublicKey key) : super._(algorithm, key);

  @override
  bool verify(Uint8List data, Signature signature) {
    final okp = key as OkpPublicKey;
    _assertEd25519(okp.curve);
    return _ed25519StrictVerify(okp.rawBytes, data, signature.data);
  }
}

const _ed25519SeedLength = 32;
const _ed25519PublicKeyLength = 32;
const _ed25519SignatureLength = 64;

/// The order `L = 2^252 + 27742317777372353535851937790883648493` of the
/// Ed25519 prime-order subgroup, little-endian (RFC 8032 §5.1).
const _ed25519L = <int>[
  0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, //
  0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
];

/// Whether the 32-byte little-endian scalar at `bytes[offset..offset+32)` is
/// strictly less than [_ed25519L].
bool _ed25519ScalarIsCanonical(List<int> bytes, int offset) {
  for (var i = 31; i >= 0; i--) {
    final b = bytes[offset + i];
    if (b < _ed25519L[i]) return true;
    if (b > _ed25519L[i]) return false;
  }
  return false; // S == L
}

/// Whether a 32-byte Ed25519 point encoding is canonical per RFC 8032 §5.1.3:
/// the y-coordinate is reduced (`y < p`, `p = 2^255 - 19`) and the encoding
/// is not "negative zero" (`x = 0` with the sign bit set, which happens
/// exactly when `y = 1` or `y = p - 1`).
///
/// It does not check that the point is on the curve; pinenacl's decoder
/// already rejects encodings with no square root.
bool _ed25519PointEncodingIsCanonical(List<int> p) {
  final sign = p[31] >> 7;
  final top = p[31] & 0x7f;

  // y >= p  <=>  y in [2^255 - 19, 2^255 - 1]  <=>  bytes 1..30 are 0xff,
  // the top byte (sign bit cleared) is 0x7f and byte 0 is >= 0xed.
  var middleAllFf = true;
  for (var i = 1; i < 31; i++) {
    if (p[i] != 0xff) {
      middleAllFf = false;
      break;
    }
  }
  if (middleAllFf && top == 0x7f && p[0] >= 0xed) return false;

  if (sign == 1) {
    // y == 1
    var isOne = p[0] == 1 && top == 0;
    for (var i = 1; isOne && i < 31; i++) {
      if (p[i] != 0) isOne = false;
    }
    // y == p - 1 == 2^255 - 20
    final isPMinusOne = middleAllFf && top == 0x7f && p[0] == 0xec;
    if (isOne || isPMinusOne) return false;
  }
  return true;
}

/// Verifies a PureEdDSA Ed25519 signature (RFC 8032 §5.1.7) and never throws.
///
/// Returns `false`, before any curve arithmetic, when:
///
/// * [publicKey] is not exactly 32 bytes, or [signature] is not exactly 64
///   bytes (truncated signatures and signatures with trailing garbage);
/// * the scalar `S` (signature bytes 32..63) is not reduced, i.e. `S >= L`.
///   Without this check `S + L` verifies too, so signatures are malleable
///   (RFC 8032 §5.1.7 step 1, §8.4);
/// * [publicKey] is a non-canonical point encoding (`y >= p`, or `x = 0`
///   with the sign bit set), which RFC 8032 §5.1.3 says must fail to decode.
///
/// Then it runs pinenacl's (TweetNaCl) cofactorless check `[S]B = R + [k]A`,
/// which also rejects a public key that is not a curve point and a non-
/// canonical `R` (the recomputed `R` is compared byte-for-byte with its
/// canonical encoding).
///
/// Like `ed25519_edwards` (Go's `crypto/ed25519`), which this replaces, it
/// accepts small-order and mixed-order public keys; Wycheproof marks those
/// cases "acceptable".
bool _ed25519StrictVerify(
    List<int> publicKey, List<int> message, List<int> signature) {
  if (publicKey.length != _ed25519PublicKeyLength) return false;
  if (signature.length != _ed25519SignatureLength) return false;
  if (!_ed25519ScalarIsCanonical(signature, 32)) return false;
  if (!_ed25519PointEncodingIsCanonical(publicKey)) return false;
  try {
    return nacl.VerifyKey(Uint8List.fromList(publicKey)).verify(
      signature: nacl.Signature(Uint8List.fromList(signature)),
      message: Uint8List.fromList(message),
    );
  } catch (_) {
    // pinenacl throws (rather than returning false) when the signature does
    // not verify or the public key does not decode to a curve point.
    return false;
  }
}
