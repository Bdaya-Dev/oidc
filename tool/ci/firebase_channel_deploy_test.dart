// Self-test for .github/scripts/firebase_channel_deploy.sh. Run from the
// repository root:
//
//   dart test tool/ci/firebase_channel_deploy_test.dart
//
// The script runs against a stub firebase CLI (FIREBASE_CLI) that replays
// canned --json output, so every branch of the classification runs without
// network or credentials. Needs bash and jq; set TEST_BASH to choose the bash
// binary (on Windows, Git Bash rather than WSL's).

import 'dart:io';

import 'package:test/test.dart';

const _script = '.github/scripts/firebase_channel_deploy.sh';

const _stub = r'''
#!/usr/bin/env bash
# Replays $STUB_DIR/<deploy|list>.{json,exit} for the matching subcommand.
case "$1" in
  hosting:channel:deploy) k=deploy ;;
  hosting:channel:list) k=list ;;
  *) echo "stub: unexpected command $1" >&2; exit 99 ;;
esac
echo "$@" >> "$STUB_DIR/calls"
echo "i  hosting: some progress line on stderr" >&2
if [ -f "$STUB_DIR/$k.json" ]; then cat "$STUB_DIR/$k.json"; fi
exit "$(cat "$STUB_DIR/$k.exit" 2>/dev/null || echo 0)"
''';

String _isoNow({Duration offset = Duration.zero}) {
  final t = DateTime.now().toUtc().add(offset).toIso8601String();
  // Dart writes ...T10:00:00.123456Z; Firebase writes nanoseconds the same
  // way, with a fractional part and Z.
  return t.endsWith('Z') ? t : '${t}Z';
}

String _channelList({
  String channel = 'pr-1-example',
  String status = 'FINALIZED',
  required String createTime,
}) =>
    '''
{
  "status": "success",
  "result": {
    "channels": [
      {
        "name": "projects/p/sites/oidc-flutter-example/channels/live",
        "url": "https://oidc-flutter-example.web.app",
        "release": {"version": {"name": "sites/oidc-flutter-example/versions/old", "status": "FINALIZED", "createTime": "2020-01-01T00:00:00.000Z"}}
      },
      {
        "name": "projects/p/sites/oidc-flutter-example/channels/$channel",
        "url": "https://oidc-flutter-example--$channel-abc123.web.app",
        "release": {"version": {"name": "sites/oidc-flutter-example/versions/v1", "status": "$status", "createTime": "$createTime"}}
      }
    ]
  }
}
''';

const _deployOk = '''
{
  "status": "success",
  "result": {
    "oidc-flutter-example": {
      "site": "oidc-flutter-example",
      "target": "oidc-flutter-example",
      "url": "https://oidc-flutter-example--pr-1-example-abc123.web.app",
      "version": "v1",
      "expireTime": "2027-01-01T00:00:00Z"
    }
  }
}
''';

const _deployRedundant = '''
{
  "status": "error",
  "error": "Request to https://firebasehosting.googleapis.com/... had HTTP Error: 400, The supplied version sites/x/versions/v1 is the current active version for the channel."
}
''';

