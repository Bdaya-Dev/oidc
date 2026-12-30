// Shared body of the #503 chain tests; see chain_503_test.dart (flutter drive)
// and ../patrol_test/chain_503_test.dart (iOS CI) for the two harnesses.
// Regression harness for Bdaya-Dev/oidc#503 (iOS only).
// Chains endSessionApple straight into authorizeApple against an in-process
// loopback stub that 302-redirects immediately to the custom scheme, so the
// ASWebAuthenticationSession completion handler fires while the previous
// SFAuthenticationViewController is still appearing/dismissing.
// FAIL (a call that never completes, reported as "hung") = bug present.
// Ephemeral sessions run unattended. Standard sessions (preferEphemeral=false,
// the configuration #503 was reported with) show the system consent alert before
// every flow, and nothing here taps it, so their chain rounds run only with
// --dart-define=CHAIN_STANDARD=true while someone taps Continue each time.
// _consentAlertTest covers standard sessions in unattended runs.
// Every call's native events, read from the public nativeBrowserEvents()
// stream, are checked against how the call ended (native_flow_events.dart).
// registerNativeStubTests holds the stub tests that also run on macOS, through
// native_stub_test.dart on hosted runners (see that file).
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart'
    show addTearDown, expect, isEmpty, isFalse;
import 'package:oidc/oidc.dart' show OidcNativeOptionsApple;
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

import 'native_flow_events.dart';

const _scheme = 'com.bdayadev.oidc.example';
const _rounds = int.fromEnvironment('CHAIN_ROUNDS', defaultValue: 5);
const _gaps = String.fromEnvironment('CHAIN_GAPS', defaultValue: '0');
const _stubDelayMs = int.fromEnvironment('STUB_DELAY_MS');
const _waitSeconds = int.fromEnvironment('CHAIN_WAIT_S', defaultValue: 20);
const _standard = bool.fromEnvironment('CHAIN_STANDARD');

/// Test timeout for a body that awaits [calls] plugin calls one after another.
/// Each call may take up to CHAIN_WAIT_S before it is reported as hung, so the
/// test timeout grows with it and a slow simulator gets a HUNG report naming
/// the call instead of a bare test timeout. Two minutes cover setup.
Duration _boundFor(int calls) => Duration(seconds: calls * _waitSeconds + 120);

/// Only iOS has a presentation probe: there the coordinator reports each
/// sheet (sheetSeen) and its settle gate (settled); macOS reports neither.
final _observesSheets = Platform.isIOS;

/// One request the stub received.
typedef _Seen = ({String path, String? state, HttpHeaders headers});

/// The loopback stand-in for an authorization server. Records every request
/// in [seen] when given.
Future<HttpServer> _stub({List<_Seen>? seen}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    seen?.add((
      path: req.uri.path,
      state: req.uri.queryParameters['state'],
      headers: req.headers,
    ));
    if (_stubDelayMs > 0) {
      // ignore: use_named_constants, avoid_redundant_argument_values
      await Future<void>.delayed(const Duration(milliseconds: _stubDelayMs));
    }
    final q = req.uri.queryParameters;
    final state = {if (q['state'] != null) 'state': q['state']};
    if (req.uri.path == '/hold') {
      // A sign-in page that never redirects: only flowTimeoutSeconds ends it.
      print('[stub] /hold -> 200');
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write('<!doctype html><title>hold</title><p>Waiting.</p>');
      await req.response.close();
      return;
    }
    final target = switch (req.uri.path) {
      '/end' => Uri.parse('$_scheme:/logout').replace(queryParameters: state),
      '/denied' => Uri.parse(
        '$_scheme:/cb',
      ).replace(queryParameters: {'error': 'access_denied', ...state}),
      '/auth' => Uri.parse(
        '$_scheme:/cb',
      ).replace(queryParameters: {'code': 'stub-code', ...state}),
      // Anything else (a favicon, say) must not end a flow.
      _ => null,
    };
    if (target == null) {
      print('[stub] ${req.uri.path} -> 404');
      req.response.statusCode = 404;
      await req.response.close();
      return;
    }
    print('[stub] ${req.uri.path} -> 302 $target');
    req.response
      ..statusCode = 302
      ..headers.set('location', target.toString());
    await req.response.close();
  });
  return server;
}

