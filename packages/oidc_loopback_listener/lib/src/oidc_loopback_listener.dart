import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// {@template oidc_loopback_listener}
/// A server that listens on loopback address for an authorization response
/// {@endtemplate}
class OidcLoopbackListener {
  /// {@macro oidc_loopback_listener}
  const OidcLoopbackListener({
    this.successfulPageResponse,
    this.methodMismatchResponse,
    this.notFoundResponse,
    this.path,
    this.port = 0,
    this.host,
    this.captureFragment = false,
    this.state,
    this.ownerId,
  });

  /// What to return if a URI is matched
  final String? successfulPageResponse;

  /// What to return if a method other than `GET` or `POST` is requested.
  ///
  /// `POST` is accepted because it is how an authorization response arrives
  /// under OAuth 2.0 Form Post Response Mode; it is a delivery method, not a
  /// mismatch.
  final String? methodMismatchResponse;

  /// Whether to recover an authorization response delivered in the URI
  /// FRAGMENT.
  ///
  /// A fragment never reaches the server -- the browser strips it before
  /// sending the request -- so a plain loopback listener sees an empty query
  /// and the response is lost. `code id_token` (hybrid) and `id_token`
  /// (implicit) default to `response_mode=fragment`, so those flows cannot work
  /// on a loopback redirect without this.
  ///
  /// When true, the first request is answered with a page whose script reads
  /// `location.hash`, promotes it to the query string, and re-requests. The
  /// listener completes on that second request.
  ///
  /// Off by default: it costs an extra round trip and REQUIRES the caller to be
  /// a real browser running JavaScript. A non-browser client (a `curl`, a test
  /// harness, a native http client) never performs the relay, so the listener
  /// would wait out its timeout instead of completing on the first request.
  final bool captureFragment;

  /// What to return if a different [path] is used.
  ///
  /// NOTE: if `path == null` this is not used.
  final String? notFoundResponse;

  /// The exact path to listen to.
  ///
  /// passing null will listen to all paths.
  final String? path;

  /// The port to listen to.
  ///
  /// passing `0` (default) will listen to any port.
  final int port;

  /// The host of the redirect URI this flow serves, as `Uri.host` spells it.
  ///
  /// `localhost` binds [port] on BOTH `127.0.0.1` and `::1`, because a browser
  /// resolves the name to either family, and answering on only one of them
  /// leaves the sign-in hanging when it picks the other. A machine without
  /// IPv6 (or with the `::1` port taken) is served over IPv4 alone. Requests
  /// on either socket reach the same flows, state routing included.
  ///
  /// A loopback IP literal binds exactly that address and nothing else, as RFC
  /// 8252 section 8.3 recommends: `::1` on IPv6, and on IPv4 any `127.x.y.z`
  /// (`127.0.0.2` is served on `127.0.0.2`, not on `127.0.0.1`). Linux and
  /// Windows answer on all of `127.0.0.0/8`; macOS only assigns `127.0.0.1`,
  /// so `127.0.0.2` there needs an alias (`sudo ifconfig lo0 alias 127.0.0.2`)
  /// or the bind fails. Anything else that is not a loopback address
  /// (`::`, `0.0.0.0`, a LAN address) is ignored and treated like null, which
  /// binds `127.0.0.1` only: the listener is never reachable from other hosts.
  ///
  /// Flows sharing a fixed [port] share one server. A flow that names a family
  /// the server doesn't have yet adds it; if that bind fails, the flow fails
  /// at once with a [SocketException].
  final String? host;

  /// The `state` value this flow expects in its authorization response.
  ///
  /// Flows that share a fixed [port] are told apart by it: each incoming
  /// request (query, form_post body, or relayed fragment) is routed to the flow
  /// whose [state] equals the request's `state` parameter.
  ///
  /// A flow with a null [state] only receives requests that carry no `state`
  /// (or a `state` no other flow claims).
  final String? state;

