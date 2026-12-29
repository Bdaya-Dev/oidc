// A callback of the app that throws is a temporary failure: no session ends
// because of it, and the refresh token that works from then on is not lost.
// What a callback answers is respected.

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _marker = 'TOKEN-MARKER';

/// The app's callbacks, one of which throws [error] while [broken].
class _App {
  _App(this.failing, this.error);

  /// The name of the callback that throws.
  final String failing;
  final Object error;
  bool broken = true;

  /// The error lists `shouldRemoveInvalidToken` got.
  final List<List<Exception>> removalAsked = [];

  T _answer<T>(String name, T value) {
    if (broken && name == failing) {
      // An app may throw anything.
      // ignore: only_throw_errors
      throw error;
    }
    return value;
  }

  Harness harness({
    bool accessTokenExpired = false,
    bool idTokenExpired = false,
    String? refreshToken = 'rt',
    UserInfo userInfo = UserInfo.off,
    bool offlineAuth = false,
    bool? removes,
  }) => Harness(
    Scenario(
      storedKeys: true,
      accessTokenExpired: accessTokenExpired,
      idTokenExpired: idTokenExpired,
      refreshToken: refreshToken,
      userInfo: userInfo,
      offlineAuth: offlineAuth,
      // The stored token's turn is in id_token_callback_test.dart.
      getIdToken: (token) async => token.accessToken == 'at'
          ? token.idToken
          : _answer('getIdToken', token.idToken),
      getExpiresIn: (response) => _answer('getExpiresIn', response.expiresIn),
      isLoadedTokenAcceptable: (_, _) =>
          _answer('isLoadedTokenAcceptable', null),
      shouldRemoveInvalidToken: (_, errors) {
        removalAsked.add(errors);
        return _answer('shouldRemoveInvalidToken', removes);
      },
      hooks: OidcUserManagerHooks(
        token: OidcHook(
          modifyResponse: (response) async => _answer('hooks.token', response),
        ),
      ),
    ),
  )..rotating = true;
}

/// What makes the check refresh the stored session.
enum _RefreshedAfter { expiry, userInfo401 }

/// The callbacks asked about the answer to a refresh.
const _refreshCallbacks = ['getExpiresIn', 'hooks.token', 'getIdToken'];

Map<String, Object> _errors() => {
  'an exception': const FormatException(_marker),
  'a string': _marker,
  'an answer to a request of its own': OidcException.serverError(
    errorResponse: OidcErrorResponse.fromJson({
      'error': 'invalid_grant',
      'error_description': _marker,
    }),
  ),
};

void _expectKept(Harness h, String callback) {
  expect(h.signedIn, isFalse);
  expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
  final kept = h.events.whereType<OidcStoredSessionKeptEvent>().single;
  expect(kept.reason, OidcStoredSessionKeptReason.checkFailed);
  expect(kept.failedCallback, callback);
  expect(kept.retryMayHelp, isTrue);
  expect(kept.oauthErrorCode, isNull);
  expect(kept.httpStatusCode, isNull);
  expect(h.manager.keptSession, same(kept));
}

void _expectNoTokenSentTwice(Harness h) => expect(
  h.sentRefreshTokens.toSet(),
  hasLength(h.sentRefreshTokens.length),
);

/// Starts again with callbacks that work.
Future<void> _expectWorksAgain(_App app, Harness h, OidcInitMode mode) async {
  app.broken = false;
  await h.restart(mode);
  expect(h.manager.currentUser?.uid, 'user-1');
  expect(h.manager.currentUser?.keystore, isNotNull);
  expect(h.manager.keptSession, isNull);
  _expectNoTokenSentTwice(h);
}

