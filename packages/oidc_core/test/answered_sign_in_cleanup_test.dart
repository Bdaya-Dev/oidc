/// A sign-in whose answer the app has handled leaves nothing for the next start.
///
/// On the web the redirect page stores the answer besides sending it to the app,
/// and may do so only after the app has handled it.
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'keep_session/test_keys.dart';

const _issuer = 'https://op.example.com';
final JsonWebKey _signingKey = JsonWebKey.fromJson(testKeyA)!;
final Uri _redirectUri = Uri.parse('https://app.example.com/redirect.html');

class _Manager extends OidcUserManagerBase {
  /// With [insistsOnPkce] the provider takes no code without the verifier.
  _Manager(
    OidcStore store,
    this.browser, {
    String? Function()? nonce,
    bool insistsOnPkce = false,
  }) : super(
         store: store,
         discoveryDocument: OidcProviderMetadata.fromJson({
           'issuer': _issuer,
           'authorization_endpoint': '$_issuer/authorize',
           'token_endpoint': '$_issuer/token',
         }),
         clientCredentials: const OidcClientAuthentication.none(
           clientId: 'client-1',
         ),
         settings: OidcUserManagerSettings(
           redirectUri: _redirectUri,
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
         ),
         keyStore: JsonWebKeyStore()..addKey(_signingKey),
         httpClient: MockClient(
           (request) async {
             final isRefused =
                 insistsOnPkce &&
                 !request.bodyFields.containsKey('code_verifier');
             return http.Response(
               jsonEncode(
                 isRefused
                     ? {'error': 'invalid_grant'}
                     : {
                         'access_token': 'at',
                         'token_type': 'Bearer',
                         'expires_in': 3600,
                         'id_token': _idToken(nonce?.call()),
                       },
               ),
               isRefused ? 400 : 200,
               headers: const {'content-type': 'application/json'},
             );
           },
         ),
       );

  static String _idToken(String? nonce) {
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    return (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': _issuer,
            'sub': 'user-1',
            'aud': 'client-1',
            'iat': now,
            'exp': now + 3600,
            'nonce': ?nonce,
          }
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();
  }

  /// What the browser comes back with.
  final Future<OidcAuthorizeRedirect?> Function(OidcAuthorizeRequest request)
  browser;

  @override
  bool get isWeb => true;

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => browser(request);

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => throw UnimplementedError();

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

void main() {
  late OidcMemoryStore store;
  late String state;
  String? nonce;

  setUp(() => store = OidcMemoryStore());

  /// Signs in with a browser that comes back with [answer], and returns the
  /// error.
  Future<Object?> signIn(Uri Function() answer) async {
    final manager = _Manager(store, (request) async {
      state = request.state!;
      nonce = request.nonce;
      return OidcAuthorizeRedirect.uri(answer(), expectedState: state);
    });
    await manager.init();
    try {
      await manager.loginAuthorizationCodeFlow();
      return null;
    } on Object catch (e) {
      return e;
    } finally {
      await manager.dispose();
    }
  }

  /// Starts the app again, and returns who is signed in then. Fails if a sign-in
  /// ended with another error than [failure].
  Future<OidcUser?> nextStart({
    bool insistsOnPkce = false,
    String? failure,
  }) async {
    final manager = _Manager(
      store,
      (_) async => null,
      nonce: () => nonce,
      insistsOnPkce: insistsOnPkce,
    );
    try {
      await manager.init();
      expect(manager.failedRedirectSignIn?.oauthErrorCode, failure);
      expect(
        manager.failedRedirectSignIn,
        failure == null ? isNull : isNotNull,
      );
      return manager.currentUser;
    } finally {
      await manager.dispose();
    }
  }

  Uri redirect(String parameters) =>
      Uri.parse('$_redirectUri?state=$state&$parameters');

  for (final (name, answer, matcher) in [
    (
      'an error from the provider',
      () => redirect('error=access_denied&iss=$_issuer'),
      isA<OidcException>().having(
        (e) => e.errorResponse?.error,
        'error',
        'access_denied',
      ),
    ),
    (
      'an answer of another provider',
      () => redirect('code=c&iss=https://other.example.com'),
      isA<OidcException>().having(
        (e) => e.message,
        'message',
        contains('RFC 9207'),
      ),
    ),
    (
      'an answer that is no signed one',
      () => redirect('response=a.b.c'),
      isA<OidcException>(),
    ),
  ]) {
    test('$name is reported once, also when it is stored late', () async {
      expect(await signIn(answer), matcher);
      expect(await store.getStateData(state), isNull);
      expect(await store.getStateCodeVerifier(state), isNull);

      await store.setStateResponseData(
        state: state,
        stateData: answer().toString(),
      );

      expect(await nextStart(), isNull);
    });
  }

  test('a window closed without an answer leaves the request open', () async {
    final manager = _Manager(store, (request) async {
      state = request.state!;
      nonce = request.nonce;
      throw const OidcException('closed', extra: {'reason': 'window_closed'});
    });
    await manager.init();
    await expectLater(
      manager.loginAuthorizationCodeFlow(),
      throwsA(isA<OidcException>()),
    );
    await manager.dispose();

    // The person opens the link in the provider's mail, in a tab of its own.
    await store.setStateResponseData(
      state: state,
      stateData: redirect('code=c').toString(),
    );

    expect((await nextStart())?.claims.subject, 'user-1');
  });

  group('a sign-out ends the sign-in that can still be finished', () {
    const closed = OidcException('closed', extra: {'reason': 'window_closed'});
    for (final (name, isCancelled, error) in [
      ('one that left the page', false, null),
      ('one that was cancelled in the same tab', true, null),
      ('one whose window was closed', false, closed),
    ]) {
      for (final (answer, isImplicit, insistsOnPkce) in [
        ('with a code and PKCE', false, true),
        ('with a code, at a provider without PKCE', false, false),
        ('without a code', true, false),
      ]) {
        test('$name, $answer', () async {
          final first = _Manager(store, (request) async {
            state = request.state!;
            nonce = request.nonce;
            if (error != null) throw error;
            return null;
          });
          await withClock(Clock.fixed(clock.minutesAgo(1)), () async {
            await first.init();
            try {
              await (isImplicit
                  ? first.loginImplicitFlow(responseType: ['id_token'])
                  : first.loginAuthorizationCodeFlow());
            } on OidcException catch (e) {
              expect(e, same(error));
            }
          });
          await first.dispose();
          if (isCancelled) {
            await store.setStateResponseData(
              state: state,
              stateData: redirect(
                'error=access_denied&iss=$_issuer',
              ).toString(),
            );
            expect(await nextStart(failure: 'access_denied'), isNull);
            expect(await store.getStateData(state), isNotNull);
          }

          final second = _Manager(store, (_) async => null);
          await second.init();
          await second.forgetUser();
          await second.dispose();

          // The person finishes at the provider after all. The redirect page
          // stores only the answer to a request it finds.
          if (await store.getStateData(state) != null) {
            await store.setStateResponseData(
              state: state,
              stateData: isImplicit
                  ? '$_redirectUri#state=$state&iss=$_issuer'
                        '&id_token=${_Manager._idToken(nonce)}'
                  : redirect('code=c&iss=$_issuer').toString(),
            );
          }
          expect(await nextStart(insistsOnPkce: insistsOnPkce), isNull);
          expect(await store.getStateData(state), isNull);
          expect(await store.getStateCodeVerifier(state), isNull);
        });
      }
    }
  });
}