/// Outcome of one call: "ok", "cancelled" (USER_CANCELLED) or "error:<code>";
/// "HUNG" when it never completes. Never throws.
Future<String> _outcome(Future<String?> f) async {
  try {
    final r = await f.timeout(const Duration(seconds: _waitSeconds));
    return r == null ? 'null' : 'ok';
  } on TimeoutException {
    return 'HUNG';
  } on PlatformException catch (e) {
    return e.code == 'USER_CANCELLED' ? 'cancelled' : 'error:${e.code}';
  } catch (e) {
    return 'error:$e';
  }
}

/// Every native event of the engine during one test, in arrival order, from
/// the stream apps read ([OidcPlatform.nativeBrowserEvents]). The plugin's
/// event channel has a single native sink, so each test holds the one
/// subscription.
class _Events {
  _Events._();

  /// Subscribes before the test's first call; cancelled at tear-down.
  factory _Events.start() {
    final events = _Events._();
    events._sub = OidcPlatform.instance.nativeBrowserEvents().listen((e) {
      if (e is OidcBrowserNativeWarningEvent) {
        print('[chain503] warn ${e.code} flow=${e.flowId} ${e.details}');
      }
      events._all.add(e);
      events._added.add(null);
    });
    addTearDown(events._stop);
    return events;
  }

  final _all = <OidcNativeBrowserEvent>[];
  final _added = StreamController<void>.broadcast(sync: true);
  late final StreamSubscription<OidcNativeBrowserEvent> _sub;

  Future<void> _stop() async {
    await _sub.cancel();
    await _added.close();
  }

  /// Every event so far, in arrival order.
  List<OidcNativeBrowserEvent> get all => List.unmodifiable(_all);

  /// The number of events so far; pass it to [flowsSince] after a step.
  int get mark => _all.length;

  /// The ids of the flows whose opening event arrived after [from], in
  /// order. The coordinator numbers flows as their calls arrive, and calls
  /// from one isolate arrive in the order they were made.
  List<String> flowsSince(int from) => [
    for (final e in _all.skip(from))
      if (e is OidcBrowserOpeningEvent) e.flowId ?? '(no flow id)',
  ];

  /// The events of flow [id], in arrival order.
  List<OidcNativeBrowserEvent> of(String id) => [
    for (final e in _all)
      if (e.flowId == id) e,
  ];

  /// Waits until [done] holds, re-checking at each new event; false if it
  /// still does not hold after [within].
  Future<bool> until(
    bool Function() done, {
    Duration within = const Duration(seconds: 10),
  }) async {
    if (done()) return true;
    try {
      await _added.stream.firstWhere((_) => done()).timeout(within);
      return true;
    } on TimeoutException {
      return done();
    }
  }
}

/// One call of a step, as [_flowProblems] checks it.
class _Call {
  const _Call(this.outcome, {this.redirect, this.queued, this.opens});

  /// From [_outcome].
  final String outcome;

  /// What the redirect must carry when [outcome] is "ok".
  final ExpectedRedirect? redirect;

  /// See [flowEventProblems].
  final bool? queued;

  /// See [flowEventProblems].
  final bool? opens;
}

const _endRedirect = ExpectedRedirect(scheme: _scheme, hasCode: false);
const _authRedirect = ExpectedRedirect(scheme: _scheme, hasCode: true);

FlowEnd? _endOf(String outcome) => switch (outcome) {
  'ok' => FlowEnd.redirect,
  'cancelled' => FlowEnd.cancelled,
  'error:SUPERSEDED' => FlowEnd.superseded,
  'error:TIMEOUT' => FlowEnd.timedOut,
  _ => null,
};

