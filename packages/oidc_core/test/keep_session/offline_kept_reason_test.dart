// With supportOfflineAuth on, a session that start-up keeps without signing
// anybody in is reported like with it off.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const Map<String, OidcStoredSessionKeptReason> _reasons = {
  'keys: connection error': OidcStoredSessionKeptReason.keysUnavailable,
  'refresh: invalid_grant': OidcStoredSessionKeptReason.sessionRejected,
  'refresh: invalid_client': OidcStoredSessionKeptReason.refreshRefused,
  'wrong claim': OidcStoredSessionKeptReason.sessionRejected,
};

/// The OAuth error code and HTTP status that come with the reason.
const Map<String, (String, int)> _answers = {
  'refresh: invalid_grant': ('invalid_grant', 400),
  'refresh: invalid_client': ('invalid_client', 401),
};

void main() {
  for (final MapEntry(key: row, value: reason) in _reasons.entries) {
    for (final mode in OidcInitMode.values) {
      test('$row (${mode.name})', () async {
        final scenario = startUpRows(offlineAuth: true)[row]!;
        await withStarted(scenario(), mode, (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isTrue);
          final kept = h.manager.keptSession;
          expect(kept?.reason, reason);
          expect(
            (kept?.oauthErrorCode, kept?.httpStatusCode),
            _answers[row] ?? (null, null),
          );
          expect(
            h.events.whereType<OidcStoredSessionKeptEvent>().map(
              (e) => e.reason,
            ),
            [reason],
          );
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
        });
      });
    }
  }
}
