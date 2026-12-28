// ignore_for_file: prefer_single_quotes

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc/oidc.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'mock_client.dart';

class MockOidcPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements OidcPlatform {
  /// The names given to [runExclusively], with the time until a take-over.
  final Map<String, Duration> turns = {};

  // Written out, because mocktail can't answer for every T.
  @override
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) {
    turns[name] = takeOverAfter;
    return action(() => false);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockOidcPlatform oidcPlatform;

  const clientCredentials = OidcClientAuthentication.none(
    clientId: 'my_client_id',
  );
  final settings = OidcUserManagerSettings(
    redirectUri: Uri.parse('http://example.com/redirect.html'),
  );
  final managerKeyStore = JsonWebKeyStore()..addKey(mockSigningKey);
  final doc = OidcProviderMetadata.fromJson(mockProviderMetadata);

  final authorizeRequest = OidcAuthorizeRequest(
    clientId: 'my_client_id',
    redirectUri: Uri.parse('http://example.com/redirect.html'),
    scope: [OidcConstants_Scopes.openid],
    responseType: [OidcConstants_AuthorizationEndpoint_ResponseType.code],
  );
  final endSessionRequest = OidcEndSessionRequest(
    clientId: 'my_client_id',
    postLogoutRedirectUri: Uri.parse('http://example.com/redirect.html'),
  );
  const platformOptions = OidcPlatformSpecificOptions();

  setUp(() {
    oidcPlatform = MockOidcPlatform();
    when(
      oidcPlatform.nativeBrowserEvents,
    ).thenAnswer((_) => const Stream.empty());
    when(() => oidcPlatform.cancelInteraction(any())).thenAnswer((_) async {});
    when(oidcPlatform.cancelAllInteractions).thenAnswer((_) async {});
    OidcPlatform.instance = oidcPlatform;
  });

  group('OidcFlutter facade', () {
    test('prepareForRedirectFlow returns whatever the platform returns', () {
      when(
        () => oidcPlatform.prepareForRedirectFlow(platformOptions),
      ).thenReturn({'prepared': true});

      final result = OidcFlutter.prepareForRedirectFlow(platformOptions);

      expect(result, {'prepared': true});
      verify(
        () => oidcPlatform.prepareForRedirectFlow(platformOptions),
      ).called(1);
    });

    test(
      'getPlatformAuthorizationResponse returns the platform response',
      () async {
        final response = OidcAuthorizeResponse(
          src: const {'code': 'abc'},
          code: 'abc',
        );
        when(
          () => oidcPlatform.getAuthorizationResponse(
            doc,
            authorizeRequest,
            platformOptions,
            const {},
          ),
        ).thenAnswer((_) async => response);

        final result = await OidcFlutter.getPlatformAuthorizationResponse(
          metadata: doc,
          request: authorizeRequest,
        );

        expect(result, same(response));
      },
    );

    test(
      'getPlatformAuthorizationResponse rethrows OidcException unchanged',
      () async {
        const original = OidcException('native failure');
        when(
          () => oidcPlatform.getAuthorizationResponse(
            doc,
            authorizeRequest,
            platformOptions,
            const {},
          ),
        ).thenThrow(original);

        await expectLater(
          () => OidcFlutter.getPlatformAuthorizationResponse(
            metadata: doc,
            request: authorizeRequest,
          ),
          throwsA(same(original)),
        );
      },
    );

    test(
      'getPlatformAuthorizationResponse wraps a non-OidcException failure',
      () async {
        final original = StateError('boom');
        when(
          () => oidcPlatform.getAuthorizationResponse(
            doc,
            authorizeRequest,
            platformOptions,
            const {},
          ),
        ).thenThrow(original);

        await expectLater(
          () => OidcFlutter.getPlatformAuthorizationResponse(
            metadata: doc,
            request: authorizeRequest,
          ),
          throwsA(
            isA<OidcException>()
                .having((e) => e.message, 'message', 'Failed to authorize user')
                .having(
                  (e) => e.internalException,
                  'internalException',
                  same(original),
                ),
          ),
        );
      },
    );

    // Regression test for unawaited_return_in_try_block: `thenThrow` above
    // makes the mock throw SYNCHRONOUSLY, which the surrounding try/catch
    // already caught even without an `await` on the returned future -- it
    // never actually exercised the bug. A platform channel failure is a
    // genuine asynchronous rejection (the Future completes with an error on
    // a later microtask, via `thenAnswer`), which `return` (without
    // `await`) lets escape the local try/catch entirely, propagating the
    // raw, unwrapped error straight to the caller instead of the typed
    // `OidcException('Failed to authorize user', ...)` this method
    // documents. This must stay wrapped.
    test('getPlatformAuthorizationResponse wraps a non-OidcException failure '
        'that rejects asynchronously', () async {
      final original = StateError('boom async');
      when(
        () => oidcPlatform.getAuthorizationResponse(
          doc,
          authorizeRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => throw original);

      await expectLater(
        () => OidcFlutter.getPlatformAuthorizationResponse(
          metadata: doc,
          request: authorizeRequest,
        ),
        throwsA(
          isA<OidcException>()
              .having((e) => e.message, 'message', 'Failed to authorize user')
              .having(
                (e) => e.internalException,
                'internalException',
                same(original),
              ),
        ),
      );
    });

    // Same asynchronous-rejection regression, but for the `on OidcException`
    // branch: an OidcException that rejects asynchronously must still come
    // out unwrapped (rethrown as-is), not escape raw and not get
    // double-wrapped.
    test('getPlatformAuthorizationResponse rethrows an OidcException that '
        'rejects asynchronously, unchanged', () async {
      const original = OidcException('native failure async');
      when(
        () => oidcPlatform.getAuthorizationResponse(
          doc,
          authorizeRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => throw original);

      await expectLater(
        () => OidcFlutter.getPlatformAuthorizationResponse(
          metadata: doc,
          request: authorizeRequest,
        ),
        throwsA(same(original)),
      );
    });

    test(
      'getPlatformEndSessionResponse returns the platform response',
      () async {
        final response = OidcEndSessionResponse.fromJson({'state': 's1'});
        when(
          () => oidcPlatform.getEndSessionResponse(
            doc,
            endSessionRequest,
            platformOptions,
            const {},
          ),
        ).thenAnswer((_) async => response);

        final result = await OidcFlutter.getPlatformEndSessionResponse(
          metadata: doc,
          request: endSessionRequest,
          preparationResult: const {},
        );

        expect(result, same(response));
      },
    );

    test(
      'getPlatformEndSessionResponse wraps any failure into an OidcException',
      () async {
        final original = StateError('logout boom');
        when(
          () => oidcPlatform.getEndSessionResponse(
            doc,
            endSessionRequest,
            platformOptions,
            const {},
          ),
        ).thenThrow(original);

        await expectLater(
          () => OidcFlutter.getPlatformEndSessionResponse(
            metadata: doc,
            request: endSessionRequest,
            preparationResult: const {},
          ),
          throwsA(
            isA<OidcException>()
                .having(
                  (e) => e.message,
                  'message',
                  'Failed to end user session',
                )
                .having(
                  (e) => e.internalException,
                  'internalException',
                  same(original),
                ),
          ),
        );
      },
    );

    // Regression test for unawaited_return_in_try_block, mirroring the
    // getPlatformAuthorizationResponse case above: `thenThrow` is a
    // SYNCHRONOUS throw that the try/catch already caught regardless of
    // `await`. A genuinely asynchronous rejection (`thenAnswer`) is what
    // previously escaped the local catch and reached the caller as the raw,
    // unwrapped error instead of the documented `OidcException('Failed to
    // end user session', ...)`.
    test('getPlatformEndSessionResponse wraps a failure that rejects '
        'asynchronously into an OidcException', () async {
      final original = StateError('logout boom async');
      when(
        () => oidcPlatform.getEndSessionResponse(
          doc,
          endSessionRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => throw original);

      await expectLater(
        () => OidcFlutter.getPlatformEndSessionResponse(
          metadata: doc,
          request: endSessionRequest,
          preparationResult: const {},
        ),
        throwsA(
          isA<OidcException>()
              .having((e) => e.message, 'message', 'Failed to end user session')
              .having(
                (e) => e.internalException,
                'internalException',
                same(original),
              ),
        ),
      );
    });

    // Same asynchronous-rejection regression as the authorize-path test
    // above, but for getPlatformEndSessionResponse: an OidcException thrown
    // by a platform implementation (e.g. oidc_desktop's "doesn't provide
    // 'end_session_endpoint'") must still come out unwrapped (rethrown as
    // the same instance), not re-wrapped into a generic
    // 'Failed to end user session' OidcException that loses the specific
    // message.
    test('getPlatformEndSessionResponse rethrows an OidcException that '
        'rejects asynchronously, unchanged', () async {
      const original = OidcException('logout native failure async');
      when(
        () => oidcPlatform.getEndSessionResponse(
          doc,
          endSessionRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => throw original);

      await expectLater(
        () => OidcFlutter.getPlatformEndSessionResponse(
          metadata: doc,
          request: endSessionRequest,
          preparationResult: const {},
        ),
        throwsA(same(original)),
      );
    });

    test(
      'listenToFrontChannelLogoutRequests streams events from the platform',
      () async {
        final incoming = OidcFrontChannelLogoutIncomingRequest.fromJson({
          'iss': 'http://server.example.com',
          'sid': 'session-1',
        });
        final listenTo = Uri.parse('http://example.com/front-channel');
        const options = OidcFrontChannelRequestListeningOptions();
        when(
          () => oidcPlatform.listenToFrontChannelLogoutRequests(
            listenTo,
            options,
          ),
        ).thenAnswer((_) => Stream.value(incoming));

        final stream = OidcFlutter.listenToFrontChannelLogoutRequests(
          listenTo: listenTo,
        );

        await expectLater(stream, emits(same(incoming)));
      },
    );

    test('monitorSessionStatus streams events from the platform', () async {
      const result = OidcValidMonitorSessionResult(changed: true);
      final checkSessionIframe = Uri.parse(
        'http://server.example.com/check-session',
      );
      const request = OidcMonitorSessionStatusRequest(
        clientId: 'my_client_id',
        sessionState: 'session-state',
        interval: Duration(seconds: 5),
      );
      when(
        () => oidcPlatform.monitorSessionStatus(
          checkSessionIframe: checkSessionIframe,
          request: request,
        ),
      ).thenAnswer((_) => Stream.value(result));

      final stream = OidcFlutter.monitorSessionStatus(
        checkSessionIframe: checkSessionIframe,
        request: request,
      );

      await expectLater(stream, emits(same(result)));
    });

    test('nativeBrowserEvents streams events from the platform', () async {
      final event = OidcBrowserOpeningEvent(at: DateTime.now());
      when(
        oidcPlatform.nativeBrowserEvents,
      ).thenAnswer((_) => Stream.value(event));

      await expectLater(OidcFlutter.nativeBrowserEvents(), emits(same(event)));
    });

    test('cancelInteraction and cancelAllInteractions delegate', () async {
      await OidcFlutter.cancelInteraction('owner-1');
      await OidcFlutter.cancelAllInteractions();
      verify(() => oidcPlatform.cancelInteraction('owner-1')).called(1);
      verify(oidcPlatform.cancelAllInteractions).called(1);
    });
  });

  group('OidcUserManager platform delegation', () {
    late OidcUserManager manager;

    setUp(() {
      manager = OidcUserManager(
        discoveryDocument: doc,
        clientCredentials: clientCredentials,
        store: OidcMemoryStore(),
        settings: settings,
        httpClient: createMockOidcClient(),
        keyStore: managerKeyStore,
      );
    });

    test('runExclusively delegates to the platform', () async {
      final result = await manager.runExclusively(
        'a name',
        (isExclusive) async => 'alone: ${isExclusive()}',
        takeOverAfter: const Duration(seconds: 7),
      );

      expect(result, 'alone: false');
      expect(oidcPlatform.turns, {'a name': const Duration(seconds: 7)});
    });

    test('isWeb reflects the current platform', () {
      expect(manager.isWeb, kIsWeb);
    });

    test('getAuthorizationResponse delegates to the platform', () async {
      final response = OidcAuthorizeResponse(
        src: const {'code': 'xyz'},
        code: 'xyz',
      );
      when(
        () => oidcPlatform.getAuthorizationResponse(
          doc,
          authorizeRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => response);

      final result = await manager.getAuthorizationResponse(
        doc,
        authorizeRequest,
        platformOptions,
        const {},
      );

      expect(result, same(response));
    });

    test('getEndSessionResponse delegates to the platform', () async {
      final response = OidcEndSessionResponse.fromJson({'state': 's2'});
      when(
        () => oidcPlatform.getEndSessionResponse(
          doc,
          endSessionRequest,
          platformOptions,
          const {},
        ),
      ).thenAnswer((_) async => response);

      final result = await manager.getEndSessionResponse(
        doc,
        endSessionRequest,
        platformOptions,
        const {},
      );

      expect(result, same(response));
    });

    test(
      'listenToFrontChannelLogoutRequests delegates to the platform',
      () async {
        final incoming = OidcFrontChannelLogoutIncomingRequest.fromJson({
          'iss': 'http://server.example.com',
          'sid': 'session-2',
        });
        final listenTo = Uri.parse('http://example.com/front-channel-2');
        const options = OidcFrontChannelRequestListeningOptions();
        when(
          () => oidcPlatform.listenToFrontChannelLogoutRequests(
            listenTo,
            options,
          ),
        ).thenAnswer((_) => Stream.value(incoming));

        final stream = manager.listenToFrontChannelLogoutRequests(
          listenTo,
          options,
        );

        await expectLater(stream, emits(same(incoming)));
      },
    );

    test('monitorSessionStatus delegates to the platform', () async {
      const result = OidcValidMonitorSessionResult(changed: false);
      final checkSessionIframe = Uri.parse(
        'http://server.example.com/check-session-2',
      );
      const request = OidcMonitorSessionStatusRequest(
        clientId: 'my_client_id',
        sessionState: 'session-state-2',
        interval: Duration(seconds: 10),
      );
      when(
        () => oidcPlatform.monitorSessionStatus(
          checkSessionIframe: checkSessionIframe,
          request: request,
        ),
      ).thenAnswer((_) => Stream.value(result));

      final stream = manager.monitorSessionStatus(
        checkSessionIframe: checkSessionIframe,
        request: request,
      );

      await expectLater(stream, emits(same(result)));
    });

    test('prepareForRedirectFlow delegates to the platform', () {
      when(
        () => oidcPlatform.prepareForRedirectFlow(platformOptions),
      ).thenReturn({'ready': true});

      final result = manager.prepareForRedirectFlow(platformOptions);

      expect(result, {'ready': true});
    });

    test('listenToNativeBrowserEvents only forwards the events of this '
        "manager's own flows", () async {
      final now = DateTime.now();
      final mine = OidcBrowserFlowCancelledEvent(
        at: now,
        flowId: '1',
        ownerId: manager.interactionOwnerId,
      );
      when(oidcPlatform.nativeBrowserEvents).thenAnswer(
        (_) => Stream.fromIterable([
          OidcBrowserOpeningEvent(at: now, flowId: '2', ownerId: 'other'),
          OidcBrowserOpeningEvent(at: now, flowId: '3'), // unattributed
          mine,
        ]),
      );

      expect(await manager.listenToNativeBrowserEvents().toList(), [
        same(mine),
      ]);
    });

    test(
      'cancelInteraction cancels only this manager on the platform',
      () async {
        await manager.cancelInteraction();
        verify(
          () => oidcPlatform.cancelInteraction(manager.interactionOwnerId),
        ).called(1);
        verifyNever(oidcPlatform.cancelAllInteractions);
      },
    );

    test('dispose cancels this manager on the platform', () async {
      await manager.dispose();
      verify(
        () => oidcPlatform.cancelInteraction(manager.interactionOwnerId),
      ).called(1);
    });
  });
}
