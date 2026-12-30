// Kills a test command mid-run under tool/run_tallied.sh and checks that the
// step fails. The fake commands copy the behaviour that let a macos job go
// green in run 51112676229: `flutter test` exits 0 when it gets SIGTERM.
@TestOn('vm && !windows')
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _wrapper = File('tool/run_tallied.sh').absolute.path;

/// Mimics `flutter test --file-reporter json:<path>`. `complete` writes a whole
/// run; `hang` writes one finished and one started test, records its pid, and
/// waits; SIGTERM makes it exit 0, as the real tool does.
const _fakeFlutter = r'''
#!/usr/bin/env bash
mode="$1"; shift
report=""
for a in "$@"; do case "$a" in json:*) report="${a#json:}";; esac; done
emit() { printf '%s\n' "$1" >> "$report"; }
emit '{"test":{"id":1,"name":"loading x","suiteID":0,"groupIDs":[]},"type":"testStart","time":0}'
if [ "$mode" = nosuite ]; then
  # Compiled, but the browser never starts a suite: no group event, ever.
  sleep 120 >/dev/null 2>&1 &
  trap 'kill $! 2>/dev/null; exit 0' TERM
  echo $$ > "$PID_FILE"
  wait
  exit 0
fi
emit '{"testID":1,"result":"success","skipped":false,"hidden":true,"type":"testDone","time":1}'
emit '{"group":{"id":2,"suiteID":0,"parentID":null,"name":"","testCount":2},"type":"group","time":1}'
if [ "$mode" = slow ]; then
  # A suite started; the rest takes longer than the first-suite timeout.
  sleep 5
fi
emit '{"test":{"id":3,"name":"fast","suiteID":0,"groupIDs":[2]},"type":"testStart","time":2}'
emit '{"testID":3,"result":"success","skipped":false,"hidden":false,"type":"testDone","time":3}'
if [ "$mode" = complete ] || [ "$mode" = slow ]; then
  emit '{"success":true,"type":"done","time":4}'
  exit 0
fi
emit '{"test":{"id":4,"name":"Hybrid RP","suiteID":0,"groupIDs":[2]},"type":"testStart","time":4}'
sleep 120 >/dev/null 2>&1 &
trap 'kill $! 2>/dev/null; exit 0' TERM
echo $$ > "$PID_FILE"
wait
''';

/// Mimics `patrol_plus test --results-json <path>`: `complete` writes a file
/// whose one test passed; `skipped` one whose only test skipped; `nofile` none;
/// `hang` records its pid and exits 0 on SIGTERM, with no file.
const _fakePatrol = r'''
#!/usr/bin/env bash
mode="$1"; shift
results=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = --results-json ]; then results="$2"; shift; fi
  shift
done
write() {
  printf '{"schema":"patrol.test_results/1","total":1,"passed":%s,"failed":0,"skipped":%s,"unfinished":0,"tests":[{"name":"app_test OIDC Conformance: Basic RP","status":"%s"}],"source":"app-service"}' "$1" "$2" "$3" > "$results"
}
case "$mode" in
  complete) write 1 0 passed; exit 0 ;;
  skipped) write 0 1 skipped; exit 0 ;;
  nofile) exit 0 ;;
esac
sleep 120 >/dev/null 2>&1 &
trap 'kill $! 2>/dev/null; exit 0' TERM
echo $$ > "$PID_FILE"
wait
''';

