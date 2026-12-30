@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// How a running app gets the answer of a popup or new-tab sign-in, and what is
// left of it. The redirect page sends the answer to the app and stores it too.
// The app may see the window close first, and get the message or the stored
// answer first.
//
// A frame stands in for the window: it closes when it is removed, and no
// browser blocks it.

const _issuer = 'https://op.example.com';
const _channel = OidcPlatformSpecificOptions_Web.defaultBroadcastChannel;
const _browserTimerLimit = Duration(milliseconds: 0x7fffffff);

/// Longer than a browser timer can hold.
const _days45 = Duration(days: 45);

/// Long enough for the app to have seen the window open.
const _seenOpen = Duration(milliseconds: 400);

final JsonWebKey _key = JsonWebKey.fromJson(const {
  'kty': 'oct',
  'alg': 'HS256',
  'kid': 'k1',
  'k': 'dGVzdHMtb25seS1rZXktdGhhdC1wcm90ZWN0cy1ub3RoaW5nLTEyMw',
})!;

Uri get _signInPage => Uri.base.resolve('fixtures/session_iframe_echo.html');

web.HTMLIFrameElement _openFrame() {
  final frame = web.document.createElement('iframe') as web.HTMLIFrameElement;
  web.document.body!.append(frame);
  // `remove` is an external interop member and can't be torn off.
  // ignore: unnecessary_lambdas
  addTearDown(() => frame.remove());
  return frame;
}

OidcProviderMetadata _metadata() => OidcProviderMetadata.fromJson({
  'issuer': _issuer,
  'authorization_endpoint': '$_signInPage',
  'end_session_endpoint': '$_signInPage',
  'token_endpoint': '$_issuer/token',
  'id_token_signing_alg_values_supported': ['HS256'],
});

/// Shows an app only the requests of this file, without the stored list of keys.
///
/// The test files run at the same time and share the browser's storage and that
/// list. An app that starts removes the requests it can't read, and other files
/// keep such ones there: sign-in requests, and the logout request, which has one
/// place for all of them (`logout_request_redirect_test.dart`).
class _OwnRequestsStore implements OidcStore {
  static final _own = <String>{};

  final _store = const OidcWebStore();

  @override
  Future<void> init() => _store.init();

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async => switch (namespace) {
    OidcStoreNamespace.state ||
    OidcStoreNamespace.stateResponse => (await _store.getMany(
      namespace,
      keys: _own,
      managerId: managerId,
    )).keys.toSet(),
    _ => await _store.getAllKeys(namespace, managerId: managerId),
  };

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async => namespace == OidcStoreNamespace.request
      ? {}
      : await _store.getMany(namespace, keys: keys, managerId: managerId);

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) {
    if (namespace == OidcStoreNamespace.state) {
      _own.addAll(values.keys);
    }
    return _store.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => _store.removeMany(namespace, keys: keys, managerId: managerId);
}

class _App extends OidcUserManagerWeb {
  _App({
    int? flowTimeoutSeconds,
    bool closedWindowEndsFlow = false,
    String? Function()? nonce,
  }) : super(
         discoveryDocument: _metadata(),
         clientCredentials: const OidcClientAuthentication.none(
           clientId: 'client-1',
         ),
         store: _OwnRequestsStore(),
         keyStore: JsonWebKeyStore()..addKey(_key),
         settings: OidcUserManagerSettings(
           redirectUri: Uri.base.resolve('redirect.html'),
           postLogoutRedirectUri: Uri.base.resolve('redirect.html'),
           userInfoSettings: const OidcUserInfoSettings(
             sendUserInfoRequest: false,
           ),
           options: OidcPlatformSpecificOptions(
             web: OidcPlatformSpecificOptions_Web(
               flowTimeoutSeconds: flowTimeoutSeconds,
               closedWindowEndsFlow: closedWindowEndsFlow,
             ),
           ),
         ),
         httpClient: MockClient((request) async {
           final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
           return http.Response(
             jsonEncode({
               'access_token': 'at',
               'token_type': 'Bearer',
               'expires_in': 3600,
               'id_token':
                   (JsonWebSignatureBuilder()
                         ..jsonContent = {
                           'iss': _issuer,
                           'sub': 'user-1',
                           'aud': 'client-1',
                           'iat': now,
                           'exp': now + 3600,
                           'nonce': nonce?.call(),
                         }
                         ..addRecipient(_key, algorithm: 'HS256'))
                       .build()
                       .toCompactSerialization(),
             }),
             200,
             headers: const {'content-type': 'application/json'},
           );
         }),
       );