  /// Optional identity of whoever started this flow (for example a manager).
  ///
  /// Starting a flow with the same non-null [ownerId] as a still-pending flow
  /// replaces that flow, on a shared [port] and on port `0` alike: the old
  /// [listenForSingleResponse] completes with `null` and its server closes
  /// when it was the last flow, so an abandoned attempt is cleared by the
  /// owner's retry. See also [cancelOwner].
  final String? ownerId;

  /// Listens for a single successful response from the server.
  ///
  /// pass [serverCompleter] to get the [HttpServer] instance that was bound.
  /// Flows sharing a fixed [port] receive the same instance.
  ///
  /// When [timeout] is non-null, the flow fails with a [TimeoutException] after
  /// that duration (counted from when it is bound) and releases its slot; this
  /// prevents an unattended flow from hanging forever and leaking the loopback
  /// socket. With no [timeout] an abandoned flow stays registered until the
  /// same [ownerId] starts another one.
  ///
  /// Flows that request the same non-zero [port] within this isolate share ONE
  /// [HttpServer]; each request is routed to the flow whose [state] it carries
  /// (see [state]). A request whose `state` is unknown, or that has none (such
  /// as an end-session redirect that does not echo it), goes to the sole
  /// waiting flow when there is exactly one, so it can fail at once on the
  /// mismatch. With two or more flows waiting it cannot be attributed, so it
  /// gets [oidcExpiredHtmlPage] and every flow keeps waiting (a flow that
  /// expects no `state` at all may claim it).
  /// The server closes when its last flow settles (success, timeout, error, or
  /// replacement). A failed bind fails fast with the bind error.
  ///
  /// Port `0` is never shared: each flow gets its own server on a fresh port.
  /// A flow with an [ownerId] still replaces that owner's earlier pending flow
  /// there, so the abandoned flow's server is closed.
  Future<Uri?> listenForSingleResponse({
    Completer<HttpServer>? serverCompleter,
    Duration? timeout,
  }) async {
    final owner = ownerId;
    if (owner != null) {
      // The same owner starting again abandons its earlier flow, whichever
      // port that one listens on.
      cancelOwner(owner);
    }
    final shared = port == 0
        ? _SharedServer(0, registered: false, host: host)
        : _servers.putIfAbsent(port, () => _SharedServer(port, host: host));
    final flow = _Flow(this);
    shared.add(flow);
    _live.add(flow);
    _flowOf[this] = flow;
    try {
      final HttpServer server;
      try {
        server = await shared.bound;
        await shared.ensure(_Want.of(host));
      } catch (e, st) {
        // Callers await serverCompleter before they ever look at the returned
        // future, so without this they would wait on a bind that already
        // failed.
        if (serverCompleter != null && !serverCompleter.isCompleted) {
          serverCompleter.completeError(e, st);
        }
        rethrow;
      }
      if (serverCompleter != null && !serverCompleter.isCompleted) {
        serverCompleter.complete(server);
      }
      flow.startTimer(timeout);
      return await flow.result.future;
    } finally {
      _live.remove(flow);
      if (identical(_flowOf[this], flow)) {
        _flowOf[this] = null;
      }
      flow.cancelTimer();
      // Wait for the socket to be released when this was the last flow, so
      // the port is free again by the time the caller sees the result.
      await shared.remove(flow);
    }
  }

  /// Cancels the flow this instance started with [listenForSingleResponse].
  ///
  /// Its future completes with `null`, and the server closes when it was the
  /// last flow on it. Unlike [cancelOwner] this never touches another flow, not
  /// even a newer one from the same [ownerId] that replaced this one.
  ///
  /// Returns whether this call ended a pending flow. It returns `false` when
  /// there is nothing to cancel, or when the flow had already ended (a
  /// redirect arrived, it timed out, or it was cancelled), so its result stands.
  ///
  /// Use one instance per flow. When one instance starts a second flow, this
  /// reaches only the most recent one.
  bool cancel() {
    final flow = _flowOf[this];
    if (flow == null || flow.settled) {
      return false;
    }
    flow.settle(null);
    return true;
  }

