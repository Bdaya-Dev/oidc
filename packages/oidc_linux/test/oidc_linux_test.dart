import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_linux/oidc_linux.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OidcLinux', () {
    test('can be registered', () {
      OidcLinux.registerWith();

      const fakeOptions = OidcPlatformSpecificOptions(
        linux: OidcPlatformSpecificOptions_Native(
          successfulPageResponse: 'hello linux',
        ),
      );

      expect(
        OidcPlatform.instance,
        isA<OidcLinux>()
            .having(
              (p0) => p0.getNativeOptions(fakeOptions).successfulPageResponse,
              'getNativeOptions',
              equals(fakeOptions.linux.successfulPageResponse),
            )
            .having(
              (p0) => p0.logger,
              'logger',
              isNotNull,
            ),
      );
    });

    // The names are the ones linux/oidc_linux_plugin.cc answers.
    test('asks the native code to bring the app to the front', () async {
      const channel = MethodChannel('com.bdayadev.oidc/linux');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      // ignore: invalid_use_of_protected_member
      await OidcLinux().bringAppToFront();

      expect(calls, [isMethodCall('bringAppToFront', arguments: null)]);
    });
  });
}