  /// The test files share one storage, so this one keeps its session apart.
  @override
  // ignore: overridden_fields
  final String? id = 'sign-in-return';

  web.HTMLIFrameElement _frame = _openFrame();
  Completer<OidcAuthorizeRequest> _request = Completer();
  final _logoutRequest = Completer<OidcEndSessionRequest>();

  /// Lets another sign-in or a logout have a window of its own.
  void prepareAnotherWindow() {
    _frame = _openFrame();
    _request = Completer();
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => {'web_window': _frame.contentWindow};

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    _request.complete(request);
    return super.getAuthorizationRedirect(
      metadata,
      request,
      options,
      preparationResult,
    );
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    _logoutRequest.complete(request);
    return super.getEndSessionResponse(
      metadata,
      request,
      options,
      preparationResult,
    );
  }
}

/// What the redirect page and the person do in the window of a sign-in.
class _Window {
  _Window(this._frame, this.state);

  final web.HTMLIFrameElement _frame;
  final String state;

  String _redirect(String parameters) =>
      '${Uri.base.resolve('redirect.html')}?state=$state&$parameters';

  void send(String parameters) =>
      _post({'v': 2, 'type': 'redirect', 'uri': _redirect(parameters)});

  Future<void> store(String parameters) => const OidcWebStore()
      .setStateResponseData(state: state, stateData: _redirect(parameters));

  void close() => _frame.remove();
}

void _post(Map<String, Object?> message) {
  final channel = web.BroadcastChannel(_channel);
  try {
    channel.postMessage(jsonEncode(message).toJS);
  } finally {
    channel.close();
  }
}

/// The app's own time, which passes only when a test says so. It holds the
/// timers that repeat and those of a second and more.
class _Time {
  Duration _now = Duration.zero;
  final _timers = <_HeldTimer>[];

  /// Whether the app still looks at the window of a sign-in.
  bool get isWatchingAWindow =>
      _timers.any((timer) => timer.every == const Duration(milliseconds: 250));

  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) =>
          duration < const Duration(seconds: 1)
          ? parent.createTimer(zone, duration, callback)
          : _hold(duration, (_) => callback()),
      createPeriodicTimer: (self, parent, zone, period, callback) =>
          _hold(period, callback, every: period),
    ),
  );

  Timer _hold(
    Duration duration,
    void Function(Timer timer) callback, {
    Duration? every,
  }) {
    final timer = _HeldTimer(this, _now + duration, callback, every);
    _timers.add(timer);
    return timer;
  }

  /// Lets [duration] pass, and then what the app has sent itself arrive.
  Future<void> pass(Duration duration) async {
    final end = _now + duration;
    while (true) {
      final next = minBy(_timers, (timer) => timer.at);
      if (next == null || next.at > end) {
        break;
      }
      _now = next.at;
      next.fire();
    }
    _now = end;
    final channel = web.BroadcastChannel(_channel);
    final arrived = Completer<void>();
    // The other test files use the channel at the same time.
    final own = {'v': 2, 'type': 'time passed', 'id': '${Object().hashCode}'};
    channel.onmessage = ((web.MessageEvent event) {
      if (event.data.dartify() == jsonEncode(own)) arrived.complete();
    }).toJS;
    _post(own);
    await arrived.future;
    channel.close();
    await pumpEventQueue();
  }
}

class _HeldTimer implements Timer {
  _HeldTimer(this._time, this.at, this._callback, this.every);

  final _Time _time;
  Duration at;
  final void Function(Timer timer) _callback;
  final Duration? every;

  @override
  int tick = 0;

  @override
  bool get isActive => _time._timers.contains(this);

  void fire() {
    tick++;
    if (every case final every?) {
      at += every;
    } else {
      cancel();
    }
    _callback(this);
  }

  @override
  void cancel() => _time._timers.remove(this);
}

/// A sign-in or logout that waits for its answer.
class _WaitingCall {
  _WaitingCall(this.app, this.window, Future<OidcUser?> call) {
    result = call.then<Object?>(
      (user) => user?.claims.subject,
      onError: (Object error) => error,
    )..whenComplete(() => isOver = true).ignore();
  }

  final _App app;
  final _Window window;

  /// Who is signed in, or the error.
  late final Future<Object?> result;
  bool isOver = false;
}