void main() {
  late List<String> logs;

  setUp(() {
    logs = [];
    final level = Logger.root.level;
    Logger.root.level = Level.ALL;
    final sub = Logger.root.onRecord.listen(
      (r) => logs.add('${r.message} ${r.error} ${r.stackTrace}'),
    );
    addTearDown(() async {
      Logger.root.level = level;
      await sub.cancel();
    });
  });

  /// The log names [callback] and holds nothing of what it threw.
  void expectLogged(String callback) {
    expect(logs.where((line) => line.contains(callback)), isNotEmpty);
    expect(logs.where((line) => line.contains(_marker)), isEmpty);
  }

  for (final mode in OidcInitMode.values) {
    for (final MapEntry(key: kind, value: error) in _errors().entries) {
      group('${mode.name}, $kind:', () {
        for (final callback in _refreshCallbacks) {
          for (final after in _RefreshedAfter.values) {
            test('$callback, refresh after ${after.name}', () async {
              await inFakeTime(() async {
                final app = _App(callback, error);
                final h = app.harness(
                  accessTokenExpired: after == _RefreshedAfter.expiry,
                  userInfo: after == _RefreshedAfter.userInfo401
                      ? UserInfo.rejectsStoredToken
                      : UserInfo.off,
                );
                await h.start(mode);

                _expectKept(h, callback);
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(app.removalAsked, isEmpty);
                final failed = h.events
                    .whereType<OidcTokenRefreshFailedEvent>()
                    .single;
                expect(failed.failedCallback, callback);
                expect(failed.kind, OidcTokenRefreshFailureKind.transient);
                expect(failed.oauthErrorCode, isNull);
                expect(failed.errorDescription, isNull);
                expectLogged(callback);

                await _expectWorksAgain(app, h, mode);
                await h.manager.dispose();
              });
            });

            test('$callback, refresh after ${after.name}, '
                'with offline auth', () async {
              await inFakeTime(() async {
                Harness start(_App app) => app.harness(
                  accessTokenExpired: after == _RefreshedAfter.expiry,
                  userInfo: after == _RefreshedAfter.userInfo401
                      ? UserInfo.rejectsStoredToken
                      : UserInfo.off,
                  offlineAuth: true,
                );
                // As after any other refresh that fails for now.
                final other = start(_App('none', 'unused'));
                other.scenario.refresh = Refresh.status503;
                await other.start(mode);

                final app = _App(callback, error);
                final h = start(app);
                await h.start(mode);

                expect(h.signedIn, other.signedIn);
                if (other.manager.keptSession != null) {
                  _expectKept(h, callback);
                } else {
                  expect(h.signedIn, isTrue);
                  expect(h.manager.keptSession, isNull);
                }
                expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
                expect(
                  h.events
                      .whereType<OidcTokenRefreshFailedEvent>()
                      .map((e) => e.failedCallback)
                      .toSet(),
                  {callback},
                );
                // Time for the retries.
                await h.settle();
                await h.settle();
                _expectNoTokenSentTwice(h);
                expect(
                  await h.storedRefreshToken(),
                  'rt-${h.sentRefreshTokens.length + 1}',
                );
                expectLogged(callback);

                await _expectWorksAgain(app, h, mode);
                await h.manager.dispose();
                await other.manager.dispose();
              });
            });
          }
        }

        for (final offlineAuth in [false, true]) {
          test('isLoadedTokenAcceptable, offline auth $offlineAuth', () async {
            await inFakeTime(() async {
              final app = _App('isLoadedTokenAcceptable', error);
              final h = app.harness(offlineAuth: offlineAuth);
              await h.start(mode);

              _expectKept(h, 'isLoadedTokenAcceptable');
              expect(await h.storedRefreshToken(), 'rt');
              expect(app.removalAsked, isEmpty);
              expect(h.sentRefreshTokens, isEmpty);
              expectLogged('isLoadedTokenAcceptable');

              await _expectWorksAgain(app, h, mode);
              await h.manager.dispose();
            });
          });
        }

        test('shouldRemoveInvalidToken', () async {
          await inFakeTime(() async {
            final app = _App('shouldRemoveInvalidToken', error);
            // Without the callback this session would be deleted.
            final h = app.harness(idTokenExpired: true, refreshToken: null);
            await h.start(mode);

            _expectKept(h, 'shouldRemoveInvalidToken');
            expect(await h.sessionKept, isTrue);
            expect(app.removalAsked, hasLength(1));
            expectLogged('shouldRemoveInvalidToken');

            app.broken = false;
            await h.restart(mode);
            expect(await h.sessionKept, isFalse);
            await h.manager.dispose();
          });
        });
      });
    }

    test(
      '${mode.name}: an answer of isLoadedTokenAcceptable is respected',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              isLoadedTokenAcceptable: (_, _) => false,
            ),
          );
          await h.start(mode);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
          await h.manager.dispose();
        });
      },
    );

    test(
      '${mode.name}: a refusal that the hook passes on is respected',
      () async {
        await inFakeTime(() async {
          final app = _App('none', 'unused');
          final h = app.harness(accessTokenExpired: true);
          h.scenario.refresh = Refresh.invalidGrant;
          await h.start(mode);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          await h.manager.dispose();
        });
      },
    );

    for (final MapEntry(key: name, value: issued) in <String, Object?>{
      'no refresh token': null,
      'an empty refresh token': '',
      'the same refresh token': 'rt',
    }.entries) {
      for (final callback in _refreshCallbacks) {
        test('${mode.name}, $callback: an answer with $name leaves the stored '
            'one', () async {
          await inFakeTime(() async {
            final app = _App(callback, StateError('callback'));
            final h = app.harness(accessTokenExpired: true)
              ..rotating = false
              ..refreshAnswer = {'refresh_token': issued};
            await h.start(mode);

            _expectKept(h, callback);
            expect(await h.storedRefreshToken(), 'rt');
            await h.manager.dispose();
          });
        });
      }
    }

    test('${mode.name}: an answer that cannot be read leaves the stored '
        'refresh token', () async {
      await inFakeTime(() async {
        final app = _App('hooks.token', StateError('callback'));
        final h = app.harness(accessTokenExpired: true)
          ..refreshAnswer = {'refresh_token': 5};
        await h.start(mode);
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), 'rt');
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.refreshUnavailable,
        );
        expect(h.manager.keptSession?.failedCallback, isNull);
        await h.manager.dispose();
      });
    });
  }

  for (final automatic in [false, true]) {
    test('a token hook that throws after dispose(), '
        '${automatic ? 'getAccessToken()' : 'refreshToken()'}', () async {
      await inFakeTime(() async {
        final app = _App('hooks.token', StateError('callback'))..broken = false;
        final h = app.harness();
        await h.start(OidcInitMode.blockingValidate);
        app.broken = true;
        h.refreshGate = Completer();
        final refresh = automatic
            ? h.manager.getAccessToken(forceRefresh: true)
            : h.manager.refreshToken();
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.dispose();
        h.refreshGate!.complete();
        await refresh;
        expect(await h.storedRefreshToken(), 'rt-2');

        await _expectWorksAgain(app, h, OidcInitMode.blockingValidate);
        await h.manager.dispose();
      });
    });
  }

  for (final MapEntry(key: kind, value: error) in _errors().entries) {
    for (final callback in _refreshCallbacks) {
      for (final offlineAuth in [false, true]) {
        test('$kind from $callback in a running app, offline auth '
            '$offlineAuth', () async {
          await inFakeTime(() async {
            final app = _App(callback, error)..broken = false;
            final h = app.harness(offlineAuth: offlineAuth);
            await h.start(OidcInitMode.blockingValidate);
            app.broken = true;

            // Past the expiry of the access token.
            await Future<void>.delayed(const Duration(minutes: 61));
            expect(h.signedIn, isTrue);
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            final failed = h.events
                .whereType<OidcTokenRefreshFailedEvent>()
                .first;
            expect(failed.source, OidcTokenRefreshSource.autoExpiry);
            expect(failed.failedCallback, callback);
            expect(failed.kind, OidcTokenRefreshFailureKind.transient);
            expect(failed.willRetry, offlineAuth);
            _expectNoTokenSentTwice(h);
            expect(
              await h.storedRefreshToken(),
              'rt-${h.sentRefreshTokens.length + 1}',
            );
            expectLogged(callback);

            app.broken = false;
            expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
            _expectNoTokenSentTwice(h);
            await h.manager.dispose();
          }, seconds: 7200);
        });
      }

      test('$kind from $callback reaches the caller of refreshToken', () async {
        await inFakeTime(() async {
          final app = _App(callback, error)..broken = false;
          final h = app.harness();
          await h.start(OidcInitMode.blockingValidate);
          app.broken = true;

          await expectLater(
            h.manager.refreshToken(),
            throwsA(
              error is String
                  ? isA<OidcException>().having(
                      (e) => e.internalException,
                      'internalException',
                      error,
                    )
                  : same(error),
            ),
          );
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt-2');
          expectLogged(callback);

          app.broken = false;
          await h.manager.refreshToken();
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          await h.manager.dispose();
        });
      });
    }
  }
}