/// Mimics an iOS `patrol_plus test`: prints the summary patrol counted from
/// the lossy device log in run 51688884935 (ios light), and, like xcodebuild,
/// writes a result bundle into $XCRESULT_DIR. The bundle holds the JSON the
/// fake `xcrun` below returns for it.
const _fakeIosPatrol = r'''
#!/usr/bin/env bash
mode="$1"
echo "🧪 app_test OIDC Conformance: Back-Channel Logout"
if [ "$mode" = hang ]; then
  sleep 120 >/dev/null 2>&1 &
  trap 'kill $! 2>/dev/null; exit 0' TERM
  echo $$ > "$PID_FILE"
  wait
  exit 0
fi
if [ "$mode" != nobundle ]; then
  b="$XCRESULT_DIR/ios_results_$$.xcresult"
  mkdir -p "$b"
  skipped=0
  if [ "$mode" = failed ]; then
    result=Failed; passed=1; failed=1; second=Failed
  elif [ "$mode" = skipped ]; then
    result=Passed; passed=1; failed=0; skipped=1; second=Skipped
  else
    result=Passed; passed=2; failed=0; second=Passed
  fi
  printf '{"result":"%s","totalTestCount":2,"passedTests":%s,"failedTests":%s,"skippedTests":%s,"expectedFailures":0,"testFailures":[]}' \
    "$result" "$passed" "$failed" "$skipped" > "$b/summary.json"
  printf '{"testNodes":[{"nodeType":"Test Suite","name":"RunnerUITests","children":[{"nodeType":"Test Case","nodeIdentifier":"RunnerUITests/a","result":"Passed"},{"nodeType":"Test Case","nodeIdentifier":"RunnerUITests/b","result":"%s"}]}]}' \
    "$second" > "$b/tests.json"
fi
echo "Test summary:"
echo "📝 Total: 2"
echo "✅ Successful: 1"
echo "❌ Failed: 0"
echo "⏩ Skipped: 0"
exit 0
''';

/// `xcrun xcresulttool get test-results <summary|tests> --path <b> --compact`.
const _fakeXcrun = r'''
#!/usr/bin/env bash
cat "$6/$4.json"
''';

late Directory _tmp;

Future<String> _writeScript(String name, String body) async {
  final file = File('${_tmp.path}/$name');
  await file.writeAsString(body);
  await Process.run('chmod', ['+x', file.path]);
  return file.path;
}

Future<Process> _start(
  String kind,
  String fake,
  String mode, {
  List<String> options = const [],
}) {
  final report = '${_tmp.path}/report-$kind-$mode';
  return Process.start(
    'bash',
    [
      _wrapper,
      kind,
      if (kind == 'patrol') 'one' else '1',
      report,
      if (kind == 'patrol') ...['--expectations', _patrolExpectations()],
      ...options,
      '--',
      fake,
      mode,
    ],
    environment: {'PID_FILE': '${_tmp.path}/pid'},
  );
}

/// A tool/patrol_expected_tests.json with legs `one` and `two`, of one and two
/// tests.
String _patrolExpectations() {
  final file = File('${_tmp.path}/patrol-expected.json');
  if (!file.existsSync()) {
    file.writeAsStringSync(
      jsonEncode({
        'schema': 'oidc.patrol_expected_tests/1',
        'legs': {
          'one': {'tests': 1},
          'two': {'tests': 2},
        },
      }),
    );
  }
  return file.path;
}

bool _alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

