// In a running app, `invalid_grant` for the session's own refresh token ends the
// session at once. Nothing else that is refused does.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

enum _How {
  beforeExpiry,
  atExpiry,
  getAccessToken,
  refreshToken,

  /// With fields of the app, which never shares a refresh.
  refreshTokenWithFields,
  signInSilent;

  bool get isCall => this != beforeExpiry && this != atExpiry;
}

/// Refreshes the way [how] says, and returns what a call threw.
Future<Object?> _refresh(Harness h, _How how) async {
  try {
    switch (how) {
      case _How.beforeExpiry || _How.atExpiry:
        await Future<void>.delayed(const Duration(hours: 1, seconds: 5));
      case _How.getAccessToken:
        await h.manager.getAccessToken(forceRefresh: true);
      case _How.refreshToken:
        await h.manager.refreshToken();
      case _How.refreshTokenWithFields:
        await h.manager.refreshToken(extraBodyFields: {'tenant': 'a'});
      case _How.signInSilent:
        await h.manager.signInSilent();
    }
  } on Object catch (e) {
    return e;
  } finally {
    // The events arrive a moment later.
    await Future<void>.delayed(Duration.zero);
  }
  return null;
}

Future<void> _run(
  _How how,
  Future<void> Function(Harness h) check, {
  bool offlineAuth = false,
  Refresh refresh = Refresh.ok,
  bool storesIdToken = true,
  Duration? httpTimeout = const Duration(seconds: 5),
}) => inFakeTime(seconds: 12000, () async {
  final h = Harness(
    Scenario(
      storedKeys: true,
      offlineAuth: offlineAuth,
      refresh: refresh,
      refreshOnlyAtExpiry: how != _How.beforeExpiry,
      storesIdToken: storesIdToken,
      getIdToken: storesIdToken ? null : (_) async => _appIdToken,
      httpTimeout: httpTimeout,
    ),
  );
  if (!storesIdToken) _appIdToken = h.idToken(signingKey);
  await h.start(OidcInitMode.blockingValidate);
  expect(h.signedIn, isTrue);
  h
    ..users.clear()
    ..events.clear();
  await check(h);
  await h.manager.dispose();
});

late String _appIdToken;

/// How long a refresh waits for one that has no answer yet, and a bit. Both run
/// side by side after that.
const _untilBothRun = Duration(seconds: 32);

/// Another tab renews the session, or signs in as [subject], while this one
/// refreshes.
void _savedMeanwhile(Harness h, {String? subject = 'user-1'}) {
  h
    ..rotating = true
    ..spend('rt')
    ..onRequest = (request) async {
      if (request.url.path != '/token') return;
      h.onRequest = null;
      await h.saveInAnotherTab(subject: subject);
    };
}

/// The events in question, in the order they came.
List<Type> _order(Harness h) => [
  for (final e in h.events)
    if (e is OidcTokenRefreshFailedEvent ||
        e is OidcPreLogoutEvent ||
        e is OidcStoredSessionKeptEvent ||
        e is OidcOfflineModeExitedEvent)
      e.runtimeType,
];

