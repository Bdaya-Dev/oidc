// An app's hook, callback or key store can throw a value an Expando cannot
// hold. What happens to the stored session is then the same as for an
// exception.

import 'dart:async';

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

class _ThrowingKeyStore extends JsonWebKeyStore {
  _ThrowingKeyStore(this.error);

  final Object error;

  @override
  Stream<JsonWebKey> findJsonWebKeys(JoseHeader header, String operation) =>
      // The app's own store may throw anything.
      // ignore: only_throw_errors
      throw error;
}

Future<(bool, String?, int, String?)> _outcome(
  Scenario scenario,
  OidcInitMode mode,
) async {
  late (bool, String?, int, String?) outcome;
  await withStarted(scenario, mode, (h) async {
    outcome = (
      h.signedIn,
      await h.storedRefreshToken(),
      h.events.whereType<OidcPreLogoutEvent>().length,
      h.manager.keptSession?.reason.name,
    );
  });
  return outcome;
}

void main() {
  final values = <String, Object>{
    'a String': 'boom',
    'a number': 7,
    'a bool': false,
    'a record': ('boom', 7),
  };
  final places = <String, Scenario Function(Object error)>{
    'the token hook': (error) => Scenario(
      accessTokenExpired: true,
      storedKeys: true,
      hooks: OidcUserManagerHooks(
        // ignore: only_throw_errors
        token: OidcHook(modifyRequest: (_) async => throw error),
      ),
    ),
    'getIdToken': (error) => Scenario(
      // ignore: only_throw_errors
      getIdToken: (_) async => throw error,
    ),
    'the key store': (error) => Scenario(keyStore: _ThrowingKeyStore(error)),
  };
  for (final mode in OidcInitMode.values) {
    for (final MapEntry(key: place, value: scenario) in places.entries) {
      for (final MapEntry(key: kind, :value) in values.entries) {
        test('${mode.name}: $place throws $kind', () async {
          expect(
            await _outcome(scenario(value), mode),
            await _outcome(scenario(Exception('boom')), mode),
          );
        });
      }
    }
  }
}
