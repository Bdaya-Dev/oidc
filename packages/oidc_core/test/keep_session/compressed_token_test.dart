import 'dart:convert';

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final JsonWebKey _key = JsonWebKey.fromJson({
  'kty': 'oct',
  'alg': 'A128KW',
  'k': 'GawgguFyGrWKav7AX4VKUg',
})!;

/// The error for a `zip` header, and no other one.
final Matcher _refused = throwsA(
  isA<JoseException>().having((e) => e.message, 'message', contains('zip')),
);

/// An encrypted token around [content] with a `zip` header parameter.
String _zipped(String content) {
  final parts =
      (JsonWebEncryptionBuilder()
            ..content = content
            ..mediaType = 'JWT'
            ..addRecipient(_key, algorithm: 'A128KW'))
          .build()
          .toCompactSerialization()
          .split('.');
  final header =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))))
          as Map<String, dynamic>;
  header['zip'] = 'DEF';
  parts[0] = base64Url
      .encode(utf8.encode(jsonEncode(header)))
      .replaceAll('=', '');
  return parts.join('.');
}

void main() {
  for (final mode in OidcInitMode.values) {
    group('a compressed token, $mode', () {
      test('in a refresh answer leaves the session as it was', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario());
          await h.start(mode);
          final before = await h.storedIdToken();
          h.scenario.refreshIdToken = _zipped(h.idToken(signingKey));

          await expectLater(h.manager.refreshToken(), _refused);

          expect(h.signedIn, isTrue);
          expect(await h.storedIdToken(), before);
          await h.manager.dispose();
        });
      });

      test('in a sign-in answer signs nobody in', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyResponse: (r) async => OidcTokenResponse.fromJson({
                    ...r.src,
                    'id_token': _zipped(r.idToken!),
                  }),
                ),
              ),
            ),
          );
          await h.prepare(mode);
          await h.store.removeMany(
            OidcStoreNamespace.secureTokens,
            keys: {OidcConstants_Store.currentToken},
          );
          await h.manager.init();

          await expectLater(h.signInAsOther(), _refused);

          expect(h.signedIn, isFalse);
          expect(await h.storedIdToken(), isNull);
          await h.manager.dispose();
        });
      });
    });
  }
}
