import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:probe_app/apple_keychain.dart';
import 'package:probe_app/probe.dart';

const _protected = SystemKeychain(dataProtection: true);
const _login = SystemKeychain(dataProtection: false);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final system = Platform.operatingSystem;

  /// What our reader finds of the plugin's items, and what is left after it
  /// deleted them.
  Map<String, Object?> takeOver(Keychain keychain) {
    final names = answer(() => keychain.accounts(pluginService));
    if (names is! List<String>) {
      return {'names': names};
    }
    return {
      'values': {
        for (final name in names)
          name: answer(() {
            final data = keychain.read(pluginService, name)?.data;
            return data == null ? null : utf8.decode(data);
          }),
      },
      'deleted': [
        for (final name in names)
          answer(() {
            keychain.delete(pluginService, name);
            return 'done';
          }),
      ],
      'left': answer(() => keychain.accounts(pluginService)),
    };
  }

  test('calls', () async {
    final service = '${bundleIdentifier()}.probe';
    report('$system bundle', bundleIdentifier());
    report('$system calls, protected', everyCall(_protected, service));
    if (Platform.isIOS) {
      report(
        '$system isolates, protected',
        await countInIsolates(_protected, service),
      );
      report('$system sizes, protected', sizes(_protected, service));
    } else {
      report('$system calls, login', everyCall(_login, service));
      report('$system isolates, login', await countInIsolates(_login, service));
      report(
        '$system isolates, login, locked',
        await countInIsolates(
          _login,
          service,
          lock: '${Directory.systemTemp.path}/keychain_probe.lock',
        ),
      );
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the plugin', () async {
    for (final isProtected in [true, if (Platform.isMacOS) false]) {
      final written = <String, String>{};
      for (final level in KeychainAccessibility.values) {
        final storage = FlutterSecureStorage(
          iOptions: IOSOptions(accessibility: level),
          mOptions: MacOsOptions(
            accessibility: level,
            usesDataProtectionKeychain: isProtected,
          ),
        );
        try {
          await storage.write(key: 'oidc.${level.name}', value: 'ä');
          written[level.name] = 'done';
        } catch (e) {
          written[level.name] = '$e';
        }
      }
      report('$system plugin writes, protected: $isProtected', written);
      report(
        '$system taken over, protected: $isProtected',
        takeOver(isProtected ? _protected : _login),
      );
      report('$system plugin reads after that, protected: $isProtected', await () async {
        try {
          return await FlutterSecureStorage(
            mOptions: MacOsOptions(usesDataProtectionKeychain: isProtected),
          ).read(key: 'oidc.unlocked');
        } catch (e) {
          return '$e';
        }
      }());
    }
  });

  test('items of older versions', skip: !Platform.isIOS, () async {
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
      report('$system add', {
        for (var level = 0; level < 5; level++)
          'access control, level $level': add(c('oidc.level$level'), level, 0),
        'synchronizable': add(c('oidc.sync'), 1, 1),
        'synchronizable, same name': add(c('oidc.level1'), 1, 1),
      });
      report('$system taken over, older versions', takeOver(_protected));
      report('$system synchronizable after that', [
        has(c('oidc.sync')),
        has(c('oidc.level1')),
      ]);
    });
  });
}