void main() {
  for (final how in _How.values) {
    for (final offlineAuth in [false, true]) {
      group('${how.name}, offline auth $offlineAuth:', () {
        test('invalid_grant ends the session', () async {
          await _run(
            how,
            offlineAuth: offlineAuth,
            refresh: Refresh.invalidGrant,
            (h) async {
              final thrown = await _refresh(h, how);
              switch (how) {
                case _How.getAccessToken || _How.signInSilent:
                  expect(thrown, isA<OidcInteractionRequiredException>());
                case _How.refreshToken || _How.refreshTokenWithFields:
                  expect(
                    (thrown! as OidcException).errorResponse?.error,
                    'invalid_grant',
                  );
                case _How.beforeExpiry || _How.atExpiry:
                  expect(thrown, isNull);
              }
              expect(h.signedIn, isFalse);
              expect(h.users, [isNull]);
              expect(await h.sessionKept, isFalse);
              expect(_order(h), [
                OidcTokenRefreshFailedEvent,
                OidcPreLogoutEvent,
              ]);

              await Future<void>.delayed(const Duration(hours: 1));
              expect(h.sentRefreshTokens, ['rt']);
            },
          );
        });

        test('another refusal leaves the user signed in', () async {
          await _run(
            how,
            offlineAuth: offlineAuth,
            refresh: Refresh.invalidClient,
            (h) async {
              expect(await _refresh(h, how), how.isCall ? isNotNull : isNull);
              expect(h.signedIn, isTrue);
              expect(await h.storedRefreshToken(), 'rt');
              expect(_order(h), [OidcTokenRefreshFailedEvent]);
              if (!how.isCall) {
                await Future<void>.delayed(const Duration(hours: 1));
                expect(h.sentRefreshTokens, ['rt']);
              }
            },
          );
        });

        test('a newer session of the same user in the store is used', () async {
          await _run(how, offlineAuth: offlineAuth, (h) async {
            _savedMeanwhile(h);
            expect(await _refresh(h, how), isNull);
            expect(h.manager.currentUser?.token.accessToken, 'at-tab');
            expect(await h.storedRefreshToken(), 'rt-tab');
            expect(h.users, isNot(contains(isNull)));
            expect(h.sentRefreshTokens, ['rt']);
          });
        });

        for (final (name, subject) in [
          ('the session of somebody else in the store', 'user-9'),
          ('a stored session that cannot be compared', null),
        ]) {
          test('$name is used', () async {
            await _run(
              how,
              offlineAuth: offlineAuth,
              storesIdToken: subject != null,
              (h) async {
                _savedMeanwhile(h, subject: subject);
                expect(await _refresh(h, how), isNull);
                expect(h.manager.currentUser?.token.accessToken, 'at-tab');
                expect(h.manager.currentUser?.uid, subject ?? 'user-1');
                expect(h.users, isNot(contains(isNull)));
                expect(h.sentRefreshTokens, ['rt']);
                expect(await h.storedRefreshToken(), 'rt-tab');
                expect(_order(h), [OidcTokenRefreshFailedEvent]);
                expect(h.manager.keptSession, isNull);
              },
            );
          });
        }
      });
    }
  }

  for (final token in ['rt', 'rt-of-the-app']) {
    test('a refused overrideRefreshToken "$token" ends nothing', () async {
      await _run(_How.atExpiry, refresh: Refresh.invalidGrant, (h) async {
        await expectLater(
          h.manager.refreshToken(overrideRefreshToken: token),
          throwsA(isA<OidcException>()),
        );
        expect(h.signedIn, isTrue);
        expect(await h.storedRefreshToken(), 'rt');
      });
    });
  }

  test('a refusal of another provider ends nothing', () async {
    await _run(_How.atExpiry, refresh: Refresh.invalidGrant, (h) async {
      final other = OidcProviderMetadata.fromJson({
        ...h.manager.discoveryDocument.src,
        'issuer': 'https://other.example.com',
      });
      await expectLater(
        h.manager.refreshToken(discoveryDocumentOverride: other),
        throwsA(isA<OidcException>()),
      );
      expect(h.signedIn, isTrue);
      expect(await h.storedRefreshToken(), 'rt');
    });
  });

  test('the retry of an outage that is refused ends offline mode and the '
      'session', () async {
    await _run(
      _How.beforeExpiry,
      offlineAuth: true,
      refresh: Refresh.status503,
      (h) async {
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at');
        expect(h.manager.isInOfflineMode, isTrue);
        await Future<void>.delayed(Duration.zero);
        h.events.clear();
        h.scenario.refresh = Refresh.invalidGrant;
        await _refresh(h, _How.beforeExpiry);

        expect(h.signedIn, isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(_order(h), [
          OidcTokenRefreshFailedEvent,
          OidcOfflineModeExitedEvent,
          OidcPreLogoutEvent,
        ]);
      },
    );
  });

  // Many providers accept a refresh token once. When two refreshes run side by
  // side, the one that is refused must not end the session that the other one
  // renews.
  for (final (first, second) in [
    (_How.refreshTokenWithFields, _How.refreshTokenWithFields),
    (_How.refreshTokenWithFields, _How.refreshToken),
    (_How.refreshToken, _How.refreshTokenWithFields),
    (_How.refreshTokenWithFields, _How.getAccessToken),
    (_How.getAccessToken, _How.refreshTokenWithFields),
  ]) {
    test('${first.name}() and ${second.name}() at the same time renew the '
        'session', () async {
      await _run(_How.atExpiry, httpTimeout: null, (h) async {
        h
          ..rotating = true
          ..refreshGate = Completer<void>();
        final calls = [
          for (final how in [first, second]) _refresh(h, how),
        ];
        await Future<void>.delayed(_untilBothRun);
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        // The check of the new ID token takes longer than the refusal.
        h
          ..scenario.keys = Keys.ok
          ..keysGate = Completer<void>()
          ..refreshGate!.complete();
        await Future<void>.delayed(const Duration(seconds: 1));
        h.keysGate!.complete();

        expect(await Future.wait(calls), [isNull, isNull]);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.users, isNot(contains(isNull)));
        expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);

        // The new token is refreshed as usual.
        h.keysGate = null;
        await Future<void>.delayed(const Duration(hours: 1, seconds: 5));
        expect(h.sentRefreshTokens, ['rt', 'rt', 'rt-2']);
      });
    });
  }

  test('a refused call says to try again when the other one brought a new '
      'refresh token but no user', () async {
    await _run(
      _How.atExpiry,
      refresh: Refresh.forgedSigner,
      httpTimeout: null,
      (
        h,
      ) async {
        h
          ..rotating = true
          ..refreshGate = Completer<void>();
        final other = _refresh(h, _How.refreshTokenWithFields);
        final call = _refresh(h, _How.getAccessToken);
        await Future<void>.delayed(_untilBothRun);
        h.refreshGate!.complete();

        expect(await other, isNotNull);
        expect(
          (await call)! as OidcException,
          isA<OidcException>().having(
            (e) => e.kind,
            'kind',
            OidcTokenRefreshFailureKind.transient,
          ),
        );
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.signedIn, isTrue);
        expect(await h.storedRefreshToken(), 'rt-2');

        // The automatic refresh still comes at the expiry.
        h.scenario.refresh = Refresh.ok;
        await Future<void>.delayed(const Duration(hours: 1));
        expect(h.sentRefreshTokens, ['rt', 'rt', 'rt-2']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
      },
    );
  });

  test('refused calls at the same time all throw', () async {
    await _run(_How.atExpiry, refresh: Refresh.invalidGrant, (h) async {
      final thrown = await Future.wait([
        _refresh(h, _How.refreshToken),
        _refresh(h, _How.refreshToken),
        _refresh(h, _How.refreshTokenWithFields),
        _refresh(h, _How.getAccessToken),
      ]);
      expect(thrown, everyElement(isA<OidcException>()));
      expect(h.signedIn, isFalse);
      expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
    });
  });

  for (final offlineAuth in [false, true]) {
    test('without a refresh before the expiry there is one at the expiry, '
        'offline auth $offlineAuth', () async {
      await _run(_How.atExpiry, offlineAuth: offlineAuth, (h) async {
        h.rotating = true;
        await Future<void>.delayed(const Duration(hours: 1, seconds: 5));
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        await Future<void>.delayed(const Duration(hours: 1));
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
      });
    });
  }

  test('an outage at the expiry starts offline mode and one line of retries, '
      'without a refresh before it', () async {
    await _run(
      _How.atExpiry,
      offlineAuth: true,
      refresh: Refresh.connectionError,
      (h) async {
        // The token expires 30 seconds before that.
        await Future<void>.delayed(const Duration(minutes: 59, seconds: 45));
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.isInOfflineMode, isTrue);
        expect(h.signedIn, isTrue);

        // The retries wait 30 seconds, then twice as long each time, up to five
        // minutes.
        await Future<void>.delayed(const Duration(minutes: 30));
        expect(h.sentRefreshTokens, hasLength(9));

        h.scenario.refresh = Refresh.ok;
        await Future<void>.delayed(const Duration(minutes: 10));
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(h.manager.isInOfflineMode, isFalse);
      },
    );
  });

  for (final how in [_How.beforeExpiry, _How.atExpiry]) {
    test('the newer session is refreshed when the outage ends, '
        '${how.name}', () async {
      await _run(how, offlineAuth: true, (h) async {
        h
          ..rotating = true
          ..spend('rt');
        h.onRequest = (request) async {
          if (h.sentRefreshTokens.isEmpty) {
            await h.saveInAnotherTab(accessTokenExpired: true);
          } else {
            h.scenario.refresh = Refresh.connectionError;
            h.onRequest = null;
          }
        };
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
        expect(h.manager.isInOfflineMode, isTrue);

        h
          ..rotating = false
          ..scenario.refresh = Refresh.ok;
        await Future<void>.delayed(const Duration(minutes: 10));
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });
  }

  test('a start from the cache switches to somebody else who signed in '
      'meanwhile', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(accessTokenExpired: true, storedKeys: true))
        ..rotating = true
        ..spend('rt');
      await h.prepare(OidcInitMode.cacheFirst);
      h.onRequest = (request) async {
        if (request.url.path == '/token') {
          await h.saveInAnotherTab(subject: 'user-9');
        }
      };
      await h.manager.init();
      expect(h.manager.currentUser?.uid, 'user-1');
      await h.settle();

      expect(h.manager.currentUser?.uid, 'user-9');
      expect(h.manager.currentUser?.token.accessToken, 'at-tab');
      expect(await h.storedRefreshToken(), 'rt-tab');
      expect(h.manager.keptSession, isNull);
      expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
      await h.manager.dispose();
    });
  });
}
