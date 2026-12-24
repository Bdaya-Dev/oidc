// Hashes a message, authenticates it with HMAC, and encrypts it with AES-GCM.
//
// Run from the package root: dart run example/pointycastle_plus_example.dart
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle_plus/export.dart';

void main() {
  final message = Uint8List.fromList(utf8.encode('Hello, Pointy Castle!'));

  // SHA-256 digest.
  final digest = SHA256Digest().process(message);
  print('SHA-256:     ${_hex(digest)}');

  // HMAC-SHA256 with a random 32-byte key.
  final macKey = _randomBytes(32);
  final mac = HMac(SHA256Digest(), 64)..init(KeyParameter(macKey));
  print('HMAC-SHA256: ${_hex(mac.process(message))}');

  // AES-256-GCM: a random key, a fresh 12-byte nonce per message, and a
  // 128-bit tag that also covers the additional authenticated data.
  final key = _randomBytes(32);
  final nonce = _randomBytes(12);
  final aad = Uint8List.fromList(utf8.encode('header'));

  final encrypter = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(key), 128, nonce, aad));
  final ciphertext = encrypter.process(message);
  print('AES-GCM:     ${_hex(ciphertext)}');

  final decrypter = GCMBlockCipher(AESEngine())
    ..init(false, AEADParameters(KeyParameter(key), 128, nonce, aad));
  // Throws InvalidCipherTextException if the ciphertext, tag or AAD changed.
  final plaintext = decrypter.process(ciphertext);
  print('Decrypted:   ${utf8.decode(plaintext)}');
}

Uint8List _randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

String _hex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