Future<int> _waitForPid() async {
  final pidFile = File('${_tmp.path}/pid');
  for (var i = 0; i < 200; i++) {
    if (pidFile.existsSync()) {
      final text = pidFile.readAsStringSync().trim();
      if (text.isNotEmpty) {
        return int.parse(text);
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('the fake command never started');
}

Future<(int, String)> _finish(Process process) async {
  final out = StringBuffer();
  final done = Future.wait([
    process.stdout.transform(const SystemEncoding().decoder).forEach(out.write),
    process.stderr.transform(const SystemEncoding().decoder).forEach(out.write),
  ]);
  final code = await process.exitCode;
  await done;
  return (code, out.toString());
}

void main() {
  setUp(() async {
    _tmp = await Directory.systemTemp.createTemp('run_tallied_test');
  });
  tearDown(() async {
    await _tmp.delete(recursive: true);
  });

  for (final kind in ['json', 'patrol']) {
    group(kind, () {
      late String fake;
      setUp(() async {
        fake = await _writeScript(
          'fake_$kind',
          kind == 'json' ? _fakeFlutter : _fakePatrol,
        );
      });

      test('passes a run that completes', () async {
        final (code, out) = await _finish(await _start(kind, fake, 'complete'));
        expect(code, 0, reason: out);
      });

      test(
        'fails when the test process is killed mid-run and exits 0',
        () async {
          final process = await _start(kind, fake, 'hang');
          Process.killPid(await _waitForPid());
          final (code, out) = await _finish(process);
          expect(code, isNot(0), reason: out);
          expect(out, contains('did not complete'));
        },
      );

      test('fails when the step itself is sent SIGTERM', () async {
        final process = await _start(kind, fake, 'hang');
        final fakePid = await _waitForPid();
        // Delivered to the wrapper first; it acts once the command returns.
        process.kill();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        Process.killPid(fakePid);
        final (code, out) = await _finish(process);
        expect(code, 143, reason: out);
        expect(out, contains('interrupted by a signal'));
      });
    });
  }

  group('patrol expectations', () {
    late String fake;
    setUp(() async {
      fake = await _writeScript('fake_patrol', _fakePatrol);
    });

    test(
      'fails a run whose test skipped when the leg allows no skip',
      () async {
        final (code, out) = await _finish(
          await _start('patrol', fake, 'skipped'),
        );
        expect(code, 1, reason: out);
        expect(out, contains('skipped app_test OIDC Conformance: Basic RP'));
      },
    );

    test('fails a run that wrote no results file', () async {
      // Also when an earlier run left one that would pass.
      File('${_tmp.path}/report-patrol-nofile.results.json').writeAsStringSync(
        '{"schema":"patrol.test_results/1","total":1,"passed":1,"failed":0,'
        '"skipped":0,"unfinished":0,"tests":[{"name":"a","status":"passed"}],'
        '"source":"app-service"}',
      );
      final (code, out) = await _finish(await _start('patrol', fake, 'nofile'));
      expect(code, 1, reason: out);
      expect(out, contains('wrote no results file'));
    });

    test('needs --expectations', () async {
      final missing = await Process.run('bash', [
        _wrapper,
        'patrol',
        'one',
        '${_tmp.path}/p.log',
        '--',
        'true',
      ]);
      expect(missing.exitCode, 64);
    });
  });

  group('xcresult', () {
    late String fake;
    late String bundles;
    late String expectations;
    late Map<String, String> env;
    setUp(() async {
      fake = await _writeScript('fake_ios_patrol', _fakeIosPatrol);
      final bin = Directory('${_tmp.path}/bin')..createSync();
      final xcrun = File('${bin.path}/xcrun')..writeAsStringSync(_fakeXcrun);
      await Process.run('chmod', ['+x', xcrun.path]);
      bundles = '${_tmp.path}/build';
      Directory(bundles).createSync();
      expectations = '${_tmp.path}/expected.json';
      File(expectations).writeAsStringSync(
        jsonEncode({
          'schema': 'oidc.ios_expected_tests/1',
          'legs': {
            'two': {'tests': 2},
          },
        }),
      );
      env = {
        'PID_FILE': '${_tmp.path}/pid',
        'XCRESULT_DIR': bundles,
        'PATH': '${bin.path}:${Platform.environment['PATH']}',
      };
    });

    Future<Process> start(String kind, String mode) => Process.start('bash', [
      _wrapper,
      kind,
      'two',
      '${_tmp.path}/patrol-ios.log',
      '--xcresult-dir',
      bundles,
      '--expectations',
      expectations,
      '--',
      fake,
      mode,
    ], environment: env);

    test('passes the same run from its result bundle', () async {
      final (code, out) = await _finish(await start('xcresult', 'lossy'));
      expect(code, 0, reason: out);
      expect(out, contains('xcresult tally passes'));
      final report =
          jsonDecode(
                File(
                  '${_tmp.path}/patrol-ios.log.xcresult-tally.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      expect(report['result'], 'passed');
      expect(report['expected_tests'], 2);
      expect(
        report['cases'],
        contains(containsPair('name', 'RunnerUITests/b')),
      );
      expect(
        File('${_tmp.path}/patrol-ios.log').readAsStringSync(),
        contains('Total: 2'),
      );
    });

    test('fails a failed test even though patrol exited 0', () async {
      final (code, out) = await _finish(await start('xcresult', 'failed'));
      expect(code, 1, reason: out);
      expect(out, contains('result is Failed'));
    });

    test('fails a skip that is not allowlisted, naming the test', () async {
      final (code, out) = await _finish(await start('xcresult', 'skipped'));
      expect(code, 1, reason: out);
      expect(out, contains('skipped without an entry in allowed_skips'));
      expect(out, contains('RunnerUITests/b'));
    });

    test(
      'fails when the run wrote no bundle, and says so in the JSON',
      () async {
        // A bundle from an earlier run doesn't count, however close in time it
        // was written: it is told apart by name, not by timestamp.
        Directory('$bundles/ios_results_old.xcresult').createSync();
        final (code, out) = await _finish(await start('xcresult', 'nobundle'));
        expect(code, 1, reason: out);
        expect(out, contains('no .xcresult bundle was written'));
        final report =
            jsonDecode(
                  File(
                    '${_tmp.path}/patrol-ios.log.xcresult-tally.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        expect(report['schema'], 'oidc.xcresult_tally/1');
        expect(report['result'], 'no_bundle');
      },
    );

    test('fails when the test process is killed mid-run', () async {
      final process = await start('xcresult', 'hang');
      Process.killPid(await _waitForPid());
      final (code, out) = await _finish(process);
      expect(code, 1, reason: out);
      expect(out, contains('did not complete'));
    });

    test(
      'requires --xcresult-dir and --expectations, only for xcresult',
      () async {
        for (final given in [
          ['--xcresult-dir', bundles],
          ['--expectations', expectations],
        ]) {
          final missing = await Process.run('bash', [
            _wrapper,
            'xcresult',
            'two',
            '${_tmp.path}/p.log',
            ...given,
            '--',
            'true',
          ]);
          expect(missing.exitCode, 64, reason: given.first);
        }
        final misplaced = await Process.run('bash', [
          _wrapper,
          'patrol',
          'one',
          '${_tmp.path}/p.log',
          '--expectations',
          _patrolExpectations(),
          '--xcresult-dir',
          bundles,
          '--',
          'true',
        ]);
        expect(misplaced.exitCode, 64);
      },
    );
  });

  group('json --first-suite-timeout', () {
    late String fake;
    setUp(() async {
      fake = await _writeScript('fake_json', _fakeFlutter);
    });

    test('stops a run whose suite never starts and fails with 124', () async {
      final snapshot = '${_tmp.path}/snapshot.txt';
      final log = '${_tmp.path}/output.log';
      final watch = Stopwatch()..start();
      final process = await _start(
        'json',
        fake,
        'nosuite',
        options: [
          '--first-suite-timeout',
          '3',
          '--output-log',
          log,
          '--stall-snapshot',
          snapshot,
          '--stall-pattern',
          'fake_json',
        ],
      );
      final fakePid = await _waitForPid();
      final (code, out) = await _finish(process);
      expect(code, 124, reason: out);
      expect(out, contains('no test suite started within 3s'));
      // Well under the fake's own 120 s wait: the stall was cut short.
      expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
      expect(_alive(fakePid), isFalse, reason: 'the stalled command runs on');
      // The snapshot was taken while the stalled command was still running.
      expect(File(snapshot).readAsStringSync(), contains('fake_json'));
      expect(File(log).existsSync(), isTrue);
    });

    test('leaves alone a run whose suite started in time', () async {
      final (code, out) = await _finish(
        await _start(
          'json',
          fake,
          'slow',
          options: ['--first-suite-timeout', '3'],
        ),
      );
      expect(code, 0, reason: out);
      expect(out, contains('first suite started'));
    });

    test('still fails a run killed mid-run that exits 0', () async {
      final process = await _start(
        'json',
        fake,
        'hang',
        options: ['--first-suite-timeout', '3'],
      );
      Process.killPid(await _waitForPid());
      final (code, out) = await _finish(process);
      expect(code, isNot(0), reason: out);
      expect(out, contains('did not complete'));
    });

    test('rejects options for patrol and a bad timeout', () async {
      final patrol = await Process.run('bash', [
        _wrapper,
        'patrol',
        'one',
        '${_tmp.path}/p.log',
        '--expectations',
        _patrolExpectations(),
        '--first-suite-timeout',
        '3',
        '--',
        'true',
      ]);
      expect(patrol.exitCode, 64);
      final bad = await Process.run('bash', [
        _wrapper,
        'json',
        '1',
        '${_tmp.path}/r.json',
        '--first-suite-timeout',
        'soon',
        '--',
        'true',
      ]);
      expect(bad.exitCode, 64);
    });
  });
}
