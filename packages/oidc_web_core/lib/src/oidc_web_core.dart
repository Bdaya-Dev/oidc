//cspell: disable
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/src/oidc_web_lock.dart';
import 'package:web/web.dart';

/// {@template oidc_web_core}
/// Core web package for oidc
/// {@endtemplate}
class OidcWebCore {
  /// {@macro oidc_web_core}
  const OidcWebCore();

  static const _windowCloseCheckInterval = Duration(milliseconds: 250);

  /// How many checks may find the window closed before the flow ends without
  /// the app's own message having come back, see [_getResponseUri].
  static const _closedChecksAtMost = 8;

  /// How many checks in a row have to find the window closed and the person in
  /// the app before the flow ends. That takes 60 seconds. Counting them leaves
  /// out the time in which the computer sleeps.
  static const _checksInApp = 4 * 60;

  static final _logger = Logger('Oidc.OidcWebCore');

  /// Monotonically increasing suffix for [monitorSessionStatus]'s hidden
  /// `check_session_iframe` ids, so two concurrently-running monitors never
  /// share a DOM id (#474). Kept unique (rather than dropped) so each
  /// monitor's iframe stays individually identifiable in devtools.
  static int _nextSessionMonitorIframeId = 0;

  /// Suffix source for per-flow popup window names and silent-renew iframe
  /// ids. Several managers (one per identity provider) can run flows at once;
  /// a shared name/id would make the second flow renavigate the first one's
  /// popup, or delete its iframe.
  static int _nextFlowId = 0;

  /// The browser flows that are waiting for a redirect right now, so
  /// [cancelInteraction] can end one from the app.
  static final List<_WebFlow> _openFlows = [];

  /// Numbers what [prepareForRedirectFlow] prepares and the cancellations, so
  /// of any two the lower one came first.
  static int _lastNumber = 0;

  /// The number of the last [cancelInteraction], by owner, and of the last
  /// [cancelAllInteractions].
  static final Map<String, int> _cancelled = {};
  static int _allCancelled = 0;

  static const _preparedKey = 'web_prepared';

  /// Whether a flow of [ownerId] was cancelled between [prepareForRedirectFlow],
  /// which returned [preparationResult], and now.
  static bool _isCancelled(
    Map<String, dynamic> preparationResult,
    String? ownerId,
  ) => switch (preparationResult[_preparedKey]) {
    final int prepared =>
      prepared < _allCancelled || prepared < (_cancelled[ownerId] ?? 0),
    _ => false,
  };

  /// Ends every open flow started for [ownerId] (an
  /// `OidcUserManager.interactionOwnerId`): its auth window or tab is closed,
  /// or its hidden iframe removed, and the pending call completes with `null`.
  /// Flows of other owners are not touched. Does nothing when [ownerId] has no
  /// open flow.
  ///
  /// A flow is open from [prepareForRedirectFlow] on. One whose request isn't
  /// ready yet ends the same way as soon as it is, and nothing is loaded. Not
  /// with `samePage`: the page still goes to the provider then.
  Future<void> cancelInteraction(String ownerId) async {
    _cancelled[ownerId] = ++_lastNumber;
    for (final flow in _openFlows.toList()) {
      if (flow.ownerId == ownerId) {
        flow.cancel();
      }
    }
  }

  /// Ends every open flow, whoever started it. See [cancelInteraction].
  Future<void> cancelAllInteractions() async {
    _allCancelled = ++_lastNumber;
    for (final flow in _openFlows.toList()) {
      flow.cancel();
    }
  }

