// Self-test for .github/scripts/firebase_channel_delete.sh. Run from the
// repository root:
//
//   dart test tool/ci/firebase_channel_delete_test.dart
//
// The script runs against a stub firebase CLI (FIREBASE_CLI). Needs bash and
// jq; set TEST_BASH to choose the bash binary (on Windows, Git Bash rather than
// WSL's).

import 'dart:io';

import 'package:test/test.dart';

const _script = '.github/scripts/firebase_channel_delete.sh';

const _stub = r'''
#!/usr/bin/env bash
# Replays $STUB_DIR/<delete|list>-<site>.{json,exit}.
echo "$@" >> "$STUB_DIR/calls"
case "$1" in
  hosting:channel:delete) k=delete; site="$4" ;;
  hosting:channel:list) k=list; site="$3" ;;
  *) echo "stub: unexpected command $1" >&2; exit 99 ;;
esac
if [ -f "$STUB_DIR/$k-$site.json" ]; then cat "$STUB_DIR/$k-$site.json"; fi
exit "$(cat "$STUB_DIR/$k-$site.exit" 2>/dev/null || echo 0)"
''';

const _ok = '{"status": "success"}';
const _error = '{"status": "error", "error": "HTTP Error: 404"}';

String _list(List<String> channels) {
  final entries = [
    for (final c in channels) '{"name": "projects/p/sites/s/channels/$c"}',
  ].join(',');
  return '{"status": "success", "result": {"channels": [$entries]}}';
}

void main() {
  late Directory tmp;
  late String stubDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fb_delete_test');
    stubDir = '${tmp.path}/stub';
    Directory(stubDir).createSync();
    File('$stubDir/firebase').writeAsStringSync(_stub);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void stub(String command, String kind, {String? json, int exit = 0}) {
    final base = '$stubDir/$command-oidc-flutter-$kind';
    if (json != null) File('$base.json').writeAsStringSync(json);
    File('$base.exit').writeAsStringSync('$exit');
  }

  ({int code, String out}) run({String pr = '12'}) {
    final r = Process.runSync(
      Platform.environment['TEST_BASH'] ?? 'bash',
      [_script],
      environment: {
        'FIREBASE_SERVICE_ACCOUNT': '{"fake": true}',
        'PROJECT_ID': 'bdaya-oidc',
        'PR_NUMBER': pr,
        'RUNNER_TEMP': tmp.path,
        'STUB_DIR': stubDir,
        'FIREBASE_CLI': 'bash ${stubDir.replaceAll(r'\', '/')}/firebase',
      },
    );
    return (code: r.exitCode, out: '${r.stdout}${r.stderr}');
  }

  List<String> calls() {
    final file = File('$stubDir/calls');
    return file.existsSync() ? file.readAsLinesSync() : [];
  }

  String delete(String kind) =>
      'hosting:channel:delete pr-12-$kind --site oidc-flutter-$kind '
      '--project bdaya-oidc --force --json';

  test('deletes exactly the two channels of the PR', () {
    stub('delete', 'docs', json: _ok);
    stub('delete', 'example', json: _ok);
    final r = run();
    expect(r.code, 0, reason: r.out);
    expect(calls(), [delete('docs'), delete('example')]);
  });

  test('a channel that does not exist counts as success', () {
    for (final kind in ['docs', 'example']) {
      stub('delete', kind, json: _error, exit: 1);
      // Another PR's channel, whose name starts the same, is not this one.
      stub('list', kind, json: _list(['live', 'pr-120-$kind']));
    }
    final r = run();
    expect(r.code, 0, reason: r.out);
    expect(r.out, contains('pr-12-docs does not exist'));
    expect(r.out, contains('pr-12-example does not exist'));
  });

  test('a channel that is still there fails, and the other is deleted', () {
    stub('delete', 'docs', json: _error, exit: 1);
    stub('list', 'docs', json: _list(['live', 'pr-12-docs']));
    stub('delete', 'example', json: _ok);
    final r = run();
    expect(r.code, 1, reason: r.out);
    expect(r.out, contains('::error title=Firebase preview cleanup failed::'));
    expect(calls().last, delete('example'));
  });

  for (final (what, json, exit) in [
    ('the list command fails', _error, 1),
    ('the list is not JSON', 'oops', 0),
    ('the list has no channels array', _ok, 0),
  ]) {
    test('a failed delete fails when $what', () {
      stub('delete', 'docs', json: _error, exit: 1);
      stub('list', 'docs', json: json, exit: exit);
      stub('delete', 'example', json: _ok);
      final r = run();
      expect(r.code, 1, reason: r.out);
    });
  }

  for (final pr in ['live', '0', '12 live', '../live']) {
    test("nothing is deleted when the PR number is '$pr'", () {
      final r = run(pr: pr);
      expect(r.code, 1, reason: r.out);
      expect(calls(), isEmpty);
    });
  }

  test('the credentials file is removed on exit', () {
    stub('delete', 'docs', json: _ok);
    stub('delete', 'example', json: _ok);
    run();
    expect(File('${tmp.path}/firebase-sa-delete.json').existsSync(), isFalse);
  });
}
