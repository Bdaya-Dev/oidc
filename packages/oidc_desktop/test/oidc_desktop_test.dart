// ignore_for_file: prefer_const_constructors

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/src/logger.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:oidc_test_support/oidc_test_support.dart';

class MockDesktopImpl extends OidcPlatform with OidcDesktop {
  MockDesktopImpl({
    this.successfulPageResponse,
    this.methodMismatchResponse,
    this.notFoundResponse,
    this.flowTimeoutSeconds,
    this.launchUrl,
  });

  final String? successfulPageResponse;
  final String? methodMismatchResponse;
  final String? notFoundResponse;
  final int? flowTimeoutSeconds;
  final Future<bool> Function(Uri url)? launchUrl;

  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) {
    return OidcPlatformSpecificOptions_Native(
      successfulPageResponse: successfulPageResponse,
      methodMismatchResponse: methodMismatchResponse,
      notFoundResponse: notFoundResponse,
      flowTimeoutSeconds: flowTimeoutSeconds,
      launchUrl: launchUrl,
    );
  }

  @override
  Logger get logger => Logger('Oidc.Mock');
}

final successfulPageResponseValues = [null, 'a'];
final methodMismatchResponseValues = [null, 'b'];
final notFoundResponseValues = [null, 'c'];
void main() {
  group('OidcDesktop', () {
    for (final successfulPageResponse in successfulPageResponseValues) {
      group('(successfulPageResponse: $successfulPageResponse)', () {
        for (final methodMismatchResponse in methodMismatchResponseValues) {
          group('(methodMismatchResponse: $methodMismatchResponse)', () {
            for (final notFoundResponse in notFoundResponseValues) {
              group('(notFoundResponse: $notFoundResponse)', () {
                final oidc = MockDesktopImpl(
                  methodMismatchResponse: methodMismatchResponse,
                  notFoundResponse: notFoundResponse,
                  successfulPageResponse: successfulPageResponse,
                );
                test('can be instantiated', () {
                  expect(oidc, isNotNull);
                });
                test('getAuthorizationResponse', () {
                  // oidc.getAuthorizationResponse(
                  //   metadata,
                  //   request,
                  //   options,
                  // );
                });
              });
            }
          });
        }
      });
    }

    test(
      'getAuthorizationResponse throws a timeout OidcException when no '
      'redirect arrives within flowTimeoutSeconds',
      () async {
        final oidc = MockDesktopImpl(
          flowTimeoutSeconds: 1,
          // Bypass url_launcher so no real browser opens.
          launchUrl: (uri) async => true,
        );
        final metadata = OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        });
        final request = OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          // Loopback redirect on an ephemeral port (0 => any free port).
          redirectUri: Uri(scheme: 'http', host: '127.0.0.1', port: 0),
          scope: const ['openid'],
        );

        await expectLater(
          oidc.getAuthorizationResponse(
            metadata,
            request,
            const OidcPlatformSpecificOptions(),
            const {},
          ),
          throwsA(
            isA<OidcFlowTimeoutException>()
                .having((e) => e.message, 'message', contains('timed out'))
                .having((e) => e.timeout, 'timeout', const Duration(seconds: 1))
                .having((e) => e.code, 'code', 'flow_timeout'),
          ),
        );
      },
    );

    group('interactive flow ownership', () {
      final metadata = OidcProviderMetadata.fromJson({
        'issuer': 'https://op.example.com',
        'authorization_endpoint': 'https://op.example.com/authorize',
      });

      OidcAuthorizeRequest request(int port, String state) =>
          OidcAuthorizeRequest(
            responseType: const ['code'],
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: port,
              path: '/cb',
            ),
            scope: const ['openid'],
            state: state,
          );

      Map<String, dynamic> prep(String owner) =>
          OidcInteractiveFlowContext(ownerId: owner).attachTo(const {});

      /// Starts a flow whose browser never answers; resolves once the
      /// listener is bound and the url was "launched".
      Future<Future<OidcAuthorizeResponse?>> startPending(
        MockDesktopImpl oidc,
        int port,
        String state,
        String? owner,
        List<Uri> launched,
      ) async {
        final f = oidc.getAuthorizationResponse(
          metadata,
          request(port, state),
          const OidcPlatformSpecificOptions(),
          owner == null ? const {} : prep(owner),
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

      MockDesktopImpl recording(List<Uri> launched) => MockDesktopImpl(
            launchUrl: (uri) async {
              launched.add(uri);
              return true;
            },
          );

      test(
        'a retry from the same manager replaces its abandoned flow',
        () async {
          final port = await freeLoopbackPort();
          final launched = <Uri>[];
          final oidc = recording(launched);
          final first = await startPending(oidc, port, 's1', 'm1', launched);
          final second = await startPending(oidc, port, 's2', 'm1', launched);
          expect(await first, isNull);
          await redirect(launched.last, 'code-2');
          expect((await second)!.code, 'code-2');
        },
      );

      test(
          'on port 0 a retry from the same manager replaces its abandoned '
          'flow and frees its listener', () async {
        final launched = <Uri>[];
        final oidc = recording(launched);
        final first = await startPending(oidc, 0, 's1', 'm1', launched);
        final firstPort = Uri.parse(
          launched.first.queryParameters['redirect_uri']!,
        ).port;
        final second = await startPending(oidc, 0, 's2', 'm1', launched);
        expect(await first, isNull);
        // The abandoned flow's listener is gone.
        await expectLater(
          Socket.connect(InternetAddress.loopbackIPv4, firstPort),
          throwsA(isA<SocketException>()),
        );
        await redirect(launched.last, 'code-2');
        expect((await second)!.code, 'code-2');
      });

      test('on port 0 cancelInteraction ends only that owner flow', () async {
        final launched = <Uri>[];
        final oidc = recording(launched);
        final a = await startPending(oidc, 0, 's1', 'm1', launched);
        final b = await startPending(oidc, 0, 's2', 'm2', launched);
        await oidc.cancelInteraction('m1');
        expect(await a, isNull);
        await redirect(launched[1], 'code-b');
        expect((await b)!.code, 'code-b');
      });

      test('different managers on one port both complete', () async {
        final port = await freeLoopbackPort();
        final launched = <Uri>[];
        final oidc = recording(launched);
        final a = await startPending(oidc, port, 's1', 'm1', launched);
        final b = await startPending(oidc, port, 's2', 'm2', launched);
        await redirect(launched[1], 'code-b');
        await redirect(launched[0], 'code-a');
        expect((await a)!.code, 'code-a');
        expect((await b)!.code, 'code-b');
      });

      test('cancelInteraction ends only that owner flow with null', () async {
        final port = await freeLoopbackPort();
        final launched = <Uri>[];
        final oidc = recording(launched);
        final a = await startPending(oidc, port, 's1', 'm1', launched);
        final b = await startPending(oidc, port, 's2', 'm2', launched);
        await oidc.cancelInteraction('m1');
        expect(await a, isNull);
        await redirect(launched[1], 'code-b');
        expect((await b)!.code, 'code-b');
      });

      test(
          'a stale flow that fails to launch leaves the retry that replaced '
          'it listening', () async {
        final port = await freeLoopbackPort();
        final gate = Completer<bool>();
        final launched = <Uri>[];
        final oidc = MockDesktopImpl(
          launchUrl: (uri) {
            launched.add(uri);
            return launched.length == 1 ? gate.future : Future.value(true);
          },
        );
        Future<Object?> outcome(Future<OidcAuthorizeResponse?> f) =>
            f.then<Object?>((r) => r, onError: (Object e) => e);
        Future<void> launchedCount(int n) async {
          while (launched.length < n) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }

        final a = outcome(
          oidc.getAuthorizationResponse(
            metadata,
            request(port, 's1'),
            const OidcPlatformSpecificOptions(),
            prep('m1'),
          ),
        );
        await launchedCount(1);
        // The retry from the same owner replaces A, while A is still launching.
        final b = outcome(
          oidc.getAuthorizationResponse(
            metadata,
            request(port, 's2'),
            const OidcPlatformSpecificOptions(),
            prep('m1'),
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
        late MockDesktopImpl oidc;

        /// Starts a flow whose launcher waits on [gate], then reports false.
        Future<
            ({
              Future<Object?> outcome,
              List<Uri> launched,
              Completer<bool> gate,
            })> startGated() async {
          final port = await freeLoopbackPort();
          final gate = Completer<bool>();
          final launched = <Uri>[];
          oidc = MockDesktopImpl(
            launchUrl: (uri) {
              launched.add(uri);
              return gate.future;
            },
          );
          final outcome = oidc
              .getAuthorizationResponse(
                metadata,
                request(port, 's1'),
                const OidcPlatformSpecificOptions(),
                prep('m1'),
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
          await oidc.cancelInteraction('m1');
          f.gate.complete(false);

          expect(await f.outcome, isNull);
        });
      });

      test('cancelAllInteractions ends every flow and frees the port',
          () async {
        final port = await freeLoopbackPort();
        final launched = <Uri>[];
        final oidc = recording(launched);
        final a = await startPending(oidc, port, 's1', 'm1', launched);
        final b = await startPending(oidc, port, 's2', null, launched);
        await oidc.cancelAllInteractions();
        expect(await a, isNull);
        expect(await b, isNull);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
        await s.close();
      });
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
          final oidc = MockDesktopImpl(launchUrl: (uri) async => true);
          final metadata = OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
            'authorization_endpoint': 'https://op.example.com/authorize',
          });
          final request = OidcAuthorizeRequest(
            responseType: const ['code'],
            clientId: 'client-1',
            redirectUri: Uri(scheme: 'http', host: c.host, port: blocker.port),
            scope: const ['openid'],
          );
          await expectLater(
            oidc.getAuthorizationResponse(
              metadata,
              request,
              const OidcPlatformSpecificOptions(),
              const {},
            ).timeout(const Duration(seconds: 5)),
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

    test(
      'getAuthorizationResponse throws an OidcException instead of hanging '
      'when the fixed loopback port is already in use',
      () async {
        final blocker = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(blocker.close);
        final oidc = MockDesktopImpl(launchUrl: (uri) async => true);
        final metadata = OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        });
        final request = OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: blocker.port,
          ),
          scope: const ['openid'],
        );

        await expectLater(
          oidc.getAuthorizationResponse(
            metadata,
            request,
            const OidcPlatformSpecificOptions(),
            const {},
          ).timeout(const Duration(seconds: 5)),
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
      },
    );

    test(
      'getAuthorizationResponse completes successfully when the loopback '
      'listener receives a matching GET redirect, and returns the '
      'configured successful page body to the caller',
      () async {
        String? receivedBody;
        int? receivedStatusCode;

        final oidc = MockDesktopImpl(
          successfulPageResponse: '<html>done</html>',
          launchUrl: (uri) async {
            final redirectUriString = uri.queryParameters['redirect_uri'];
            expect(redirectUriString, isNotNull);
            final redirectUri = Uri.parse(redirectUriString!);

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
              final response = await request.close();
              receivedStatusCode = response.statusCode;
              receivedBody = await response.transform(utf8.decoder).join();
            } finally {
              client.close(force: true);
            }
            return true;
          },
        );

        final metadata = OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        });
        final request = OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/callback',
          ),
          scope: const ['openid'],
        );

        final response = await oidc.getAuthorizationResponse(
          metadata,
          request,
          const OidcPlatformSpecificOptions(),
          const {},
        );

        expect(receivedStatusCode, HttpStatus.ok);
        expect(receivedBody, '<html>done</html>');
        expect(response, isNotNull);
        expect(response!.code, 'auth-code-123');
      },
    );

    test(
      'a hybrid flow with response_mode=jwt runs the fragment relay, so the '
      'JARM response is not lost on the first request',
      () async {
        // JARM `jwt` on a non-code type means `fragment.jwt`: the `response`
        // JWT arrives in the fragment, which the browser never sends. Without
        // the relay the listener completed on the first request, which
        // carried nothing at all.
        String? firstPage;
        late final MockDesktopImpl oidc;
        oidc = MockDesktopImpl(
          launchUrl: (uri) async {
            final redirectUri = Uri.parse(uri.queryParameters['redirect_uri']!);
            final client = HttpClient();
            try {
              final first = await (await client.getUrl(redirectUri)).close();
              firstPage = await first.transform(utf8.decoder).join();
            } finally {
              client.close(force: true);
            }
            // No browser runs the relay script here; end the flow.
            await oidc.cancelAllInteractions();
            return true;
          },
        );

        final response = await oidc.getAuthorizationResponse(
          OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
            'authorization_endpoint': 'https://op.example.com/authorize',
          }),
          OidcAuthorizeRequest(
            responseType: const ['code', 'id_token'],
            responseMode: 'jwt',
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: 0,
              path: '/callback',
            ),
            scope: const ['openid'],
            state: 'state-jarm',
            nonce: 'nonce-jarm',
          ),
          const OidcPlatformSpecificOptions(),
          const {},
        );

        expect(firstPage, contains(kOidcFragmentRelayMarker));
        expect(response, isNull);
      },
    );

    test(
      'the loopback listener responds 405 with the configured mismatch '
      'body to an unsupported method, then still completes the flow on a '
      'subsequent matching GET',
      () async {
        int? mismatchStatusCode;
        String? mismatchBody;

        final oidc = MockDesktopImpl(
          methodMismatchResponse: 'method-not-allowed-body',
          launchUrl: (uri) async {
            final redirectUri = Uri.parse(uri.queryParameters['redirect_uri']!);
            final client = HttpClient();
            try {
              // First: send a PUT, which the listener should reject. This
              // used to be a POST, but POST is how a form_post authorization
              // response is delivered -- asserting a 405 for it encoded the
              // very limitation that made response_mode=form_post unusable on
              // desktop. PUT is genuinely unsupported, so it still 405s.
              final putRequest = await client.putUrl(redirectUri);
              final putResponse = await putRequest.close();
              mismatchStatusCode = putResponse.statusCode;
              mismatchBody = await putResponse.transform(utf8.decoder).join();

              // Then: send the matching GET so the flow can complete.
              final callbackUri = redirectUri.replace(
                queryParameters: {
                  ...redirectUri.queryParameters,
                  'code': 'auth-code-456',
                  'state': '',
                },
              );
              final getRequest = await client.getUrl(callbackUri);
              await (await getRequest.close()).drain<void>();
            } finally {
              client.close(force: true);
            }
            return true;
          },
        );

        final metadata = OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        });
        final request = OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/callback',
          ),
          scope: const ['openid'],
        );

        final response = await oidc.getAuthorizationResponse(
          metadata,
          request,
          const OidcPlatformSpecificOptions(),
          const {},
        );

        expect(mismatchStatusCode, HttpStatus.methodNotAllowed);
        expect(mismatchBody, 'method-not-allowed-body');
        expect(response, isNotNull);
        expect(response!.code, 'auth-code-456');
      },
    );

    test(
      'the loopback listener responds 404 with the configured not-found '
      'body when the request path does not match the redirect path, then '
      'still completes the flow on a subsequent matching GET',
      () async {
        int? notFoundStatusCode;
        String? notFoundBody;

        final oidc = MockDesktopImpl(
          notFoundResponse: 'not-found-body',
          launchUrl: (uri) async {
            final redirectUri = Uri.parse(uri.queryParameters['redirect_uri']!);
            final client = HttpClient();
            try {
              // First: hit a path that does not match the configured one.
              final wrongPathUri = redirectUri.replace(path: '/wrong-path');
              final wrongRequest = await client.getUrl(wrongPathUri);
              final wrongResponse = await wrongRequest.close();
              notFoundStatusCode = wrongResponse.statusCode;
              notFoundBody = await wrongResponse.transform(utf8.decoder).join();

              // Then: send the matching GET so the flow can complete.
              final callbackUri = redirectUri.replace(
                queryParameters: {
                  ...redirectUri.queryParameters,
                  'code': 'auth-code-789',
                  'state': '',
                },
              );
              final getRequest = await client.getUrl(callbackUri);
              await (await getRequest.close()).drain<void>();
            } finally {
              client.close(force: true);
            }
            return true;
          },
        );

        final metadata = OidcProviderMetadata.fromJson({
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        });
        final request = OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: 0,
            path: '/callback',
          ),
          scope: const ['openid'],
        );

        final response = await oidc.getAuthorizationResponse(
          metadata,
          request,
          const OidcPlatformSpecificOptions(),
          const {},
        );

        expect(notFoundStatusCode, HttpStatus.notFound);
        expect(notFoundBody, 'not-found-body');
        expect(response, isNotNull);
        expect(response!.code, 'auth-code-789');
      },
    );

    group('browser launch failure', () {
      final metadata = OidcProviderMetadata.fromJson({
        'issuer': 'https://op.example.com',
        'authorization_endpoint': 'https://op.example.com/authorize',
      });

      OidcAuthorizeRequest requestOn(int port, {String host = '127.0.0.1'}) =>
          OidcAuthorizeRequest(
            responseType: const ['code'],
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: host,
              port: port,
              path: '/callback',
            ),
            scope: const ['openid'],
            state: 's',
          );

      Future<Object?> run(MockDesktopImpl oidc, OidcAuthorizeRequest r) async {
        try {
          await oidc.getAuthorizationResponse(
            metadata,
            r,
            const OidcPlatformSpecificOptions(),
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

      test(
          'launchUrl throwing raises OidcBrowserLaunchException with the '
          'original error and frees the port', () async {
        final port = await freeLoopbackPort();
        final original = StateError('no browser');
        final caught = await run(
          MockDesktopImpl(launchUrl: (uri) async => throw original),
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
        final caught = await run(
          MockDesktopImpl(launchUrl: (uri) async => false),
          requestOn(port),
        );

        expect(
          caught,
          isA<OidcBrowserLaunchException>().having(
            (e) => e.message,
            'message',
            contains('could not be opened'),
          ),
        );
        await expectPortFree(port);
      });

      test(
          'a failed bind names the address that failed, not the redirect '
          'host', () async {
        final port = await freeLoopbackPort();
        final blocker = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        addTearDown(blocker.close);

        final caught = await run(
          MockDesktopImpl(launchUrl: (uri) async => true),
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

    group('launchAuthUrl fallback to package:url_launcher', () {
      // `platformOpts.launchUrl` overrides the launch mechanism entirely
      // (already covered above). When no override is configured, the mixin
      // falls back to the real `canLaunchUrl`/`launchUrl` free functions,
      // which delegate to `UrlLauncherPlatform.instance` (a method-channel
      // implementation by default). We drive that fallback branch by
      // mocking the platform's own method channel directly, without
      // depending on `url_launcher_platform_interface`.
      const channel = MethodChannel('plugins.flutter.io/url_launcher');

      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
        // `ensureInitialized` installs an `HttpOverrides` that fakes every
        // `HttpClient` request (returning 400 without touching the
        // network). We only need the binding for
        // `TestDefaultBinaryMessengerBinding`, not for HTTP faking -- other
        // tests in this file spin up a real loopback HttpServer/HttpClient
        // pair and would hang/fail if that override stayed active.
        HttpOverrides.global = null;
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      test(
        'warns (but still attempts to launch) when canLaunchUrl reports '
        'false, and returns false when the launch itself also fails',
        () async {
          final calledMethods = <String>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            calledMethods.add(call.method);
            if (call.method == 'canLaunch') {
              return false;
            }
            if (call.method == 'launch') {
              return false;
            }
            return null;
          });

          final oidc = MockDesktopImpl();
          final result = await oidc.launchAuthUrl(
            Uri.parse('https://op.example.com/authorize'),
            logRequestDesc: 'authorization',
            platformOpts: oidc.getNativeOptions(
              const OidcPlatformSpecificOptions(),
            ),
          );

          expect(result, isFalse);
          expect(calledMethods, containsAll(<String>['canLaunch', 'launch']));
        },
      );

      test(
        'returns true when canLaunchUrl and launchUrl both report success',
        () async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'canLaunch') {
              return true;
            }
            if (call.method == 'launch') {
              return true;
            }
            return null;
          });

          final oidc = MockDesktopImpl();
          final result = await oidc.launchAuthUrl(
            Uri.parse('https://op.example.com/authorize'),
            logRequestDesc: 'authorization',
            platformOpts: oidc.getNativeOptions(
              const OidcPlatformSpecificOptions(),
            ),
          );

          expect(result, isTrue);
        },
      );
    });

    group('getEndSessionResponse', () {
      test(
        'throws an OidcException when the discovery document has no '
        'end_session_endpoint',
        () async {
          final oidc = MockDesktopImpl();
          final metadata = OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
          });
          const request = OidcEndSessionRequest();

          await expectLater(
            oidc.getEndSessionResponse(
              metadata,
              request,
              const OidcPlatformSpecificOptions(),
              const {},
            ),
            throwsA(isA<OidcException>()),
          );
        },
      );

      test(
        'returns null without starting a listener when the request has no '
        'postLogoutRedirectUri',
        () async {
          var launchAttempted = false;
          final oidc = MockDesktopImpl(
            launchUrl: (uri) async {
              launchAttempted = true;
              return true;
            },
          );
          final metadata = OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
            'end_session_endpoint': 'https://op.example.com/end-session',
          });
          const request = OidcEndSessionRequest();

          final response = await oidc.getEndSessionResponse(
            metadata,
            request,
            const OidcPlatformSpecificOptions(),
            const {},
          );

          expect(response, isNull);
          expect(launchAttempted, isFalse);
        },
      );

      test(
        'completes the flow and parses the state query parameter from the '
        'loopback redirect',
        () async {
          final oidc = MockDesktopImpl(
            launchUrl: (uri) async {
              final redirectUri =
                  Uri.parse(uri.queryParameters['post_logout_redirect_uri']!);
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
          );

          final metadata = OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
            'end_session_endpoint': 'https://op.example.com/end-session',
          });
          final request = OidcEndSessionRequest(
            postLogoutRedirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: 0,
              path: '/post-logout',
            ),
          );

          final response = await oidc.getEndSessionResponse(
            metadata,
            request,
            const OidcPlatformSpecificOptions(),
            const {},
          );

          expect(response, isNotNull);
          expect(response!.state, 'logout-state-1');
        },
      );
    });
  });

  group('loopback routing by state', () {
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

        final oidc = MockDesktopImpl(
          successfulPageResponse: '<html>done</html>',
          launchUrl: (uri) async {
            final redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
            expect(uri.queryParameters['state'], 'desk-state');
            bodies.add(await hit(redirect, {'code': 'evil', 'state': 'other'}));
            return true;
          },
        );
        final response = await oidc.getAuthorizationResponse(
          OidcProviderMetadata.fromJson({
            'issuer': 'https://op.example.com',
            'authorization_endpoint': 'https://op.example.com/authorize',
          }),
          OidcAuthorizeRequest(
            responseType: const ['code'],
            clientId: 'client-1',
            redirectUri: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: 0,
              path: '/callback',
            ),
            scope: const ['openid'],
            state: 'desk-state',
          ),
          const OidcPlatformSpecificOptions(),
          const {},
        );

        expect(bodies.single, '<html>done</html>');
        // The foreign state is returned as is; the manager rejects it with
        // "Didn't receive correct state value".
        expect(response!.code, 'evil');
        expect(response.state, 'other');
      },
    );
  });
}
