@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/lifecycle.dart';
import '../integration_test/conformance/sign_out_repeat.dart';

/// Native browser events as a job log records them (`native_browser_event`):
/// event, flow, owner, time and, for a warning or a failure, its code.
List<OidcNativeBrowserEvent> _events(
  List<(String, String?, String, int, String?)> rows,
) => [
  for (final (event, flow, owner, atMs, code) in rows)
    OidcNativeBrowserEvent.fromMap({
      'type': code == 'TIMEOUT' ? 'timeout' : event,
      'flowId': ?flow,
      'timestampMs': atMs,
      if (event == 'warning') 'code': code,
      if (code == 'TIMEOUT') 'afterSeconds': 90,
    })!.withOwner(owner),
];

/// One failed sign-out as recorded, and what the suite's log says about it.
///
/// The events and the times the page asked for are the job's own. The job
/// keeps no copy of the suite's log, so its entries are written after the
/// suite's source: TestDispatcher.logIncomingHttpRequest for an arriving
/// request, AbstractCondition.execute for a missing `session_state_data`, and
/// AbstractTestModule.stop.
class _Run {
  _Run({
    required this.scenario,
    required this.owner,
    required this.events,
    required this.status,
    required this.log,
  });

  final String scenario;
  final String owner;
  List<OidcNativeBrowserEvent> events;
  String? status;
  List<Map<String, dynamic>> log;
  String platform = 'ios';
  List<String> problems = [];
  bool ownAddress = true;
  Object error = const OidcFlowTimeoutException();
  Duration? flowTimeout = const Duration(seconds: 90);

  TimedOutSignOut? get flow =>
      timedOutSignOut(events, ownerId: owner, flowTimeout: flowTimeout);

  SignOutRepeatReason? reason({int attempt = 1}) => signOutRepeatReason(
    platform: platform,
    attempt: attempt,
    error: error,
    flow: flow,
    otherProblems: problems,
    ownAddress: ownAddress,
    suiteStatus: status,
    suiteLog: log,
  );
}

Map<String, dynamic> _arrived(
  String path,
  int time, [
  Map<String, String> query = const {},
]) => {
  'msg': 'Incoming HTTP request to /test/abc/$path',
  'http': 'incoming',
  'incoming_query_string_params': query,
  'time': time,
};

/// What a sign-in leaves in the suite's log.
List<Map<String, dynamic>> _signIn(int start) => [
  {'msg': 'Setup Done', 'time': start},
  _arrived('.well-known/openid-configuration', start + 1000),
  _arrived('authorize', start + 6000, {'state': 'sign-in'}),
  {'msg': 'Authorization endpoint', 'startBlock': true, 'time': start + 6001},
  _arrived('token', start + 7000),
];

Map<String, dynamic> _endSession(int time, {String state = 's1'}) =>
    _arrived('end_session_endpoint', time, {
      'id_token_hint': 'eyJ',
      'post_logout_redirect_uri':
          'com.bdayadev.oidc.example://example.com/redirect',
      'state': state,
    });

Map<String, dynamic> _missing(String object, int time) => {
  'src': 'CreateRPFrontChannelLogoutRequestUrl',
  'msg':
      "Something unexpected happened - couldn't find required object in "
      'environment before evaluation: $object',
  'expected': object,
  'result': 'FAILURE',
  'time': time,
};

Map<String, dynamic> _interrupted(int time) => {
  'msg': 'Test was interrupted before it could complete.',
  'result': 'INTERRUPTED',
  'time': time,
};

Never _raise(Object error) =>
    Error.throwWithStackTrace(error, StackTrace.current);

const _opened741 = 1798535973418;
const _opened744 = 1798531454960;

const _suite = 'https://suite.example/test';

/// The instance [id], whose address the suite gives without a slash at the end.
SuiteInstance _instance(String id) => (id: id, issuer: '$_suite/$id');

