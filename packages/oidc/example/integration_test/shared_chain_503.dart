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
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart'
    show addTearDown, expect, isEmpty, isFalse;
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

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

Future<HttpServer> _stub() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (_stubDelayMs > 0) {
      // ignore: use_named_constants, avoid_redundant_argument_values
      await Future<void>.delayed(const Duration(milliseconds: _stubDelayMs));
    }
    final q = req.uri.queryParameters;
    final isEnd = req.uri.path == '/end';
    final target = isEnd
        ? Uri.parse('$_scheme:/logout').replace(
            queryParameters: {if (q['state'] != null) 'state': q['state']},
          )
        : Uri.parse('$_scheme:/cb').replace(
            queryParameters: {
              'code': 'stub-code',
              if (q['state'] != null) 'state': q['state'],
            },
          );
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

void _logEvent(Map<Object?, Object?> e) {
  if (e['type'] == 'warning') {
    print(
      "[chain503] warn ${e["code"]} flow=${e["flowId"]} class=${e["class"] ?? ""} waitedMs=${e["waitedMs"] ?? ""} capped=${e["capped"] ?? ""}",
    );
  }
}

/// Registers one test with the surrounding harness: `testWidgets` for the
/// `flutter drive` runner, `patrolTest` for the iOS CI job.
typedef Chain503Register =
    void Function(String name, Future<void> Function() body, Duration timeout);

/// Registers the #503 chain tests. CHAIN_STANDARD=true adds the standard-session
/// rounds, which need someone to tap Continue on the consent alert.
void registerChain503Tests(Chain503Register register) {
  for (final ephemeral in [if (_standard) false, true]) {
    _chainTests(register, ephemeral: ephemeral);
  }
  _consentAlertTest(register);
}

void _chainTests(Chain503Register register, {required bool ephemeral}) {
  final kind = ephemeral ? 'ephemeral' : 'standard';

  register(
    '$kind: end-session then authorize chain completes (#503)',
    () async {
      final server = await _stub();
      final base = 'http://127.0.0.1:${server.port}';
      final api = OidcAppleHostApi();
      final sub = streamNativeEvents().listen(_logEvent);
      addTearDown(sub.cancel);
      final sw = Stopwatch()..start();
      void log(String m) => print('[chain503 +${sw.elapsedMilliseconds}ms] $m');
      final failures = <String>[];
      final gaps = _gaps.split(',').map(int.parse).toList();
      for (var i = 0; i < _rounds; i++) {
        final gap = gaps[i % gaps.length];
        for (final step in ['end', 'auth']) {
          if (step == 'auth' && gap > 0) {
            await Future<void>.delayed(Duration(milliseconds: gap));
          }
          log("round $i: $step START (gap ${step == "auth" ? gap : 0}ms)");
          try {
            final r =
                await (step == 'end'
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
                          ))
                    .timeout(const Duration(seconds: _waitSeconds));
            log('round $i: $step DONE $r');
          } on TimeoutException {
            log('round $i: $step HUNG (no completion in ${_waitSeconds}s)');
            failures.add('round $i $step hung');
            // free the plugin so later rounds can proceed
            try {
              await api.cancelApple();
            } catch (_) {}
          }
        }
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
    final sub = streamNativeEvents().listen(_logEvent);
    addTearDown(sub.cancel);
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

    for (var i = 0; i < (_rounds > 6 ? 6 : _rounds); i++) {
      // A and B start at the same instant: B supersedes A.
      check(
        'round $i concurrent A+B',
        await Future.wait([_outcome(auth('A', i)), _outcome(auth('B', i))]),
      );
      // A and B and C rapid fire: B is superseded by C before it ever presents.
      check(
        'round $i rapid A+B+C',
        await Future.wait([
          _outcome(auth('A', i)),
          _outcome(auth('B', i)),
          _outcome(auth('C', i)),
        ]),
      );
      // Chained across managers: A's end-session, then B's authorize with no gap.
      final a = await _outcome(end('A', i));
      final b = await _outcome(auth('B', i));
      check('round $i chained A end -> B auth', [a, b], okAtLeast: 2);
      // Chained without awaiting A: B starts the moment A's future completes.
      final f = end('A', i);
      final g = f.then((_) => auth('B', i));
      check('round $i A then-B', [
        await _outcome(f),
        await _outcome(g),
      ], okAtLeast: 2);
    }
    await stub.close(force: true);
    expect(failures, isEmpty, reason: failures.join('; '));
    // Each round waits at most 6 times in a row: once for the concurrent pair,
    // once for the rapid triple, and twice for each chained pair.
  }, _boundFor(6 * (_rounds > 6 ? 6 : _rounds)));
}

void _consentAlertTest(Chain503Register register) {
  // Review of #504: the DEFAULT session (preferEphemeral=false) first shows the
  // system consent alert, which no app-side probe can see. Nothing may cancel it
  // for a user who takes longer than 2 s to tap Continue. Nobody taps here, so
  // the call must stay pending well past 2 s and only end on an explicit cancel.
  register(
    'non-ephemeral: consent alert is never cancelled by the plugin (#503)',
    () async {
      final stub = await _stub();
      final base = 'http://127.0.0.1:${stub.port}';
      final api = OidcAppleHostApi();
      final sub = streamNativeEvents().listen(_logEvent);
      addTearDown(sub.cancel);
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
      expect(await pending, 'cancelled');
      await stub.close(force: true);
    },
    const Duration(minutes: 2),
  );
}
