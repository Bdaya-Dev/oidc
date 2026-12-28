@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/screenshot_idp.dart' as idp;

/// Git Bash on Windows, where a bare `bash` is WSL's.
final _bash = Platform.isWindows ? 'C:/Program Files/Git/bin/bash.exe' : 'bash';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('screenshots'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows keeps a folder a just-killed stub still runs in.
    }
  });

  String path(String name) => '${tmp.path}/$name'.replaceAll(r'\', '/');

  void write(String name, String content) => File(path(name))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  test('capture_screenshot.ps1 fails and saves nothing when the screen '
      'cannot be read', () async {
    // The screen, the bitmap and its graphics are stand-ins, so this needs no
    // desktop: only CopyFromScreen throws.
    var script = File('tool/capture_screenshot.ps1').readAsStringSync();
    void replace(String start, String with_) {
      final line = RegExp('^${RegExp.escape(start)}[^\r\n]*', multiLine: true);
      expect(line.allMatches(script), hasLength(1), reason: start);
      script = script.replaceFirst(line, with_);
    }

    replace('Add-Type ', '');
    replace(r'$bounds = ', r'$bounds = @{ Width = 1; Height = 1 }');
    replace(
      r'$bitmap = ',
      r'$bitmap = [pscustomobject]@{} | '
          r'Add-Member -PassThru ScriptMethod Save { Set-Content $args[0] x } | '
          r'Add-Member -PassThru ScriptMethod Dispose {}',
    );
    replace(
      r'$g = ',
      r'$g = [pscustomobject]@{} | '
          r"Add-Member -PassThru ScriptMethod CopyFromScreen { throw 'no' } | "
          r'Add-Member -PassThru ScriptMethod Dispose {}',
    );
    write('capture.ps1', script);

    final result = await Process.run('pwsh', [
      '-NoProfile',
      '-File',
      path('capture.ps1'),
      path('shot.png'),
    ]);

    expect(result.exitCode, isNot(0), reason: '${result.stdout}');
    expect(File(path('shot.png')).existsSync(), isFalse);
  });

  group('run_screenshots.sh', () {
    setUp(() {
      write(
        'tool/run_screenshots.sh',
        File('tool/run_screenshots.sh').readAsStringSync(),
      );
      write('screenshots/screenshots_test.dart', '');
      Directory(path('patrol_test')).createSync();
      // No provider and no network: it "runs" and "answers" at once.
      write('stubs/dart', '#!/bin/sh\nexit 0\n');
      write('stubs/curl', '#!/bin/sh\nexit 0\n');
    });

    Future<ProcessResult> run(String command) => Process.run(_bash, [
      '-c',
      r'chmod +x "$1"/*; PATH="$(cd "$1" && pwd):$PATH"; '
          r'exec "$BASH" "$2" linux "$3" -- "$BASH" -c "$4"',
      'run',
      path('stubs'),
      path('tool/run_screenshots.sh'),
      path('out'),
      command,
    ]);

    const takeAll =
        r'for s in sign-in provider-page signed-in; do '
        r'echo x > "$CAPTURE_DIR/$s.png"; done';

    test('passes with the three pictures of this run', () async {
      final result = await run(takeAll);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    });

    test('does not count a picture left by an earlier run', () async {
      write('out/provider-page.png', 'old');
      final result = await run(
        r'echo x > "$CAPTURE_DIR/sign-in.png"; '
        r'echo x > "$CAPTURE_DIR/signed-in.png"',
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
    });

    test('fails when a capture failed, whatever files it left', () async {
      final result = await run(
        '$takeAll; echo provider-page > "\$CAPTURE_DIR.capture-failed"',
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
    });
  });

  test('the provider records a failed provider-page capture', () async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    write('fail.sh', 'exit 3\n');
    unawaited(
      idp.main([
        '--port',
        '$port',
        '--capture-shell',
        _bash,
        '--capture-script',
        path('fail.sh'),
        '--failure-file',
        path('failed'),
      ]),
    );
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    Future<void> signInPage() async {
      final request = await client.getUrl(
        Uri.parse(
          'http://127.0.0.1:$port/authorize?response_type=code&redirect_uri=x:/y',
        ),
      );
      await (await request.close()).drain<void>();
    }

    // The server binds during main; ask until it answers.
    for (var tries = 0; ; tries++) {
      try {
        await signInPage();
        break;
      } on SocketException {
        if (tries == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    final failed = File(path('failed'));
    for (var i = 0; i < 100 && !failed.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(failed.readAsStringSync(), 'provider-page ');
  });
}
