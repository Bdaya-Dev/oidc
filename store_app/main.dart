import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// `set <default|secure> <file with the value> <result file>` or
/// `get <default|secure> <result file>`. The value is stored as the current
/// token.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  const key = OidcConstants_Store.currentToken;
  final result = <String, Object?>{};
  try {
    final store = args[1] == 'secure'
        ? OidcDefaultStore(
            secureStorageInstance:
                OidcDefaultStore.createHardenedSecureStorage(),
          )
        : OidcDefaultStore();
    await store.init();
    if (args[0] == 'set') {
      await store.setMany(
        OidcStoreNamespace.secureTokens,
        values: {key: File(args[2]).readAsStringSync()},
      );
    }
    final values = await store.getMany(
      OidcStoreNamespace.secureTokens,
      keys: {key},
    );
    result['value'] = values[key];
  } catch (e) {
    result['error'] = '$e';
  }
  File(args.last).writeAsStringSync(jsonEncode(result), flush: true);
  exit(0);
}
