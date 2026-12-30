import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:oidc_windows/oidc_windows.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OidcWindows', () {
    test('can be registered', () {
      const fakeOptions = OidcPlatformSpecificOptions(
        windows: OidcPlatformSpecificOptions_Native(
          successfulPageResponse: 'hello windows',
        ),
      );

      OidcWindows.registerWith();

      expect(
        OidcPlatform.instance,
        isA<OidcWindows>()
            .having(
              (p0) => p0.getNativeOptions(fakeOptions).successfulPageResponse,
              'getNativeOptions',
              equals(fakeOptions.windows.successfulPageResponse),
            )
            .having(
              (p0) => p0.logger,
              'logger',
              isNotNull,
            ),
      );
    });

    // The names are the ones windows/oidc_windows_plugin.cpp answers.
    test('asks the native code to bring the app to the front', () async {
      const channel = MethodChannel('com.bdayadev.oidc/windows');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      // ignore: invalid_use_of_protected_member
      await OidcWindows().bringAppToFront();

      expect(calls, [isMethodCall('bringAppToFront', arguments: null)]);
    });
  });
}
