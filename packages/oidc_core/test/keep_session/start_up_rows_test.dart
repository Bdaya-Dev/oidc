// What start-up does with a stored session when `supportOfflineAuth` is off.
// One test per table row and init mode.

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

typedef _Outcome = ({
  bool signedIn,
  String? rt,
  OidcStoredSessionKeptReason? kept,
});

/// Nobody signed in, the stored session untouched.
_Outcome _kept(OidcStoredSessionKeptReason reason) =>
    (signedIn: false, rt: 'rt', kept: reason);

/// Nobody signed in, nothing stored.
const _Outcome _deleted = (signedIn: false, rt: null, kept: null);

final Map<String, _Outcome> _expected = {
  for (final row in [
    'keys: connection error',
    'keys: TLS failure',
    'keys: timeout',
    'keys: HTTP error',
    'keys: bad body',
  ])
    row: _kept(OidcStoredSessionKeptReason.keysUnavailable),
  for (final row in [
    'not current: stale copy without the rotated key',
    'not current: stale copy, same kid, another key',
  ])
    row: _kept(OidcStoredSessionKeptReason.keysNotCurrent),
  'signature definitely wrong': _deleted,
  for (final row in [
    'refresh: network',
    'refresh: TLS failure',
    'refresh: timeout',
    'refresh: 5xx',
    'refresh: 2xx that is not a token response',
  ])
    row: _kept(OidcStoredSessionKeptReason.refreshUnavailable),
  'refresh: invalid_grant': _deleted,
  'refresh: invalid_client': _kept(OidcStoredSessionKeptReason.refreshRefused),
  'refresh: bare 4xx': _kept(OidcStoredSessionKeptReason.refreshUnavailable),
  'expired ID token, no refresh token': _deleted,
  'wrong claim': _deleted,
  'UserInfo 401, then invalid_grant': _deleted,
  'UserInfo 401, then temporary': _kept(
    OidcStoredSessionKeptReason.refreshUnavailable,
  ),
  'UserInfo 401, then other refusal': _kept(
    OidcStoredSessionKeptReason.refreshRefused,
  ),
  'UserInfo 401, refresh works, 401 again': (
    signedIn: true,
    rt: 'rt-2',
    kept: null,
  ),
  'UserInfo 401, no refresh token': (signedIn: true, rt: '', kept: null),
};

void main() {
  group('supportOfflineAuth off, start-up', () {
    for (final row in startUpRows().entries) {
      for (final mode in OidcInitMode.values) {
        test('${row.key} (${mode.name})', () async {
          await withStarted(row.value(), mode, (h) async {
            final expected = _expected[row.key]!;
            final kept = h.events.whereType<OidcStoredSessionKeptEvent>();

            expect(
              (
                signedIn: h.signedIn,
                rt: await h.storedRefreshToken(),
                kept: h.manager.keptSession?.reason,
              ),
              expected,
            );
            expect(kept.map((e) => e.reason), [
              ?expected.kept,
            ]);
            // Pre-logout means the app may wipe its data: only before a delete.
            expect(
              h.events.whereType<OidcPreLogoutEvent>(),
              hasLength(expected.rt == null ? 1 : 0),
            );
          });
        });
      }
    }
  });

  group('shouldRemoveInvalidToken at start-up', () {
    for (final mode in OidcInitMode.values) {
      Future<void> run(
        bool? answer,
        Refresh refresh,
        _Outcome expected,
      ) => withStarted(
        Scenario(
          refresh: refresh,
          accessTokenExpired: true,
          storedKeys: true,
          shouldRemoveInvalidToken: (_, _) => answer,
        ),
        mode,
        (h) async => expect(
          (
            signedIn: h.signedIn,
            rt: await h.storedRefreshToken(),
            kept: h.manager.keptSession?.reason,
          ),
          expected,
        ),
      );

      test('true deletes on a temporary failure (${mode.name})', () async {
        await run(true, Refresh.status503, _deleted);
      });

      test('false keeps even on invalid_grant (${mode.name})', () async {
        await run(
          false,
          Refresh.invalidGrant,
          _kept(OidcStoredSessionKeptReason.sessionRejected),
        );
      });

      test(
        'false keeps the reason of a temporary failure (${mode.name})',
        () async {
          await withStarted(
            Scenario(
              refresh: Refresh.status503,
              accessTokenExpired: true,
              storedKeys: true,
              shouldRemoveInvalidToken: (_, _) => false,
            ),
            mode,
            (h) async {
              final kept = h.manager.keptSession;
              expect(
                kept?.reason,
                OidcStoredSessionKeptReason.refreshUnavailable,
              );
              expect(kept?.retryMayHelp, isTrue);
              expect(kept?.httpStatusCode, 503);

              h.scenario.refresh = Refresh.ok;
              expect((await h.manager.restoreSession())?.uid, 'user-1');
              expect(h.manager.keptSession, isNull);
            },
          );
        },
      );

      test('null keeps on a temporary failure (${mode.name})', () async {
        await run(
          null,
          Refresh.status503,
          _kept(OidcStoredSessionKeptReason.refreshUnavailable),
        );
      });
    }
  });

  group('when the signature cannot be judged', () {
    test(
      'a forced refetch held back by its rate limit keeps the session',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedSigner: rotatedKey, refreshToken: null),
          );
          await h.start(OidcInitMode.blockingValidate);
          // The first pass did refetch, so its answer was definite.
          expect(await h.sessionKept, isFalse);

          final again = Harness(
            Scenario(storedSigner: rotatedKey, refreshToken: null),
            issuer: h.issuer,
          );
          await again.start(OidcInitMode.blockingValidate);

          expect(
            again.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.keysNotCurrent,
          );
          expect(await again.sessionKept, isTrue);
          await h.manager.dispose();
          await again.manager.dispose();
        });
      },
    );

    test("an app's key store that throws keeps the session", () async {
      await withStarted(
        Scenario(storedSigner: forgedKey, keyStore: _ThrowingKeyStore()),
        OidcInitMode.blockingValidate,
        (h) async {
          expect(await h.sessionKept, isTrue);
          expect(h.signedIn, isFalse);
          expect(h.manager.keptSession, isNotNull);
        },
      );
    });
  });
}

class _ThrowingKeyStore extends JsonWebKeyStore {
  @override
  Stream<JsonWebKey?> findJsonWebKeys(JoseHeader header, String operation) =>
      Stream.error(StateError('the app store is locked'));
}
