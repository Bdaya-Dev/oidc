@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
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

  /// capture_screenshot.ps1 with the lines starting with each key replaced.
  String ps1(Map<String, String> lines) {
    var script = File('tool/capture_screenshot.ps1').readAsStringSync();
    for (final MapEntry(key: start, value: with_) in lines.entries) {
      final line = RegExp(
        '^[ \t]*${RegExp.escape(start)}[^\r\n]*',
        multiLine: true,
      );
      expect(line.allMatches(script), hasLength(1), reason: start);
      script = script.replaceFirst(line, with_);
    }
    return script;
  }

  Future<ProcessResult> runPs1(String script) {
    write('capture.ps1', script);
    return Process.run('pwsh', [
      '-NoProfile',
      '-File',
      path('capture.ps1'),
      path('shot.png'),
      '-Title',
      'no window has this title',
      '-Tries',
      '1',
    ]);
  }

  test('capture_screenshot.ps1 fails and saves nothing without the '
      'window', () async {
    final result = await runPs1(
      ps1({'Add-Type -AssemblyName': '', 'Add-Type -Path': ''}),
    );

    expect(result.exitCode, isNot(0), reason: '${result.stdout}');
    expect('${result.stderr}', contains('no window titled'));
    expect(File(path('shot.png')).existsSync(), isFalse);
  });

  test('capture_screenshot.ps1 fails and saves nothing when the screen '
      'cannot be read', () async {
    // The window, the bitmap and its graphics are stand-ins, so this needs no
    // desktop: only CopyFromScreen throws.
    final script = ps1({
      'Add-Type -AssemblyName': '',
      'Add-Type -Path': '',
      r'$window = ': r'$window = 1',
      'Set-ShotWindow ': '',
      r'$bounds = Get-': r'$bounds = @{ Width = 1; Height = 1 }',
      r'$bitmap = New-':
          r'$bitmap = [pscustomobject]@{} | '
          r'Add-Member -PassThru ScriptMethod Save { Set-Content $args[0] x } | '
          'Add-Member -PassThru ScriptMethod Dispose {}',
      r'$g = [':
          r'$g = [pscustomobject]@{} | '
          "Add-Member -PassThru ScriptMethod CopyFromScreen { throw 'no' } | "
          'Add-Member -PassThru ScriptMethod Dispose {}',
    });

    final result = await runPs1(script);

    expect(result.exitCode, isNot(0), reason: '${result.stdout}');
    expect(File(path('shot.png')).existsSync(), isFalse);
  });

  group('capture_screenshot.sh', () {
    /// Runs the real script for [platform] with [stubs] in front of PATH.
    Future<ProcessResult> capture(
      String platform,
      String name,
      Map<String, String> stubs, {
      int tries = 1,
    }) {
      for (final MapEntry(key: stub, value: body) in stubs.entries) {
        write('stubs/$stub', '#!/bin/sh\n$body\n');
      }
      return Process.run(_bash, [
        '-c',
        r'chmod +x "$1"/*; PATH="$(cd "$1" && pwd):$PATH"; '
            r'CAPTURE_PLATFORM="$3" CAPTURE_DIR="$4" CAPTURE_TRIES="$6" '
            r'exec "$BASH" "$2" "$5"',
        'run',
        path('stubs'),
        File('tool/capture_screenshot.sh').absolute.path.replaceAll(r'\', '/'),
        platform,
        path('out'),
        name,
        '$tries',
      ]);
    }

    // What the raw screen holds: the provider's button colour, or white.
    final button = r'\077\121\265\377' * 16;
    final blank = r'\377\377\377\377' * 16;

    Map<String, String> android(
      String focused, {
      String? screen,
      bool demoMode = true,
    }) => {
      'adb':
          '''
case "\$*" in
  *"screencap -p"*) echo png ;;
  *screencap*) printf '${screen ?? button}' ;;
  *DemoModeController*) echo '  isInDemoMode=$demoMode' ;;
  *dumpsys*) echo '  mCurrentFocus=Window{1 u0 $focused}' ;;
esac''',
    };

    const chrome = 'com.android.chrome/org.chromium.CustomTabActivity';

    test('takes the Android shot when the expected window is up', () async {
      final result = await capture('android', 'provider-page', android(chrome));
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(File(path('out/provider-page.png')).existsSync(), isTrue);
    });

    test('fails on Android when another window is up', () async {
      final result = await capture(
        'android',
        'provider-page',
        android('com.android.chrome/org.chromium.FirstRunActivity'),
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(File(path('out/provider-page.png')).existsSync(), isFalse);
    });

    test('fails on Android while the provider page is blank', () async {
      final result = await capture(
        'android',
        'provider-page',
        android(chrome, screen: blank),
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(File(path('out/provider-page.png')).existsSync(), isFalse);
    });

    test('fails on Android outside status bar demo mode', () async {
      final result = await capture(
        'android',
        'sign-in',
        android('com.bdayadev.oidc.example/.MainActivity', demoMode: false),
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(File(path('out/sign-in.png')).existsSync(), isFalse);
    });

    test('enters the status bar demo mode before an Android shot', () async {
      // Demo mode is on only once `enter` has been sent.
      final entered = path('entered');
      final result = await capture('android', 'sign-in', {
        'adb':
            '''
case "\$*" in
  *"command enter"*) : >"$entered" ;;
  *DemoModeController*)
    echo '  isDemoModeAllowed=true'
    if [ -e "$entered" ]; then echo '  isInDemoMode=true'; fi ;;
  *dumpsys*) echo '  mCurrentFocus=Window{1 u0 com.bdayadev.oidc.example/.A}' ;;
  *screencap*) echo png ;;
esac''',
      }, tries: 2);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });

    test('fails on Linux when the window is not there', () async {
      final result = await capture('linux', 'sign-in', {
        'xdotool': 'exit 1',
        'import': r'echo png > "$3"',
      });
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(File(path('out/sign-in.png')).existsSync(), isFalse);
    });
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
        'for s in sign-in provider-page signed-in; do '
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

  // One provider for both cases: its settings are set once per process.
  test('the provider records a capture that fails or never ends', () async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    // The failing case also writes a byte that is not UTF-8.
    write(
      'fail.sh',
      'if [ "\$1" = hangs ]; then exec sleep 60; fi\n'
          "printf '\\377' >&2\n"
          'exit 3\n',
    );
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
        '--capture-timeout',
        '2',
      ]),
    );
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    Future<(int, String)> get(String pathAndQuery) async {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port$pathAndQuery'),
      );
      final response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    }

    // The server binds during main; ask until it answers.
    var page = '';
    for (var tries = 0; page.isEmpty; tries++) {
      try {
        (_, page) = await get(
          '/authorize?response_type=code&redirect_uri=x:/y',
        );
      } on SocketException {
        if (tries == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    // The page asks for its own picture once it has rendered.
    expect(page, contains("fetch('/capture/provider-page')"));

    final (status, _) = await get('/capture/provider-page');
    expect(status, 500);
    expect(File(path('failed')).readAsStringSync(), 'provider-page ');

    final (hung, _) = await get('/capture/hangs');
    expect(hung, 500);
    expect(File(path('failed')).readAsStringSync(), 'provider-page hangs ');
  });
}
