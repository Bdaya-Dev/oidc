import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

String describe(Object? error) => switch (error) {
  OidcException(:final internalException?) =>
    'OidcException, caused by ${describe(internalException)}',
  PlatformException(:final code, :final message) =>
    'PlatformException($code, $message)',
  _ => '${error.runtimeType}',
};

/// One start of an app. `ACTION` is `write`, `own`, `use` or `stop`.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final environment = Platform.environment;
  const own = FlutterSecureStorage();
  const tokens = OidcStoreNamespace.secureTokens;
  const token = 'currentToken';
  final store = OidcDefaultStore();

  // Counts how long the main thread stands still.
  var last = DateTime.now();
  var longest = Duration.zero;
  Timer.periodic(const Duration(milliseconds: 20), (_) {
    final now = DateTime.now();
    if (now.difference(last) > longest) longest = now.difference(last);
    last = now;
  });

  Future<void> attempt(String what, Future<Object?> Function() run) async {
    longest = Duration.zero;
    stdout.write('record: $what: ');
    await stdout.flush();
    String result;
    try {
      result = 'ok ${jsonEncode(await run())}';
    } catch (e) {
      result = describe(e).replaceAll('\n', ' ');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (result.length > 260) result = result.substring(0, 260);
    stdout.writeln('$result [longest stop ${longest.inMilliseconds} ms]');
    await stdout.flush();
  }

  Future<void> read(String what) =>
      attempt(what, () => store.get(tokens, key: token));
  Future<void> write(String value) => attempt(
    'store saves $value',
    () => store.set(tokens, key: token, value: value),
  );

  await store.init();
  switch (environment['ACTION']) {
    case 'write':
      await write('first');
    case 'own':
      await write('first');
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await attempt('app saves', () => own.write(key: 'own', value: r'C:\x'));
    case 'use':
      await read('store reads');
      await write('second');
      await read('store reads again');
      await attempt('app reads', () => own.read(key: 'own'));
    case 'stop':
      await write('first');
      Process.killPid(int.parse(environment['SERVICE_PID']!));
      await Future<void>.delayed(const Duration(seconds: 1));
      await read('store reads');
      await write('second');
  }
  exit(0);
}
