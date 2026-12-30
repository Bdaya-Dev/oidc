// A refresh answer whose ID token is rejected is a failed refresh: its refresh
// token is not sent again.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  for (final mode in OidcInitMode.values) {
    test('${mode.name}: at start-up it is sent once', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            accessTokenExpired: true,
            refreshClaims: {'aud': 'another-client'},
          ),
        )..rotating = true;
        await h.start(mode);
        await Future<void>.delayed(const Duration(hours: 3));

        expect(h.sentRefreshTokens, ['rt']);
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), 'rt-2');
        await h.manager.dispose();
      }, seconds: 12000);
    });

    test('${mode.name}: in a running app it is sent once', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true))..rotating = true;
        await h.start(mode);
        h.scenario.refreshClaims['aud'] = 'another-client';
        await Future<void>.delayed(const Duration(hours: 3));

        expect(h.sentRefreshTokens, ['rt']);
        await h.manager.dispose();
      }, seconds: 12000);
    });
  }
}
