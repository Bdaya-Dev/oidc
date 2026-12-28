import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A fake [OidcPlatform] implementation, following the
/// `plugin_platform_interface` mock-platform pattern: it must call
/// `PlatformInterface.verifyToken` against the base class's protected token
/// via `MockPlatformInterfaceMixin`, otherwise `OidcPlatform.instance = ...`
/// throws.
class _FakeOidcPlatform extends OidcPlatform with MockPlatformInterfaceMixin {
  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    return {'prepared': true};
  }

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    return null;
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    return null;
  }

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) {
    return const Stream.empty();
  }

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    return const Stream.empty();
  }
}

/// A type that does *not* extend [OidcPlatform] via the token mechanism, used
/// to prove `PlatformInterface.verify` actually gates the setter.
class _UnverifiedOidcPlatform implements OidcPlatform {
  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) =>
      throw UnimplementedError();

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) =>
      throw UnimplementedError();

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) =>
      throw UnimplementedError();

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) =>
          throw UnimplementedError();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) =>
      throw UnimplementedError();

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) =>
      throw UnimplementedError();

  @override
  Stream<OidcNativeBrowserEvent> nativeBrowserEvents() => const Stream.empty();

  @override
  Future<void> cancelInteraction(String ownerId) async {}

  @override
  Future<void> cancelAllInteractions() async {}

  @override
  Future<Map<String, Uri>> pendingRedirects() async => const {};

  @override
  Future<void> forgetSignIns(Set<String> states) async {}

  @override
  Stream<void> pendingRedirectArrivals() => const Stream.empty();

  @override
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      throw UnimplementedError();
}

/// A third-party platform written before `getAuthorizationRedirect` existed:
/// it implements only `getAuthorizationResponse`.
class _LegacyOidcPlatform extends OidcPlatform with MockPlatformInterfaceMixin {
  _LegacyOidcPlatform(this.response);

  final OidcAuthorizeResponse? response;
  int calls = 0;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) =>
      const {};

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    calls++;
    return response;
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async =>
      null;

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) =>
          const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) =>
      const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final metadata = OidcProviderMetadata.fromJson(const {});
  final authorizeRequest = OidcAuthorizeRequest(
    responseType: const ['code'],
    clientId: 'client',
    redirectUri: Uri.parse('https://example.com/cb'),
    scope: const ['openid'],
  );
  final endSessionRequest = OidcEndSessionRequest();
  const platformOptions = OidcPlatformSpecificOptions();
  const frontChannelOptions = OidcFrontChannelRequestListeningOptions();
  const monitorRequest = OidcMonitorSessionStatusRequest(
    clientId: 'client',
    sessionState: 'state',
    interval: Duration(seconds: 1),
  );

  group('OidcPlatform.instance', () {
    test('defaults to a NoOpOidcPlatform', () {
      // Reset in case a previous test in this process replaced it.
      OidcPlatform.instance = NoOpOidcPlatform();
      expect(OidcPlatform.instance, isA<NoOpOidcPlatform>());
    });

    test('setter replaces the singleton with a verified platform', () {
      final fake = _FakeOidcPlatform();
      OidcPlatform.instance = fake;
      expect(OidcPlatform.instance, same(fake));
      expect(
        OidcPlatform.instance.prepareForRedirectFlow(platformOptions),
        {'prepared': true},
      );
      // restore default for other tests in this file.
      OidcPlatform.instance = NoOpOidcPlatform();
    });

    test(
      'setter throws AssertionError for a platform not built on the token',
      () {
        expect(
          () => OidcPlatform.instance = _UnverifiedOidcPlatform(),
          throwsAssertionError,
        );
        // The singleton must remain unchanged after a rejected assignment.
        expect(OidcPlatform.instance, isNot(isA<_UnverifiedOidcPlatform>()));
      },
    );

    test('nativeBrowserEvents() default implementation is an empty stream',
        () async {
      final fake = _FakeOidcPlatform();
      final events = await fake.nativeBrowserEvents().toList();
      expect(events, isEmpty);
    });

    test(
        'cancelInteraction / cancelAllInteractions default to no-ops, so '
        'platforms without a native browser queue need no override', () async {
      final fake = _FakeOidcPlatform();
      await expectLater(fake.cancelInteraction('owner'), completes);
      await expectLater(fake.cancelAllInteractions(), completes);
    });

    test(
        'a platform has no pending redirects by default, so one where a '
        'sign-in ends with the app needs no override', () async {
      final fake = _FakeOidcPlatform();
      expect(await fake.pendingRedirects(), isEmpty);
      await expectLater(
        fake.forgetSignIns({'state-1'}),
        completes,
      );
      expect(await fake.pendingRedirectArrivals().isEmpty, isTrue);
    });
  });

  group(
      'getAuthorizationRedirect default (a platform with only the old '
      'method)', () {
    test('wraps the parsed response unchanged', () async {
      final response = OidcAuthorizeResponse.fromJson(const {
        'code': 'c',
        'state': 's',
      });
      final platform = _LegacyOidcPlatform(response);
      final redirect = await platform.getAuthorizationRedirect(
        metadata,
        authorizeRequest,
        platformOptions,
        const {},
      );
      expect(platform.calls, 1);
      expect(
        redirect,
        isA<OidcAuthorizeRedirectParsed>()
            .having((r) => r.response, 'response', same(response)),
      );
      expect(await redirect!.resolve(), same(response));
    });

    test('keeps a cancelled flow null', () async {
      final platform = _LegacyOidcPlatform(null);
      expect(
        await platform.getAuthorizationRedirect(
          metadata,
          authorizeRequest,
          platformOptions,
          const {},
        ),
        isNull,
      );
      expect(platform.calls, 1);
    });
  });

  group('NoOpOidcPlatform', () {
    late NoOpOidcPlatform platform;

    setUp(() {
      platform = NoOpOidcPlatform();
    });

    test('prepareForRedirectFlow throws UnimplementedError', () {
      expect(
        () => platform.prepareForRedirectFlow(platformOptions),
        throwsUnimplementedError,
      );
    });

    test('getAuthorizationResponse throws UnimplementedError', () {
      expect(
        () => platform.getAuthorizationResponse(
          metadata,
          authorizeRequest,
          platformOptions,
          const {},
        ),
        throwsUnimplementedError,
      );
    });

    test('getEndSessionResponse throws UnimplementedError', () {
      expect(
        () => platform.getEndSessionResponse(
          metadata,
          endSessionRequest,
          platformOptions,
          const {},
        ),
        throwsUnimplementedError,
      );
    });

    test('listenToFrontChannelLogoutRequests throws UnimplementedError', () {
      expect(
        () => platform.listenToFrontChannelLogoutRequests(
          Uri.parse('https://example.com'),
          frontChannelOptions,
        ),
        throwsUnimplementedError,
      );
    });

    test('monitorSessionStatus throws UnimplementedError', () {
      expect(
        () => platform.monitorSessionStatus(
          checkSessionIframe: Uri.parse('https://example.com/session'),
          request: monitorRequest,
        ),
        throwsUnimplementedError,
      );
    });

    test('nativeBrowserEvents falls back to the default empty stream',
        () async {
      final events = await platform.nativeBrowserEvents().toList();
      expect(events, isEmpty);
    });

    test('has no pending redirects, so a manager without a platform can init',
        () async {
      expect(await platform.pendingRedirects(), isEmpty);
    });
  });
}
