// A new ID token is checked against the provider's keys, also when a hook of
// the cache-first check asks for the refresh.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _calls = <String, Future<Object?> Function(Harness h)>{
  'refreshToken()': (h) => h.manager.refreshToken(),
  'refreshToken(override)': (h) =>
      h.manager.refreshToken(overrideRefreshToken: 'mine'),
  'getAccessToken(forceRefresh)': (h) =>
      h.manager.getAccessToken(forceRefresh: true),
};

void main() {
  for (final offlineAuth in [false, true]) {
    for (final MapEntry(key: name, value: call) in _calls.entries) {
      for (final refresh in [Refresh.forgedSigner, Refresh.ok]) {
        test('$name, ${refresh.name}, offline auth $offlineAuth', () async {
          await inFakeTime(() async {
            late Harness h;
            var first = true;
            String? stored;
            String? storedToken;
            OidcUser? published;
            h = Harness(
              Scenario(
                refresh: refresh,
                accessTokenExpired: true,
                storedKeys: true,
                offlineAuth: offlineAuth,
                hooks: OidcUserManagerHooks(
                  token: OidcHook(
                    modifyRequest: (request) async {
                      if (first) {
                        first = false;
                        try {
                          await call(h);
                        } on Object catch (_) {
                          // A refused ID token is thrown to the caller.
                        }
                        stored = await h.storedIdToken();
                        storedToken = await h.storedRefreshToken();
                        published = h.manager.currentUser;
                        h.scenario.refresh = Refresh.status503;
                      }
                      return request;
                    },
                  ),
                ),
              ),
            );
            await h.prepare(OidcInitMode.cacheFirst);
            final before = await h.storedIdToken();
            await h.manager.init();
            await h.settle();

            if (refresh == Refresh.ok) {
              expect(stored, isNot(before));
              expect(storedToken, 'rt-2');
              expect(published?.keystore, isNotNull);
            } else {
              expect(stored, before);
              expect(storedToken, 'rt');
              expect(published?.token.accessToken, isNot('at-2'));
              expect(await h.storedIdToken(), before);
              expect(await h.storedRefreshToken(), 'rt');
            }
            await h.manager.dispose();
          });
        });
      }
    }
  }
}
