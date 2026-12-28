// One rule says which answers to a refresh are temporary, which are final and
// which one ends the session, at start-up and in a running app.

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

enum _Meaning { temporary, refused, sessionEnded }

http.Response _oauth(String code, int status) => http.Response(
  '{"error":"$code"}',
  status,
  headers: {'content-type': 'application/json'},
);

final Map<String, (http.Response Function(), _Meaning)> _answers = {
  '429, whatever the body says': (
    () => _oauth('invalid_grant', 429),
    _Meaning.temporary,
  ),
  '408': (() => http.Response('', 408), _Meaning.temporary),
  '500, whatever the body says': (
    () => _oauth('invalid_grant', 500),
    _Meaning.temporary,
  ),
  '503 with a page': (
    () => http.Response('<html></html>', 503),
    _Meaning.temporary,
  ),
  '403 with a page': (
    () => http.Response('<html></html>', 403),
    _Meaning.temporary,
  ),
  '400 with nothing': (() => http.Response('', 400), _Meaning.temporary),
  '400 with JSON that is no OAuth error': (
    () => http.Response('{"message":"blocked"}', 400),
    _Meaning.temporary,
  ),
  'temporarily_unavailable': (
    () => _oauth('temporarily_unavailable', 400),
    _Meaning.temporary,
  ),
  'server_error': (() => _oauth('server_error', 400), _Meaning.temporary),
  'invalid_client': (() => _oauth('invalid_client', 401), _Meaning.refused),
  'invalid_request': (() => _oauth('invalid_request', 400), _Meaning.refused),
  'a code of the provider': (() => _oauth('blocked', 403), _Meaning.refused),
  'invalid_grant': (() => _oauth('invalid_grant', 400), _Meaning.sessionEnded),
};

Future<OidcTokenRefreshFailedEvent> _failure(Harness h) async {
  // The events arrive a moment later.
  await Future<void>.delayed(Duration.zero);
  return h.events.whereType<OidcTokenRefreshFailedEvent>().first;
}

void main() {
  for (final MapEntry(key: name, value: (answer, meaning))
      in _answers.entries) {
    final kind = meaning == _Meaning.temporary
        ? OidcTokenRefreshFailureKind.transient
        : OidcTokenRefreshFailureKind.terminal;

    for (final mode in OidcInitMode.values) {
      for (final offlineAuth in [false, true]) {
        test('at start-up, ${mode.name}, offline auth $offlineAuth: '
            '$name', () async {
          await inFakeTime(() async {
            final h = Harness(
              Scenario(
                accessTokenExpired: true,
                storedKeys: true,
                offlineAuth: offlineAuth,
              ),
            )..refreshResponse = answer;
            await h.start(mode);

            expect((await _failure(h)).kind, kind);
            final staysOffline = offlineAuth && meaning == _Meaning.temporary;
            expect(h.signedIn, staysOffline);
            expect(h.manager.isInOfflineMode, staysOffline);
            expect(
              await h.storedRefreshToken(),
              meaning == _Meaning.sessionEnded ? null : 'rt',
            );
            expect(
              h.manager.keptSession?.reason,
              switch (meaning) {
                _Meaning.sessionEnded => null,
                _Meaning.refused => OidcStoredSessionKeptReason.refreshRefused,
                _Meaning.temporary when offlineAuth => null,
                _Meaning.temporary =>
                  OidcStoredSessionKeptReason.refreshUnavailable,
              },
            );
            expect(
              h.events.whereType<OidcPreLogoutEvent>(),
              hasLength(meaning == _Meaning.sessionEnded ? 1 : 0),
            );
            await h.manager.dispose();
          });
        });
      }
    }

    test('in a running app: $name', () async {
      await withStarted(
        Scenario(storedKeys: true),
        OidcInitMode.blockingValidate,
        (h) async {
          h.refreshResponse = answer;
          await expectLater(
            h.manager.getAccessToken(forceRefresh: true),
            throwsA(
              isA<OidcException>()
                  .having((e) => e.kind, 'kind', kind)
                  .having(
                    (e) => e is OidcInteractionRequiredException,
                    'needs a sign-in',
                    meaning != _Meaning.temporary,
                  ),
            ),
          );
          expect((await _failure(h)).kind, kind);
        },
      );
    });

    test('with offline auth in a running app: $name', () async {
      await withStarted(
        Scenario(storedKeys: true, offlineAuth: true),
        OidcInitMode.blockingValidate,
        (h) async {
          h.refreshResponse = answer;
          Object? thrown;
          try {
            expect(await h.manager.getAccessToken(forceRefresh: true), 'at');
          } on OidcInteractionRequiredException catch (e) {
            thrown = e;
          }
          final temporary = meaning == _Meaning.temporary;
          expect(thrown == null, temporary);
          expect(h.manager.isInOfflineMode, temporary);
          expect((await _failure(h)).willRetry, temporary);
        },
      );
    });
  }
}
