// A user built with keys is refused at once when a claim has the wrong type.

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'keep_session/test_keys.dart';

final JsonWebKey _key = JsonWebKey.fromJson(testKeyA)!;

Future<OidcUser> _user(Map<String, dynamic> claims, {bool keys = true}) {
  final idToken =
      (JsonWebSignatureBuilder()
            ..jsonContent = {'sub': 'user-1', ...claims}
            ..addRecipient(_key, algorithm: 'RS256'))
          .build()
          .toCompactSerialization();
  return OidcUser.fromIdToken(
    token: OidcToken(creationTime: DateTime.utc(2026), idToken: idToken),
    keystore: keys ? (JsonWebKeyStore()..addKey(_key)) : null,
  );
}

void main() {
  for (final MapEntry(key: claim, value: (value, read))
      in <String, (Object, Object? Function(OidcUser user))>{
        'sub': (5, (user) => user.claims.subject),
        'iss': (5, (user) => user.claims.issuer),
        'aud': (5, (user) => user.claims.audience),
        'exp': ('later', (user) => user.claims.expiry),
        'iat': ('now', (user) => user.claims.issuedAt),
        'nbf': ('now', (user) => user.claims.notBefore),
      }.entries) {
    test('$claim: with keys, building the user throws', () async {
      await expectLater(_user({claim: value}), throwsA(isA<Object>()));
    });

    test('$claim: without keys, reading the claim throws', () async {
      final user = await _user({claim: value}, keys: false);

      expect(() => read(user), throwsA(isA<Object>()));
    });
  }

  test('claims that are missing are fine', () async {
    final user = await _user(const {});

    expect(user.claims.subject, 'user-1');
    expect(user.claims.expiry, isNull);
  });
}
