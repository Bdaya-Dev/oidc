@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../tool/conformance_http.dart' show eventMarker, eventSchema;
import '../tool/ios_sheet_runs.dart';

// Run 3 of "cancel before the sheet waits for it" in a hosted ios (light) job.
// B opened at 21:59:10.413 and timed out 40 s after its sheet was requested,
// at 21:59:52.400. The web process its sheet asked for got a pid at
// 22:00:01.341.
const _opened = 1798408750413;
const _timedOut = 1798408792400;

const _webContent = 'com.apple.WebKit.WebContent';
const _host = 'app<com.apple.SafariViewService((null))>:22618';

String _web(String uuid) => [
  'xpcservice<$_webContent([$_host])>',
  '{vt hash: 71395982}',
  '[uuid:$uuid-0000-0000-0000-000000000000]',
  '{definition:$_webContent[extension][client]}',
].join();

String _asked(String at, String uuid) =>
    '2026-12-27 $at Df runningboardd[2662:175ea] [com.apple.runningboard:ttl] '
    'Executing launch request for ${_web(uuid)} (Launching extension '
    '$_webContent(B67A666E-6EBA-4F06-8AD2-E5FE01C8B249 for host 22618))';

String _started(String at, String uuid, int pid) =>
    '2026-12-27 $at Df runningboardd[2662:175ea] '
    '[com.apple.runningboard:general] Full encoding handle '
    '[${_web(uuid)}:$pid], with data f574441e00007db8, and pid $pid';

String _ended(String at, String uuid, int pid) =>
    '2026-12-27 $at Df runningboardd[2662:18781] [com.apple.runningboard:ttl] '
    '[${_web(uuid)}:$pid] termination reported by launchd (0, 0, 0)';

/// A's web process, gone just after B opened.
final _aLines = [
  _asked('21:59:08.995', '3D5E5E38'),
  _started('21:59:09.728', '3D5E5E38', 32146),
  _ended('21:59:10.758', '3D5E5E38', 32146),
];

/// The next sheet's launch request, after B timed out.
final _nextSheet = _asked('22:00:05.000', '7C1D0A42');

/// The recorded stall.
final _stalled = [
  ..._aLines,
  _asked('21:59:11.499', '299B067E'),
  _started('22:00:01.341', '299B067E', 32184),
  _ended('22:00:01.780', '299B067E', 32184),
];

String _run(
  String type,
  int n, {
  bool needsProof = false,
  int of = 3,
  String at = '2026-12-27 21:59:53.464',
}) {
  final event = jsonEncode({
    'schema': eventSchema,
    'type': type,
    'run': 'run $n',
    'of': of,
    'recorded_at_ms': 1798408793460,
    'b_opened_at_ms': _opened,
    'b_timed_out_at_ms': needsProof ? _timedOut : null,
    'b_needs_launch_proof': needsProof,
  });
  return '$at Df Runner[31481:17612] (Flutter) flutter: $eventMarker $event';
}

/// All six runs of both scenarios; [needsProof] of them, from the first
/// scenario's run 3 on, leave B's failure to the launch log.
List<String> _runs({int needsProof = 0, String? at}) {
  final proof = [('cancel_before_sheet_run', 3), ('unseen_sheet_run', 1)];
  return [
    for (final type in sheetRunTypes)
      for (var n = 1; n <= 3; n++)
        _run(
          type,
          n,
          needsProof: proof.take(needsProof).contains((type, n)),
          at: at ?? '2026-12-27 21:59:53.464',
        ),
  ];
}

Map<String, Object?> _check(List<String> runs, List<String> launches) =>
    checkSheetRuns(parseSheetRuns(runs.join('\n')), launches.join('\n'));

