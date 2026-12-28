// What an app with `supportOfflineAuth` on gets at start-up. The rows that
// change what happens with it off must leave this alone.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Signed in with the stored session.
const (bool, String) _signedIn = (true, 'rt');

/// Nobody signed in, the stored session untouched.
const (bool, String) _kept = (false, 'rt');

/// Nobody signed in and nothing stored.
const (bool, String?) _deleted = (false, null);

const Map<String, (bool, String?)> _expected = {
  'keys: connection error': _kept,
  'keys: TLS failure': _kept,
  'keys: timeout': _kept,
  'keys: HTTP error': _kept,
  'keys: bad body': _kept,
  'not current: stale copy without the rotated key': _kept,
  'not current: stale copy, same kid, another key': _kept,
  'signature definitely wrong': _kept,
  'refresh: network': _signedIn,
  'refresh: TLS failure': _signedIn,
  'refresh: timeout': _signedIn,
  'refresh: 5xx': _signedIn,
  'refresh: 2xx that is not a token response': _signedIn,
  'refresh: invalid_grant': _deleted,
  'refresh: invalid_client': _kept,
  'refresh: bare 4xx': _signedIn,
  'expired ID token, no refresh token': (true, ''),
  'wrong claim': _kept,
  // As the same refresh without the 401, see userinfo_401_test.dart.
  'UserInfo 401, then invalid_grant': _deleted,
  'UserInfo 401, then temporary': _signedIn,
  'UserInfo 401, then other refusal': _kept,
  'UserInfo 401, refresh works, 401 again': (true, 'rt-2'),
  'UserInfo 401, no refresh token': (true, ''),
};

void main() {
  group('supportOfflineAuth on, start-up', () {
    for (final row in startUpRows(offlineAuth: true).entries) {
      for (final mode in OidcInitMode.values) {
        test('${row.key} (${mode.name})', () async {
          await withStarted(row.value(), mode, (h) async {
            expect(
              (h.signedIn, await h.storedRefreshToken()),
              _expected[row.key],
            );
          });
        });
      }
    }
  });

  group('supportOfflineAuth on, a refresh that fails after a UserInfo 401', () {
    for (final refresh in [Refresh.status503, Refresh.connectionError]) {
      for (final mode in OidcInitMode.values) {
        test('${refresh.name} says so (${mode.name})', () async {
          await withStarted(
            Scenario(
              offlineAuth: true,
              userInfo: UserInfo.rejectsStoredToken,
              refresh: refresh,
            ),
            mode,
            (h) async {
              expect(h.manager.currentUser?.keystore, isNotNull);
              expect(h.manager.keptSession, isNull);
              expect(
                h.events.whereType<OidcTokenRefreshFailedEvent>(),
                isNotEmpty,
              );
              expect(h.events.whereType<OidcUserInfoFailedEvent>(), isEmpty);
            },
          );
        });
      }
    }
  });

  group('supportOfflineAuth off, UserInfo 401 without a refresh token', () {
    for (final mode in OidcInitMode.values) {
      test('stays signed in with the stored session (${mode.name})', () async {
        final row = startUpRows()['UserInfo 401, no refresh token']!;
        await withStarted(row(), mode, (h) async {
          expect((h.signedIn, await h.storedRefreshToken()), (true, ''));
          expect(h.events.whereType<OidcUserInfoFailedEvent>(), isNotEmpty);
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
        });
      });
    }
  });

  group('supportOfflineAuth on, UserInfo 401 without a refresh token', () {
    for (final mode in OidcInitMode.values) {
      test('stays signed in with the stored session (${mode.name})', () async {
        final row = startUpRows(
          offlineAuth: true,
        )['UserInfo 401, no refresh token']!;
        await withStarted(row(), mode, (h) async {
          expect(h.signedIn, isTrue);
          expect(h.events.whereType<OidcUserInfoFailedEvent>(), hasLength(1));
          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
        });
      });
    }
  });

  test('every row is pinned', () {
    expect(startUpRows().keys, _expected.keys);
  });
}