void main() {
  late Directory tmp;
  late String stubDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fb_deploy_test');
    stubDir = '${tmp.path}/stub';
    Directory(stubDir).createSync();
    File('$stubDir/firebase').writeAsStringSync(_stub);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void stub(String key, {String? json, int exit = 0}) {
    if (json != null) {
      File('$stubDir/$key.json').writeAsStringSync(json);
    }
    File('$stubDir/$key.exit').writeAsStringSync('$exit');
  }

  ({int code, String out, String output, String summary}) run() {
    final ghOutput = File('${tmp.path}/github_output')..writeAsStringSync('');
    final ghSummary = File('${tmp.path}/github_summary')..writeAsStringSync('');
    final bash = Platform.environment['TEST_BASH'] ?? 'bash';
    final r = Process.runSync(
      bash,
      [_script],
      environment: {
        'FIREBASE_SERVICE_ACCOUNT': '{"fake": true}',
        'PROJECT_ID': 'bdaya-oidc',
        'TARGET': 'oidc-flutter-example',
        'CHANNEL': 'pr-1-example',
        'RUNNER_TEMP': tmp.path,
        'GITHUB_OUTPUT': ghOutput.path,
        'GITHUB_STEP_SUMMARY': ghSummary.path,
        'STUB_DIR': stubDir,
        // The script splits FIREBASE_CLI on spaces, so this names bash by its
        // PATH name (TEST_BASH may contain a space) and uses forward slashes.
        'FIREBASE_CLI': 'bash ${stubDir.replaceAll(r'\', '/')}/firebase',
      },
    );
    return (
      code: r.exitCode,
      out: '${r.stdout}${r.stderr}',
      output: ghOutput.readAsStringSync(),
      summary: ghSummary.readAsStringSync(),
    );
  }

  test('a successful deploy outputs the URL from the JSON result', () {
    stub('deploy', json: _deployOk);
    final r = run();
    expect(r.code, 0, reason: r.out);
    expect(
      r.output,
      'url=https://oidc-flutter-example--pr-1-example-abc123.web.app\n',
    );
    expect(r.summary, contains('pr-1-example-abc123.web.app'));
    // The channel is only read back when the deploy fails.
    expect(File('$stubDir/calls').readAsLinesSync(), hasLength(1));
  });

  test('stderr log lines do not reach the JSON parse', () {
    // The stub always writes a progress line to stderr. The old script merged
    // stderr into the captured output with 2>&1.
    stub('deploy', json: _deployOk);
    final r = run();
    expect(r.code, 0, reason: r.out);
    expect(r.out, contains('some progress line on stderr'));
  });

  test('a success with no url for the target fails', () {
    stub('deploy', json: '{"status": "success", "result": {"other-site": {}}}');
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains('has no url for oidc-flutter-example'));
  });

  test('exit 0 with output that is not JSON fails', () {
    stub('deploy', json: 'Deploy complete!\n');
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains("status 'invalid'"));
  });

  test('exit 0 with empty output fails', () {
    stub('deploy');
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains("status 'invalid'"));
  });

  test(
    'a failed deploy whose channel serves a version this run created passes',
    () {
      stub('deploy', json: _deployRedundant, exit: 1);
      stub('list', json: _channelList(createTime: _isoNow()));
      final r = run();
      expect(r.code, 0, reason: r.out);
      expect(r.out, contains('Redundant release'));
      expect(
        r.output,
        'url=https://oidc-flutter-example--pr-1-example-abc123.web.app\n',
      );
    },
  );

  test('a failed deploy whose channel serves an older version fails', () {
    // The error text is the redundant-release message the old script matched
    // with grep. It passed this case; the channel shows nothing from this run.
    stub('deploy', json: _deployRedundant, exit: 1);
    stub(
      'list',
      json: _channelList(
        createTime: _isoNow(offset: const Duration(hours: -1)),
      ),
    );
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains('not a version created by this run'));
    expect(r.output, isEmpty);
  });

  test('a failed deploy whose new version is not FINALIZED fails', () {
    stub('deploy', json: _deployRedundant, exit: 1);
    stub(
      'list',
      json: _channelList(createTime: _isoNow(), status: 'CREATED'),
    );
    expect(run().code, 1);
  });

  test('a failed deploy fails when only another channel is fresh', () {
    stub('deploy', json: _deployRedundant, exit: 1);
    stub(
      'list',
      json: _channelList(createTime: _isoNow(), channel: 'pr-2-example'),
    );
    expect(run().code, 1);
  });

  test('a failed deploy fails when the channel cannot be read back', () {
    stub('deploy', json: _deployRedundant, exit: 1);
    stub('list', json: '{"status": "error", "error": "403"}', exit: 1);
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains('could not be read back'));
  });

  test('a full channel quota fails with one clear error', () {
    stub(
      'deploy',
      json:
          '{"status": "error", "error": "Request to https://x had HTTP Error: '
          "429, Couldn't create channel on `projects/1/sites/s`: channel quota "
          'reached."}',
      exit: 1,
    );
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect('::error'.allMatches(r.out), hasLength(1), reason: r.out);
    expect(r.out, contains('channel quota reached::oidc-flutter-example'));
    expect(r.out, contains('closed PRs frees up space'));
    expect(r.output, isEmpty);
  });

  test('a failed deploy with no JSON at all still checks the channel', () {
    stub('deploy', exit: 2);
    stub('list', json: _channelList(createTime: _isoNow()));
    final r = run();
    expect(r.code, 0, reason: r.out);
    expect(r.out, contains('status=invalid'));
  });

  test('the credentials file is removed on exit', () {
    stub('deploy', json: _deployOk);
    run();
    expect(
      File('${tmp.path}/firebase-sa-oidc-flutter-example.json').existsSync(),
      isFalse,
    );
  });
}