void main() {
  test('runs whose second sign-in succeeded need no launch log', () {
    final report = _check(_runs(), const []);
    expect(report['result'], 'passed');
    expect(report['runs'], 6);
    expect(report['simulator_stalls'], isEmpty);
  });

  test('a web process that came after the timeout is the simulator stall', () {
    final report = _check(_runs(needsProof: 1), _stalled);
    expect(report['result'], 'passed');
    final stall = (report['simulator_stalls']! as List).single as Map;
    expect(stall['run'], 'cancel_before_sheet_run run 3');
    expect(stall['web_process_wait_ms'], 40901);
    expect(stall['web_process_started_ms'], 49842);
    expect(sheetRunAnnotations(report).single, startsWith('::warning'));
  });

  test('a launch that never finished is the simulator stall too', () {
    final report = _check(_runs(needsProof: 1), [
      ..._aLines,
      _asked('21:59:11.499', '299B067E'),
      _nextSheet,
    ]);
    expect(report['result'], 'passed');
    final stall = (report['simulator_stalls']! as List).single as Map;
    expect(stall['web_process_started_ms'], isNull);
  });

  test('a process asked for while A was still up can be the stalled one', () {
    // The host often asks for the next page's process ahead of time, and A's
    // process often outlives B's opening.
    final report = _check(_runs(needsProof: 1), [
      _asked('21:59:08.995', '3D5E5E38'),
      _started('21:59:09.728', '3D5E5E38', 32146),
      _asked('21:59:10.200', '299B067E'),
      _ended('21:59:14.000', '3D5E5E38', 32146),
      _nextSheet,
    ]);
    expect(report['result'], 'passed');
    expect(report['simulator_stalls'], hasLength(1));
  });

  test('a log in the zone of the machine reads the same', () {
    String shifted(String line) => line
        .replaceFirst('2026-12-27 21:', '2026-12-28 00:')
        .replaceFirst('2026-12-27 22:', '2026-12-28 01:');
    final report = _check(
      _runs(needsProof: 1).map(shifted).toList(),
      _stalled.map(shifted).toList(),
    );
    expect(report['result'], 'passed');
    expect(report['simulator_stalls'], hasLength(1));
  });

  group('fails a run that the simulator does not explain', () {
    void unexplained(List<String> launches, String why) {
      final report = _check(_runs(needsProof: 1), launches);
      expect(report['result'], 'unexplained_timeout');
      final run = (report['unexplained']! as List).single as Map;
      expect(run['why'], contains(why));
      expect(sheetRunAnnotations(report).single, startsWith('::error'));
    }

    test('B had its web process in time', () {
      unexplained([
        ..._aLines,
        _asked('21:59:11.499', '299B067E'),
        _started('21:59:11.900', '299B067E', 32184),
      ], 'was running');
    });

    test('B had one late, but before its timeout', () {
      unexplained([
        ..._aLines,
        _asked('21:59:11.499', '299B067E'),
        _started('21:59:50.000', '299B067E', 32184),
      ], 'was running');
    });

    test('B had one that ended while B waited', () {
      unexplained([
        ..._aLines,
        _asked('21:59:09.900', '9C0DCC35'),
        _started('21:59:10.500', '9C0DCC35', 40604),
        _ended('21:59:30.000', '9C0DCC35', 40604),
        _asked('21:59:11.499', '299B067E'),
      ], 'was running');
    });

    test('another web process was running while the launch hung', () {
      // A process kept from an earlier sheet serves B's page, and the launch
      // that hangs is only the spare one.
      unexplained([
        _asked('21:58:50.000', '9C0DCC35'),
        _started('21:58:50.500', '9C0DCC35', 40604),
        _asked('21:59:11.499', '299B067E'),
        _started('22:00:01.341', '299B067E', 32184),
      ], 'was running');
    });

    test('no web process was asked for', () {
      unexplained([
        ..._aLines,
        _nextSheet,
      ], 'no web process launch was pending');
    });

    test('one was asked for long after B opened', () {
      unexplained([
        ..._aLines,
        _asked('21:59:40.000', '299B067E'),
        _nextSheet,
      ], 'no web process launch was pending');
    });

    test('B timed out while the web processes were still changing hands', () {
      final report = _check([
        for (final run in _runs(needsProof: 1))
          run.replaceFirst('$_timedOut', '${_opened + 15000}'),
      ], _stalled);
      expect(report['result'], 'unexplained_timeout');
      final run = (report['unexplained']! as List).single as Map;
      expect(run['why'], 'B timed out too soon to tell');
    });

    test('the launch log is empty', () {
      unexplained(const [], 'the launch log shows no web process start');
    });

    test('the launch log was cut off while B waited', () {
      // B's start line may be among the lines that are missing.
      unexplained(
        _stalled.sublist(0, 4),
        'the launch log ends before B timed out',
      );
    });

    test('the log writes process starts in a way the tool does not know', () {
      String otherPid(String line) =>
          line.replaceAll(RegExp(r':(?=\d+\](,| term))'), ' pid=');
      final loaded = [
        ..._aLines,
        _asked('21:59:11.499', '299B067E'),
        _started('21:59:11.900', '299B067E', 32184),
        _ended('21:59:53.000', '299B067E', 32184),
      ].map(otherPid).toList();
      expect(loaded[1], contains('[client]} pid=32146], with data'));
      unexplained(loaded, 'the launch log shows no web process start');
    });
  });

  test('a missing run fails: its verdict may be the one that is lost', () {
    final runs = _runs()..removeAt(2);
    final report = _check(runs, const []);
    expect(report['result'], 'incomplete');
    expect(report['missing'], ['cancel_before_sheet_run: 2 of 3 runs']);

    final none = _check(const [], const []);
    expect(none['result'], 'incomplete');
    expect(none['missing'], [
      'cancel_before_sheet_run: no run',
      'unseen_sheet_run: no run',
    ]);
  });

  test('a cut-off record is an error, not a missing run', () {
    expect(
      () => parseSheetRuns(
        '2026-12-27 21:59:53.464 Df Runner[1:2] flutter: $eventMarker '
        '{"schema":"$eventSchema","type":"unseen_sheet_run","run":"run',
      ),
      throwsFormatException,
    );
  });
}
