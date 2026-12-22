// Kills a test command mid-run under tool/run_tallied.sh and checks that the
// step fails. The fake commands copy the behaviour that let a macos job go
// green in run 51112676229: `flutter test` exits 0 when it gets SIGTERM.
@TestOn('vm && !windows')
@Timeout(Duration(minutes: 3))
library;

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
emit '{"testID":1,"result":"success","skipped":false,"hidden":true,"type":"testDone","time":1}'
emit '{"test":{"id":3,"name":"fast","suiteID":0,"groupIDs":[2]},"type":"testStart","time":2}'
emit '{"testID":3,"result":"success","skipped":false,"hidden":false,"type":"testDone","time":3}'
if [ "$mode" = complete ]; then
  emit '{"success":true,"type":"done","time":4}'
  exit 0
fi
emit '{"test":{"id":4,"name":"Hybrid RP","suiteID":0,"groupIDs":[2]},"type":"testStart","time":4}'
sleep 120 >/dev/null 2>&1 &
trap 'kill $! 2>/dev/null; exit 0' TERM
echo $$ > "$PID_FILE"
wait
''';

/// Mimics `patrol_plus test`: `complete` prints a reconciling summary; `hang`
/// announces a test, records its pid, and exits 0 on SIGTERM.
const _fakePatrol = r'''
#!/usr/bin/env bash
mode="$1"
echo "🧪 app_test OIDC Conformance: Basic RP"
if [ "$mode" = complete ]; then
  echo "✅ app_test OIDC Conformance: Basic RP (1s)"
  echo "Test summary:"
  echo "📝 Total: 1"
  echo "✅ Successful: 1"
  echo "❌ Failed: 0"
  echo "⏩ Skipped: 0"
  exit 0
fi
sleep 120 >/dev/null 2>&1 &
trap 'kill $! 2>/dev/null; exit 0' TERM
echo $$ > "$PID_FILE"
wait
''';

late Directory _tmp;

Future<String> _writeScript(String name, String body) async {
  final file = File('${_tmp.path}/$name');
  await file.writeAsString(body);
  await Process.run('chmod', ['+x', file.path]);
  return file.path;
}

Future<Process> _start(String kind, String fake, String mode) {
  final report = '${_tmp.path}/report-$kind-$mode';
  return Process.start(
    'bash',
    [_wrapper, kind, '1', report, '--', fake, mode],
    environment: {'PID_FILE': '${_tmp.path}/pid'},
  );
}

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
}
