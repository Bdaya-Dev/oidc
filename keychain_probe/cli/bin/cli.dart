// Usage: cli <label> <command> [service] [account]
//
// The system may ask the user for permission here.
import 'apple_keychain.dart';
import 'probe.dart';

const _login = SystemKeychain(dataProtection: false);

void main(List<String> args) {
  final [label, command, service, account] = args;
  final watch = Stopwatch()..start();
  final result = switch (command) {
    'add' => answer(() => _login.add(service, account, itemOf([1, 2, 3]))),
    'list' => answer(() => _login.accounts(service)),
    'contains' => answer(() => _login.contains(service, account)),
    'read' => answer(() => _login.read(service, account)),
    _ => 'unknown command',
  };
  report('$label: $command', '$result, ${watch.elapsedMilliseconds} ms');
}
