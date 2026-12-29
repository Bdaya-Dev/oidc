// Runs by itself when the app starts, and writes what it finds to probe.log in
// the temporary folder of the app.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'apple_keychain.dart';
import 'probe.dart';

const _keychain = SystemKeychain(dataProtection: true);

Future<void> main() async {
  final log = File('${Directory.systemTemp.path}/probe.log')
    ..writeAsStringSync('');
  write = (line) =>
      log.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  try {
    WidgetsFlutterBinding.ensureInitialized();
    runApp(const SizedBox());
    await WidgetsBinding.instance.endOfFrame;
    await _probe();
  } catch (e, st) {
    report('failed', '$e\n$st');
  }
  write('PROBE-END');
}

Future<void> _probe() async {
  final service = '${bundleIdentifier()}.probe';
  report('bundle', bundleIdentifier());

  // Is what the last run of the app stored still there?
  report('kept item', answer(() => _keychain.read(service, 'kept')?.data));
  answer(() => _keychain.add(service, 'kept', itemOf([7])));

  report('calls', everyCall(_keychain, service));
  report('isolates', await countInIsolates(_keychain, service));
  report('sizes', sizes(_keychain, service));

  final written = <String, String>{};
  for (final level in KeychainAccessibility.values) {
    try {
      await FlutterSecureStorage(iOptions: IOSOptions(accessibility: level))
          .write(key: 'oidc.${level.name}', value: 'ä');
      written[level.name] = 'done';
    } catch (e) {
      written[level.name] = '$e';
    }
  }
  report('plugin writes', written);
  report('contains', [
    answer(() => _keychain.contains(pluginService, 'oidc.unlocked')),
    answer(() => _keychain.contains(pluginService, 'oidc.nothing')),
  ]);
  report('taken over', _takeOver());
  report(
    'plugin reads after that',
    await const FlutterSecureStorage().read(key: 'oidc.unlocked'),
  );

  final app = DynamicLibrary.process();
  final add = app
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32, Int32),
        int Function(Pointer<Utf8>, int, int)
      >('probe_add');
  final has = app
      .lookupFunction<
        Int32 Function(Pointer<Utf8>),
        int Function(Pointer<Utf8>)
      >('probe_has_synchronizable');
  using((arena) {
    Pointer<Utf8> c(String text) => text.toNativeUtf8(allocator: arena);
    report('add as older versions did', {
      for (var level = 0; level < 5; level++)
        'access control, level $level': add(c('oidc.level$level'), level, 0),
      'synchronizable': add(c('oidc.sync'), 1, 1),
      'synchronizable, same name': add(c('oidc.level1'), 1, 1),
    });
    report('taken over, older versions', _takeOver());
    report('synchronizable after that', [
      has(c('oidc.sync')),
      has(c('oidc.level1')),
    ]);
  });
}

/// What our reader finds of the plugin's items, and what is left after it
/// deleted them.
Map<String, Object?> _takeOver() {
  final names = answer(() => _keychain.accounts(pluginService));
  if (names is! List<String>) {
    return {'names': names};
  }
  return {
    'values': {
      for (final name in names)
        name: answer(() {
          final data = _keychain.read(pluginService, name)?.data;
          return data == null ? null : utf8.decode(data);
        }),
    },
    'deleted': [
      for (final name in names)
        answer(() {
          _keychain.delete(pluginService, name);
          return 'done';
        }),
    ],
    'left': answer(() => _keychain.accounts(pluginService)),
  };
}
