import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

// The user finishes in the browser, so when the redirect arrives the browser
// is in front. The flow then asks the platform package to bring the app back.
// Whatever comes of that, the flow keeps its own result.

final _logger = Logger.detached('Oidc.Mock');

/// Like a platform package of somebody else that doesn't know
/// `bringAppToFront`.
class _WithoutFront extends OidcPlatform with OidcDesktop {
  _WithoutFront(this.launchUrl);

  final Future<bool> Function(Uri url) launchUrl;

  @override
  Logger get logger => _logger;

  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) => OidcPlatformSpecificOptions_Native(launchUrl: launchUrl);
}

class _WithFront extends _WithoutFront {
  _WithFront(super.launchUrl, this.toFront);

  final Future<void> Function() toFront;

  @override
  Future<void> bringAppToFront() => toFront();
}

void main() {
  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': 'https://op.example.com',
    'authorization_endpoint': 'https://op.example.com/authorize',
    'end_session_endpoint': 'https://op.example.com/logout',
  });
  final loopback = Uri.parse('http://127.0.0.1:0/cb');

  late List<String> events;
  late List<LogRecord> logs;

  setUp(() {
    events = [];
    logs = [];
    final subscription = _logger.onRecord.listen(logs.add);
    addTearDown(subscription.cancel);
  });

  /// A browser that answers at once.
  Future<bool> answer(Uri uri) async {
    final query = uri.queryParameters;
    final redirectUri = Uri.parse(
      query['redirect_uri'] ?? query['post_logout_redirect_uri']!,
    );
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        redirectUri.replace(
          queryParameters: {'code': 'c', 'state': query['state']},
        ),
      );
      await (await request.close()).drain<void>();
    } finally {
      client.close(force: true);
    }
    events.add('answer');
    return true;
  }

  Future<OidcAuthorizeResponse?> signIn(OidcDesktop oidc) =>
      oidc.getAuthorizationResponse(
        metadata,
        OidcAuthorizeRequest(
          clientId: 'client-1',
          redirectUri: loopback,
          responseType: const ['code'],
          scope: const ['openid'],
          state: 'state-1',
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      );

  Future<void> toFront() async => events.add('front');

  test('is called once, after the answer to a sign-in', () async {
    final response = await signIn(_WithFront(answer, toFront));

    expect(response!.code, 'c');
    expect(events, ['answer', 'front']);
  });

  test('is called once, after the answer to a sign-out', () async {
    final response = await _WithFront(answer, toFront).getEndSessionResponse(
      metadata,
      OidcEndSessionRequest(postLogoutRedirectUri: loopback, state: 'st'),
      const OidcPlatformSpecificOptions(),
      const {},
    );

    expect(response!.state, 'st');
    expect(events, ['answer', 'front']);
  });

  test('is not called for a cancelled sign-in', () async {
    late final _WithFront oidc;
    oidc = _WithFront((uri) async {
      await oidc.cancelAllInteractions();
      return true;
    }, toFront);

    expect(await signIn(oidc), isNull);
    expect(events, isEmpty);
  });

  test('is not called when the browser could not be opened', () async {
    await expectLater(
      signIn(_WithFront((uri) async => false, toFront)),
      throwsA(isA<OidcBrowserLaunchException>()),
    );
    expect(events, isEmpty);
  });

  for (final (how, fail) in <(String, Future<void> Function())>[
    ('at once', () => throw StateError('no window')),
    ('later', () async => throw StateError('no window')),
  ]) {
    test('an error it throws $how is logged and the sign-in works', () async {
      final response = await signIn(_WithFront(answer, fail));
      await pumpEventQueue();

      expect(response!.code, 'c');
      expect(
        logs.map((r) => r.message),
        contains(
          'Could not bring the app to the front after the authorization '
          'request.',
        ),
      );
    });
  }

  test('the sign-in does not wait for a call that never returns', () async {
    final response = await signIn(
      _WithFront(answer, () => Completer<void>().future),
    ).timeout(const Duration(seconds: 10));

    expect(response!.code, 'c');
  });

  test('a platform package without it signs in as before', () async {
    final response = await signIn(_WithoutFront(answer));
    await pumpEventQueue();

    expect(response!.code, 'c');
    expect(logs.where((r) => r.level >= Level.INFO), isEmpty);
  });
}
