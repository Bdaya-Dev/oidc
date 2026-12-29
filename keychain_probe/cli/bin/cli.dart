// Usage: cli <label> <command> [service] [account]
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'apple_keychain.dart';
import 'probe.dart';

const _login = SystemKeychain(dataProtection: false);
const _protected = SystemKeychain(dataProtection: true);

Future<void> main(List<String> args) async {
  // An error instead of a question that nobody answers.
  final status =
      DynamicLibrary.open(
        '/System/Library/Frameworks/Security.framework/Security',
      ).lookupFunction<Int32 Function(Uint8), int Function(int)>(
        'SecKeychainSetUserInteractionAllowed',
      )(0);
  final [label, command, ...rest] = args;
  final service = rest.isEmpty ? 'probe' : rest.first;
  final account = rest.length < 2 ? 'x' : rest[1];
  final lock = '${Directory.systemTemp.path}/keychain_probe.lock';
  final result = switch (command) {
    'info' => {'bundle': bundleIdentifier(), 'no questions': status},
    'calls-login' => everyCall(_login, service),
    'calls-protected' => everyCall(_protected, service),
    'sizes-login' => sizes(_login, service),
    'sizes-protected' => sizes(_protected, service),
    'isolates-login' => await countInIsolates(_login, service),
    'isolates-login-locked' => await countInIsolates(
      _login,
      service,
      lock: lock,
    ),
    'isolates-protected' => await countInIsolates(_protected, service),
    'start' => answer(
      () => _login.add(service, 'counter', itemOf(utf8.encode('0'))),
    ),
    'count' => countUp(_login, service, 25),
    'count-locked' => countUp(_login, service, 25, lock: lock),
    'end' => answer(() {
      final item = _login.read(service, 'counter');
      _login.delete(service, 'counter');
      return item == null ? null : utf8.decode(item.data);
    }),
    // Reads next to somebody who counts.
    'watch' => () {
      final seen = <String, int>{};
      final watch = Stopwatch()..start();
      while (watch.elapsed < const Duration(seconds: 4)) {
        final found = switch (answer(() => _login.read(service, 'counter'))) {
          null => 'no item found',
          final String text when text.startsWith('status') => text,
          _ => 'found',
        };
        seen[found] = (seen[found] ?? 0) + 1;
      }
      return seen;
    }(),
    'add' => answer(() => _login.add(service, account, itemOf([1, 2, 3]))),
    'list' => answer(() => _login.accounts(service)),
    'read' => answer(() => _login.read(service, account)),
    'replace' => answer(
      () => _login.replace(
        service,
        account,
        itemOf([4]),
        stamp: _login.read(service, account)!.stamp,
      ),
    ),
    'delete' => answer(() {
      _login.delete(service, account);
      return 'done';
    }),
    _ => 'unknown command',
  };
  report('$label: $command', result);
}