  /// Cancels every pending flow started with [ownerId] in this isolate.
  ///
  /// Each cancelled [listenForSingleResponse] completes with `null`, and a
  /// shared server closes once its last flow is gone. Returns how many flows
  /// were cancelled.
  static int cancelOwner(String ownerId) {
    var cancelled = 0;
    for (final flow in [..._live]) {
      if (flow.config.ownerId == ownerId && !flow.settled) {
        flow.settle(null);
        cancelled++;
      }
    }
    return cancelled;
  }

  /// Cancels every pending flow in this isolate, whoever started it.
  ///
  /// Returns how many flows were cancelled.
  static int cancelAll() {
    var cancelled = 0;
    for (final flow in [..._live]) {
      if (!flow.settled) {
        flow.settle(null);
        cancelled++;
      }
    }
    return cancelled;
  }

  static final Set<_Flow> _live = {};
  static final Expando<_Flow> _flowOf = Expando<_Flow>('OidcLoopbackListener');
  static final Map<int, _SharedServer> _servers = {};
  static final Map<int, Future<void>> _closing = {};
}

/// One pending flow registered on a [_SharedServer].
class _Flow {
  _Flow(this.config);

  final OidcLoopbackListener config;
  final Completer<Uri?> result = Completer<Uri?>();
  Timer? _timer;

  bool get settled => result.isCompleted;

  void startTimer(Duration? timeout) {
    if (timeout == null || settled) {
      return;
    }
    _timer = Timer(timeout, () {
      if (!settled) {
        result.completeError(
          TimeoutException('Loopback listener timed out', timeout),
        );
      }
    });
  }

  void cancelTimer() => _timer?.cancel();

  void settle(Uri? value) {
    if (!settled) {
      result.complete(value);
    }
  }
}

/// The loopback families a flow's redirect host needs.
///
/// Only loopback addresses are ever bound. A host that is not a loopback
/// address (`::`, `0.0.0.0`, a LAN address, an unparseable name) is treated
/// like no host at all: `127.0.0.1`. Honoring it would expose the listener on
/// other interfaces.
class _Want {
  const _Want(
    this.host, {
    required this.ipv4,
    required this.ipv6,
    required this.v4,
    this.ipv6Optional = false,
  });

  factory _Want.of(String? host) {
    final h = host ?? '';
    if (h.toLowerCase() == 'localhost') {
      return _Want(
        h,
        ipv4: true,
        ipv6: true,
        v4: InternetAddress.loopbackIPv4,
        ipv6Optional: true,
      );
    }
    final address = InternetAddress.tryParse(h);
    if (address != null &&
        address.isLoopback &&
        address.type == InternetAddressType.IPv6) {
      return _Want(
        h,
        ipv4: false,
        ipv6: true,
        v4: InternetAddress.loopbackIPv4,
      );
    }
    // Any 127.x.y.z literal is loopback; bind that very address, not 127.0.0.1.
    final v4 =
        address != null &&
            address.isLoopback &&
            address.type == InternetAddressType.IPv4
        ? address
        : InternetAddress.loopbackIPv4;
    return _Want(h, ipv4: true, ipv6: false, v4: v4);
  }

  final String host;
  final bool ipv4;
  final bool ipv6;

  /// The IPv4 loopback address to bind when [ipv4] is set.
  final InternetAddress v4;

  /// The IPv6 socket is best effort (the `localhost` case).
  final bool ipv6Optional;
}

/// A bound loopback server plus the flows it serves.
class _SharedServer {
  _SharedServer(this.port, {this.registered = true, String? host}) {
    final after = OidcLoopbackListener._closing[port] ?? Future<void>.value();
    final first = _Want.of(host);
    bound = after
        .then(
          (_) => HttpServer.bind(
            first.ipv4 ? first.v4 : InternetAddress.loopbackIPv6,
            port,
            v6Only: !first.ipv4,
          ),
        )
        .then((server) {
          _attach(server, ipv4: first.ipv4);
          if (first.ipv4) {
            _bound4.add(first.v4.address);
          }
          return server;
        });
    // A failed bind must not poison later flows on this port, and must not be
    // reported as unhandled if every waiting flow already moved on.
    bound.then<void>(
      (_) {},
      onError: (Object _) {
        _unregister();
      },
    );
  }

