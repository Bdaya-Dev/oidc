import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// Writes what a sign-in writes, and reads it back with new stores in the same
/// process: at once, and 2.5 seconds later. Nothing restarts the keyring daemon.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final out = File(Platform.environment['RESULTS']!);
  try {
    for (final timing in ['later second', 'same second']) {
      for (var round = 0; round < 8; round++) {
        out.writeAsStringSync(
          '${jsonEncode(await signIn(timing, round.isEven ? 'user $round' : 'user "$round"'))}\n',
          mode: FileMode.append,
          flush: true,
        );
      }
    }
  } catch (error, trace) {
    stderr.writeln('$error\n$trace');
    exit(1);
  }
  exit(0);
}

Future<void> nextSecond() => Future<void>.delayed(
  Duration(milliseconds: 1010 - DateTime.now().millisecond),
);

Future<OidcDefaultStore> newStore() async {
  final store = OidcDefaultStore();
  await store.init();
  return store;
}

Future<Map<String, Object?>> signIn(String timing, String id) async {
  const tokens = OidcStoreNamespace.secureTokens;
  final session = {
    'currentToken': jsonEncode({'access_token': 'a' * 900, 'id': id}),
    'userInfo': jsonEncode({'sub': id}),
    'userAttributes': jsonEncode({'at': '${DateTime.now()}'}),
  };
  Future<List<String>> missing() async {
    final stored = await (await newStore()).getMany(
      tokens,
      keys: session.keys.toSet(),
      managerId: id,
    );
    return [
      for (final key in session.keys)
        if (stored[key] != session[key]) key,
    ];
  }

  final store = await newStore();
  await nextSecond();
  final watch = Stopwatch()..start();
  await store.set(tokens, key: 'nonce', value: 'n' * 32, managerId: id);
  await store.set(tokens, key: 'code_verifier.$id', value: 'v' * 64);
  if (timing == 'later second') {
    await nextSecond();
  }
  await store.setMany(tokens, values: session, managerId: id);
  final saved = watch.elapsedMilliseconds;
  final soon = await missing();
  final read = watch.elapsedMilliseconds;
  await Future<void>.delayed(const Duration(milliseconds: 2500));
  final later = await missing();
  await store.removeMany(tokens, keys: session.keys.toSet(), managerId: id);
  return {
    'timing': timing,
    'read_after_ms': read - saved,
    'missing_soon': soon,
    'missing_later': later,
  };
}
