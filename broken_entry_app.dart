import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// What the values of an app's own do to a keyring without a password, and what
/// `deleteAll` repairs.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final out = File(Platform.environment['RESULTS']!);
  const own = FlutterSecureStorage();
  const tokens = OidcStoreNamespace.secureTokens;

  Future<String> attempt(Future<Object?> Function() run) async {
    try {
      return '${await run()}';
    } catch (e) {
      return e.runtimeType.toString();
    }
  }

  Future<void> nextSecond() => Future<void>.delayed(
    Duration(milliseconds: 1010 - DateTime.now().millisecond),
  );

  try {
    for (final (name, value) in [
      ('own', 'plain'),
      ('own', 'a"b'),
      ('own', r'C:\x'),
      ('own', 'a\nb'),
      (r'DOMAIN\user', 'plain'),
    ]) {
      final store = OidcDefaultStore();
      await store.init();
      await store.set(tokens, key: 'currentToken', value: 'token');
      await nextSecond();
      await own.write(key: name, value: value);
      await nextSecond();
      final record = {
        'name': name,
        'value': value,
        'token': await attempt(() => store.get(tokens, key: 'currentToken')),
        'own': await attempt(() => own.read(key: name)),
        'save': await attempt(
          () => store.set(tokens, key: 'currentToken', value: 'token 2'),
        ),
        'deleteAll': await attempt(own.deleteAll),
      };
      await nextSecond();
      record['save after deleteAll'] = await attempt(
        () => store.set(tokens, key: 'currentToken', value: 'token 3'),
      );
      await nextSecond();
      record['token after deleteAll'] = await attempt(
        () => store.get(tokens, key: 'currentToken'),
      );
      await own.deleteAll();
      out.writeAsStringSync(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    }
  } catch (error, trace) {
    stderr.writeln('$error\n$trace');
    exit(1);
  }
  exit(0);
}
