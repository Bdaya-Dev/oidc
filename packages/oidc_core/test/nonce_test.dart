import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/nonce.dart';
import 'package:test/test.dart';

const _alphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
final _alphanumeric32 = RegExp(r'^[A-Za-z0-9]{32}$');

/// A [Random] that replays [values] for [nextInt] and records each `max`.
class _ScriptedRandom implements Random {
  _ScriptedRandom(this.values);

  final List<int> values;
  final maxes = <int>[];
  var _i = 0;

  @override
  int nextInt(int max) {
    maxes.add(max);
    return values[_i++ % values.length];
  }

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  double nextDouble() => throw UnimplementedError();
}

void main() {
  group('oidcGenerateNonce', () {
    test('is 32 alphanumeric characters by default', () {
      for (var i = 0; i < 100; i++) {
        expect(oidcGenerateNonce(), matches(_alphanumeric32));
      }
    });

    test('maps each draw from the 62-character alphabet in order', () {
      final random = _ScriptedRandom([0, 25, 26, 51, 52, 61]);

      final nonce = oidcGenerateNonce(length: 6, random: random);

      expect(nonce, 'AZaz09');
      // One uniform draw over the whole alphabet per character, never a
      // character-class pick first.
      expect(random.maxes, List.filled(6, 62));
    });

    test('draws every character uniformly', () {
      // The `nonce` package this replaces picked a class (digit, upper,
      // lower) first, so each digit came up 62/30 times as often as it should.
      // 62 * 1000 draws: each character is expected 1000 times, with a
      // standard deviation of about 31, so the bounds below are 8 sigma wide.
      final counts = <String, int>{};
      final random = Random(42);
      for (var i = 0; i < 1000; i++) {
        for (final c in oidcGenerateNonce(length: 62, random: random).split(
          '',
        )) {
          counts[c] = (counts[c] ?? 0) + 1;
        }
      }
      expect(counts.keys.toSet(), _alphabet.split('').toSet());
      for (final entry in counts.entries) {
        expect(
          entry.value,
          inInclusiveRange(750, 1250),
          reason: '${entry.key} appeared ${entry.value} times',
        );
      }
    });

    test('two nonces from the default source differ', () {
      expect(oidcGenerateNonce(), isNot(oidcGenerateNonce()));
    });

    test('rejects a non-positive length', () {
      expect(() => oidcGenerateNonce(length: 0), throwsArgumentError);
    });
  });

  group('authorization requests carry a generated nonce', () {
    final metadata = OidcProviderMetadata.fromJson({
      'issuer': 'https://op.example.com',
      'authorization_endpoint': 'https://op.example.com/authorize',
      'scopes_supported': ['openid'],
    });
    final redirectUri = Uri.parse('https://example.com/redirect');

    test('the code flow stores the nonce and sends SHA-256 of it', () async {
      final store = OidcMemoryStore();
      final container = await OidcEndpoints.prepareAuthorizationCodeFlowRequest(
        metadata: metadata,
        store: store,
        input: OidcSimpleAuthorizationCodeFlowRequest(
          scope: [OidcConstants_Scopes.openid],
          clientId: 'abc',
          redirectUri: redirectUri,
        ),
      );

      final raw = await store.getCurrentNonce();
      expect(raw, matches(_alphanumeric32));
      final hashed = sha256.convert(utf8.encode(raw!)).toString();
      expect(container.request.nonce, hashed);
      expect(container.stateData.nonce, hashed);
      expect(container.stateData.id, matches(_alphanumeric32));
      expect(container.stateData.id, isNot(raw));

      final next = await OidcEndpoints.prepareAuthorizationCodeFlowRequest(
        metadata: metadata,
        store: store,
        input: OidcSimpleAuthorizationCodeFlowRequest(
          scope: [OidcConstants_Scopes.openid],
          clientId: 'abc',
          redirectUri: redirectUri,
        ),
      );
      expect(next.stateData.id, isNot(container.stateData.id));
    });

    test('the implicit flow sends the nonce it stores', () async {
      Future<OidcAuthorizeRequest> prepare() =>
          OidcEndpoints.prepareImplicitFlowRequest(
            metadata: metadata,
            input: OidcSimpleImplicitFlowRequest(
              responseType: [
                OidcConstants_AuthorizationEndpoint_ResponseType.idToken,
              ],
              scope: [OidcConstants_Scopes.openid],
              clientId: 'abc',
              redirectUri: redirectUri,
            ),
          );

      final request = await prepare();

      expect(request.nonce, matches(_alphanumeric32));
      expect(request.state, matches(_alphanumeric32));
      expect(request.state, isNot(request.nonce));
      expect((await prepare()).state, isNot(request.state));
    });
  });
}
