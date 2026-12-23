import 'package:jose_plus/jose.dart';

/// Signs a JWS, verifies it, then decodes a JWT.
Future<void> main() async {
  // A symmetric (HMAC) key. Use a long random secret in real code.
  final key = JsonWebKey.fromJson({
    'kty': 'oct',
    'k':
        'AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUu'
            'TwjAzZr1Z9CAow',
  });

  // Sign: build a JWS and serialize it in the compact form.
  final builder = JsonWebSignatureBuilder()
    ..stringContent = 'It is me'
    ..addRecipient(key, algorithm: 'HS256');
  final compact = builder.build().toCompactSerialization();
  print('JWS: $compact');

  // Verify: parse the compact form and check the signature against a key store.
  final keyStore = JsonWebKeyStore()..addKey(key);
  final jws = JsonWebSignature.fromCompactSerialization(compact);
  final verified = await jws.verify(keyStore);
  print('signature verified: $verified');
  print('payload: ${jws.unverifiedPayload.stringContent}');

  // Decode a JWT: sign some claims, then read them back.
  final claims = JsonWebTokenClaims.fromJson({
    'iss': 'https://issuer.example.com',
    'sub': 'user-1',
    'exp':
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000,
  });
  final jwtBuilder = JsonWebSignatureBuilder()
    ..jsonContent = claims.toJson()
    ..addRecipient(key, algorithm: 'HS256');
  final jwt = JsonWebToken.unverified(
    jwtBuilder.build().toCompactSerialization(),
  );
  print('issuer: ${jwt.claims.issuer}, subject: ${jwt.claims.subject}');
  print('jwt verified: ${await jwt.verify(keyStore)}');
}
