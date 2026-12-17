import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

const _eventChannelName =
    'dev.flutter.pigeon.oidc_platform_interface.OidcNativeEventApi.streamNativeEvents';

Future<void> _pump() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('shared native events stream', () {
    const codec = StandardMethodCodec();
    var listenCount = 0;
    var cancelCount = 0;

    setUp(() {
      listenCount = 0;
      cancelCount = 0;
      messenger.setMockMessageHandler(_eventChannelName, (message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen') listenCount++;
        if (call.method == 'cancel') cancelCount++;
        return codec.encodeSuccessEnvelope(null);
      });
    });

    tearDown(() => messenger.setMockMessageHandler(_eventChannelName, null));

    Future<void> push(String flowId) async {
      await messenger.handlePlatformMessage(
        _eventChannelName,
        codec.encodeSuccessEnvelope(<String, Object?>{
          'type': 'opening',
          'flowId': flowId,
        }),
        (_) {},
      );
      await _pump();
    }

    test(
      'two managers both receive events over a single native listen',
      () async {
        final a = OidcDarwin();
        final b = OidcDarwin();
        final gotA = <String?>[];
        final gotB = <String?>[];
        final subA = a.nativeBrowserEvents().listen((e) => gotA.add(e.flowId));
        final subB = b.nativeBrowserEvents().listen((e) => gotB.add(e.flowId));
        await _pump();

        await push('f1');

        expect(gotA, ['f1']);
        expect(gotB, ['f1']);
        expect(listenCount, 1);

        await subA.cancel();
        await subB.cancel();
      },
    );

    test('cancelling one subscriber keeps the other receiving', () async {
      final a = OidcDarwin();
      final b = OidcDarwin();
      final gotB = <String?>[];
      final subA = a.nativeBrowserEvents().listen((_) {});
      final subB = b.nativeBrowserEvents().listen((e) => gotB.add(e.flowId));
      await _pump();

      await subA.cancel();
      await _pump();
      expect(cancelCount, 0);

      await push('f2');
      expect(gotB, ['f2']);

      await subB.cancel();
      await _pump();
      expect(cancelCount, 1);
    });
  });
}
