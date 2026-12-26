import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_android/oidc_android.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

// Its own file: the plugin shares one native event stream per isolate, so
// a test that ends that stream must not run beside another that reads it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const eventChannel = EventChannel(
    'dev.flutter.pigeon.oidc_platform_interface.OidcNativeEventApi'
    '.streamNativeEvents',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('an option the Auth Tab ignored reaches the app as a warning with its '
      'option name', () async {
    messenger.setMockStreamHandler(
      eventChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events
            ..success({
              'type': 'optionIgnoredOnAuthTab',
              'option': 'showTitle',
              'flowId': 'flow-2',
            })
            ..endOfStream();
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));

    final events = await OidcAndroid().nativeBrowserEvents().toList();

    final warning = events.single as OidcBrowserNativeWarningEvent;
    expect(warning.code, 'optionIgnoredOnAuthTab');
    expect(warning.details, {'option': 'showTitle'});
    expect(warning.flowId, 'flow-2');
  });
}
