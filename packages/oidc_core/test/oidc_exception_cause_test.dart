@TestOn('vm')
library;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

/// A failed discovery fetch used to print as
/// `OidcException: Couldn't fetch the discoveryDocument, extra: {...}, error: null`:
/// the transport error that caused it was kept in [OidcException.internalException]
/// but left out of `toString()`, so a test failure or an app's crash report never
/// said what went wrong (iOS conformance run 51015850732).
class _Manager extends OidcUserManagerBase {
  _Manager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  }) : super.lazy();

  @override
  bool get isWeb => false;
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;
  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;
  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};
  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();
  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}

const _transportError = 'Connection closed before full header was received';

void main() {
  final wellKnown = Uri.parse(
    'https://op.example.com/.well-known/openid-configuration',
  );

  test('a failed discovery fetch names the transport error in toString()', () {
    final manager = _Manager.lazy(
      discoveryDocumentUri: wellKnown,
      clientCredentials: const OidcClientAuthentication.none(clientId: 'c1'),
      store: OidcMemoryStore(),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
      ),
      httpClient: MockClient(
        (req) async => throw http.ClientException(_transportError, req.url),
      ),
    );

    expect(
      manager.init(),
      throwsA(
        isA<OidcException>()
            .having(
              (e) => e.internalException,
              'internalException',
              isA<http.ClientException>(),
            )
            .having(
              (e) => e.toString(),
              'toString()',
              allOf(
                startsWith(
                  "OidcException: Couldn't fetch the discoveryDocument",
                ),
                contains('cause: ClientException: $_transportError'),
              ),
            ),
      ),
    );
  });

  group('toString()', () {
    test('appends the cause after the existing fields', () {
      final e = OidcException(
        'm',
        internalException: http.ClientException(_transportError),
      );
      expect(
        e.toString(),
        'OidcException: m, extra: {}, error: null, '
        'cause: ClientException: $_transportError',
      );
    });

    test('does not quote the input of a FormatException cause', () {
      // A token response cut off mid-body fails jsonDecode, and
      // FormatException.toString() quotes the input around the failure, which
      // here is part of a token.
      const body = '{"access_token":"secret-token-value';
      const e = OidcException(
        'Failed to handle the response from endpoint: https://op/token',
        internalException: FormatException(
          'Unexpected end of input',
          body,
          body.length,
        ),
      );
      expect(e.toString(), isNot(contains('secret-token-value')));
      expect(
        e.toString(),
        endsWith('cause: FormatException: Unexpected end of input'),
      );
    });

    test('is unchanged when there is no cause', () {
      expect(
        const OidcException('m').toString(),
        'OidcException: m, extra: {}, error: null',
      );
    });

    test('OidcInteractionRequiredException names its cause too', () {
      final e = OidcInteractionRequiredException.from(
        http.ClientException(_transportError),
        message: 'refresh failed',
      );
      expect(
        e.toString(),
        'OidcInteractionRequiredException: refresh failed, extra: {}, '
        'error: null, cause: ClientException: $_transportError',
      );
    });
  });
}