  final int port;
  final bool registered;
  final List<HttpServer> _sockets = [];

  final Set<String> _bound4 = {};
  bool _has6 = false;
  bool _triedOptional6 = false;
  Future<void> _ensureChain = Future<void>.value();

  /// Makes sure every loopback family [want] needs is bound on [port], once
  /// [bound] has the first socket. A flow that joins a shared port can name a
  /// different family than the flow that created the server.
  ///
  /// A required family that cannot be bound throws a [SocketException]; the
  /// IPv6 half of `localhost` is best effort and never throws.
  Future<void> ensure(_Want want) {
    final run = _ensureChain.then((_) async {
      final actualPort = (await bound).port;
      if (want.ipv4 && !_bound4.contains(want.v4.address)) {
        _attach(await _bindOrExplain(want.v4, actualPort, want), ipv4: true);
        _bound4.add(want.v4.address);
      }
      if (want.ipv6 && !_has6) {
        if (want.ipv6Optional) {
          if (!_triedOptional6) {
            _triedOptional6 = true;
            try {
              _attach(
                await HttpServer.bind(
                  InternetAddress.loopbackIPv6,
                  actualPort,
                  v6Only: true,
                ),
                ipv4: false,
              );
            } catch (_) {
              // No IPv6, or the port is taken there: the browser reaches us
              // over IPv4.
            }
          }
        } else {
          _attach(
            await _bindOrExplain(
              InternetAddress.loopbackIPv6,
              actualPort,
              want,
            ),
            ipv4: false,
          );
        }
      }
    });
    _ensureChain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<HttpServer> _bindOrExplain(
    InternetAddress address,
    int actualPort,
    _Want want,
  ) async {
    try {
      return await HttpServer.bind(address, actualPort, v6Only: true);
    } on SocketException catch (e) {
      throw SocketException(
        'This flow redirects to ${want.host} on port $actualPort, but the '
        'listener already serving that port could not also bind '
        '${address.address} (the address that failed): ${e.message}',
        osError: e.osError,
        address: address,
        port: actualPort,
      );
    }
  }

  void _attach(HttpServer server, {required bool ipv4}) {
    if (!ipv4) {
      _has6 = true;
    }
    _sockets.add(server);
    server.listen(
      _handle,
      onError: (Object _) => _settleAll(),
      onDone: _settleAll,
    );
  }

  late final Future<HttpServer> bound;
  final List<_Flow> flows = [];

  void _unregister() {
    if (registered && identical(OidcLoopbackListener._servers[port], this)) {
      OidcLoopbackListener._servers.remove(port);
    }
  }

  void add(_Flow flow) {
    final owner = flow.config.ownerId;
    if (owner != null) {
      for (final old in flows.where((f) => f.config.ownerId == owner)) {
        old.settle(null);
      }
      flows.removeWhere((f) => f.config.ownerId == owner);
    }
    flows.add(flow);
  }

  Future<void> remove(_Flow flow) {
    flow.settle(null);
    flows.remove(flow);
    if (flows.isEmpty) {
      _unregister();
      final closed = bound.then<void>(
        (_) => Future.wait(
          _sockets.map(
            (s) => s.close(force: true).then<void>((_) {}, onError: (_) {}),
          ),
        ),
        onError: (Object _) {},
      );
      OidcLoopbackListener._closing[port] = closed;
      unawaited(
        closed.whenComplete(() {
          if (identical(OidcLoopbackListener._closing[port], closed)) {
            OidcLoopbackListener._closing.remove(port);
          }
        }),
      );
      return closed;
    }
    return Future<void>.value();
  }

  void _settleAll() {
    // Historical behavior: a genuine IO error ends the flow with null.
    for (final f in flows) {
      f.settle(null);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      await _route(request);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _route(HttpRequest request) async {
    final active = flows.where((f) => !f.settled).toList();
    request.response.headers.contentType = ContentType.html;
    if (active.isEmpty) {
      request.response.statusCode = HttpStatus.gone;
      request.response.write(oidcExpiredHtmlPage);
      await request.response.close();
      return;
    }
    // POST is how a form_post authorization response arrives; anything else is
    // a genuine mismatch.
    if (request.method != 'GET' && request.method != 'POST') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      final body = active.first.config.methodMismatchResponse;
      if (body != null) {
        request.response.write(body);
      }
      await request.response.close();
      return;
    }

    // Read the form_post body BEFORE answering, and fold it into the query
    // string. Downstream parses one Uri and does not care which transport
    // carried each parameter.
    var res = request.uri;
    if (request.method == 'POST') {
      final posted = await _readFormBody(request);
      if (posted.isNotEmpty) {
        res = res.replace(queryParameters: {...res.queryParameters, ...posted});
      }
    }

    final requestState = res.queryParameters['state'];
    final isRelayHop = res.queryParameters.containsKey(
      kOidcFragmentRelayMarker,
    );

    // First hop of a fragment response: the fragment (and so the `state` it
    // carries) never reached us, so this request cannot be attributed yet.
    // Relay it before routing, whatever the number of waiting flows; the
    // second hop carries the state.
    final relayFlow =
        requestState == null && request.method == 'GET' && !isRelayHop
        ? active.where((f) => f.config.captureFragment).firstOrNull
        : null;

    final _Flow? target;
    if (relayFlow != null) {
      target = relayFlow;
    } else if (requestState != null) {
      // The flow that expects this state; failing that, a flow that expects no
      // state at all.
      target =
          active.where((f) => f.config.state == requestState).firstOrNull ??
          active.where((f) => f.config.state == null).firstOrNull ??
          // Nobody expects it. With exactly ONE flow waiting the response can
          // only be meant for it, so it gets it and fails at once on the
          // state mismatch ("Didn't receive correct state value"), as a
          // single-flow listener always did.
          (active.length == 1 ? active.first : null);
    } else {
      // No state at all (an end-session redirect that does not echo it, or a
      // response with the state stripped). The sole waiter gets it; of
      // several, only a flow that expects no state can claim it.
      target = active.length == 1
          ? active.first
          : active.where((f) => f.config.state == null).firstOrNull;
    }
    if (target == null) {
      // Two or more flows waiting and nothing says whose this is: ignore it,
      // so it cannot settle the wrong manager's flow. They end at their own
      // flowTimeoutSeconds.
      request.response.statusCode = HttpStatus.gone;
      request.response.write(oidcExpiredHtmlPage);
      await request.response.close();
      return;
    }
    final config = target.config;

    final targetPath = config.path;
    if (targetPath != null &&
        !_listsAreEqual(
          request.uri.pathSegments,
          Uri(path: targetPath).pathSegments,
        )) {
      request.response.statusCode = HttpStatus.notFound;
      if (config.notFoundResponse != null) {
        request.response.write(config.notFoundResponse);
      }
      await request.response.close();
      return;
    }

    // Fragment recovery: the browser has already dropped the fragment on the
    // way in, so the first request cannot carry it. Answer with the relay page
    // and keep listening; the script re-requests with the fragment promoted to
    // the query string and tagged with the marker.
    //
    // GET only. A fragment can only ride a GET navigation -- a form POST's
    // response is in its BODY, already folded into `res` above, and the relay
    // page's re-request carries location.search/hash but never a request body.
    // Relaying a POST therefore destroys the very response it is trying to
    // recover: observed live as every form_post hybrid/implicit module failing
    // with "Couldn't resolve the response mode" because `state` arrived in the
    // POST body and was dropped.
    final needsRelay =
        relayFlow != null ||
        (requestState != null &&
            config.captureFragment &&
            request.method == 'GET' &&
            !isRelayHop);
    if (needsRelay) {
      request.response.write(oidcFragmentRelayHtmlPage);
      await request.response.close();
      return;
    }
    if (res.queryParameters.containsKey(kOidcFragmentRelayMarker)) {
      // Strip the transport marker; it is not part of the OIDC response.
      res = res.replace(
        queryParameters: {...res.queryParameters}
          ..remove(kOidcFragmentRelayMarker),
      );
    }

    request.response.write(
      config.successfulPageResponse ?? oidcDefaultHtmlPage,
    );
    await request.response.close();
    target.settle(res);
  }
}

/// Reads an `application/x-www-form-urlencoded` request body.
///
/// Returns an empty map for any other content type, so a POST that is not a
/// form_post response degrades to "no extra parameters" rather than throwing.
Future<Map<String, String>> _readFormBody(HttpRequest request) async {
  final contentType = request.headers.contentType;
  if (contentType?.mimeType != 'application/x-www-form-urlencoded') {
    return const {};
  }
  // The charset the OP declared, defaulting to the form-urlencoded default.
  final encoding = Encoding.getByName(contentType?.charset) ?? utf8;
  final body = await encoding.decodeStream(request);
  if (body.isEmpty) {
    return const {};
  }
  return Uri.splitQueryString(body);
}

bool _listsAreEqual(List<String> list1, List<String> list2) {
  if (list1.length != list2.length) {
    return false;
  }
  for (var i = 0; i < list1.length; i++) {
    final p1 = list1[i];
    final p2 = list2[i];
    if (p1 != p2) {
      return false;
    }
  }
  return true;
}

/// Query key marking a request as the second hop of the fragment relay.
///
/// Named with a leading underscore so it cannot collide with an OAuth or OIDC
/// response parameter, and stripped before the Uri is returned.
const kOidcFragmentRelayMarker = '_oidc_fragment_relay';

/// Page served on the first hit when `captureFragment` is on.
///
/// The browser has already discarded the fragment by the time the request
/// arrives, so the only place it still exists is the address bar of the page
/// being served right now. The script promotes `location.hash` into the query
/// string and re-requests, which is the one way a server can observe it.
///
/// `location.replace` is used rather than an assignment so the relay does not
/// add a history entry the user can go "back" into.
const oidcFragmentRelayHtmlPage =
    '''
<html>

<head>
  <meta charset="utf-8">
  <title>Flutter Oidc Redirect</title>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
</head>

<body>
Completing sign-in&hellip;
<script>
(function () {
  var hash = window.location.hash ? window.location.hash.substring(1) : '';
  var search = window.location.search ? window.location.search.substring(1) : '';
  var parts = [];
  if (search) { parts.push(search); }
  if (hash) { parts.push(hash); }
  parts.push('$kOidcFragmentRelayMarker=1');
  window.location.replace(window.location.pathname + '?' + parts.join('&'));
})();
</script>
</body>

</html>
''';

/// The default html page to display to the user.
const oidcDefaultHtmlPage = '''
<html>

<head>
  <meta charset="utf-8">
  <title>Flutter Oidc Redirect</title>
  <meta http-equiv='refresh' content='10;url=https://google.com'>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">  
</head>

<body>Please return to the app.</body>

</html>
''';

/// Page shown when a redirect arrives whose `state` matches no pending sign-in
/// and cannot be given to a flow, for example a stale browser tab from an
/// abandoned attempt while two or more flows are waiting.
///
/// With exactly one flow waiting, such a redirect goes to that flow instead, so
/// it fails at once on the state mismatch.
const oidcExpiredHtmlPage = '''
<html>

<head>
  <meta charset="utf-8">
  <title>Flutter Oidc Redirect</title>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
</head>

<body>This sign-in has expired. Please return to the app and try again.</body>

</html>
''';
