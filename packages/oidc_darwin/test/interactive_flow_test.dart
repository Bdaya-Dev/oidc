import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// A fake native iOS/macOS plugin whose calls stay open until the test ends
/// them. Like the real one it is "newest wins": a call arriving while one is
/// open ends the open one with `SUPERSEDED`.
class _FakeHost extends OidcAppleHostApi {
  final calls = <String>[];
  final open = <Completer<String?>>[];
  int cancelCalls = 0;
  int supersededCalls = 0;

  Future<String?> _start(String method) {
    for (final c in open) {
      if (!c.isCompleted) {
        supersededCalls++;
        c.completeError(
          PlatformException(code: OidcNativeErrorCodes.superseded),
        );
      }
    }
    calls.add(method);
    final c = Completer<String?>();
    open.add(c);
    return c.future;
  }

  @override
  Future<String?> authorizeApple(
    String url,
    String? redirectUri,
    String? callbackScheme,
    bool preferEphemeral,
    Map<String, Object?> options,
  ) => _start('authorize');

  @override
  Future<String?> endSessionApple(
    String url,
    String? redirectUri,
    String? callbackScheme,
    bool preferEphemeral,
    Map<String, Object?> options,
  ) => _start('endSession');

  @override
  Future<void> cancelApple() async {
    cancelCalls++;
    for (final c in open) {
      if (!c.isCompleted) {
        c.completeError(
          PlatformException(code: OidcNativeErrorCodes.userCancelled),
        );
      }
    }
  }

  void finish(int i, String v) => open[i].complete(v);

  void fail(int i, String code) =>
      open[i].completeError(PlatformException(code: code, message: code));
}

final _metadata = OidcProviderMetadata.fromJson(const {
  'issuer': 'https://op.example.com',
  'authorization_endpoint': 'https://op.example.com/authorize',
  'token_endpoint': 'https://op.example.com/token',
  'end_session_endpoint': 'https://op.example.com/logout',
});

OidcAuthorizeRequest _request({String state = 's', bool silent = false}) =>
    OidcAuthorizeRequest(
      clientId: 'client-1',
      redirectUri: Uri.parse('com.example.app://callback'),
      responseType: const [
        OidcConstants_AuthorizationEndpoint_ResponseType.code,
      ],
      scope: const ['openid'],
      state: state,
      prompt: silent ? const ['none'] : null,
    );

Future<void> _settle() => pumpEventQueue();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeHost host;
  late OidcDarwin platform;

  setUp(() {
    host = _FakeHost();
    platform = OidcDarwin(
      hostApi: host,
      coordinator: OidcInteractiveFlowCoordinator(),
    );
  });

  Future<OidcAuthorizeResponse?> authorize(
    String owner, {
    String state = 's',
    bool silent = false,
  }) => platform.getAuthorizationResponse(
    _metadata,
    _request(state: state, silent: silent),
    const OidcPlatformSpecificOptions(),
    OidcInteractiveFlowContext(ownerId: owner).attachTo(const {}),
  );

  test('a flow of another manager waits; neither is cancelled', () async {
    final a = authorize('A', state: 'a');
    final b = authorize('B', state: 'b');
    await _settle();
    expect(host.calls, ['authorize']);
    host.finish(0, 'com.example.app://callback?code=a&state=a');
    expect((await a)?.state, 'a');
    await _settle();
    host.finish(1, 'com.example.app://callback?code=b&state=b');
    expect((await b)?.state, 'b');
    expect(host.supersededCalls, 0);
    expect(host.cancelCalls, 0);
  });

  test(
    'the same manager replaces its own flow: the old call returns null',
    () async {
      final first = authorize('A', state: '1');
      await _settle();
      final second = authorize('A', state: '2');
      expect(await first, isNull);
      expect(host.cancelCalls, 1);
      await _settle();
      host.finish(1, 'com.example.app://callback?code=c&state=2');
      expect((await second)?.state, '2');
    },
  );

  test('a prompt=none flow fails at once while the browser is busy', () async {
    final a = authorize('A');
    await expectLater(
      authorize('B', silent: true),
      throwsA(isA<OidcInteractionInProgressException>()),
    );
    await _settle();
    host.finish(0, 'com.example.app://callback?code=a&state=s');
    await a;
    expect(host.calls, hasLength(1));
  });

  test('TIMEOUT is an OidcFlowTimeoutException, not a null', () async {
    final a = authorize('A');
    await _settle();
    host.fail(0, OidcNativeErrorCodes.timeout);
    await expectLater(a, throwsA(isA<OidcFlowTimeoutException>()));
  });

  test('end-session TIMEOUT is an OidcFlowTimeoutException too', () async {
    final f = platform.getEndSessionResponse(
      _metadata,
      OidcEndSessionRequest(
        postLogoutRedirectUri: Uri.parse('com.example.app://logout'),
      ),
      const OidcPlatformSpecificOptions(),
      const {},
    );
    await _settle();
    host.fail(0, OidcNativeErrorCodes.timeout);
    await expectLater(f, throwsA(isA<OidcFlowTimeoutException>()));
  });

  test('SUPERSEDED is an OidcInteractionSupersededException', () async {
    final a = authorize('A');
    await _settle();
    host.fail(0, OidcNativeErrorCodes.superseded);
    await expectLater(a, throwsA(isA<OidcInteractionSupersededException>()));
  });

  test('USER_CANCELLED stays a null', () async {
    final a = authorize('A');
    await _settle();
    host.fail(0, OidcNativeErrorCodes.userCancelled);
    expect(await a, isNull);
  });

  test('cancelInteraction(owner) only touches that owner', () async {
    final a = authorize('A');
    final b = authorize('B');
    await platform.cancelInteraction('B');
    expect(await b, isNull);
    expect(host.cancelCalls, 0);
    await _settle();
    await platform.cancelInteraction('A');
    expect(await a, isNull);
    expect(host.cancelCalls, 1);
  });

  test('cancelAllInteractions ends everything and calls cancelApple', () async {
    final a = authorize('A');
    final b = authorize('B');
    await _settle();
    await platform.cancelAllInteractions();
    expect(await a, isNull);
    expect(await b, isNull);
    expect(host.cancelCalls, greaterThanOrEqualTo(1));
  });

  group('owner-tagged native events', () {
    const eventChannel =
        'dev.flutter.pigeon.oidc_platform_interface.OidcNativeEventApi'
        '.streamNativeEvents';
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() {
      messenger.setMockMessageHandler(
        eventChannel,
        (_) async => codec.encodeSuccessEnvelope(null),
      );
    });
    tearDown(() => messenger.setMockMessageHandler(eventChannel, null));

    Future<void> push(String type, String flowId) async {
      await messenger.handlePlatformMessage(
        eventChannel,
        codec.encodeSuccessEnvelope(<String, Object?>{
          'type': type,
          'flowId': flowId,
        }),
        (_) {},
      );
      await _settle();
    }

    test('each event carries the owner of its flow', () async {
      final got = <(String?, String?)>[];
      final sub = platform.nativeBrowserEvents().listen(
        (e) => got.add((e.flowId, e.ownerId)),
      );
      await _settle();
      final a = authorize('A');
      await _settle();
      await push('opening', '7');
      host.finish(0, 'com.example.app://callback?code=a&state=s');
      await a;
      await push('warning', '7'); // e.g. `settled`, after the reply
      expect(got, [('7', 'A'), ('7', 'A')]);
      await sub.cancel();
    });
  });
}
