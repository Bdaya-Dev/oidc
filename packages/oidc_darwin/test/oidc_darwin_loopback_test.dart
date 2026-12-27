// ignore_for_file: prefer_const_constructors

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_test_support/oidc_test_support.dart';

// These tests exercise the macOS `loopbackSystemBrowser` navigation mode, which
// runs entirely in Dart (system browser + `oidc_loopback_listener`) and never
// touches the Pigeon native channel. They therefore deliberately DO NOT call
// `TestWidgetsFlutterBinding.ensureInitialized()`: that binding installs an
// `HttpOverrides` that fakes every `HttpClient`, which would prevent the fake
// browser launcher below from reaching the real loopback `HttpServer`. The
// browser is faked through the `OidcNativeOptionsApple.launchUrl` seam, exactly
// like `oidc_desktop`'s tests fake `launchUrl`.
void main() {
  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': 'https://op.example.com',
    'authorization_endpoint': 'https://op.example.com/authorize',
    'token_endpoint': 'https://op.example.com/token',
    'end_session_endpoint': 'https://op.example.com/logout',
  });

  OidcAuthorizeRequest authRequest() => OidcAuthorizeRequest(
    clientId: 'client-1',
    // Loopback redirect on an ephemeral port (0 => any free port), as required
    // by RFC 8252 §7.3.
    redirectUri: Uri(scheme: 'http', host: '127.0.0.1', port: 0, path: '/cb'),
    responseType: const [OidcConstants_AuthorizationEndpoint_ResponseType.code],
    scope: const ['openid'],
    state: 'state-1',
  );

  group('macOS loopbackSystemBrowser navigation mode', () {
    setUp(() {
      // The mode is only honored on macOS.
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test(
      'useLoopbackSystemBrowser is true on macOS when the macos options select '
      'the loopback mode, and false for the default mode / on iOS',
      () {
        final darwin = OidcDarwin();
        const loopback = OidcPlatformSpecificOptions(
          macos: OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
          ),
        );

        expect(darwin.useLoopbackSystemBrowser(loopback), isTrue);
        // Default mode (ASWebAuthenticationSession) => false even on macOS.
        expect(
          darwin.useLoopbackSystemBrowser(const OidcPlatformSpecificOptions()),
          isFalse,
        );

        // Same loopback selection, but on iOS => ignored (false). The iOS
        // field carries the mode here to prove the platform gate, not the
        // field, is what disables it.
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(
          darwin.useLoopbackSystemBrowser(
            const OidcPlatformSpecificOptions(
              ios: OidcNativeOptionsApple(
                navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              ),
            ),
          ),
          isFalse,
        );
      },
    );

    test('getAuthorizationResponse opens the system browser, captures the '
        'loopback redirect, and returns the parsed response with the '
        'configured success page written back to the browser', () async {
      String? receivedBody;
      int? receivedStatusCode;

      final response = await OidcDarwin().getAuthorizationResponse(
        metadata,
        authRequest(),
        OidcPlatformSpecificOptions(
          macos: OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
            successfulPageResponse: '<html>done</html>',
            launchUrl: (uri) async {
              // The launched authorization URL must carry the port-rewritten
              // loopback redirect_uri.
              final redirectUriString = uri.queryParameters['redirect_uri'];
              expect(redirectUriString, isNotNull);
              final redirectUri = Uri.parse(redirectUriString!);
              expect(redirectUri.host, '127.0.0.1');
              expect(redirectUri.port, isNot(0));

              final client = HttpClient();
              try {
                final callbackUri = redirectUri.replace(
                  queryParameters: {
                    ...redirectUri.queryParameters,
                    'code': 'auth-code-123',
                    'state': uri.queryParameters['state'] ?? '',
                  },
                );
                final request = await client.getUrl(callbackUri);
                final res = await request.close();
                receivedStatusCode = res.statusCode;
                receivedBody = await res.transform(utf8.decoder).join();
              } finally {
                client.close(force: true);
              }
              return true;
            },
          ),
        ),
        const {},
      );

      expect(receivedStatusCode, HttpStatus.ok);
      expect(receivedBody, '<html>done</html>');
      expect(response, isNotNull);
      expect(response!.code, 'auth-code-123');
      expect(response.state, 'state-1');
    });

    test('a hybrid response, which arrives in the fragment, is captured '
        "through the listener's relay", () async {
      // A browser strips the fragment before requesting the loopback URL, so
      // the first request arrives with an empty query and the listener must
      // answer with its relay page. Without the relay the flow saw no `state`
      // and failed with "Couldn't resolve the response mode" (every hybrid and
      // implicit module on the macOS loopback mode, CI run 51197830938).
      String? firstPage;
      final response = await OidcDarwin().getAuthorizationResponse(
        metadata,
        OidcAuthorizeRequest(
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/cb',
          ),
          responseType: const [
            OidcConstants_AuthorizationEndpoint_ResponseType.code,
            OidcConstants_AuthorizationEndpoint_ResponseType.idToken,
          ],
          scope: const ['openid'],
          state: 'state-h',
          nonce: 'nonce-h',
        ),
        OidcPlatformSpecificOptions(
          macos: OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
            launchUrl: (uri) async {
              final redirectUri = Uri.parse(
                uri.queryParameters['redirect_uri']!,
              );
              final client = HttpClient();
              try {
                // First hop: what the browser requests, fragment stripped.
                final first = await (await client.getUrl(redirectUri)).close();
                firstPage = await first.transform(utf8.decoder).join();
                // Second hop: what the relay script requests.
                final relayed = redirectUri.replace(
                  queryParameters: {
                    'code': 'auth-code-h',
                    'id_token': 'eyJ.a.b',
                    'state': uri.queryParameters['state'] ?? '',
                    kOidcFragmentRelayMarker: '1',
                  },
                );
                await (await client.getUrl(relayed)).close();
              } finally {
                client.close(force: true);
              }
              return true;
            },
          ),
        ),
        const {},
      );

      expect(firstPage, contains(kOidcFragmentRelayMarker));
      expect(response, isNotNull);
      expect(response!.code, 'auth-code-h');
      expect(response.idToken, 'eyJ.a.b');
      expect(response.state, 'state-h');
    });

    test('getAuthorizationResponse throws an OidcException instead of '
        'hanging when the fixed loopback port is already in use', () async {
      final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blocker.close);
      final request = authRequest()
        ..redirectUri = Uri(
          scheme: 'http',
          host: '127.0.0.1',
          port: blocker.port,
          path: '/cb',
        );
      await expectLater(
        OidcDarwin()
            .getAuthorizationResponse(
              metadata,
              request,
              OidcPlatformSpecificOptions(
                macos: OidcNativeOptionsApple(
                  navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
                  launchUrl: (uri) async => true,
                ),
              ),
              const {},
            )
            .timeout(const Duration(seconds: 5)),
        throwsA(
          isA<OidcException>()
              .having((e) => e.message, 'message', contains('bind'))
              .having(
                (e) => e.internalException,
                'internalException',
                isA<SocketException>(),
              ),
        ),
      );
    });

    for (final c in [
      (host: '::1', blocker: InternetAddress.loopbackIPv6, shown: '[::1]:'),
      (
        host: '127.0.0.2',
        blocker: InternetAddress('127.0.0.2'),
        shown: '127.0.0.2:',
      ),
    ]) {
      test(
        'a bind failure for ${c.host} names that host, not 127.0.0.1',
        () async {
          final ServerSocket blocker;
          try {
            blocker = await ServerSocket.bind(c.blocker, 0, v6Only: true);
          } on SocketException {
            markTestSkipped('${c.host} is not assignable on this machine');
            return;
          }
          addTearDown(blocker.close);
          final request = authRequest()
            ..redirectUri = Uri(
              scheme: 'http',
              host: c.host,
              port: blocker.port,
              path: '/cb',
            );
          await expectLater(
            OidcDarwin()
                .getAuthorizationResponse(
                  metadata,
                  request,
                  OidcPlatformSpecificOptions(
                    macos: OidcNativeOptionsApple(
                      navigationMode:
                          OidcAppleNavigationMode.loopbackSystemBrowser,
                      launchUrl: (uri) async => true,
                    ),
                  ),
                  const {},
                )
                .timeout(const Duration(seconds: 5)),
            throwsA(
              isA<OidcException>().having(
                (e) => e.message,
                'message',
                allOf(contains(c.shown), isNot(contains('127.0.0.1'))),
              ),
            ),
          );
        },
      );
    }

    test('getAuthorizationResponse throws a timeout OidcException when no '
        'redirect arrives within flowTimeoutSeconds', () async {
      await expectLater(
        OidcDarwin().getAuthorizationResponse(
          metadata,
          authRequest(),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              flowTimeoutSeconds: 1,
              // Bypass url_launcher: pretend the browser opened but the user
              // never completes the flow.
              launchUrl: (uri) async => true,
            ),
          ),
          const {},
        ),
        throwsA(
          isA<OidcFlowTimeoutException>()
              .having((e) => e.message, 'message', contains('timed out'))
              .having((e) => e.timeout, 'timeout', const Duration(seconds: 1)),
        ),
      );
    });

    group('interactive flow ownership', () {
      OidcAuthorizeRequest fixedPortRequest(int port, String state) =>
          OidcAuthorizeRequest(
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: port,
              path: '/cb',
            ),
            responseType: const [
              OidcConstants_AuthorizationEndpoint_ResponseType.code,
            ],
            scope: const ['openid'],
            state: state,
          );

      Future<Future<OidcAuthorizeResponse?>> startPending(
        OidcDarwin darwin,
        int port,
        String state,
        String owner,
        List<Uri> launched,
      ) async {
        final f = darwin.getAuthorizationResponse(
          metadata,
          fixedPortRequest(port, state),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              launchUrl: (uri) async {
                launched.add(uri);
                return true;
              },
            ),
          ),
          OidcInteractiveFlowContext(ownerId: owner).attachTo(const {}),
        );
        unawaited(f.then<void>((_) {}, onError: (_) {}));
        final want = launched.length + 1;
        while (launched.length < want) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return f;
      }

      Future<void> redirect(Uri launchedUri, String code) async {
        final redirectUri = Uri.parse(
          launchedUri.queryParameters['redirect_uri']!,
        );
        final client = HttpClient();
        try {
          final req = await client.getUrl(
            redirectUri.replace(
              queryParameters: {
                'code': code,
                'state': launchedUri.queryParameters['state'],
              },
            ),
          );
          await (await req.close()).drain<void>();
        } finally {
          client.close(force: true);
        }
      }

      test(
        'a retry from the same manager replaces its abandoned flow',
        () async {
          final port = await freeLoopbackPort();
          final launched = <Uri>[];
          final darwin = OidcDarwin();
          final first = await startPending(darwin, port, 's1', 'm1', launched);
          final second = await startPending(darwin, port, 's2', 'm1', launched);
          expect(await first, isNull);
          await redirect(launched.last, 'code-2');
          expect((await second)!.code, 'code-2');
        },
      );

      test('cancelInteraction ends only that owner loopback flow', () async {
        final port = await freeLoopbackPort();
        final launched = <Uri>[];
        final darwin = OidcDarwin();
        final a = await startPending(darwin, port, 's1', 'm1', launched);
        final b = await startPending(darwin, port, 's2', 'm2', launched);
        await darwin.cancelInteraction('m1');
        expect(await a, isNull);
        await redirect(launched[1], 'code-b');
        expect((await b)!.code, 'code-b');
      });

      test('a stale flow that fails to launch leaves the retry that replaced '
          'it listening', () async {
        final port = await freeLoopbackPort();
        final gate = Completer<bool>();
        final launched = <Uri>[];
        final darwin = OidcDarwin();
        final options = OidcPlatformSpecificOptions(
          macos: OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
            launchUrl: (uri) {
              launched.add(uri);
              return launched.length == 1 ? gate.future : Future.value(true);
            },
          ),
        );
        Future<Object?> outcome(Future<OidcAuthorizeResponse?> f) =>
            f.then<Object?>((r) => r, onError: (Object e) => e);
        Future<void> launchedCount(int n) async {
          while (launched.length < n) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }

        final a = outcome(
          darwin.getAuthorizationResponse(
            metadata,
            fixedPortRequest(port, 's1'),
            options,
            OidcInteractiveFlowContext(ownerId: 'm1').attachTo(const {}),
          ),
        );
        await launchedCount(1);
        // The retry from the same owner replaces A, while A is still launching.
        final b = outcome(
          darwin.getAuthorizationResponse(
            metadata,
            fixedPortRequest(port, 's2'),
            options,
            OidcInteractiveFlowContext(ownerId: 'm1').attachTo(const {}),
          ),
        );
        await launchedCount(2);
        gate.complete(false);

        // A was replaced by the retry, so it ends the way a replaced flow does.
        expect(await a, isNull);
        await redirect(launched[1], 'code-b');
        expect(
          await b.timeout(const Duration(seconds: 10)),
          isA<OidcAuthorizeResponse>().having((r) => r.code, 'code', 'code-b'),
        );
      });

      group('a launch that reports false after the flow already ended', () {
        late OidcDarwin darwin;

        /// Starts a flow whose launcher waits on [gate], then reports false.
        Future<
          ({Future<Object?> outcome, List<Uri> launched, Completer<bool> gate})
        >
        startGated() async {
          final port = await freeLoopbackPort();
          final gate = Completer<bool>();
          final launched = <Uri>[];
          darwin = OidcDarwin();
          final outcome = darwin
              .getAuthorizationResponse(
                metadata,
                fixedPortRequest(port, 's1'),
                OidcPlatformSpecificOptions(
                  macos: OidcNativeOptionsApple(
                    navigationMode:
                        OidcAppleNavigationMode.loopbackSystemBrowser,
                    launchUrl: (uri) {
                      launched.add(uri);
                      return gate.future;
                    },
                  ),
                ),
                OidcInteractiveFlowContext(ownerId: 'm1').attachTo(const {}),
              )
              .then<Object?>((r) => r, onError: (Object e) => e);
          while (launched.isEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          return (outcome: outcome, launched: launched, gate: gate);
        }

        test('a redirect that arrived first is still returned', () async {
          final f = await startGated();
          await redirect(f.launched.single, 'code-early');
          // The flow has fully ended once its port can be bound again.
          final redirectPort = Uri.parse(
            f.launched.single.queryParameters['redirect_uri']!,
          ).port;
          for (;;) {
            try {
              final probe = await ServerSocket.bind(
                InternetAddress.loopbackIPv4,
                redirectPort,
              );
              await probe.close();
              break;
            } on SocketException {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          }
          f.gate.complete(false);

          expect(
            await f.outcome,
            isA<OidcAuthorizeResponse>().having(
              (r) => r.code,
              'code',
              'code-early',
            ),
          );
        });

        test('a cancel that came first still returns null', () async {
          final f = await startGated();
          await darwin.cancelInteraction('m1');
          f.gate.complete(false);

          expect(await f.outcome, isNull);
        });
      });

      test('cancelAllInteractions ends every loopback flow', () async {
        final port = await freeLoopbackPort();
        final launched = <Uri>[];
        final darwin = OidcDarwin();
        final a = await startPending(darwin, port, 's1', 'm1', launched);
        final b = await startPending(darwin, port, 's2', 'm2', launched);
        await darwin.cancelAllInteractions();
        expect(await a, isNull);
        expect(await b, isNull);
      });
    });

    test(
      'the loopback listener responds 405 with the configured mismatch body '
      'to an unsupported method, then still completes on a subsequent GET',
      () async {
        int? mismatchStatusCode;
        String? mismatchBody;

        final response = await OidcDarwin().getAuthorizationResponse(
          metadata,
          authRequest(),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              methodMismatchResponse: 'method-not-allowed-body',
              launchUrl: (uri) async {
                final redirectUri = Uri.parse(
                  uri.queryParameters['redirect_uri']!,
                );
                final client = HttpClient();
                try {
                  // First: a PUT, which the listener rejects with 405. This
                  // was a POST until the listener learned form_post delivery
                  // (OAuth 2.0 Form Post Response Mode) -- a POST is now a
                  // captured authorization response, not a mismatch, so
                  // asserting 405 for it would re-encode the very limitation
                  // that made form_post undeliverable.
                  final putRequest = await client.putUrl(redirectUri);
                  final putResponse = await putRequest.close();
                  mismatchStatusCode = putResponse.statusCode;
                  mismatchBody = await putResponse
                      .transform(utf8.decoder)
                      .join();

                  // Then: the matching GET so the flow can complete.
                  final callbackUri = redirectUri.replace(
                    queryParameters: {
                      ...redirectUri.queryParameters,
                      'code': 'auth-code-456',
                      'state': 'state-1',
                    },
                  );
                  final getRequest = await client.getUrl(callbackUri);
                  await (await getRequest.close()).drain<void>();
                } finally {
                  client.close(force: true);
                }
                return true;
              },
            ),
          ),
          const {},
        );

        expect(mismatchStatusCode, HttpStatus.methodNotAllowed);
        expect(mismatchBody, 'method-not-allowed-body');
        expect(response, isNotNull);
        expect(response!.code, 'auth-code-456');
      },
    );

    group('browser launch failure', () {
      OidcAuthorizeRequest requestOn(int port, {String host = '127.0.0.1'}) =>
          OidcAuthorizeRequest(
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: host,
              port: port,
              path: '/cb',
            ),
            responseType: const [
              OidcConstants_AuthorizationEndpoint_ResponseType.code,
            ],
            scope: const ['openid'],
            state: 'state-1',
          );

      Future<Object?> run(
        Future<bool> Function(Uri) launch,
        OidcAuthorizeRequest r,
      ) async {
        try {
          await OidcDarwin()
              .getAuthorizationResponse(
                metadata,
                r,
                OidcPlatformSpecificOptions(
                  macos: OidcNativeOptionsApple(
                    navigationMode:
                        OidcAppleNavigationMode.loopbackSystemBrowser,
                    launchUrl: launch,
                  ),
                ),
                const {},
              )
              // No flow timeout is configured: only the fix ends this early.
              .timeout(const Duration(seconds: 10));
        } on Object catch (e) {
          return e;
        }
        return null;
      }

      /// Binding throws while the listener still holds the port.
      Future<void> expectPortFree(int port) async {
        final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
        await probe.close(force: true);
      }

      tearDown(OidcLoopbackListener.cancelAll);

      test('launchUrl throwing raises OidcBrowserLaunchException with the '
          'original error and frees the port', () async {
        final port = await freeLoopbackPort();
        final original = StateError('no browser');
        final caught = await run(
          (uri) async => throw original,
          requestOn(port),
        );

        expect(
          caught,
          isA<OidcBrowserLaunchException>().having(
            (e) => e.internalException,
            'internalException',
            same(original),
          ),
        );
        await expectPortFree(port);
      });

      test(
        'launchUrl returning false throws OidcBrowserLaunchException '
        'right away, with no timeout configured, and frees the port',
        () async {
          final port = await freeLoopbackPort();
          final caught = await run((uri) async => false, requestOn(port));

          expect(
            caught,
            isA<OidcBrowserLaunchException>().having(
              (e) => e.message,
              'message',
              contains('could not be opened'),
            ),
          );
          await expectPortFree(port);
        },
      );

      test('a failed bind names the address that failed, not the redirect '
          'host', () async {
        final port = await freeLoopbackPort();
        final blocker = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        addTearDown(blocker.close);

        final caught = await run(
          (uri) async => true,
          requestOn(port, host: '::'),
        );

        expect(
          caught,
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            allOf(contains('127.0.0.1:$port'), isNot(contains('[::]'))),
          ),
        );
      });
    });

    test(
      'getEndSessionResponse runs the loopback flow and parses the state from '
      'the post-logout redirect',
      () async {
        final response = await OidcDarwin().getEndSessionResponse(
          metadata,
          OidcEndSessionRequest(
            postLogoutRedirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: 0,
              path: '/post-logout',
            ),
          ),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              launchUrl: (uri) async {
                final redirectUri = Uri.parse(
                  uri.queryParameters['post_logout_redirect_uri']!,
                );
                final client = HttpClient();
                try {
                  final callbackUri = redirectUri.replace(
                    queryParameters: {
                      ...redirectUri.queryParameters,
                      'state': 'logout-state-1',
                    },
                  );
                  final getRequest = await client.getUrl(callbackUri);
                  await (await getRequest.close()).drain<void>();
                } finally {
                  client.close(force: true);
                }
                return true;
              },
            ),
          ),
          const {},
        );

        expect(response, isNotNull);
        expect(response!.state, 'logout-state-1');
      },
    );

    test(
      'getEndSessionResponse returns null without launching a browser when the '
      'request has no postLogoutRedirectUri',
      () async {
        var launchAttempted = false;
        final response = await OidcDarwin().getEndSessionResponse(
          metadata,
          const OidcEndSessionRequest(),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              launchUrl: (uri) async {
                launchAttempted = true;
                return true;
              },
            ),
          ),
          const {},
        );

        expect(response, isNull);
        expect(launchAttempted, isFalse);
      },
    );
  });

  group('loopback routing by state', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test(
      'the flow state reaches the listener: with one flow waiting, a redirect '
      'with another state is handed to it so the caller can reject it at once',
      () async {
        final bodies = <String>[];
        Future<String> hit(Uri redirect, Map<String, String> q) async {
          final client = HttpClient();
          try {
            final req = await client.getUrl(
              redirect.replace(queryParameters: q),
            );
            return await (await req.close()).transform(utf8.decoder).join();
          } finally {
            client.close(force: true);
          }
        }

        final response = await OidcDarwin().getAuthorizationResponse(
          metadata,
          authRequest(),
          OidcPlatformSpecificOptions(
            macos: OidcNativeOptionsApple(
              navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
              successfulPageResponse: '<html>done</html>',
              launchUrl: (uri) async {
                final redirect = Uri.parse(
                  uri.queryParameters['redirect_uri']!,
                );
                bodies.add(
                  await hit(redirect, {'code': 'evil', 'state': 'other'}),
                );
                return true;
              },
            ),
          ),
          const {},
        );

        expect(bodies.single, '<html>done</html>');
        expect(response!.code, 'evil');
        expect(response.state, 'other');
      },
    );
  });

  group('responseArrivesInFragment', () {
    test('code alone stays on the query encoding', () {
      expect(
        OidcDarwin.responseArrivesInFragment({'response_type': 'code'}),
        isFalse,
      );
    });

    test('hybrid and implicit response types use the fragment encoding', () {
      for (final t in [
        'code id_token',
        'code token',
        'code id_token token',
        'id_token',
        'id_token token',
        'token',
      ]) {
        expect(
          OidcDarwin.responseArrivesInFragment({'response_type': t}),
          isTrue,
          reason: t,
        );
      }
    });

    test('an explicit response_mode overrides the default', () {
      expect(
        OidcDarwin.responseArrivesInFragment({
          'response_type': 'code id_token',
          'response_mode': 'form_post',
        }),
        isFalse,
      );
      expect(
        OidcDarwin.responseArrivesInFragment({
          'response_type': 'code',
          'response_mode': 'fragment',
        }),
        isTrue,
      );
    });

    test(
      'JARM: fragment.jwt, and jwt on a non-code type, use the fragment',
      () {
        // JARM section 2.3.4: `jwt` is the type's default encoding, so
        // `fragment.jwt` for anything but `code` and `none`.
        for (final t in ['code id_token', 'id_token', 'id_token token']) {
          for (final mode in ['jwt', 'fragment.jwt']) {
            expect(
              OidcDarwin.responseArrivesInFragment({
                'response_type': t,
                'response_mode': mode,
              }),
              isTrue,
              reason: '$t with response_mode=$mode',
            );
          }
        }
        expect(
          OidcDarwin.responseArrivesInFragment({
            'response_type': 'code',
            'response_mode': 'jwt',
          }),
          isFalse,
          reason: 'jwt on a code flow is query.jwt',
        );
      },
    );

    test('a hybrid flow with response_mode=jwt runs the relay on the macOS '
        'loopback path', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      String? firstPage;
      final darwin = OidcDarwin();
      final response = await darwin.getAuthorizationResponse(
        OidcProviderMetadata.fromJson(const {
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        }),
        OidcAuthorizeRequest(
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/cb',
          ),
          responseType: const ['code', 'id_token'],
          responseMode: 'jwt',
          scope: const ['openid'],
          state: 'state-jarm',
          nonce: 'nonce-jarm',
        ),
        OidcPlatformSpecificOptions(
          macos: OidcNativeOptionsApple(
            navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
            launchUrl: (uri) async {
              final redirectUri = Uri.parse(
                uri.queryParameters['redirect_uri']!,
              );
              final client = HttpClient();
              try {
                final first = await (await client.getUrl(redirectUri)).close();
                firstPage = await first.transform(utf8.decoder).join();
              } finally {
                client.close(force: true);
              }
              // No browser runs the relay script here; end the flow.
              await darwin.cancelAllInteractions();
              return true;
            },
          ),
        ),
        const {},
      );
      expect(firstPage, contains(kOidcFragmentRelayMarker));
      expect(response, isNull);
    });

    test('an end-session request (no response_type) has nothing to relay', () {
      expect(
        OidcDarwin.responseArrivesInFragment({
          'state': 's',
          'id_token_hint': 'x',
        }),
        isFalse,
      );
    });
  });
}
