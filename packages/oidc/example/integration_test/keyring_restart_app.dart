import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:oidc_core/oidc_core.dart';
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
    if (action != 'read') {
      final store = await newStore();
      // A sign-in stores its nonce first and the tokens in a later second. The
      // daemon notices only then that its file has changed.
      await store.set(tokens, key: 'nonce', value: 'nonce');
      await Future<void>.delayed(
        Duration(milliseconds: 1010 - DateTime.now().millisecond),
      );
      await store.setMany(tokens, values: values);
    }
    final stored = await (await newStore()).getMany(
      tokens,
      keys: values.keys.toSet(),
    );
    File(
      environment['RESULT']!,
    ).writeAsStringSync(jsonEncode(stored), flush: true);
  } catch (error) {
    stderr.writeln(error);
    exit(1);
  }
  exit(0);
}
