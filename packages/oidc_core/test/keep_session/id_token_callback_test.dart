// A `getIdToken` callback that throws says nothing about the stored session:
// the start-up check keeps it, and it works again once the callback does.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Which token the check asks the callback about when it throws.
enum _Asked {
  /// The stored one.
  stored,

  /// The one a refresh of the expired access token got.
  refreshed,

  /// The one a refresh got after UserInfo refused the stored access token.
  refreshedAfterUserInfo401,
}

/// Throws [error] while [broken], as far as [asked] says.
class _Callback {
  _Callback(this.asked, this.error);

  final _Asked asked;
  final Object error;
  bool broken = true;

  Future<String?> call(OidcToken token) async {
    if (broken && (asked == _Asked.stored || token.accessToken != 'at')) {
      // An app may throw anything.
      // ignore: only_throw_errors
      throw error;
    }
    return token.idToken;
  }
}

Harness _harness(
  _Callback callback, {
  bool offlineAuth = false,
  OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
}) => Harness(
  Scenario(
    storedKeys: true,
    accessTokenExpired: callback.asked == _Asked.refreshed,
    userInfo: callback.asked == _Asked.refreshedAfterUserInfo401
        ? UserInfo.rejectsStoredToken
        : UserInfo.off,
    offlineAuth: offlineAuth,
    getIdToken: callback.call,
    shouldRemoveInvalidToken: shouldRemoveInvalidToken,
  ),
)..rotating = true;

void main() {
  final errors = <String, Object>{
    'an exception': Exception('callback'),
    'a string': 'callback',
    'an answer to a request of its own': OidcException.serverError(
      errorResponse: OidcErrorResponse.fromJson({'error': 'invalid_grant'}),
    ),
  };

  for (final mode in OidcInitMode.values) {
    for (final asked in _Asked.values) {
      for (final MapEntry(key: kind, value: error) in errors.entries) {
        test('${mode.name}, ${asked.name}: $kind keeps the session', () async {
          await inFakeTime(() async {
            var policyAsked = false;
            final callback = _Callback(asked, error);
            final h = _harness(
              callback,
              shouldRemoveInvalidToken: (_, _) => policyAsked = true,
            );
            // The refresh token that works from now on.
            final newest = asked == _Asked.stored ? 'rt' : 'rt-2';
            await h.start(mode);

            expect(h.signedIn, isFalse);
            expect(await h.storedRefreshToken(), newest);
            expect(policyAsked, isFalse);
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            final kept = h.events
                .whereType<OidcStoredSessionKeptEvent>()
                .single;
            expect(kept.reason, OidcStoredSessionKeptReason.checkFailed);
            expect(kept.retryMayHelp, isTrue);
            expect(kept.oauthErrorCode, isNull);
            expect(h.manager.keptSession, same(kept));

            callback.broken = false;
            await h.restart(mode);
            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.manager.currentUser?.keystore, isNotNull);
            expect(h.manager.keptSession, isNull);
            expect(
              h.sentRefreshTokens.toSet(),
              hasLength(
                h.sentRefreshTokens.length,
              ),
            );
            await h.manager.dispose();
          });
        });
      }
    }

    test('${mode.name}: the session outlasts several starts', () async {
      await inFakeTime(() async {
        final callback = _Callback(_Asked.stored, StateError('callback'));
        final h = _harness(callback);
        await h.start(mode);
        await h.restart(mode);
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), 'rt');

        callback.broken = false;
        expect((await h.manager.restoreSession())?.uid, 'user-1');
        expect(h.manager.keptSession, isNull);
        await h.manager.dispose();
      });
    });

    for (final asked in _Asked.values) {
      test('${mode.name}, ${asked.name}: with offline auth', () async {
        await inFakeTime(() async {
          final callback = _Callback(asked, StateError('callback'));
          final h = _harness(callback, offlineAuth: true);
          await h.start(mode);

          if (asked == _Asked.stored) {
            expect(h.signedIn, isFalse);
            expect(
              h.manager.keptSession?.reason,
              OidcStoredSessionKeptReason.checkFailed,
            );
          } else {
            // As after any other refresh that fails for now.
            final other = _harness(
              _Callback(asked, 'unused')..broken = false,
              offlineAuth: true,
            );
            other.scenario.refresh = Refresh.status503;
            await other.start(mode);
            expect(h.signedIn, other.signedIn);
            expect(
              h.manager.keptSession?.reason,
              other.manager.keptSession == null
                  ? isNull
                  : OidcStoredSessionKeptReason.checkFailed,
            );
            await other.manager.dispose();
          }
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          final issued = h.sentRefreshTokens.length;
          expect(
            await h.storedRefreshToken(),
            issued == 0 ? 'rt' : 'rt-${issued + 1}',
          );

          callback.broken = false;
          await h.restart(mode);
          expect(h.manager.currentUser?.uid, 'user-1');
          expect(h.manager.currentUser?.keystore, isNotNull);
          expect(
            h.sentRefreshTokens.toSet(),
            hasLength(h.sentRefreshTokens.length),
          );
          await h.manager.dispose();
        });
      });
    }
  }

  test('a refresh in a running app keeps the new refresh token', () async {
    await inFakeTime(() async {
      final callback = _Callback(_Asked.refreshedAfterUserInfo401, 'callback')
        ..broken = false;
      final h = Harness(
        Scenario(storedKeys: true, getIdToken: callback.call),
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      callback.broken = true;
      await expectLater(
        h.manager.refreshToken(),
        throwsA(isA<OidcException>()),
      );
      expect(h.signedIn, isTrue);
      expect(await h.storedRefreshToken(), 'rt-2');

      callback.broken = false;
      expect((await h.manager.refreshToken())?.token.accessToken, 'at-2');
      expect(h.sentRefreshTokens, ['rt', 'rt-2']);
      await h.manager.dispose();
    });
  });

  test("a sign-in gets the callback's own error", () async {
    await inFakeTime(() async {
      final callback = _Callback(_Asked.stored, 'callback');
      final h = _harness(callback);
      await h.start(OidcInitMode.blockingValidate);

      await expectLater(h.signInAsOther(), throwsA('callback'));
      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.dispose();
    });
  });
}
