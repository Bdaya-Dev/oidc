@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// No log record or diagnostic may carry a value that completes, replays or
/// correlates a sign-in or a sign-out.
const _state = 'secret-state-1b7d';
const _endState = 'secret-end-state-93ac';
const _nonce = 'secret-nonce-52fe';
const _code = 'secret-code-0d44';
const _loginHint = 'secret-hint-bob@example.com';
const _idToken = 'secret-id-token-e81a';
const _sid = 'secret-sid-6c29';

const List<String> _secrets = [
  _state,
  _endState,
  _nonce,
  _code,
  _loginHint,
  'secret-hint-bob%40example.com',
  _idToken,
  _sid,
];

web.HTMLIFrameElement _frame({String? src}) {
  final frame = web.document.createElement('iframe') as web.HTMLIFrameElement
    ..style.visibility = 'hidden';
  if (src != null) {
    frame.src = src;
  }
  web.document.body!.append(frame);
  // `remove` is an external interop member and can't be torn off.
  // ignore: unnecessary_lambdas
  addTearDown(() => frame.remove());
  return frame;
}

void main() {
  const core = OidcWebCore();
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> subscription;
  late Level previousLevel;

  setUp(() {
    records = [];
    previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen(records.add);
  });

  tearDown(() async {
    await subscription.cancel();
    Logger.root.level = previousLevel;
  });

  void expectNoSecrets() {
    for (final record in records) {
      final text = '${record.message}\n${record.error}\n${record.object}';
      for (final secret in _secrets) {
        expect(
          text,
          isNot(contains(secret)),
          reason: '${record.level.name} ${record.loggerName} leaked $secret',
        );
      }
    }
  }

  Iterable<String> messages() => records.map((e) => e.message);

  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': 'https://op.example.com',
    'authorization_endpoint': 'https://op.example.com/authorize',
    'end_session_endpoint': 'https://op.example.com/logout',
  });

  /// Runs [flow] in a prepared window and answers it with [response].
  Future<T?> answer<T>(
    String channel,
    String response,
    Future<T?> Function(
      OidcPlatformSpecificOptions_Web options,
      Map<String, dynamic> preparation,
    )
    flow,
  ) async {
    final window = _frame().contentWindow!;
    final sender = web.BroadcastChannel(channel);
    // Interop members cannot be torn off.
    // ignore: unnecessary_lambdas
    addTearDown(() => sender.close());
    final future = flow(
      OidcPlatformSpecificOptions_Web(broadcastChannel: channel),
      {'web_window': window},
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    sender.postMessage(response.toJS);
    return future.timeout(const Duration(seconds: 10));
  }

  test('a sign-in logs the endpoint without its query', () async {
    final result = await answer(
      'redaction-sign-in',
      'https://app.example.com/cb?state=$_state&code=$_code',
      (options, preparation) => core.getAuthorizationResponse(
        metadata,
        OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: 'client-1',
          redirectUri: Uri.parse('https://app.example.com/cb'),
          scope: const ['openid'],
          state: _state,
          nonce: _nonce,
          loginHint: _loginHint,
          idTokenHint: _idToken,
        ),
        options,
        preparation,
      ),
    );

    expect(result?.code, _code);
    expect(
      messages(),
      contains(
        allOf(
          contains('sign-in'),
          endsWith('https://op.example.com/authorize'),
        ),
      ),
    );
    expectNoSecrets();
  });

  test('a sign-out logs the endpoint without its query', () async {
    final result = await answer(
      'redaction-sign-out',
      'https://app.example.com/out?state=$_endState',
      (options, preparation) => core.getEndSessionResponse(
        metadata,
        OidcEndSessionRequest(
          idTokenHint: _idToken,
          logoutHint: _loginHint,
          state: _endState,
          postLogoutRedirectUri: Uri.parse('https://app.example.com/out'),
        ),
        options,
        preparation,
      ),
    );

    expect(result?.state, _endState);
    expect(
      messages(),
      contains(
        allOf(contains('sign-out'), endsWith('https://op.example.com/logout')),
      ),
    );
    expectNoSecrets();
  });

  test('the front-channel logout listener logs no message data', () async {
    Future<void> deliver(String channel, Uri listenOn) async {
      final sender = web.BroadcastChannel(channel);
      // Interop members cannot be torn off.
      // ignore: unnecessary_lambdas
      addTearDown(() => sender.close());
      final sub = core
          .listenToFrontChannelLogoutRequests(
            listenOn,
            OidcFrontChannelRequestListeningOptions_Web(
              broadcastChannel: channel,
            ),
          )
          .listen((_) {});
      addTearDown(sub.cancel);
      sender
        // Not a string.
        ..postMessage([_sid.toJS].toJS)
        // Not a Uri.
        ..postMessage(':::sid=$_sid'.toJS)
        // Another path, another query, and a match.
        ..postMessage('https://app.example.com/other?sid=$_sid'.toJS)
        ..postMessage('https://app.example.com/fc?x=2&sid=$_sid'.toJS)
        ..postMessage(
          'https://app.example.com/fc'
                  '?x=1&requestType=front-channel-logout&sid=$_sid'
              .toJS,
        );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    await deliver(
      'redaction-fc-plain',
      Uri.parse('https://app.example.com/fc'),
    );
    await deliver(
      'redaction-fc-query',
      Uri.parse('https://app.example.com/fc?x=1'),
    );

    for (final fragment in [
      'Received non-string data',
      'Failed to parse data',
      'different path segment',
      'different query segment',
      'no requestType=front-channel-logout',
      'successfully matched data',
    ]) {
      expect(messages(), contains(contains(fragment)));
    }
    expectNoSecrets();
  });

  test('an unknown session iframe message is not logged', () async {
    final results = <OidcMonitorSessionResult>[];
    final sub = core
        .monitorSessionStatus(
          checkSessionIframe: Uri.base.resolve(
            'fixtures/session_iframe_echo.html',
          ),
          request: const OidcMonitorSessionStatusRequest(
            clientId: 'client-1',
            sessionState: 'sess-1',
            interval: Duration(seconds: 30),
          ),
        )
        .listen(results.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(const Duration(seconds: 2));

    final iframe =
        web.document.querySelector('iframe[id^="oidc-session-management"]')!
            as web.HTMLIFrameElement;
    iframe.contentWindow!.postMessage(
      'reply:$_sid'.toJS,
      web.window.location.origin.toJS,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(messages(), contains(contains('unknown iframe message')));
    expectNoSecrets();
  });

  test('a same-origin auth window is described without its query', () async {
    final frame = _frame(
      src: 'fixtures/session_iframe_echo.html?code=$_code#state=$_state',
    );
    await frame.onLoad.first;

    final description = OidcWebCore.describeAuthWindow(frame.contentWindow!);

    expect(description, contains('session_iframe_echo'));
    expect(description, isNot(contains(_code)));
    expect(description, isNot(contains(_state)));
  });
}