/// A user whose ID token the instance [id] issued.
Future<OidcUser> _userOf(String id) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return OidcUser.fromIdToken(
    token: OidcToken(
      creationTime: DateTime.utc(2026),
      idToken:
          '${part({'alg': 'RS256'})}.'
          '${part({'iss': '$_suite/$id/', 'sub': 'user'})}.c2ln',
    ),
  );
}

/// Signed in until logout() is through, which first does [onLogout].
class _Manager implements OidcUserManager {
  _Manager(this.id, this.currentUser, {this.onLogout, this.keepsUser = false});

  @override
  final String id;
  @override
  final OidcStore store = OidcMemoryStore();
  final void Function()? onLogout;
  final bool keepsUser;
  @override
  OidcUser? currentUser;

  Future<void> _logout() async {
    onLogout?.call();
    if (!keepsUser) currentUser = null;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      invocation.memberName == #logout
      ? _logout()
      : super.noSuchMethod(invocation);
}

/// Job 162363920807: the logout page loaded and its web process was killed
/// (GPUProcessCrashedTooManyTimes). Safari loaded it again 38 s after the
/// sheet opened, and the suite answered that request with a 400.
_Run _reloaded() => _Run(
  scenario: LifecycleScenario.backToBack,
  owner: 'lifecycle-a',
  status: 'INTERRUPTED',
  events: _events([
    ('opening', '2', 'lifecycle-a', 1798535973416, null),
    ('opened', '2', 'lifecycle-a', _opened741, null),
    ('warning', '2', 'lifecycle-a', 1798535973627, 'sheetSeen'),
    ('failed', '2', 'lifecycle-a', 1798536067911, 'TIMEOUT'),
    ('warning', '2', 'lifecycle-a', 1798536071875, 'settled'),
  ]),
  log: [
    ..._signIn(1798535960000),
    _endSession(_opened741 + 7000),
    {
      'msg': 'End session endpoint',
      'startBlock': true,
      'time': _opened741 + 7001,
    },
    _endSession(_opened741 + 38200),
    _missing('session_state_data', _opened741 + 38210),
    _interrupted(_opened741 + 38211),
  ],
);

/// Run 52468025523: three sign-outs at once. The third one's page asked for
/// the network at once and heard nothing more for 94 s.
_Run _neverArrived() => _Run(
  scenario: LifecycleScenario.logoutThree,
  owner: 'lifecycle-logout-2',
  status: 'WAITING',
  events: _events([
    ('opening', '12', 'lifecycle-logout-0', 1798531436009, null),
    ('opened', '12', 'lifecycle-logout-0', 1798531436014, null),
    ('warning', '12', 'lifecycle-logout-0', 1798531436328, 'sheetSeen'),
    ('redirectReceived', '12', 'lifecycle-logout-0', 1798531445448, null),
    ('warning', '12', 'lifecycle-logout-0', 1798531446178, 'settled'),
    ('opening', '13', 'lifecycle-logout-1', 1798531446209, null),
    ('opened', '13', 'lifecycle-logout-1', 1798531446212, null),
    ('warning', '13', 'lifecycle-logout-1', 1798531446578, 'sheetSeen'),
    ('redirectReceived', '13', 'lifecycle-logout-1', 1798531454231, null),
    ('warning', '13', 'lifecycle-logout-1', 1798531454926, 'settled'),
    ('opening', '14', 'lifecycle-logout-2', 1798531454956, null),
    ('opened', '14', 'lifecycle-logout-2', _opened744, null),
    ('warning', '14', 'lifecycle-logout-2', 1798531455226, 'sheetSeen'),
    ('failed', '14', 'lifecycle-logout-2', 1798531549463, 'TIMEOUT'),
    ('warning', '14', 'lifecycle-logout-2', 1798531550641, 'settled'),
  ]),
  log: _signIn(1798531420000),
);

void main() {
  final runs = {
    'a page that loaded twice (job 162363920807)': (
      _reloaded,
      SignOutRepeatReason.pageReloaded,
    ),
    'a request that never arrived (run 52468025523)': (
      _neverArrived,
      SignOutRepeatReason.noRequest,
    ),
  };

  for (final MapEntry(key: name, value: (run, proof)) in runs.entries) {
    group(name, () {
      test('may run again', () => expect(run().reason(), proof));

      test('may not run a third time', () {
        expect(run().reason(attempt: 2), isNull);
      });

      test('counts on iOS only', () {
        for (final p in lifecyclePlatforms.where((p) => p != 'ios')) {
          expect((run()..platform = p).reason(), isNull, reason: p);
        }
      });

      test('keeps any other error', () {
        for (final e in [
          StateError('boom'),
          const OidcException('Native endSession failed (START_FAILED)'),
        ]) {
          expect((run()..error = e).reason(), isNull, reason: '$e');
        }
      });

      test('does not hide another problem of the attempt', () {
        final r = run()..problems = ['lifecycle-b had no user to sign out'];
        expect(r.reason(), isNull);
      });

      // Twice the same request at this instance shows its address by itself.
      test('needs the right address where the suite saw no request', () {
        expect(
          (run()..ownAddress = false).reason(),
          proof == SignOutRepeatReason.noRequest ? isNull : proof,
        );
      });

      test('needs a readable log with the sign-in in it', () {
        expect((run()..log = []).reason(), isNull);
        final r = run();
        r.log = [
          for (final e in r.log)
            if (!'${e['msg']}'.toLowerCase().contains('authoriz')) e,
        ];
        expect(r.reason(), isNull);
      });

      test('needs the status that goes with it', () {
        final other = proof == SignOutRepeatReason.noRequest
            ? 'INTERRUPTED'
            : 'WAITING';
        for (final status in [null, 'RUNNING', 'FINISHED', other]) {
          expect((run()..status = status).reason(), isNull, reason: '$status');
        }
      });

      // The page redirects to the client only after this report.
      test('is no proof when the logout page reported back', () {
        final r = run();
        r.log = [
          ...r.log,
          _arrived('frontchannel_logout_callback', 1, {'loaded': 'true'}),
        ];
        expect(r.reason(), isNull);
      });

      test('is no proof when the suite found an earlier failure', () {
        final r = run();
        r.log = [_missing('id_token_hint', 1), ...r.log];
        expect(r.reason(), isNull);
      });

      List<OidcNativeBrowserEvent> without(_Run r, String event) => r.events
          .where(
            (e) =>
                e.ownerId != r.owner ||
                !lifecycleNativeEventLine(e, scenario: '').contains('"$event"'),
          )
          .toList();

      _Run plus(String event, {String flow = 'x', String? code}) {
        final r = run();
        return r
          ..events = [
            ...r.events,
            ..._events([(event, flow, r.owner, 1798536068000, code)]),
          ];
      }

      test('needs the sheet to have been on screen', () {
        final r = run();
        r.events = without(r, 'sheetSeen');
        expect(r.reason(), isNull);
        // The coordinator's last look, after the timeout, is too late.
        r.events = [
          ...r.events,
          ..._events([
            (
              'warning',
              r.events.last.flowId!,
              r.owner,
              1798536068000,
              'sheetSeen',
            ),
          ]),
        ];
        expect(r.reason(), isNull);
      });

      test('needs the native timeout', () {
        final r = run();
        r.events = without(r, 'TIMEOUT');
        expect(r.reason(), isNull);
      });

      test('needs the whole flow timeout to have passed', () {
        expect((run()..flowTimeout = null).reason(), isNull);
        final r = run()..flowTimeout = const Duration(seconds: 96);
        expect(r.reason(), isNull);
      });

      test('is no proof when a redirect reached the client', () {
        final flow = run().events.last.flowId!;
        expect(plus('redirectReceived', flow: flow).reason(), isNull);
      });

      test('ignores the late redirect of the sign-in before it', () {
        expect(plus('redirectReceived').reason(), proof);
      });

      test('needs events that name their flow', () {
        final r = run();
        r.events = _events([
          ('opened', null, r.owner, 0, null),
          ('warning', null, r.owner, 200, 'sheetSeen'),
          ('failed', null, r.owner, 94000, 'TIMEOUT'),
        ]);
        expect(r.reason(), isNull);
      });

      test('is no proof when the client opened a second sheet', () {
        expect(plus('opened').reason(), isNull);
      });

      test('is no proof when a late sheet of another flow showed', () {
        final r = plus('warning', code: 'staleSheetSeen');
        expect(r.reason(), isNull);
      });
    });
  }

  group('a request that arrived', () {
    test('at another endpoint is no end-session request', () {
      final r = _neverArrived();
      r.log = [...r.log, _arrived('end_session_endpoint_x', _opened744 + 500)];
      expect(r.reason(), SignOutRepeatReason.noRequest);
    });

    test('once is no proof, in time or late', () {
      for (final after in [500, 95000]) {
        final r = _neverArrived();
        r.log = [...r.log, _endSession(_opened744 + after)];
        expect(r.reason(), isNull, reason: '$after');
      }
    });

    test('once and was refused is no proof', () {
      final r = _reloaded()
        ..log = [
          ..._signIn(0),
          _endSession(7000),
          _missing('session_state_data', 7001),
        ];
      expect(r.reason(), isNull);
    });

    test('twice with different contents is no proof', () {
      final r = _reloaded()
        ..log = [
          ..._signIn(0),
          _endSession(7000),
          _endSession(38200, state: 's2'),
          _missing('session_state_data', 38210),
        ];
      expect(r.reason(), isNull);
    });

    test('twice with unknown contents is no proof', () {
      final r = _reloaded();
      r.log = [
        for (final e in r.log) {...e}..remove('incoming_query_string_params'),
      ];
      expect(r.reason(), isNull);
    });

    test('twice is no proof when the second one was not refused', () {
      final r = _reloaded();
      r.log = [
        for (final e in r.log)
          if (e['result'] != 'FAILURE') e,
      ];
      expect(r.reason(), isNull);
    });

    test('twice is no proof when it was refused for another reason', () {
      final r = _reloaded()
        ..log = [
          ..._signIn(0),
          _endSession(1),
          _endSession(2),
          _missing('x', 3),
        ];
      expect(r.reason(), isNull);
    });

    test('twice is no proof when the first one was refused', () {
      final r = _reloaded()
        ..log = [
          ..._signIn(0),
          _endSession(7000),
          _missing('session_state_data', 7001),
          _endSession(38200),
        ];
      expect(r.reason(), isNull);
    });

    test('three times is no proof', () {
      final r = _reloaded();
      r.log = [...r.log, _endSession(_opened741 + 60000)];
      expect(r.reason(), isNull);
    });
  });

  group('AttemptSignOuts', () {
    const timeout = OidcFlowTimeoutException();
    late AttemptSignOuts signOuts;
    late OidcUser user;
    setUp(() async {
      signOuts = AttemptSignOuts();
      user = await _userOf('a');
    });

    Future<Object?> signOut(
      _Manager manager, {
      int firstEvent = 0,
      List<String> Function()? otherChecks,
    }) async {
      try {
        await signOuts.signOut(
          manager,
          _instance('instance-${manager.id}'),
          firstEvent: firstEvent,
          otherChecks: otherChecks ?? () => const [],
        );
        return null;
      } on Object catch (e) {
        return e;
      }
    }

    _Manager timesOut(String id, {bool signedIn = true}) =>
        _Manager(id, signedIn ? user : null, onLogout: () => _raise(timeout));

    Future<List<String>> problems({String verdict = 'FINISHED/PASSED'}) =>
        signOuts.otherProblems(
          verdictOf: (_) async => verdict,
          accepted: (v) => v == 'FINISHED/PASSED',
        );

    test('a timeout on its own is the only thing wrong', () async {
      expect(await signOut(_Manager('a', user)), isNull);
      expect(await signOut(timesOut('b'), firstEvent: 7), same(timeout));
      final failed = signOuts.endedIn(timeout)!;
      expect(failed.manager.id, 'b');
      expect(failed.instance.id, 'instance-b');
      expect(failed.user, same(user));
      expect(failed.firstEvent, 7);
      expect(await problems(), isEmpty);
    });

    test('knows only the errors of its own sign-outs', () async {
      await signOut(timesOut('b'));
      expect(signOuts.endedIn(StateError('sign-in')), isNull);
    });

    test("asks the failed sign-out's checks, at the time of asking", () async {
      final found = <String>[];
      // What held for a when it signed out need not hold once b signed in.
      await signOut(_Manager('a', user), otherChecks: () => ['b saw events']);
      await signOut(timesOut('b'), otherChecks: () => found);
      expect(await problems(), isEmpty);
      found.add('signed in without the redirect');
      expect(await problems(), ['signed in without the redirect']);
    });

    test('reports a manager that had no user', () async {
      await signOut(timesOut('b', signedIn: false));
      expect(await problems(), ['b had no user to sign out']);
    });

    test('reports a sign-out that left its user signed in', () async {
      await signOut(_Manager('a', user, keepsUser: true));
      await signOut(timesOut('b'));
      expect(await problems(), ['a still signed in']);
    });

    test('reports a sign-out that the suite did not accept', () async {
      await signOut(_Manager('a', user));
      await signOut(timesOut('b'));
      expect(await problems(verdict: 'FINISHED/FAILED'), [
        'instance instance-a verdict FINISHED/FAILED',
      ]);
    });

    test('reports a second failed sign-out', () async {
      await signOut(timesOut('a'));
      await signOut(timesOut('b'));
      expect(await problems(), ['2 failed sign-outs']);
    });
  });

  group('handedOverOwnAddress', () {
    late FailedSignOut failed;
    late Uri own;

    Uri address({
      String instance = 'own',
      String path = 'end_session_endpoint',
      String? hint,
      String? state = 'signs-out',
    }) => Uri.parse('$_suite/$instance/$path').replace(
      queryParameters: {
        'client_id': 'client',
        'id_token_hint': hint ?? failed.user!.idToken,
        'state': ?state,
      },
    );

    Future<bool> judge(
      List<Uri> addresses, {
      String? instance,
      OidcUser? user,
    }) => handedOverOwnAddress((
      manager: failed.manager,
      instance: instance == null ? failed.instance : _instance(instance),
      user: user ?? failed.user,
      error: failed.error,
      firstEvent: 0,
      otherChecks: failed.otherChecks,
    ), addresses);

    setUp(() async {
      final manager = _Manager('m', await _userOf('own'));
      Future<void> store(OidcState state) => manager.store.setStateData(
        state: state.id,
        stateData: state.toStorageString(),
      );
      OidcEndSessionState signsOut(String id, String? managerId) =>
          OidcEndSessionState(
            id: id,
            postLogoutRedirectUri: Uri.parse('app://example.com/redirect'),
            originalUri: null,
            options: null,
            managerId: managerId,
          );
      await store(signsOut('signs-out', 'm'));
      await store(signsOut('other-manager', 'n'));
      await store(signsOut('no-manager', null));
      await store(
        OidcAuthorizeState(
          id: 'signs-in',
          redirectUri: Uri.parse('app://example.com/redirect'),
          clientId: 'client',
          codeChallenge: null,
          nonce: 'n',
          originalUri: null,
          extraTokenParams: null,
          extraTokenHeaders: null,
          options: null,
          managerId: 'm',
        ),
      );
      failed = (
        manager: manager,
        instance: _instance('own'),
        user: manager.currentUser,
        error: const OidcFlowTimeoutException(),
        firstEvent: 0,
        otherChecks: () => const [],
      );
      own = address();
    });

    test('accepts the one right address, among those of others', () async {
      expect(await judge([own]), isTrue);
      expect(await judge([address(instance: 'x', state: 'x'), own]), isTrue);
    });

    test('needs an address, and only one', () async {
      expect(await judge([]), isFalse);
      expect(await judge([own, own]), isFalse);
    });

    test('refuses another endpoint', () async {
      for (final wrong in [
        address(instance: 'x'),
        address(path: 'authorize'),
        address(path: 'end_session_endpoint/x'),
        Uri.parse('$own'.replaceFirst('suite.example', 'other.example')),
        Uri.parse('$own'.replaceFirst('https:', 'http:')),
      ]) {
        expect(await judge([wrong]), isFalse, reason: '$wrong');
      }
    });

    test('refuses another ID token', () async {
      final other = await _userOf('x');
      for (final hint in ['', other.idToken]) {
        expect(await judge([address(hint: hint)]), isFalse, reason: hint);
      }
      // The manager's own token, but from another instance.
      expect(await judge([address(hint: other.idToken)], user: other), isFalse);
    });

    test('refuses a state that is not of this sign-out', () async {
      for (final state in [
        null,
        '',
        'unknown',
        'other-manager',
        'no-manager',
        'signs-in',
      ]) {
        expect(await judge([address(state: state)]), isFalse, reason: state);
      }
    });

    test('refuses a sign-out that nobody was signed in for', () async {
      final nobody = (
        manager: failed.manager,
        instance: failed.instance,
        user: null,
        error: failed.error,
        firstEvent: 0,
        otherChecks: failed.otherChecks,
      );
      expect(await handedOverOwnAddress(nobody, [own]), isFalse);
    });
  });

  // Uses the plugins' own class for the call, so a renamed channel shows here.
  test('watchEndSessionAddresses sees the call and lets it through', () async {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    final addresses = <Uri>[];
    Future<void> call(String url) => expectLater(
      OidcAppleHostApi().endSessionApple(url, null, null, true, {}),
      // Nothing answers in a unit test: the call got past the watcher.
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'channel-error'),
      ),
    );

    watchEndSessionAddresses(addresses.add);
    await call('$_suite/own/end_session_endpoint?state=1');
    expect(addresses, [Uri.parse('$_suite/own/end_session_endpoint?state=1')]);

    watchEndSessionAddresses(null);
    await call('$_suite/own/end_session_endpoint?state=2');
    expect(addresses, hasLength(1));
    // Nothing stands between the app and the platform any more.
    expect(messenger.checkMockMessageHandler(endSessionChannel, null), isTrue);
  });

  group('runLifecycleScenario', () {
    // The scenario's first attempt ends like [run]; [later] is what each
    // further attempt does.
    Future<({LifecycleOutcome outcome, List<int> attempts, int ended})> play(
      _Run run, {
      required LifecycleOutcome Function() later,
    }) async {
      final attempts = <int>[];
      var ended = 0;
      final outcome = await runLifecycleScenario(
        run.scenario,
        body: () async => attempts.length == 1 ? _raise(run.error) : later(),
        startAttempt: (attempt) async => attempts.add(attempt),
        endAttempt: (_) => ended++,
        repeatReason: (error, attempt) async => run.reason(attempt: attempt),
      );
      return (outcome: outcome, attempts: attempts, ended: ended);
    }

    for (final MapEntry(key: name, value: (run, proof)) in runs.entries) {
      test('$name: one repeat, which decides', () async {
        final r = run();
        final passed = await play(
          r,
          later: () => LifecycleOutcome.passed(r.scenario, 'a=FINISHED/PASSED'),
        );
        expect(passed.attempts, [1, 2]);
        expect(passed.ended, 2);
        expect(passed.outcome.passed, isTrue);
        expect(passed.outcome.name, r.scenario);
        expect(passed.outcome.detail, contains(proof.id));
        expect(passed.outcome.detail, contains('a=FINISHED/PASSED'));

        final failed = await play(
          r,
          later: () => LifecycleOutcome.failed(r.scenario, 'b got no user'),
        );
        expect(failed.attempts, [1, 2]);
        expect(failed.outcome.passed, isFalse);
        expect(failed.outcome.detail, contains('b got no user'));
      });

      test('$name: a repeat that times out again fails', () async {
        final r = run();
        final again = await play(r, later: () => _raise(r.error));
        expect(again.attempts, [1, 2]);
        expect(again.outcome.passed, isFalse);
        expect(again.outcome.detail, contains('OidcFlowTimeoutException'));
      });

      test('$name: a repeat that is skipped fails', () async {
        final r = run();
        final skipped = await play(
          r,
          later: () => LifecycleOutcome.skipped(r.scenario, 'not here'),
        );
        expect(skipped.outcome.passed, isFalse);
      });

      test('$name: without the proof it fails after one attempt', () async {
        final r = run()..log = [];
        final red = await play(
          r,
          later: () => LifecycleOutcome.passed(r.scenario),
        );
        expect(red.attempts, [1]);
        expect(red.outcome.passed, isFalse);
        expect(red.outcome.detail, startsWith('threw OidcFlowTimeout'));
      });
    }

    test('a repeat never leads to another one', () async {
      final attempts = <int>[];
      final outcome = await runLifecycleScenario(
        'n',
        body: () async => _raise(const OidcFlowTimeoutException()),
        startAttempt: (attempt) async => attempts.add(attempt),
        endAttempt: (_) {},
        repeatReason: (_, _) async => SignOutRepeatReason.noRequest,
      );
      expect(attempts, [1, 2]);
      expect(outcome.passed, isFalse);
    });

    test('no repeat when looking for the proof fails', () async {
      final outcome = await runLifecycleScenario(
        'n',
        body: () async => _raise(const OidcFlowTimeoutException()),
        startAttempt: (attempt) async => expect(attempt, 1),
        endAttempt: (_) {},
        repeatReason: (_, _) async => _raise(StateError('suite unreachable')),
      );
      expect(outcome.passed, isFalse);
      expect(outcome.detail, contains('suite unreachable'));
      expect(outcome.detail, contains('OidcFlowTimeoutException'));
    });

    test('a scenario that ends by itself runs once, as it is', () async {
      for (final outcome in const [
        LifecycleOutcome.passed('n', 'fine'),
        LifecycleOutcome.failed('n', 'instance verdict FINISHED/FAILED'),
        LifecycleOutcome.skipped('n', 'not here'),
      ]) {
        var bodies = 0;
        final result = await runLifecycleScenario(
          'n',
          body: () async {
            bodies++;
            return outcome;
          },
          startAttempt: (_) async {},
          endAttempt: (_) {},
          repeatReason: (_, _) async => SignOutRepeatReason.noRequest,
        );
        expect(bodies, 1);
        expect(result, same(outcome));
      }
    });
  });

  group('signOutTimeoutRecord', () {
    Map<String, Object?> record(_Run r) => signOutTimeoutRecord(
      scenario: r.scenario,
      platform: r.platform,
      instanceId: 'bRIX9riFie4kPBx',
      attempt: 1,
      reason: r.reason(),
      flow: r.flow,
      ownAddress: r.ownAddress,
      suiteStatus: r.status,
      suiteLog: r.log,
    );

    test('says why the scenario ran again and when the requests came', () {
      expect(record(_reloaded()), {
        'schema': 'oidc.e2e_event/1',
        'type': 'sign_out_timeout',
        'scenario': 'two managers back to back',
        'platform': 'ios',
        'instance': 'bRIX9riFie4kPBx',
        'attempt': 1,
        'repeat_reason': 'page-reloaded',
        'opened_at_ms': _opened741,
        'gave_up_at_ms': 1798536067911,
        'own_address': true,
        'suite_status': 'INTERRUPTED',
        'suite_log_read': true,
        'end_session_requests_ms': [_opened741 + 7000, _opened741 + 38200],
      });
      expect(record(_neverArrived())['repeat_reason'], 'no-request');
      expect(record(_neverArrived())['end_session_requests_ms'], isEmpty);
    });

    test('is written without a reason too, and stays one short line', () {
      final r = _reloaded()
        ..events = []
        ..status = null
        ..log = [for (var i = 0; i < 100; i++) _endSession(1798535973418 + i)];
      final json = record(r);
      expect(json['repeat_reason'], isNull);
      expect(json['opened_at_ms'], isNull);
      // The iOS unified log keeps a message only up to about 1 KB.
      expect(utf8.encode(jsonEncode(json)).length, lessThan(800));
    });
  });
}
