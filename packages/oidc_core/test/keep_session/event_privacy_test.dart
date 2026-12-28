// Whose session it was is only ever in the two pre-logout fields.

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const _marker = 'SUBJECT-MARKER';

void main() {
  for (final mode in OidcInitMode.values) {
    test('the subject is in no log, error or additionalInfo '
        '(${mode.name})', () async {
      final records = <LogRecord>[];
      Logger.root.level = Level.ALL;
      final sub = Logger.root.onRecord.listen(records.add);
      addTearDown(sub.cancel);

      await withStarted(
        Scenario(keys: Keys.connectionError, storedClaims: {'sub': _marker}),
        mode,
        (h) async {
          await h.manager.restoreSession();
          await h.manager.logout();
          await h.settle();

          expect(
            h.events.whereType<OidcPreLogoutEvent>().single.unverifiedSubject,
            _marker,
          );
          for (final event in h.events) {
            expect('${event.additionalInfo}', isNot(contains(_marker)));
          }
        },
      );

      for (final record in records) {
        expect(
          '${record.message} ${record.error}',
          isNot(contains(_marker)),
        );
      }
    });
  }

  test('a stored token that cannot be read is still deleted', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate);
      await h.store.set(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentToken,
        value: 'not json',
      );

      await h.manager.init();
      await h.settle();

      final event = h.events.whereType<OidcPreLogoutEvent>().single;
      expect(event.currentUser, isNull);
      expect(event.unverifiedSubject, isNull);
      expect(event.unverifiedIssuer, isNull);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });
}
