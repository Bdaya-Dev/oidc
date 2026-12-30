import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// One start of an app, for `tool/keyring_restart.py`. The environment has an
/// `ACTION` and the path of a JSON file with `VALUES`:
///
/// - `save` stores the values with [OidcDefaultStore.new].
/// - `save-plaintext` stores them where 2.x kept them.
/// - `read` stores nothing.
///
/// Then a new store reads the keys of `VALUES`, and the file `RESULT` gets what
/// it finds.
///
/// With `unavailable`, the keyring can't be used. The app reads, saves, starts a
/// manager and signs in, and `RESULT` gets what each of these ends with. It also
/// calls `flutter_secure_storage`, which an app can use itself: that throws in
/// C++, and must not end the app.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final environment = Platform.environment;
  final action = environment['ACTION'];
  final values =
      (jsonDecode(File(environment['VALUES']!).readAsStringSync()) as Map)
          .cast<String, String>();
  const tokens = OidcStoreNamespace.secureTokens;

  Future<OidcDefaultStore> newStore() async {
    final store = action == 'save-plaintext'
        ? OidcDefaultStore.insecure()
        : OidcDefaultStore();
    await store.init();
    return store;
  }

  try {
    if (action != 'read' && action != 'unavailable') {
      final store = await newStore();
      // A sign-in stores its nonce first and the tokens in a later second. The
      // daemon notices only then that its file has changed.
      await store.set(tokens, key: 'nonce', value: 'nonce');
      await Future<void>.delayed(
        Duration(milliseconds: 1010 - DateTime.now().millisecond),
      );
      await store.setMany(tokens, values: values);
    }
    final store = await newStore();
    final result = action == 'unavailable'
        ? await _withoutKeyring(store, values)
        : await store.getMany(tokens, keys: values.keys.toSet());
    File(
      environment['RESULT']!,
    ).writeAsStringSync(jsonEncode(result), flush: true);
  } catch (error) {
    stderr.writeln(error);
    exit(1);
  }
  exit(0);
}

Future<Map<String, String?>> _withoutKeyring(
  OidcStore store,
  Map<String, String> values,
) async {
  const tokens = OidcStoreNamespace.secureTokens;
  const plugin = FlutterSecureStorage();
  final manager = OidcUserManager(
    // The sign-in has to end before it opens a browser.
    discoveryDocument: OidcProviderMetadata.fromJson({
      'issuer': 'https://op.invalid',
      'authorization_endpoint': 'https://op.invalid/authorize',
      'token_endpoint': 'https://op.invalid/token',
      'jwks_uri': 'https://op.invalid/jwks',
      'response_types_supported': ['code'],
      'subject_types_supported': ['public'],
      'id_token_signing_alg_values_supported': ['RS256'],
    }),
    clientCredentials: const OidcClientAuthentication.none(clientId: 'client'),
    store: store,
    settings: OidcUserManagerSettings(
      redirectUri: Uri.parse('http://127.0.0.1:0/callback'),
    ),
  );
  return {
    'read': await _outcome(
      () => store.getMany(tokens, keys: values.keys.toSet()),
    ),
    'save': await _outcome(() => store.setMany(tokens, values: values)),
    'start': await _outcome(manager.init),
    'session': manager.keptSession?.reason.name,
    'sign-in': await _outcome(manager.loginAuthorizationCodeFlow),
    'plugin read': await _outcome(() => plugin.read(key: 'a')),
    'plugin save': await _outcome(() => plugin.write(key: 'a', value: 'b')),
  };
}

/// `done`, or the error of [call] with its cause or code.
Future<String> _outcome(Future<Object?> Function() call) async {
  try {
    await call();
    return 'done';
  } on OidcException catch (error) {
    return 'OidcException, ${error.internalException}';
  } on PlatformException catch (error) {
    return 'PlatformException, ${error.code}';
  } on Object catch (error) {
    return '${error.runtimeType}';
  }
}
