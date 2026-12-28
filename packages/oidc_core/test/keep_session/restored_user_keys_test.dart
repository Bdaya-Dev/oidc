// Once the cache-first check is over, a restored user has its keys, whatever
// happened during the check.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void _expectVerifiedOrNobody(Harness h) {
  final user = h.manager.currentUser;
  if (user != null) {
    expect(user.keystore, isNotNull);
  }
}

void main() {
  for (final offlineAuth in [false, true]) {
    for (final MapEntry(key: row, value: scenario) in startUpRows(
      offlineAuth: offlineAuth,
    ).entries) {
      for (final refresh in [false, true]) {
        test(
          '$row, offline auth $offlineAuth, manual refresh $refresh',
          () async {
            await inFakeTime(() async {
              final h = Harness(scenario());
              await h.prepare(OidcInitMode.cacheFirst);
              await h.manager.init();
              if (refresh) {
                try {
                  await h.manager.refreshToken();
                } on Object catch (_) {
                  // Some rows refuse every refresh.
                }
              }
              await h.settle();
              _expectVerifiedOrNobody(h);
              await h.manager.dispose();
            });
          },
        );
      }
    }

    for (final keys in [Keys.ok, Keys.connectionError]) {
      for (final fromHook in [false, true]) {
        test(
          'a refresh without an ID token, from a hook $fromHook, keys '
          '${keys.name}, offline auth $offlineAuth',
          () async {
            await inFakeTime(() async {
              late Harness h;
              var first = true;
              h = Harness(
                Scenario(
                  keys: keys,
                  refresh: Refresh.noIdToken,
                  offlineAuth: offlineAuth,
                  accessTokenExpired: fromHook,
                  hooks: !fromHook
                      ? null
                      : OidcUserManagerHooks(
                          token: OidcHook(
                            modifyRequest: (request) async {
                              if (first) {
                                first = false;
                                await h.manager.refreshToken();
                              }
                              return request;
                            },
                          ),
                        ),
                ),
              )..keysGate = Completer();
              await h.prepare(OidcInitMode.cacheFirst);
              await h.manager.init();
              await Future<void>.delayed(const Duration(seconds: 1));
              final refreshed = fromHook ? null : h.manager.refreshToken();
              await Future<void>.delayed(const Duration(seconds: 1));
              h.keysGate!.complete();
              await refreshed;
              await h.settle();
              _expectVerifiedOrNobody(h);
              await h.manager.dispose();
            });
          },
        );
      }
    }
  }
}
