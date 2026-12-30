import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_android/oidc_android.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

const _eventChannelName =
    'dev.flutter.pigeon.oidc_platform_interface.OidcNativeEventApi'
    '.streamNativeEvents';

/// The native side's store of redirects, as opaque text by their state.
class _FakeHostApi extends OidcAndroidHostApi {
  _FakeHostApi([this.stored = const {}]);

  final Map<String, String> stored;
  final forgotten = <List<String>>[];
  String? url;
  Map<String, Object?>? options;

  @override
  Future<String?> authorize(
    String url,
    String? redirectUri,
    String? callbackScheme,
    Map<String, Object?> options,
  ) async {
    this.url = url;
    this.options = options;
    return null;
  }

  @override
  Future<String?> endSession(
    String url,
    String? redirectUri,
    String? callbackScheme,
    Map<String, Object?> options,
  ) => authorize(url, redirectUri, callbackScheme, options);

  @override
  Future<Map<String, String>> listPendingRedirects() async => {...stored};

  @override
  Future<List<String>> forgetSignIns(List<String> states) async {
    forgotten.add(states);
    return [
      for (final state in states)
        if (stored.remove(state) != null) state,
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('pending redirects are listed and stay until forgotten', () async {
    final api = _FakeHostApi({
      'a': 'com.example.app://cb?code=1',
      'b': 'com.example.app://cb?code=2',
    });
    final platform = OidcAndroid(hostApi: api);

    expect(await platform.pendingRedirects(), {
      'a': Uri.parse('com.example.app://cb?code=1'),
      'b': Uri.parse('com.example.app://cb?code=2'),
    });
    expect(api.stored, hasLength(2));
    expect(api.forgotten, isEmpty);

    // Also a sign-in whose redirect hasn't come yet.
    expect(await platform.forgetSignIns({'a', 'c'}), {'a'});
    expect(api.stored.keys, ['b']);
    expect(api.forgotten, [
      ['a', 'c'],
    ]);
  });

  test('forgetting nothing asks the native side for nothing', () async {
    final api = _FakeHostApi();
    expect(await OidcAndroid(hostApi: api).forgetSignIns({}), isEmpty);
    expect(api.forgotten, isEmpty);
  });

  test('text that is not a URI is deleted and hides nothing', () async {
    final api = _FakeHostApi({
      'a': '://%%',
      'b': 'com.example.app://cb?code=1',
    });

    final redirects = await OidcAndroid(hostApi: api).pendingRedirects();

    expect(redirects.keys, ['b']);
    expect(api.stored.keys, ['b']);
  });

  group('the native side can tell which request a redirect answers', () {
    final metadata = OidcProviderMetadata.fromJson(const {
      'issuer': 'https://op.example.com',
      'authorization_endpoint': 'https://op.example.com/authorize',
      'end_session_endpoint': 'https://op.example.com/logout',
    });

    OidcAuthorizeRequest request() => OidcAuthorizeRequest(
      clientId: 'client-1',
      redirectUri: Uri.parse('com.example.app://cb'),
      responseType: const ['code'],
      scope: const ['openid'],
      state: 'state-1',
    );

    test('from the state it gets with every sign-in', () async {
      final api = _FakeHostApi();
      await OidcAndroid(hostApi: api).getAuthorizationRedirect(
        metadata,
        request(),
        const OidcPlatformSpecificOptions(),
        const {},
      );
      expect(api.options, containsPair(stateOption, 'state-1'));
    });

    test('also when the URL does not show the state (PAR)', () async {
      final api = _FakeHostApi();
      await OidcAndroid(hostApi: api).getAuthorizationRedirect(
        metadata,
        request()
          ..requestUri = Uri.parse('urn:ietf:params:oauth:request_uri:1'),
        const OidcPlatformSpecificOptions(),
        const {},
      );
      expect(api.url, isNot(contains('state-1')));
      expect(api.options, containsPair(stateOption, 'state-1'));
    });

    test('and with every sign-out', () async {
      final api = _FakeHostApi();
      await OidcAndroid(hostApi: api).getEndSessionResponse(
        metadata,
        OidcEndSessionRequest(
          postLogoutRedirectUri: Uri.parse('com.example.app://bye'),
          state: 'state-2',
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      );
      expect(api.options, containsPair(stateOption, 'state-2'));
    });

    test('by the name that the Kotlin side reads', () {
      final plugin = File(
        'android/src/main/kotlin/com/bdayadev/oidc/OidcPlugin.kt',
      ).readAsStringSync();
      expect(plugin, contains('STATE_OPTION = "$stateOption"'));
    });
  });

  group('arrivals', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const codec = StandardMethodCodec();

    Future<void> push(Map<String, Object?> event) =>
        messenger.handlePlatformMessage(
          _eventChannelName,
          codec.encodeSuccessEnvelope(event),
          (_) {},
        );

    test('are announced to every manager and are not an event of the '
        'browser', () async {
      var listens = 0;
      messenger.setMockMessageHandler(_eventChannelName, (message) async {
        if (codec.decodeMethodCall(message).method == 'listen') listens++;
        return codec.encodeSuccessEnvelope(null);
      });
      addTearDown(
        () => messenger.setMockMessageHandler(_eventChannelName, null),
      );
      final browserEvents = <OidcNativeBrowserEvent>[];
      var first = 0;
      var second = 0;
      final subscriptions = [
        OidcAndroid().nativeBrowserEvents().listen(browserEvents.add),
        OidcAndroid().pendingRedirectArrivals().listen((_) => first++),
        OidcAndroid().pendingRedirectArrivals().listen((_) => second++),
      ];
      await pumpEventQueue();

      await push({'type': 'opening', 'flowId': '1'});
      await push({'type': pendingRedirectEventType});
      await pumpEventQueue();

      expect((first, second), (1, 1));
      expect(browserEvents.single, isA<OidcBrowserOpeningEvent>());
      expect(listens, 1);
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });

    test('have the event type that the Kotlin side sends', () {
      final plugin = File(
        'android/src/main/kotlin/com/bdayadev/oidc/OidcPlugin.kt',
      ).readAsStringSync();
      expect(
        plugin,
        contains('PENDING_REDIRECT_EVENT = "$pendingRedirectEventType"'),
      );
    });
  });
}