/// What the browser tells the app about the app's own page.
void _showApp({bool isVisible = true, bool hasFocus = true}) {
  final object = globalContext.getProperty<JSObject>('Object'.toJS);
  for (final (name, value) in [
    ('hasFocus', (() => hasFocus.toJS).toJS),
    ('visibilityState', (isVisible ? 'visible' : 'hidden').toJS),
  ]) {
    object.callMethod<JSAny?>(
      'defineProperty'.toJS,
      web.document,
      name.toJS,
      JSObject()
        ..['value'] = value
        ..['configurable'] = true.toJS,
    );
  }
}

void main() {
  const store = OidcWebStore();
  String? nonce;

  /// Signs in while [browser] acts in the window, and returns the error.
  Future<({Object? error, String state})> signIn(
    FutureOr<void> Function(_Window window) browser, {
    int? flowTimeoutSeconds,
    bool closedWindowEndsFlow = false,
  }) async {
    final app = _App(
      flowTimeoutSeconds: flowTimeoutSeconds,
      closedWindowEndsFlow: closedWindowEndsFlow,
      nonce: () => nonce,
    );
    await app.init();
    final result = app.loginAuthorizationCodeFlow().then<Object?>(
      (user) => user == null ? 'nobody' : null,
      onError: (Object error) => error,
    );
    final request = await app._request.future;
    nonce = request.nonce;
    final state = request.state!;
    addTearDown(() async {
      await store.setStateData(state: state, stateData: null);
      await store.setStateCodeVerifier(state: state, codeVerifier: null);
      await store.setStateResponseData(state: state, stateData: null);
    });
    await browser(_Window(app._frame, state));
    final error = await result.timeout(const Duration(seconds: 10));
    await app.dispose();
    return (error: error, state: state);
  }

  /// Starts the app again, and returns who is signed in.
  Future<String?> nextStart() async {
    final app = _App(nonce: () => nonce);
    try {
      await app.init();
      final user = app.currentUser;
      if (user != null) {
        await app.forgetUser();
      }
      return user?.claims.subject;
    } finally {
      await app.dispose();
    }
  }

  Matcher providerError(String error) => isA<OidcException>().having(
    (e) => e.errorResponse?.error,
    'error',
    error,
  );
  Matcher reason(String reason) =>
      isA<OidcException>().having((e) => e.extra['reason'], 'reason', reason);

  group('the window is seen closed before the message arrives', () {
    for (final (name, closedWindowEndsFlow) in [
      ('by default', false),
      ('with closedWindowEndsFlow', true),
    ]) {
      test(
        'a stored Cancel is the result, and the next start is fine, $name',
        () async {
          final result = await signIn((window) async {
            await Future<void>.delayed(_seenOpen);
            await window.store('error=access_denied');
            window.close();
          }, closedWindowEndsFlow: closedWindowEndsFlow);

          expect(result.error, providerError('access_denied'));
          expect(await store.getStateResponseData(result.state), isNull);
          expect(await nextStart(), isNull);
        },
      );

      test('a stored answer with a code signs in, $name', () async {
        final result = await signIn((window) async {
          await Future<void>.delayed(_seenOpen);
          await window.store('code=c');
          window.close();
        }, closedWindowEndsFlow: closedWindowEndsFlow);

        expect(result.error, isNull);
        expect(await store.getStateResponseData(result.state), isNull);
        expect(await nextStart(), 'user-1');
      });
    }

    // A window that is open reads as closed too, once a page in it has cut the
    // link to the app.
    test('without an answer the sign-in goes on, and one that is sent later '
        'signs in', () async {
      final result = await signIn((window) async {
        await Future<void>.delayed(_seenOpen);
        window.close();
        await Future<void>.delayed(_seenOpen);
        window.send('code=c');
      });

      expect(result.error, isNull);
      expect(await nextStart(), 'user-1');
    });

    test('without an answer the sign-in goes on, and one that is stored later '
        'signs in', () async {
      final result = await signIn((window) async {
        await Future<void>.delayed(_seenOpen);
        window.close();
        await Future<void>.delayed(_seenOpen);
        await window.store('code=c');
      });

      expect(result.error, isNull);
      expect(await nextStart(), 'user-1');
    });

    test('closedWindowEndsFlow ends the sign-in without an answer, and the '
        'request stays', () async {
      final result = await signIn((window) async {
        await Future<void>.delayed(_seenOpen);
        window.close();
      }, closedWindowEndsFlow: true);

      expect(result.error, reason('window_closed'));
      expect(await nextStart(), isNull);
      // The person finishes in another tab, for example from a mail.
      await _Window(_openFrame(), result.state).store('code=c');
      expect(await nextStart(), 'user-1');
    });

    test('closedWindowEndsFlow ends the sign-in when no message comes back at '
        'all', () async {
      final prototype = globalContext
          .getProperty<JSObject>('BroadcastChannel'.toJS)
          .getProperty<JSObject>('prototype'.toJS);
      final postMessage = prototype.getProperty<JSFunction>('postMessage'.toJS);
      addTearDown(() => prototype.setProperty('postMessage'.toJS, postMessage));

      final result = await signIn((window) async {
        await Future<void>.delayed(_seenOpen);
        prototype.setProperty('postMessage'.toJS, ((JSAny? _) {}).toJS);
        window.close();
      }, closedWindowEndsFlow: true);

      expect(result.error, reason('window_closed'));
    });

    test('a window that is closed before it goes to the provider ends the '
        'sign-in', () async {
      final frame = _openFrame();
      final window = frame.contentWindow;
      frame.remove();

      await expectLater(
        const OidcWebCore()
            .getAuthorizationRedirect(
              _metadata(),
              OidcAuthorizeRequest(
                responseType: const ['code'],
                clientId: 'client-1',
                redirectUri: Uri.base.resolve('redirect.html'),
                scope: const ['openid'],
                state: 'sign-in-return-closed-early',
              ),
              const OidcPlatformSpecificOptions_Web(),
              {'web_window': window},
            )
            .timeout(const Duration(seconds: 5)),
        throwsA(reason('window_closed')),
      );
    });
  });

  // Nothing tells a closed window from one that is cut off from the app. So the
  // call ends once the person has been back in the app for a minute.
  group('the window reads as closed and no answer comes', () {
    const minute = Duration(seconds: 60);
    const almost = Duration(seconds: 59);
    const second = Duration(seconds: 1);

    late _Time time;

    setUp(() {
      time = _Time();
      _showApp();
    });
    tearDown(() {
      (web.document as JSObject)
        ..delete('hasFocus'.toJS)
        ..delete('visibilityState'.toJS);
    });

    /// Begins a sign-in, in a window that reads as closed from the start. It is
    /// another one of [running], or the first one of a new app.
    Future<_WaitingCall> begin({
      _App? running,
      int? flowTimeoutSeconds,
      bool isClosed = true,
    }) async {
      final app =
          running ??
          _App(flowTimeoutSeconds: flowTimeoutSeconds, nonce: () => nonce);
      if (running == null) {
        addTearDown(app.dispose);
        await app.init();
      } else {
        app.prepareAnotherWindow();
      }
      final result = time.run(app.loginAuthorizationCodeFlow);
      final request = await app._request.future;
      nonce = request.nonce;
      final state = request.state!;
      addTearDown(() async {
        await store.setStateData(state: state, stateData: null);
        await store.setStateCodeVerifier(state: state, codeVerifier: null);
        await store.setStateResponseData(state: state, stateData: null);
      });
      final window = _Window(app._frame, state);
      if (isClosed) window.close();
      return _WaitingCall(app, window, result);
    }

    /// Signs in, and begins a logout in a window that reads as closed.
    Future<_WaitingCall> beginLogout() async {
      final signIn = await begin(isClosed: false);
      signIn.window.send('code=c');
      expect(await signIn.result, 'user-1');
      final app = signIn.app..prepareAnotherWindow();
      final result = time.run(app.logout).then((_) => app.currentUser);
      final state = (await app._logoutRequest.future).state!;
      addTearDown(() async {
        await store.setStateData(state: state, stateData: null);
        await store.setStateResponseData(state: state, stateData: null);
      });
      return _WaitingCall(app, _Window(app._frame, state)..close(), result);
    }

    /// Checks how [call] ends. A second end would be an error in the app's time
    /// that passes here.
    Future<void> expectEnd(_WaitingCall call, Object? result) async {
      expect(await call.result, result);
      expect(time.isWatchingAWindow, isFalse);
      await time.pass(minute * 2);
    }

    test('the sign-in ends after a minute in the app, and an answer that comes '
        'later signs in at the next start', () async {
      final signIn = await begin();
      await time.pass(almost);
      expect(signIn.isOver, isFalse);
      await time.pass(second);
      expect(signIn.isOver, isTrue);
      await expectEnd(signIn, reason('window_closed'));
      await signIn.app.dispose();

      // The person has confirmed on the phone.
      await signIn.window.store('code=c');

      expect(await nextStart(), 'user-1');
    });

    test('the minute begins when the window reads as closed', () async {
      final signIn = await begin(isClosed: false);
      await time.pass(minute * 5);
      signIn.window.close();
      await time.pass(almost);
      expect(signIn.isOver, isFalse);
      await time.pass(second);
      await expectEnd(signIn, reason('window_closed'));
    });

    for (final (name, leave) in [
      ('is hidden', () => _showApp(isVisible: false)),
      ('loses the focus', () => _showApp(hasFocus: false)),
    ]) {
      test('the minute begins again when the app $name', () async {
        final signIn = await begin();
        await time.pass(almost);
        leave();
        await time.pass(minute * 5);
        expect(signIn.isOver, isFalse);
        _showApp();
        await time.pass(almost);
        expect(signIn.isOver, isFalse);
        await time.pass(second);
        await expectEnd(signIn, reason('window_closed'));
      });
    }

    test('an answer that arrives at the last moment signs in', () async {
      final signIn = await begin();
      await time.pass(almost);
      signIn.window.send('code=c');
      await time.pass(second);

      await expectEnd(signIn, 'user-1');
      expect(await nextStart(), 'user-1');
    });

    for (final (name, end) in [
      ('cancelInteraction()', (_App app) => app.cancelInteraction()),
      ('dispose()', (_App app) => app.dispose()),
    ]) {
      test('$name ends the sign-in before that', () async {
        final signIn = await begin();
        await time.pass(almost);
        await end(signIn.app);

        await expectEnd(signIn, isNull);
      });
    }

    test('flowTimeoutSeconds ends the sign-in before that', () async {
      final signIn = await begin(flowTimeoutSeconds: 30);
      await time.pass(const Duration(seconds: 30));

      await expectEnd(signIn, reason('flow_timeout'));
    });

    test('a second sign-in goes on when the first one ends', () async {
      final first = await begin();
      await time.pass(almost);
      final next = await begin(running: first.app);
      await time.pass(second);
      expect(await first.result, reason('window_closed'));
      expect(next.isOver, isFalse);
      next.window.send('code=c');

      await expectEnd(next, 'user-1');
      expect(await nextStart(), 'user-1');
    });

    test('after a sign-out it ends without an error', () async {
      final signIn = await begin();
      await time.pass(almost);
      await signIn.app.forgetUser();
      await time.pass(second);

      await expectEnd(signIn, isNull);
    });

    test('after a newer sign-in it ends without an error', () async {
      final older = await begin();
      await time.pass(almost);
      final newer = await begin(running: older.app, isClosed: false);
      newer.window.send('code=c');
      expect(await newer.result, 'user-1');
      final user = older.app.currentUser;
      await time.pass(second);

      await expectEnd(older, isNull);
      expect(older.app.currentUser, same(user));
    });

    test('a logout() that ended so and is finished after a newer sign-in signs '
        'nobody out', () async {
      final logout = await beginLogout();
      await time.pass(minute);
      await expectEnd(logout, reason('window_closed'));
      final next = await begin(running: logout.app, isClosed: false);
      next.window.send('code=c');
      await expectEnd(next, 'user-1');
      await logout.app.dispose();

      await logout.window.store('');

      expect(await nextStart(), 'user-1');
    });

    test('a logout() ends in the same way, and the user stays', () async {
      final logout = await beginLogout();
      await time.pass(almost);
      expect(logout.isOver, isFalse);
      await time.pass(second);
      await expectEnd(logout, reason('window_closed'));

      expect(logout.app.currentUser, isNotNull);
      await logout.app.dispose();
      expect(await nextStart(), 'user-1');
    });

    test('a canceled logout() signs out, and finishing it later leaves the '
        'next user alone', () async {
      final logout = await beginLogout();
      await logout.app.cancelInteraction();
      await expectEnd(logout, isNull);
      final next = await begin(running: logout.app, isClosed: false);
      next.window.send('code=c');
      await expectEnd(next, 'user-1');
      await logout.app.dispose();

      await logout.window.store('');

      expect(await nextStart(), 'user-1');
    });
  });

  test('a Cancel that is stored after the app has handled it is not reported '
      'again', () async {
    late _Window opened;
    final result = await signIn((window) {
      opened = window;
      window.send('error=access_denied');
    });
    expect(result.error, providerError('access_denied'));

    await opened.store('error=access_denied');

    expect(await nextStart(), isNull);
  });

  test("another tab's closed window does not end the sign-in", () async {
    final result = await signIn((window) async {
      _post({'v': 2, 'type': 'closed', 'id': 'of another tab'});
      await Future<void>.delayed(_seenOpen);
      window.send('code=c');
    });

    expect(result.error, isNull);
    expect(await nextStart(), 'user-1');
  });

  group('the message never arrives', () {
    test('at the flow timeout the stored answer counts', () async {
      final result = await signIn(
        (window) => window.store('error=access_denied'),
        flowTimeoutSeconds: 1,
      );

      expect(result.error, providerError('access_denied'));
      expect(await nextStart(), isNull);
    });

    test(
      'at the timeout of the hidden frame the stored answer counts',
      () async {
        const state = 'sign-in-return-frame';
        await _Window(_openFrame(), state).store('error=login_required');
        addTearDown(
          () => store.setStateResponseData(state: state, stateData: null),
        );

        final redirect = await const OidcWebCore().getAuthorizationRedirect(
          _metadata(),
          OidcAuthorizeRequest(
            responseType: const ['code'],
            clientId: 'client-1',
            redirectUri: Uri.base.resolve('redirect.html'),
            scope: const ['openid'],
            state: state,
            prompt: const ['none'],
          ),
          const OidcPlatformSpecificOptions_Web(
            navigationMode:
                OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
            hiddenIframeTimeout: Duration(milliseconds: 300),
          ),
          const {},
        );

        await expectLater(
          redirect!.resolve(),
          throwsA(providerError('login_required')),
        );
      },
    );
  });

  group('times longer than a browser timer can hold', () {
    const core = OidcWebCore();

    /// Runs [body] and checks the timers it asks the browser for.
    Future<void> expectShortTimers(Future<void> Function() body) async {
      final asked = <Duration>[];
      await runZoned(
        body,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            asked.add(duration);
            return parent.createTimer(zone, duration, callback);
          },
          createPeriodicTimer: (self, parent, zone, duration, callback) {
            asked.add(duration);
            return parent.createPeriodicTimer(zone, duration, callback);
          },
        ),
      );
      expect(asked, contains(greaterThan(const Duration(days: 1))));
      expect(asked, everyElement(lessThanOrEqualTo(_browserTimerLimit)));
    }

    for (final mode in [
      OidcPlatformSpecificOptions_Web_NavigationMode.newPage,
      OidcPlatformSpecificOptions_Web_NavigationMode.popup,
      OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
    ]) {
      test('a sign-in in ${mode.name} mode goes on', () async {
        await expectShortTimers(() async {
          var isOver = false;
          final flow = core
              .getAuthorizationRedirect(
                _metadata(),
                OidcAuthorizeRequest(
                  responseType: const ['code'],
                  clientId: 'client-1',
                  redirectUri: Uri.base.resolve('redirect.html'),
                  scope: const ['openid'],
                  state: 'sign-in-return-${mode.name}',
                  prompt: const ['none'],
                ),
                OidcPlatformSpecificOptions_Web(
                  navigationMode: mode,
                  flowTimeoutSeconds: _days45.inSeconds,
                  hiddenIframeTimeout: _days45,
                ),
                OidcInteractiveFlowContext(
                  ownerId: mode.name,
                ).attachTo({'web_window': _openFrame().contentWindow}),
              )
              .whenComplete(() => isOver = true);
          await Future<void>.delayed(const Duration(milliseconds: 500));

          expect(isOver, isFalse);
          await core.cancelInteraction(mode.name);
          expect(await flow, isNull);
        });
      });
    }

    test('the session is not checked all the time', () async {
      await expectShortTimers(() async {
        final results = <OidcMonitorSessionResult>[];
        final subscription = core
            .monitorSessionStatus(
              checkSessionIframe: _signInPage,
              request: const OidcMonitorSessionStatusRequest(
                clientId: 'client-1',
                sessionState: 'unchanged',
                interval: _days45,
              ),
            )
            .listen(results.add);
        await Future<void>.delayed(const Duration(seconds: 1));
        await subscription.cancel();

        expect(results, hasLength(1));
      });
    });

    test('a turn of another tab is waited for', () async {
      const name = 'sign-in-return-lock';
      final isDone = Completer<void>();
      final first = core.runExclusively(
        name,
        (_) => isDone.future,
        takeOverAfter: _days45,
      );
      await expectShortTimers(() async {
        var isOver = false;
        final second = core.runExclusively(
          name,
          (_) async => isOver = true,
          takeOverAfter: _days45,
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));

        expect(isOver, isFalse);
        isDone.complete();
        await Future.wait([first, second]);
      });
    });
  });
}
