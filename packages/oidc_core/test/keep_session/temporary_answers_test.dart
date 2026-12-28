// HTTP 408, 429 and 5xx, whatever OAuth error comes with them, and OAuth errors
// that say the server is busy, pass. They keep the session, and a later try can
// succeed.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _refreshes = <Refresh, ({String? code, int status})>{
  Refresh.status408: (code: null, status: 408),
  Refresh.status429: (code: null, status: 429),
  Refresh.status503WithInvalidGrant: (code: 'invalid_grant', status: 503),
  Refresh.status429WithError: (code: 'slow_down', status: 429),
  Refresh.temporarilyUnavailable: (
    code: 'temporarily_unavailable',
    status: 400,
  ),
};

void main() {
  for (final mode in OidcInitMode.values) {
    for (final MapEntry(key: refresh, value: (:code, :status))
        in _refreshes.entries) {
      test('${mode.name}: token endpoint, ${refresh.name}', () async {
        await withStarted(
          Scenario(refresh: refresh, accessTokenExpired: true),
          mode,
          (h) async {
            final kept = h.manager.keptSession;
            expect(
              kept?.reason,
              OidcStoredSessionKeptReason.refreshUnavailable,
            );
            expect(kept?.retryMayHelp, isTrue);
            expect(kept?.oauthErrorCode, code);
            expect(kept?.httpStatusCode, status);
            expect(h.signedIn, isFalse);
            expect(await h.storedRefreshToken(), 'rt');

            h.scenario.refresh = Refresh.ok;
            expect((await h.manager.restoreSession())?.uid, 'user-1');
          },
        );
      });

      test('${mode.name}: automatic refresh, ${refresh.name}', () async {
        await inFakeTime(seconds: 5000, () async {
          final h = Harness(Scenario(refresh: refresh));
          await h.start(mode);
          await Future<void>.delayed(const Duration(hours: 1, minutes: 5));

          final failures = h.events.whereType<OidcTokenRefreshFailedEvent>();
          expect(failures.map((e) => e.kind).toSet(), {
            OidcTokenRefreshFailureKind.transient,
          });
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt');
          await h.manager.dispose();
        });
      });

      test('${mode.name}: with offline auth, ${refresh.name}', () async {
        await withStarted(
          Scenario(
            refresh: refresh,
            accessTokenExpired: true,
            offlineAuth: true,
          ),
          mode,
          (h) async {
            expect(h.signedIn, isTrue);
            expect(h.manager.isInOfflineMode, isTrue);
          },
        );
      });
    }

    for (final keys in [Keys.status408, Keys.status429]) {
      test('${mode.name}: key endpoint, ${keys.name}', () async {
        await withStarted(Scenario(keys: keys), mode, (h) async {
          final kept = h.manager.keptSession;
          expect(kept?.reason, OidcStoredSessionKeptReason.keysUnavailable);
          expect(kept?.retryMayHelp, isTrue);
          expect(await h.storedRefreshToken(), 'rt');

          h.scenario.keys = Keys.ok;
          expect((await h.manager.restoreSession())?.uid, 'user-1');
        });
      });
    }

    for (final status in [408, 429]) {
      test('${mode.name}: discovery endpoint, $status without a stored '
          'document', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario())..discoveryStatus = status;
          await h.prepare(mode, withDiscovery: false);
          Object? error;
          try {
            await h.manager.init();
          } on Object catch (e) {
            error = e;
          }
          await h.settle();

          // The cache-first start reports it in the background.
          if (mode == OidcInitMode.blockingValidate) {
            expect(error, isNotNull);
          }
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          expect(await h.storedRefreshToken(), 'rt');
          await h.manager.dispose();
        });
      });

      test('${mode.name}: discovery endpoint, $status with an old stored '
          'document', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(staleDiscovery: true))
            ..discoveryStatus = status;
          await h.start(mode);

          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt');
          await h.manager.dispose();
        });
      });
    }
  }
}