  /// Runs [action] while no other tab of this origin runs one with the same
  /// [name], and returns its result. The others wait for their turn.
  ///
  /// A tab gives its turn back when [action] ends, or when it is closed. If one
  /// tab keeps it for [takeOverAfter], because it hangs or the browser suspended
  /// it, one of those waiting takes over.
  ///
  /// `isExclusive` tells [action] whether it is really alone at that moment. It
  /// returns false when the browser has no
  /// [Web Locks](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API)
  /// (they need `https` or `localhost`), after taking over from a tab that may
  /// wake up again, and once another tab has taken over from this one. [action]
  /// runs all the same.
  @experimental
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) async {
    final lock = await OidcWebLock.wait(name, takeOverAfter: takeOverAfter);
    try {
      return await action(() => lock?.isExclusive ?? false);
    } finally {
      lock?.release();
    }
  }

  /// Version of the structured redirect wire protocol understood by this
  /// consumer and emitted by the bundled `redirect.html` template.
  ///
  /// See `docs/oidc_web_core.md` ("How the page talks to the app") for the full
  /// message shapes.
  static const _redirectWireVersion = 2;

  /// Extracts the response URI from a message posted on the redirect
  /// [BroadcastChannel].
  ///
  /// Accepts both wire formats, so an existing (older) copy of `redirect.html`
  /// keeps working after the package is upgraded:
  ///  * the structured v2 envelope emitted by the current template —
  ///    `{"v":2,"type":"redirect","uri":"<full redirect url>"}`, and
  ///  * a bare redirect URL string emitted by older copied templates.
  ///
  /// Returns `null` for anything else — including the app's own `ack` envelope
  /// (see [_postRedirectAck]) echoed back on the channel — so the caller
  /// ignores it.
  static String? _extractRedirectUri(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // Not JSON -> a legacy plain redirect URL string.
      return raw;
    }
    if (decoded is Map &&
        decoded['v'] == _redirectWireVersion &&
        decoded['type'] == 'redirect') {
      final uri = decoded['uri'];
      return uri is String ? uri : null;
    }
    // Valid JSON, but not a v2 redirect envelope (e.g. an `ack`).
    return null;
  }

  /// The parameters of [answer] that tell which flow it belongs to.
  ///
  /// An answer that can't be decoded is read like the redirect page reads it:
  /// the browser replaces what it can't decode. That is enough to find the flow,
  /// which then fails with the decoding error.
  ///
  /// Throws an [OidcException] when there are none.
  static Map<String, dynamic> _lookupParameters(Uri answer) {
    try {
      return OidcEndpoints.resolveAuthorizeResponseParameters(
        responseUri: answer,
        resolveResponseModeByKey: OidcConstants_AuthParameters.state,
      ).parameters;
    } on OidcException {
      for (final part in [answer.query, answer.fragment]) {
        final parameters = URLSearchParams(part.toJS);
        final found = {
          for (final name in const [
            OidcConstants_AuthParameters.state,
            OidcConstants_AuthParameters.response,
          ])
            if (parameters.get(name) case final value?) name: value,
        };
        if (found.isNotEmpty) {
          return found;
        }
      }
      rethrow;
    }
  }

  /// The answer that the redirect page has stored for the flow with [state].
  /// The page always writes to this place, whatever store the app uses.
  static String? _storedAnswer(String? state) {
    if (state == null) {
      return null;
    }
    try {
      return window.localStorage.getItem(
        'oidc.${OidcStoreNamespace.stateResponse.value}.$state',
      );
    } on Object {
      // The browser gives this page no storage.
      return null;
    }
  }

  /// Posts the app-side acknowledgement of a processed redirect back on the
  /// redirect [BroadcastChannel], so the `redirect.html` template can render a
  /// truthful terminal state (success vs. failure) instead of the hardcoded
  /// "Operation Successful" it used to show (#116).
  ///
  /// Emits `{"v":2,"type":"ack","status":"ok"|"error","message":<string?>}`.
  /// A fresh channel is opened for the post because the receiving channel used
  /// during the flow is already torn down by the time processing finishes.
  static void _postRedirectAck(
    String broadcastChannel, {
    required bool ok,
    String? message,
  }) {
    final payload = <String, Object?>{
      'v': _redirectWireVersion,
      'type': 'ack',
      'status': ok ? 'ok' : 'error',
      if (message != null) 'message': message,
    };
    _post(broadcastChannel, jsonEncode(payload));
  }

  /// Sends [message] through a channel of its own, so that a listener of this
  /// page gets it too.
  static void _post(String broadcastChannel, String message) {
    final channel = BroadcastChannel(broadcastChannel);
    try {
      channel.postMessage(message.toJS);
    } finally {
      channel.close();
    }
  }

  String _calculatePopupOptions(OidcPlatformSpecificOptions_Web options) {
    final h = options.popupHeight;
    final w = options.popupWidth;
    //  html.window.screen.available.top;
    final top = (window.outerHeight - h) / 2 + (window.screenTop);
    final left = (window.outerWidth - w) / 2 + (window.screenLeft);

    final windowOpts =
        'width=$w,height=$h,toolbar=no,location=no,directories=no,status=no,menubar=no,copyhistory=no&top=$top,left=$left';
    return windowOpts;
  }

  static const _webWindowKey = 'web_window';

  /// Describes what the authorization window is actually doing, for the error
  /// raised when a redirect never arrives.
  ///
  /// `flow_timeout` alone cannot tell a popup the browser refused to open from
  /// one that opened and never navigated from a provider that rejected the
  /// request -- three different bugs, one message. The same-origin policy
  /// answers the first fork for free: reading `location.href` on a window that
  /// navigated CROSS-ORIGIN throws, while one still sitting on `about:blank`
  /// reads back fine and proves the navigation never happened.
  ///
  /// Never throws. It runs inside an error path, and a probe that can fail
  /// would replace the diagnosis with a worse failure.
  @visibleForTesting
  static String describeAuthWindow(Window authWindow) {
    try {
      if (authWindow.closed) {
        return 'the auth window reads as closed -- the user closed it, or the '
            'app or a page in it was sent with a Cross-Origin-Opener-Policy '
            'header';
      }
      final href = authWindow.location.href;
      if (href.isEmpty || href == 'about:blank') {
        return 'the auth window never navigated (still at "$href") -- the '
            'browser did not follow location.replace, so the provider was '
            'never asked';
      }
      // Likely the redirect page itself, whose URL holds the response.
      final location = Uri.tryParse(href);
      final shown = location == null ? 'an unparseable URL' : _forLog(location);
      return 'the auth window is same-origin at "$shown" -- it did not reach '
          'the provider';
    } on Object catch (e) {
      // Reading location across origins throws, and that is the HEALTHY shape:
      // the window did navigate to the provider, so the redirect back is what
      // went missing.
      return 'the auth window navigated cross-origin (its location is walled '
          'off: $e) -- it reached the provider, and the redirect back is what '
          'did not arrive';
    }
  }

  /// Whether the app's page is in front and takes the keyboard.
  static bool get _isPersonInApp =>
      document.visibilityState == 'visible' && document.hasFocus();

  static const _windowClosed = OidcException(
    'The authentication window was closed before the flow completed.',
    extra: {'reason': 'window_closed'},
  );

  static String _forLog(Uri url) =>
      // ignore: invalid_use_of_internal_member
      OidcInternalUtilities.redactUriForLog(url);

  HTMLElement _getBody() => window.document.body!;

  HTMLIFrameElement _createHiddenIframe({
    required String iframeId,
    bool appendToDocument = true,
  }) {
    final res = (window.document.createElement('iframe') as HTMLIFrameElement)
      ..id = iframeId
      ..width = '0'
      ..height = '0'
      ..hidden = true.toJS
      ..style.visibility = 'hidden'
      ..style.position = 'fixed'
      ..style.left = '-1000px'
      ..style.top = '0';
    if (appendToDocument) {
      _getBody().append(res);
    }
    return res;
  }

  Future<Uri?> _getResponseUri({
    required String flow,
    required OidcPlatformSpecificOptions_Web options,
    required Uri uri,
    required String? state,
    required Map<String, dynamic> preparationResult,
  }) async {
    final ownerId = OidcInteractiveFlowContext.of(preparationResult)?.ownerId;
    final preparedWindow = preparationResult[_webWindowKey] as Window?;
    if (_isCancelled(preparationResult, ownerId)) {
      preparedWindow?.close();
      return null;
    }
    final channel = BroadcastChannel(options.broadcastChannel);
    final c = Completer<Uri>();
    // A cancelled flow completes `c` with this marker, and returns null.
    final cancelledMarker = Uri();
    final openFlow = _WebFlow(
      ownerId: ownerId,
      cancel: () {
        if (!c.isCompleted) {
          c.complete(cancelledMarker);
        }
      },
    );
    Timer? preparedWindowClosedTimer;
    var closedChecks = 0;
    var checksInApp = 0;

    void takeAnswer(String uriString) {
      final parsed = Uri.tryParse(uriString);
      if (parsed == null) {
        _logger.fine('Ignoring a message on the redirect channel: no address.');
        return;
      }

      if (state != null) {
        // The redirect channel is shared by every context on this origin, so
        // this callback also receives messages it did not cause: a late
        // redirect from a previous flow, a stray `redirect.html` tab, a
        // post-logout redirect carrying no `state`.
        //
        // `resolveAuthorizeResponseParameters` THROWS when a Uri carries none
        // of `state`/`error`/`response` in either the query or the fragment
        // (oidc_core `facade.dart`). Unguarded, that throw escapes a JS event
        // callback: it cannot fail the flow, so it surfaces as an uncaught
        // browser error while the response `Completer` below is simply never
        // completed -- the flow then waits out `flowTimeoutSeconds`, which
        // defaults to `null`, i.e. forever.
        //
        // A message without the `state` of this flow is not this flow's
        // message. Ignore it and keep listening.
        final Map<String, dynamic> parameters;
        try {
          parameters = _lookupParameters(parsed);
        } on OidcException {
          _logger.fine(
            'Ignoring a message on the redirect channel that carries no '
            'resolvable authorization response.',
          );
          return;
        }
        // The plain `state`, or for a JARM response the `state` claim of the
        // `response` JWT, read unverified. It only picks the flow: the
        // redirect returned below carries it as `expectedState`, so the
        // manager refuses the response unless the verified `state` equals it.
        final incomingState = OidcAuthorizeRedirect.lookupState(parameters);
        //if we give it a state, we expect it to be returned.
        if (incomingState != state) {
          //check for state mismatch.
          return;
        }
      }
      c.complete(parsed);
    }

    // The window can be seen closed before the answer it has sent arrives. So
    // the app sends itself a message through the same channel, which comes after
    // everything sent before. When it is back, the app also looks for the answer
    // that the redirect page has stored, in case the browser kept no such order.
    final closedMessage = jsonEncode({
      'v': _redirectWireVersion,
      'type': 'closed',
      'id': '${Random().nextDouble()}',
    });

    void takeStoredAnswer() {
      if (c.isCompleted) {
        return;
      }
      if (_storedAnswer(state) case final answer?) {
        takeAnswer(answer);
      }
    }

    void endClosed() {
      takeStoredAnswer();
      if (!c.isCompleted) {
        c.completeError(_windowClosed);
      }
    }

    void eventFunction(MessageEvent event) {
      if (c.isCompleted) {
        return;
      }
      final data = event.data;
      if (!data.isA<JSString>()) {
        return;
      }
      final message = (data! as JSString).toDart;
      if (message == closedMessage) {
        endClosed();
        return;
      }
      if (_extractRedirectUri(message) case final uriString?) {
        takeAnswer(uriString);
      }
    }

    channel.onmessage = eventFunction.toJS;
    // Registered only once nothing above can throw, so the finally below always
    // pairs with it.
    _openFlows.add(openFlow);
    try {
      //first prepare
      switch (options.navigationMode) {
        case OidcPlatformSpecificOptions_Web_NavigationMode.samePage:
          //
          window.location.assign(uri.toString());
          // return null, since this mode can't be awaited.
          return null;
        case OidcPlatformSpecificOptions_Web_NavigationMode.newPage:
        case OidcPlatformSpecificOptions_Web_NavigationMode.popup:
          //
          if (preparedWindow == null) {
            throw const OidcException(
              'please prepare the window in $_webWindowKey parameter first.',
            );
          }
          if (preparedWindow.closed) {
            // No page has been in it that could make it read as closed.
            throw _windowClosed;
          }
          // Logged before the navigation, not after: if the browser refuses
          // the popup or the tab goes nowhere, this is the only record that
          // the request was even formed, and what it asked for. 75 conformance
          // modules failed on this line's far side with no way to tell a
          // malformed request from a refused one. The values stay out: these
          // URLs carry `state`, `nonce`, `login_hint` and, on sign-out, the
          // ID token in `id_token_hint`.
          _logger.fine(
            'Navigating the auth window for $flow to: ${_forLog(uri)}',
          );
          preparedWindow.location.replace(uri.toString());
          preparedWindowClosedTimer = Timer.periodic(_windowCloseCheckInterval, (
            _,
          ) {
            if (closedChecks > 0) {
              // The message to itself is on its way.
              if (++closedChecks > _closedChecksAtMost) {
                endClosed();
              }
              return;
            }
            if (c.isCompleted || !preparedWindow.closed) {
              return;
            }
            if (!options.closedWindowEndsFlow) {
              // It may well be open. The header Cross-Origin-Opener-Policy, on
              // a page in the window or on the app itself, cuts the link
              // between them, and the window reads as closed from then on.
              // Nothing else tells the two apart. But somebody who signs in in
              // another tab or a popup isn't in the app meanwhile.
              takeStoredAnswer();
              checksInApp = _isPersonInApp ? checksInApp + 1 : 0;
              if (c.isCompleted || checksInApp < _checksInApp) {
                return;
              }
            }
            closedChecks = 1;
            _post(options.broadcastChannel, closedMessage);
          });
          //listen to response uri.
          //
          // Without a timeout, a user who walks away from the login leaves this
          // future pending until the flow is cancelled. hiddenIframeTimeout
          // does not apply here; it bounds only the iframe mode below.
          final flowTimeout = options.flowTimeoutSeconds;
          final Uri res;
          try {
            res = flowTimeout == null || flowTimeout <= 0
                ? await c.future
                : await OidcInternalUtilities.waitAtMost(
                    Duration(seconds: flowTimeout),
                    c.future,
                    // Wrapped, not raw. The window_closed path above throws
                    // OidcException, and every documented failure contract in
                    // this library promises OidcException -- letting a bare
                    // TimeoutException out would slip past an app catching
                    // exactly what the docs tell it to catch.
                    onTimeout: () {
                      takeStoredAnswer();
                      if (c.isCompleted) {
                        return c.future;
                      }
                      // Ask the window what it did. Without this the message
                      // is identical whether the browser refused the popup,
                      // the tab never navigated, the provider rejected the
                      // request, or the user walked away -- four bugs, one
                      // string, which is how 0/75 conformance modules failed
                      // for a whole investigation without naming a cause.
                      final windowState = describeAuthWindow(preparedWindow);
                      // OidcFlowTimeoutException (an OidcException), so a
                      // timeout reads the same on every platform.
                      throw OidcFlowTimeoutException(
                        message:
                            'The authentication flow timed out after '
                            '$flowTimeout seconds without a redirect. '
                            '$windowState.',
                        timeout: Duration(seconds: flowTimeout),
                        extra: {
                          'reason': 'flow_timeout',
                          'auth_window': windowState,
                        },
                      );
                    },
                  );
          } finally {
            // Also runs when the flow throws (window closed, or timed out).
            // Previously these two lines were only reached on success, so an
            // aborted flow left the auth window open behind the app.
            preparedWindowClosedTimer.cancel();
            if (!preparedWindow.closed) {
              preparedWindow.close();
            }
          }
          return identical(res, cancelledMarker) ? null : res;

        case OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame:
          final iframe = _createHiddenIframe(
            iframeId: 'oidc-redirect-iframe-${_nextFlowId++}',
          )..src = uri.toString();
          final emptyUri = Uri();
          final Uri res;
          try {
            res = await OidcInternalUtilities.waitAtMost(
              options.hiddenIframeTimeout,
              c.future,
              onTimeout: () {
                takeStoredAnswer();
                return c.isCompleted ? c.future : emptyUri;
              },
            );
          } finally {
            iframe.remove();
          }
          if (res == emptyUri || identical(res, cancelledMarker)) {
            return null;
          }
          return res;
      }
    } finally {
      _openFlows.remove(openFlow);
      preparedWindowClosedTimer?.cancel();
      channel.close();
    }
  }

  Window? _prepareWindow(OidcPlatformSpecificOptions_Web options) {
    return switch (options.navigationMode) {
      OidcPlatformSpecificOptions_Web_NavigationMode.newPage => window.open(
        '',
        '_blank',
      ),
      OidcPlatformSpecificOptions_Web_NavigationMode.popup => window.open(
        '',
        'oidc_auth_popup_${_nextFlowId++}',
        _calculatePopupOptions(options),
      ),
      _ => null,
    };
  }

  /// prepares the window for the given navigation mode
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions_Web options,
  ) {
    final prepared = _prepareWindow(options);
    final isHidden =
        options.navigationMode ==
        OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame;
    return {
      if (prepared != null) _webWindowKey: prepared,
      if (prepared != null || isHidden) _preparedKey: ++_lastNumber,
    };
  }

  /// Returns the authorization response.
  /// may throw an [OidcException].
  ///
  /// Parsed here without a key store, so a JARM response is refused. The user
  /// managers call [getAuthorizationRedirect] and verify it instead, so they
  /// no longer go through this method.
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions_Web options,
    Map<String, dynamic> preparationResult,
  ) async {
    final redirect = await getAuthorizationRedirect(
      metadata,
      request,
      options,
      preparationResult,
    );
    return redirect?.resolve();
  }

  /// Runs the authorization request and returns the raw redirect, or `null`
  /// when it can't be awaited (same-page navigation) or was cancelled.
  /// may throw an [OidcException]. Its `extra['reason']` is `flow_timeout` when
  /// no answer came in time, and `window_closed` when the window was closed.
  /// If that happens after the window went to the provider, the flow ends only
  /// once the app has been visible and focused for 60 seconds, or at once with
  /// [OidcPlatformSpecificOptions_Web.closedWindowEndsFlow].
  ///
  /// The redirect page is told whether sign-in succeeded once the redirect
  /// has been parsed (and, for JARM, verified):
  /// [OidcAuthorizeRedirectUri.onProcessed] sends that acknowledgement.
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions_Web options,
    Map<String, dynamic> preparationResult,
  ) async {
    final endpoint = metadata.authorizationEndpoint;
    if (endpoint == null) {
      throw const OidcException(
        "The OpenId Provider doesn't provide '${OidcConstants_ProviderMetadata.authorizationEndpoint}'",
      );
    }
    final isNonePrompt =
        request.prompt?.contains(OidcConstants_AuthorizeRequest_Prompt.none) ??
        false;
    if (options.navigationMode ==
            OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame &&
        !isNonePrompt) {
      throw const OidcException(
        'hidden iframe can only be used with "none" prompt, '
        'since it prohibits user interaction',
      );
    }
    final respUri = await _getResponseUri(
      flow: 'sign-in',
      options: options,
      uri: request.generateUri(endpoint),
      state: request.state,
      preparationResult: preparationResult,
    );
    if (respUri == null) {
      return null;
    }
    return OidcAuthorizeRedirect.uri(
      respUri,
      responseMode: request.responseMode,
      // The redirect was matched to this flow by this state (see
      // _getResponseUri); the parsed response must carry the same one.
      expectedState: request.state,
      onProcessed: (error) {
        if (error == null) {
          // Structured wire v2 (#116): acknowledge that the app accepted the
          // response, so `redirect.html` renders success only after the
          // app-side processing actually succeeded — not unconditionally.
          _postRedirectAck(options.broadcastChannel, ok: true);
        } else {
          // The response was delivered but couldn't be processed — an OP
          // error redirect (RFC 6749 §4.1.2.1), a JARM failure, etc. Tell the
          // page to render an error state instead of success.
          _postRedirectAck(
            options.broadcastChannel,
            ok: false,
            message: 'Sign-in could not be completed.',
          );
        }
      },
    );
  }

  /// Returns the end session response for an RP initiated logout request.
  /// may throw an [OidcException].
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions_Web options,
    Map<String, dynamic> preparationResult,
  ) async {
    final endpoint = metadata.endSessionEndpoint;
    if (endpoint == null) {
      throw const OidcException(
        "The OpenId Provider doesn't provide '${OidcConstants_ProviderMetadata.endSessionEndpoint}'.",
      );
    }

    final respUri = await _getResponseUri(
      flow: 'sign-out',
      options: options,
      uri: request.generateUri(endpoint),
      state: request.state,
      preparationResult: preparationResult,
    );
    if (respUri == null) {
      return null;
    }
    // Structured wire v2: acknowledge the processed logout redirect so the page
    // can render a truthful terminal state.
    _postRedirectAck(options.broadcastChannel, ok: true);
    return OidcEndSessionResponse.fromJson(
      _resolveResponseParameters(respUri, state: request.state),
    );
  }

  /// Picks the parameter map an interactive response was actually delivered in,
  /// applying the same query-then-fragment precedence
  /// [OidcEndpoints.resolveAuthorizeResponseParameters] uses.
  ///
  /// [_getResponseUri] already gates a response with that resolver, so reading
  /// `respUri.queryParameters` alone afterwards made the two halves of one call
  /// disagree: a response delivered in the fragment passed the `state` check
  /// and then parsed to an object with every field null.
  ///
  /// The mode is taken from the resolver but the parameters are re-read from
  /// the Uri, so the synthetic `response_mode` key the resolver appends does
  /// not leak into the response's `src`.
  ///
  /// An answer that can't be decoded has only the [state] its flow was found
  /// by: nothing in it may stop the sign-out.
  static Map<String, String> _resolveResponseParameters(
    Uri responseUri, {
    required String? state,
  }) {
    final String mode;
    try {
      mode = OidcEndpoints.resolveAuthorizeResponseParameters(
        responseUri: responseUri,
        resolveResponseModeByKey: OidcConstants_AuthParameters.state,
      ).responseMode;
    } on OidcException catch (e) {
      if (e.extra['reason'] == 'unreadable_response') {
        return {OidcConstants_AuthParameters.state: ?state};
      }
      // Neither location carries `state`/`error`/`response`, so there is
      // nothing to disambiguate. OpenID Connect RP-Initiated Logout 1.0 §3
      // defines the response on the query, so that is the answer.
      return responseUri.queryParameters;
    }
    return mode == OidcConstants_AuthorizeRequest_ResponseMode.fragment
        ? Uri(query: responseUri.fragment).queryParameters
        : responseUri.queryParameters;
  }

  /// Listens to incoming front channel logout requests.
  /// returns an empty stream on non-supported platforms.
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions_Web options,
  ) {
    final logger = Logger(
      'Oidc.OidcWebCore.listenToFrontChannelLogoutRequests',
    );
    final channel = BroadcastChannel(options.broadcastChannel);
    StreamController<OidcFrontChannelLogoutIncomingRequest>? streamController;

    void eventHandler(MessageEvent event) {
      final sc = streamController;
      if (sc == null) {
        //ignore received messages if the user hasn't started listening yet.
        return;
      }

      final dataJs = event.data;
      if (!dataJs.isA<JSString>()) {
        logger.finer('Received non-string data.');
        return;
      }

      final data = (dataJs! as JSString).toDart;
      final uri = Uri.tryParse(data);
      if (uri == null) {
        logger.finer('Failed to parse data into uri.');
        return;
      }

      final List<String> pathSegments;
      final Map<String, String> queryParameters;
      final OidcFrontChannelLogoutIncomingRequest request;
      try {
        pathSegments = uri.pathSegments;
        queryParameters = uri.queryParameters;
        request = OidcFrontChannelLogoutIncomingRequest.fromJson(
          queryParameters,
        );
      } on Object catch (e) {
        logger.fine('Ignoring data that can not be read (${e.runtimeType}).');
        return;
      }

      if (listenOn.pathSegments.isNotEmpty) {
        logger.finer(
          'listenOn has a path segment (${listenOn.path}), checking if it matches the input data.',
        );
        const eq = IterableEquality<String>();

        if (!eq.equals(pathSegments, listenOn.pathSegments)) {
          logger.finer(
            'listenOn has a different path segment (${listenOn.path}), than data (${_forLog(uri)}), '
            'skipping the event.',
          );
          // the paths don't match
          return;
        }
      }
      if (listenOn.hasQuery) {
        logger.finer(
          'listenOn has a query segment (${listenOn.query}), checking if it matches the input data.',
        );
        // check if every queryParameter in listenOn is the same in uri
        if (!listenOn.queryParameters.entries.every(
          (element) => queryParameters[element.key] == element.value,
        )) {
          logger.finer(
            'listenOn has a different query segment (${listenOn.query}), than data (${_forLog(uri)}), '
            'skipping the event.',
          );
          return;
        }
      } else {
        logger.finer(
          'listenOn has NO query segment, checking if data contains requestType=front-channel-logout by default.',
        );
        //by default, if no query parameter exists, check that
        // requestType=front-channel-logout
        if (queryParameters[OidcConstants_Store.requestType] !=
            OidcConstants_Store.frontChannelLogout) {
          logger.finer(
            'data has no requestType=front-channel-logout in its query segment (${_forLog(uri)}), '
            'skipping the event.',
          );
          return;
        }
      }
      logger.fine('successfully matched data (${_forLog(uri)})');
      sc.add(request);
    }

    streamController = StreamController<OidcFrontChannelLogoutIncomingRequest>(
      onListen: () {
        channel.onmessage = eventHandler.toJS;
      },
      onCancel: () {
        channel.close();
      },
    );

    return streamController.stream;
  }

  /// starts monitoring the session status.
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    final logger = Logger('Oidc.OidcWebCore.monitorSessionStatus');

    StreamController<OidcMonitorSessionResult>? sc;
    Timer? checkTimer;
    StreamSubscription<MessageEvent>? messageSub;

    // The iframe THIS monitor instance owns. Every monitor used to share the
    // fixed id below, so creating or tearing down one monitor's iframe could
    // delete a *different*, still-running monitor's iframe (#474).
    // Tracking our own element (rather than re-querying the DOM by id) means
    // teardown can only ever affect this monitor.
    HTMLIFrameElement? ownIframe;

    final iframeId =
        'oidc-session-management-iframe-${_nextSessionMonitorIframeId++}';
    void onMessageReceived(MessageEvent event) {
      final streamController = sc;
      final iframe = ownIframe;
      final eventOrigin = event.origin;
      // `window.onMessage` is a single, shared, broadcast stream: every
      // concurrently-running monitor's listener sees every message posted on
      // it, including a reply meant for a *different* monitor's iframe (two
      // monitors can share the same OP origin, e.g. two signed-in accounts).
      // Matching `event.source` against this monitor's own iframe window --
      // not just the origin -- is what keeps one monitor from reading
      // another's replies (#474).
      // `strictEquals` (JS `===`), not Dart `==`: under DDC, `==` reads a
      // property off the cross-origin source window and throws SecurityError.
      final ownWindow = iframe?.contentWindow;
      final sourceIsOwnIframe =
          ownWindow != null && event.source.strictEquals(ownWindow).toDart;
      if (iframe == null ||
          !iframe.isConnected ||
          !sourceIsOwnIframe ||
          streamController == null ||
          eventOrigin != checkSessionIframe.origin) {
        logger.warning(
          'ignoring received message; '
          'iframe is null ? ${iframe == null}; '
          'iframe is connected ? ${iframe?.isConnected}; '
          "event source is this monitor's own iframe ? $sourceIsOwnIframe; "
          'streamController is null ? ${streamController == null}; '
          'eventOrigin is: ($eventOrigin), should be equal to: (${checkSessionIframe.origin}).',
        );
        return;
      }
      final eventDataJs = event.data;
      if (!eventDataJs.isA<JSString>()) {
        logger.warning('Received iframe message was not a string.');
        return;
      }
      final eventData = (eventDataJs! as JSString).toDart;
      switch (eventData) {
        case 'error':
          logger.warning('Received error iframe message');
          streamController.add(const OidcErrorMonitorSessionResult());
        case 'changed':
          logger.fine('Received changed iframe message');
          streamController.add(
            const OidcValidMonitorSessionResult(changed: true),
          );
        case 'unchanged':
          logger.fine('Received unchanged iframe message');
          streamController.add(
            const OidcValidMonitorSessionResult(changed: false),
          );
        default:
          logger.warning('Received unknown iframe message.');
          streamController.add(
            OidcUnknownMonitorSessionResult(data: eventData),
          );
      }
    }

    //send message to iframe
    void sendCheckSession() {
      final iframe = ownIframe;
      if (iframe == null || !iframe.isConnected) {
        return;
      }
      try {
        final cw = iframe.contentWindow;
        if (cw == null) {
          return;
        }
        const space = ' ';
        cw.postMessage(
          '${request.clientId}$space${request.sessionState}'.toJS,
          checkSessionIframe.origin.toJS,
        );
      } catch (e, st) {
        checkTimer?.cancel();
        checkTimer = null;
        logger.severe(
          "Failed to send postMessage to OP's iframe", // ignore: invalid_use_of_internal_member
          OidcInternalUtilities.errorForLog(e),
          st,
        );
      }
    }

    void startChecks() {
      checkTimer?.cancel();
      checkTimer = OidcInternalUtilities.startPeriodicTimer(
        request.interval,
        sendCheckSession,
      );
    }

    // Completed by `onCancel` if cancellation happens while `onListen` is
    // still awaiting the iframe's `load`. Without this, removing an iframe
    // that never fired `load` can leave that wait pending forever -- a
    // never-completing future holding a reference to the detached iframe and
    // the whole monitor closure (#474).
    Completer<void>? cancelledBeforeLoad;

    sc = StreamController<OidcMonitorSessionResult>(
      onListen: () async {
        final localIframe = _createHiddenIframe(
          appendToDocument: false,
          iframeId: iframeId,
        )..src = checkSessionIframe.toString();
        ownIframe = localIframe;
        final waitForCancel = Completer<void>();
        cancelledBeforeLoad = waitForCancel;

        _getBody().append(localIframe);
        await Future.any<void>([
          localIframe.onLoad.first,
          waitForCancel.future,
        ]);

        if (!identical(ownIframe, localIframe)) {
          // Cancelled (onCancel already removed `localIframe` and cleared
          // `ownIframe`) before `load` fired. Stop setup here: no
          // listener/timer gets attached for an iframe nobody owns anymore.
          return;
        }

        //start the session iframe
        messageSub = window.onMessage.listen(onMessageReceived);

        logger.info('Starting periodic stream!');
        // Emit once immediately (previously rxdart's startWith(-1)), then on
        // every interval.
        startChecks();
        sendCheckSession();
      },
      onCancel: () {
        //stop the session iframe -- only THIS monitor's iframe, never a
        //different monitor's (#474).
        checkTimer?.cancel();
        messageSub?.cancel();
        ownIframe?.remove();
        ownIframe = null;
        final waiting = cancelledBeforeLoad;
        if (waiting != null && !waiting.isCompleted) {
          waiting.complete();
        }
      },
      onPause: () {
        checkTimer?.cancel();
      },
      onResume: () {
        // Not before the first check, and not after one that failed.
        if (checkTimer != null) {
          startChecks();
        }
      },
    );
    return sc.stream;
  }
}

/// One browser flow waiting for its redirect; see `OidcWebCore.cancelInteraction`.
class _WebFlow {
  _WebFlow({required this.ownerId, required this.cancel});

  final String? ownerId;
  final void Function() cancel;
}
