import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// One start of an app that keeps a value of its own next to the tokens.
/// `ACTION` is `write`, `use` or `repair`.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final environment = Platform.environment;
  const own = FlutterSecureStorage();
  const tokens = OidcStoreNamespace.secureTokens;
  const token = 'currentToken';
  final [name, value] = (jsonDecode(environment['ENTRY']!) as List)
      .cast<String>();

  Future<void> attempt(String what, Future<Object?> Function() run) async {
    stdout.write('record: ${environment['ACTION']}, $what: ');
    await stdout.flush();
    try {
      stdout.writeln(jsonEncode(await run()));
    } catch (e) {
      stdout.writeln(e.runtimeType);
    }
    await stdout.flush();
  }

  Future<void> nextSecond() => Future<void>.delayed(
    Duration(milliseconds: 1010 - DateTime.now().millisecond),
  );

  final store = OidcDefaultStore();
  await store.init();
  switch (environment['ACTION']) {
    case 'write':
      await store.set(tokens, key: token, value: 'token');
      await nextSecond();
      await attempt('own value', () => own.write(key: name, value: value));
    case 'use':
      await attempt('own value', () => own.read(key: name));
      await attempt('token', () => store.get(tokens, key: token));
      await attempt(
        'new token',
        () => store.set(tokens, key: token, value: 'token 2'),
      );
    case 'repair':
      await attempt('deleteAll', own.deleteAll);
      await nextSecond();
      await attempt(
        'new token',
        () => store.set(tokens, key: token, value: 'token 3'),
      );
      await nextSecond();
      await attempt('token', () => store.get(tokens, key: token));
  }
  exit(0);
}