/// Waits for the flows of the calls made since [from] (one per entry of
/// [calls], in call order) to finish reporting, then checks each one's
/// events against its outcome. Returns the problems, each prefixed by
/// [what].
Future<List<String>> _flowProblems(
  _Events events,
  int from,
  String what,
  List<_Call> calls, {
  required bool ephemeral,
}) async {
  bool finished() {
    final ids = events.flowsSince(from);
    return ids.length >= calls.length &&
        ids
            .take(calls.length)
            .every(
              (id) =>
                  flowFinished(events.of(id), observesSheets: _observesSheets),
            );
  }

  final complete = await events.until(finished);
  final ids = events.flowsSince(from);
  if (ids.length != calls.length) {
    return ['$what: ${ids.length} flows opened for ${calls.length} calls'];
  }
  final problems = <String>[
    if (!complete) '$what: flows $ids had not finished reporting after 10 s',
    for (final p in presentationOrderProblems(events.all, ids)) '$what: $p',
  ];
  for (final (i, call) in calls.indexed) {
    final label =
        '$what, call ${i + 1} of ${calls.length} (flow ${ids[i]}, '
        '${call.outcome})';
    final end = _endOf(call.outcome);
    if (end == null) {
      problems.add('$label: unexpected outcome');
      continue;
    }
    problems.addAll(
      flowEventProblems(
        events.of(ids[i]),
        end: end,
        sessionType: ephemeral
            ? OidcNativeSessionType.ephemeral
            : OidcNativeSessionType.standard,
        redirect: call.redirect,
        queued: call.queued,
        opens: call.opens,
        observesSheets: _observesSheets,
      ).map((p) => '$label: $p'),
    );
  }
  return problems;
}

/// Registers one test with the surrounding harness: `testWidgets` for the
/// `flutter drive` runner, `patrolTest` for the iOS CI job.
typedef Chain503Register =
    void Function(String name, Future<void> Function() body, Duration timeout);

/// Registers the #503 chain tests and the native event checks. CHAIN_STANDARD
/// =true adds the standard-session rounds, which need someone to tap Continue
/// on the consent alert.
void registerChain503Tests(Chain503Register register) {
  for (final ephemeral in [if (_standard) false, true]) {
    _chainTests(register, ephemeral: ephemeral);
  }
  registerNativeStubTests(register);
  _modalTest(register);
  _consentAlertTest(register);
}

/// Registers the stub tests that need neither a second caller nor a tap, so
/// they also run on macOS: the end-session, sign-in and error round trips,
/// additionalHeaderFields, a programmatic cancel and flowTimeoutSeconds.
void registerNativeStubTests(Chain503Register register) {
  _roundTripTest(register);
  _headersTest(register);
  _cancelTest(register);
  _timeoutTest(register);
}

void _chainTests(Chain503Register register, {required bool ephemeral}) {
  final kind = ephemeral ? 'ephemeral' : 'standard';

  register(
    '$kind: end-session then authorize chain completes (#503)',
    () async {
      final server = await _stub();
      final base = 'http://127.0.0.1:${server.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final sw = Stopwatch()..start();
      void log(String m) => print('[chain503 +${sw.elapsedMilliseconds}ms] $m');
      final failures = <String>[];
      final gaps = _gaps.split(',').map(int.parse).toList();
      // The events are checked after the last round: waiting for a flow's
      // events between two calls would give its sheet time to leave, which
      // is the window these chains have to hit.
      final from = events.mark;
      final calls = <_Call>[];
      for (var i = 0; i < _rounds; i++) {
        final gap = gaps[i % gaps.length];
        for (final step in ['end', 'auth']) {
          if (step == 'auth' && gap > 0) {
            await Future<void>.delayed(Duration(milliseconds: gap));
          }
          log("round $i: $step START (gap ${step == "auth" ? gap : 0}ms)");
          final outcome = await _outcome(
            step == 'end'
                ? api.endSessionApple(
                    '$base/end?state=s$i',
                    '$_scheme:/logout',
                    _scheme,
                    ephemeral,
                    {},
                  )
                : api.authorizeApple(
                    '$base/auth?state=s$i',
                    '$_scheme:/cb',
                    _scheme,
                    ephemeral,
                    {},
                  ),
          );
          log('round $i: $step DONE $outcome');
          if (outcome == 'HUNG') {
            failures.add(
              'round $i $step hung (no completion in '
              '${_waitSeconds}s)',
            );
            // free the plugin so later rounds can proceed
            try {
              await api.cancelApple();
            } catch (_) {}
            continue;
          }
          // Nothing here cancels or replaces a call, so each returns its
          // redirect.
          final wrong = outcomeProblem('round $i $step', outcome);
          if (wrong != null) failures.add(wrong);
          // The previous call had settled before this one started, so this
          // one never waits for a sheet to go.
          calls.add(
            _Call(
              outcome,
              redirect: step == 'end' ? _endRedirect : _authRedirect,
              queued: false,
            ),
          );
        }
      }
      // A hung call is already a failure, and its flow never finishes
      // reporting.
      if (calls.length == 2 * _rounds) {
        failures.addAll(
          await _flowProblems(
            events,
            from,
            'end then auth, $_rounds rounds',
            calls,
            ephemeral: ephemeral,
          ),
        );
      }
      await server.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    // Each round awaits an end-session and an authorize.
    _boundFor(2 * _rounds),
  );

  // Two OidcUserManager instances share the one plugin, so these callers are
  // just independent callers of the same OidcAppleHostApi.
  register('$kind: two managers, concurrent and chained flows all complete '
      '(#503)', () async {
    final stub = await _stub();
    final base = 'http://127.0.0.1:${stub.port}';
    final api = OidcAppleHostApi();
    final events = _Events.start();
    final failures = <String>[];
    Future<String?> auth(String tag, int i) => api.authorizeApple(
      '$base/auth?state=$tag$i',
      '$_scheme:/cb',
      _scheme,
      ephemeral,
      {},
    );
    Future<String?> end(String tag, int i) => api.endSessionApple(
      '$base/end?state=$tag$i',
      '$_scheme:/logout',
      _scheme,
      ephemeral,
      {},
    );
    void check(String what, List<String> outcomes, {int okAtLeast = 1}) {
      print('[chain503] $what -> $outcomes');
      if (outcomes.contains('HUNG')) failures.add('$what hung: $outcomes');
      if (outcomes.where((o) => o == 'ok').length < okAtLeast) {
        failures.add('$what: no manager got a result: $outcomes');
      }
      // The last caller always wins and must succeed.
      if (outcomes.last != 'ok') {
        failures.add('$what: last caller not ok: $outcomes');
      }
    }

    // Checks each call's events, unless a call hung (already a failure, and
    // its flow never finishes reporting).
    Future<void> checkEvents(String what, int from, List<_Call> calls) async {
      if (calls.any((c) => c.outcome == 'HUNG')) return;
      failures.addAll(
        await _flowProblems(events, from, what, calls, ephemeral: ephemeral),
      );
    }

    for (var i = 0; i < (_rounds > 6 ? 6 : _rounds); i++) {
      // A and B start at the same instant: B supersedes A. A started first,
      // so B queues behind A's sheet. A either redirected before its cancel
      // took effect or ends superseded; its events must say which.
      var what = 'round $i concurrent A+B';
      var from = events.mark;
      var outcomes = await Future.wait([
        _outcome(auth('A', i)),
        _outcome(auth('B', i)),
      ]);
      check(what, outcomes);
      void checkReplaced() {
        final wrong = outcomeProblem(
          '$what, A',
          outcomes[0],
          allowed: const {'ok', 'error:SUPERSEDED'},
        );
        if (wrong != null) failures.add(wrong);
      }

      checkReplaced();
      await checkEvents(what, from, [
        _Call(outcomes[0], redirect: _authRedirect, queued: false),
        _Call(outcomes[1], redirect: _authRedirect, queued: true),
      ]);
      // A and B and C rapid fire: B is superseded by C before it ever presents.
      what = 'round $i rapid A+B+C';
      from = events.mark;
      outcomes = await Future.wait([
        _outcome(auth('A', i)),
        _outcome(auth('B', i)),
        _outcome(auth('C', i)),
      ]);
      check(what, outcomes);
      checkReplaced();
      if (outcomes[1] != 'error:SUPERSEDED') {
        failures.add(
          '$what: B, queued behind A, ended ${outcomes[1]}, not '
          'superseded by C',
        );
      }
      await checkEvents(what, from, [
        _Call(outcomes[0], redirect: _authRedirect, queued: false),
        _Call(outcomes[1], queued: true, opens: false),
        _Call(outcomes[2], redirect: _authRedirect, queued: true),
      ]);
      // Chained across managers: A's end-session, then B's authorize with no
      // gap. A's call returns only once its sheet is gone, so B never waits.
      what = 'round $i chained A end -> B auth';
      from = events.mark;
      final a = await _outcome(end('A', i));
      final b = await _outcome(auth('B', i));
      check(what, [a, b], okAtLeast: 2);
      await checkEvents(what, from, [
        _Call(a, redirect: _endRedirect, queued: false),
        _Call(b, redirect: _authRedirect, queued: false),
      ]);
      // Chained without awaiting A: B starts the moment A's future completes.
      what = 'round $i A then-B';
      from = events.mark;
      final f = end('A', i);
      final g = f.then((_) => auth('B', i));
      final thenOutcomes = [await _outcome(f), await _outcome(g)];
      check(what, thenOutcomes, okAtLeast: 2);
      await checkEvents(what, from, [
        _Call(thenOutcomes[0], redirect: _endRedirect, queued: false),
        _Call(thenOutcomes[1], redirect: _authRedirect, queued: false),
      ]);
    }
    await stub.close(force: true);
    expect(failures, isEmpty, reason: failures.join('; '));
    // Each round waits at most 6 times in a row: once for the concurrent pair,
    // once for the rapid triple, and twice for each chained pair.
  }, _boundFor(6 * (_rounds > 6 ? 6 : _rounds)));
}

void _roundTripTest(Chain503Register register) {
  // One end-session, one sign-in and one sign-in the server refuses, each
  // through the stub: the call returns the stub's redirect unchanged, and
  // nativeBrowserEvents() reports opening, opened, the sheet, the redirect
  // (with the right code, state and error flags) and the settle, in order.
  register(
    'ephemeral: end-session, sign-in and error redirects report their native '
    'events (#520)',
    () async {
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final failures = <String>[];
      Future<void> run(
        String what,
        Future<String?> Function() call,
        Uri expected,
        ExpectedRedirect redirect,
      ) async {
        final from = events.mark;
        String? url;
        var outcome = 'ok';
        try {
          url = await call().timeout(const Duration(seconds: _waitSeconds));
        } on TimeoutException {
          failures.add('$what hung (no completion in ${_waitSeconds}s)');
          try {
            await api.cancelApple();
          } catch (_) {}
          return;
        } on PlatformException catch (e) {
          outcome = 'error:${e.code}';
        }
        final p =
            outcomeProblem(what, outcome) ??
            redirectUrlProblem(what, url, expected);
        if (p != null) failures.add(p);
        failures.addAll(
          await _flowProblems(events, from, what, [
            _Call(outcome, redirect: redirect, queued: false),
          ], ephemeral: true),
        );
      }

      await run(
        'end-session',
        () => api.endSessionApple(
          '$base/end?state=e1',
          '$_scheme:/logout',
          _scheme,
          true,
          {},
        ),
        Uri.parse('$_scheme:/logout?state=e1'),
        _endRedirect,
      );
      await run(
        'sign-in',
        () => api.authorizeApple(
          '$base/auth?state=a1',
          '$_scheme:/cb',
          _scheme,
          true,
          {},
        ),
        Uri.parse('$_scheme:/cb?code=stub-code&state=a1'),
        _authRedirect,
      );
      await run(
        'refused sign-in',
        () => api.authorizeApple(
          '$base/denied?state=d1',
          '$_scheme:/cb',
          _scheme,
          true,
          {},
        ),
        Uri.parse('$_scheme:/cb?error=access_denied&state=d1'),
        const ExpectedRedirect(scheme: _scheme, hasCode: false, hasError: true),
      );
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    _boundFor(3),
  );
}

/// Whether this OS sends ASWebAuthenticationSession.additionalHeaderFields
/// (iOS 17.4, macOS 14.4); throws if the version can't be read.
bool _sendsAdditionalHeaders() {
  final v = RegExp(r'(\d+)\.(\d+)').firstMatch(Platform.operatingSystemVersion);
  if (v == null) {
    throw StateError('no OS version in "${Platform.operatingSystemVersion}"');
  }
  final version = (int.parse(v[1]!), int.parse(v[2]!));
  final (major, minor) = Platform.isIOS ? (17, 4) : (14, 4);
  return version.$1 > major || (version.$1 == major && version.$2 >= minor);
}

void _headersTest(Chain503Register register) {
  // The header set through OidcNativeOptionsApple reaches the stub on the
  // sign-in's first request, and a sign-in without the option sends none.
  // Before iOS 17.4 / macOS 14.4 the option is documented as ignored, so
  // there the header must be absent.
  register(
    'ephemeral: additionalHeaderFields reach the sign-in request (#520)',
    () async {
      final seen = <_Seen>[];
      final stub = await _stub(seen: seen);
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final sends = _sendsAdditionalHeaders();
      const header = 'X-Oidc-E2e';
      final failures = <String>[];
      for (final (state, options) in [
        (
          'h1',
          const OidcNativeOptionsApple(
            additionalHeaderFields: {header: 'h1'},
          ).toJson(),
        ),
        ('h0', <String, Object?>{}),
      ]) {
        final from = events.mark;
        final outcome = await _outcome(
          api.authorizeApple(
            '$base/auth?state=$state',
            '$_scheme:/cb',
            _scheme,
            true,
            options,
          ),
        );
        if (outcome == 'HUNG') {
          failures.add('sign-in $state hung');
          try {
            await api.cancelApple();
          } catch (_) {}
          continue;
        }
        final wrong = outcomeProblem('sign-in $state', outcome);
        if (wrong != null) failures.add(wrong);
        failures.addAll(
          await _flowProblems(events, from, 'sign-in $state', [
            _Call(outcome, redirect: _authRedirect, queued: false),
          ], ephemeral: true),
        );
        final requests = seen
            .where((r) => r.path == '/auth' && r.state == state)
            .toList();
        if (requests.isEmpty) {
          failures.add('sign-in $state: the stub saw no /auth request');
          continue;
        }
        final want = state == 'h1' && sends ? 'h1' : null;
        final got = requests.first.headers.value(header);
        if (got != want) {
          failures.add(
            'sign-in $state on ${Platform.operatingSystemVersion}: '
            '$header was ${got ?? 'absent'}, expected ${want ?? 'absent'}',
          );
        }
      }
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    _boundFor(2),
  );
}

void _cancelTest(Chain503Register register) {
  // cancelApple on a sign-in whose page is up: the call ends USER_CANCELLED
  // and the stream reports a cancelled event. On iOS the cancel waits for
  // the sheet to be seen first, so it never races the sheet's appearance.
  register(
    'ephemeral: a cancelled sign-in ends with a cancelled event (#520)',
    () async {
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final from = events.mark;
      final pending = _outcome(
        api.authorizeApple(
          '$base/hold?state=c1',
          '$_scheme:/cb',
          _scheme,
          true,
          {},
        ),
      );
      bool up() {
        final ids = events.flowsSince(from);
        if (ids.isEmpty) return false;
        return events
            .of(ids.first)
            .any(
              (e) => _observesSheets
                  ? e is OidcBrowserNativeWarningEvent && e.code == 'sheetSeen'
                  : e is OidcBrowserOpenedEvent,
            );
      }

      final failures = <String>[];
      if (!await events.until(
        up,
        within: const Duration(seconds: _waitSeconds),
      )) {
        failures.add('the sign-in page was not up after ${_waitSeconds}s');
      }
      await api.cancelApple();
      final outcome = await pending;
      if (outcome != 'cancelled') {
        failures.add('the call ended $outcome, not cancelled');
      }
      if (outcome != 'HUNG') {
        failures.addAll(
          await _flowProblems(events, from, 'cancelled sign-in', [
            _Call(outcome, queued: false),
          ], ephemeral: true),
        );
      }
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    _boundFor(2),
  );
}

void _timeoutTest(Chain503Register register) {
  // A sign-in page that never redirects: flowTimeoutSeconds ends the flow.
  // The call fails with TIMEOUT (not USER_CANCELLED) and nativeBrowserEvents()
  // reports it as a failed event carrying the TIMEOUT code. The timeout is
  // CHAIN_WAIT_S, the time this file allows any sheet to show, so the sheet
  // is up when it fires: a timeout before the sheet would leave a late sheet
  // behind (#518) for the next test.
  register(
    'ephemeral: a sign-in that never redirects times out with a failed event '
    '(#520)',
    () async {
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final from = events.mark;
      String outcome;
      try {
        await api
            .authorizeApple(
              '$base/hold?state=t1',
              '$_scheme:/cb',
              _scheme,
              true,
              {'flowTimeoutSeconds': _waitSeconds},
            )
            .timeout(const Duration(seconds: 2 * _waitSeconds));
        outcome = 'ok';
      } on TimeoutException {
        outcome = 'HUNG';
        try {
          await api.cancelApple();
        } catch (_) {}
      } on PlatformException catch (e) {
        outcome = 'error:${e.code}';
      }
      final failures = <String>[
        if (outcome != 'error:TIMEOUT') 'the call ended $outcome, not TIMEOUT',
        if (outcome != 'HUNG')
          ...await _flowProblems(events, from, 'held sign-in', [
            _Call(outcome, queued: false),
          ], ephemeral: true),
      ];
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    // One call bounded by twice CHAIN_WAIT_S.
    _boundFor(2),
  );
}

/// The coordinator's settle cap (OidcFlowCoordinator's settleCapMs).
const _settleCapMs = 2000;

void _modalTest(Chain503Register register) {
  // An end-session while the app shows its own modal (a plain view
  // controller, presented by the DEBUG-only test hook). The sheet presents
  // over the modal; the call returns the stub's redirect, its settle gate
  // waits no longer than the cap, and the app's modal is still up afterwards.
  // iPhone simulator only: an iPad form sheet and multi-window scenes are not
  // covered.
  register(
    'ephemeral: end-session completes while an app modal is open (#520)',
    () async {
      const hooks = MethodChannel('dev.bdaya.oidc_darwin/test_hooks');
      Future<int> presented() async =>
          await hooks.invokeMethod<int>('presentedControllerCount') ?? -1;
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final failures = <String>[];
      final before = await presented();
      if (before != 0) failures.add('$before controllers presented before');
      await hooks.invokeMethod<void>('presentTestModal');
      var modalUp = true;
      try {
        final withModal = await presented();
        if (withModal != 1) {
          failures.add('$withModal controllers presented with the modal up');
        }
        final from = events.mark;
        final outcome = await _outcome(
          api.endSessionApple(
            '$base/end?state=m1',
            '$_scheme:/logout',
            _scheme,
            true,
            {},
          ),
        );
        if (outcome == 'HUNG') {
          failures.add('end-session hung with the modal up');
          try {
            await api.cancelApple();
          } catch (_) {}
        } else {
          final wrong = outcomeProblem('end-session over a modal', outcome);
          if (wrong != null) failures.add(wrong);
          failures.addAll(
            await _flowProblems(events, from, 'end-session over a modal', [
              _Call(outcome, redirect: _endRedirect, queued: false),
            ], ephemeral: true),
          );
          final ids = events.flowsSince(from);
          final settled = ids.isEmpty
              ? null
              : events
                    .of(ids.first)
                    .whereType<OidcBrowserNativeWarningEvent>()
                    .where((e) => e.code == 'settled')
                    .firstOrNull;
          final waited = settled?.details['waitedMs'];
          if (waited is! int || waited > _settleCapMs + 500) {
            failures.add(
              'the settle gate waited ${waited}ms, over the '
              '${_settleCapMs}ms cap',
            );
          }
        }
        modalUp = false;
        final stillUp = await hooks.invokeMethod<bool>('dismissTestModal');
        if (stillUp != true) {
          failures.add('the app modal was gone after the end-session');
        }
        final after = await presented();
        if (after != 0) failures.add('$after controllers presented after');
      } finally {
        if (modalUp) await hooks.invokeMethod<bool>('dismissTestModal');
      }
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    _boundFor(1),
  );
}

void _consentAlertTest(Chain503Register register) {
  // Review of #504: the DEFAULT session (preferEphemeral=false) first shows the
  // system consent alert, which no app-side probe can see. Nothing may cancel it
  // for a user who takes longer than 2 s to tap Continue. Nobody taps here, so
  // the call must stay pending well past 2 s and only end on an explicit cancel,
  // which nativeBrowserEvents() reports as a cancelled event.
  register(
    'non-ephemeral: consent alert is never cancelled by the plugin (#503)',
    () async {
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final events = _Events.start();
      final from = events.mark;
      final pending = _outcome(
        api.authorizeApple(
          '$base/auth?state=ne',
          '$_scheme:/cb',
          _scheme,
          false,
          {'flowTimeoutSeconds': 60},
        ),
      );
      var settled = false;
      unawaited(pending.then((_) => settled = true));
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(settled, isFalse, reason: 'plugin ended a pending consent alert');
      await api.cancelApple();
      final outcome = await pending;
      expect(outcome, 'cancelled');
      final failures = await _flowProblems(events, from, 'consent alert', [
        _Call(outcome, queued: false),
      ], ephemeral: false);
      await stub.close(force: true);
      expect(failures, isEmpty, reason: failures.join('; '));
    },
    const Duration(minutes: 2),
  );
}
