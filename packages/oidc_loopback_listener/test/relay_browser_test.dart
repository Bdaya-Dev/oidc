@TestOn('vm')
@Timeout(Duration(seconds: 90))
library;

import 'dart:async';
import 'dart:io';

import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:test/test.dart';

// Runs the listener's pages in a real headless Chrome. The relay page and the
// default success page do their work in JavaScript (submit the fragment as a
// form POST, scrub the response from the URL), and a string check on the
// page cannot tell whether that script still does it.
//
// Chrome is found through CHROME_EXECUTABLE, then the usual install paths.
// GitHub's Ubuntu runners have it preinstalled.

void main() {
  late String chrome;
  setUpAll(() {
    chrome = _findChrome();
  });

  test('the fragment relay delivers every parameter by POST and leaves no '
      'response in the URL or the Referer', () async {
    final reports = await _ReportServer.start();
    addTearDown(reports.close);
    final completer = Completer<HttpServer>();
    final result =
        OidcLoopbackListener(
          path: '/cb',
          captureFragment: true,
          state: 'st',
          successfulPageResponse: reports.reportingPage(),
        ).listenForSingleResponse(
          serverCompleter: completer,
          timeout: const Duration(seconds: 45),
        );
    final port = (await completer.future).port;

    final browser = await _Browser.open(
      chrome,
      'http://127.0.0.1:$port/cb'
      '#access_token=AT-1&id_token=eyJ.a.b&code=C-1&state=st&token_type=Bearer',
    );
    addTearDown(browser.close);

    final uri = (await result)!;
    expect(uri.queryParameters, {
      'access_token': 'AT-1',
      'id_token': 'eyJ.a.b',
      'code': 'C-1',
      'state': 'st',
      'token_type': 'Bearer',
    });

    final report = await reports.next;
    expect(report.href, 'http://127.0.0.1:$port/cb');
    expect(report.historyLength, '1');
    expect(report.referer, isNull);
  });

  test(
    'the fragment relay keeps parameters named after form members',
    () async {
      final completer = Completer<HttpServer>();
      final result =
          OidcLoopbackListener(
            path: '/cb',
            captureFragment: true,
            state: 'st',
          ).listenForSingleResponse(
            serverCompleter: completer,
            timeout: const Duration(seconds: 45),
          );
      final port = (await completer.future).port;

      // `submit` and `appendChild` as input names would shadow the form's own
      // methods, and the browser rewrites a hidden input named `_charset_`.
      final browser = await _Browser.open(
        chrome,
        'http://127.0.0.1:$port/cb?submit=s&appendChild=a&_charset_=original'
        '#state=st&id_token=eyJ.a.b',
      );
      addTearDown(browser.close);

      final uri = (await result)!;
      expect(uri.queryParameters, {
        'submit': 's',
        'appendChild': 'a',
        '_charset_': 'original',
        'state': 'st',
        'id_token': 'eyJ.a.b',
      });
    },
  );

  test('the default success page removes a code response from its URL', () {
    return _defaultPageScrubs(chrome);
  });
}

Future<void> _defaultPageScrubs(String chrome) async {
  final reports = await _ReportServer.start();
  addTearDown(reports.close);
  // The default page as shipped, with a reporter appended to its body. The
  // page's own script, in <head>, runs first.
  final page = oidcDefaultHtmlPage.replaceFirst(
    '</body>',
    '${reports.reportScript()}</body>',
  );
  expect(page, isNot(oidcDefaultHtmlPage));
  final completer = Completer<HttpServer>();
  final result =
      OidcLoopbackListener(
        path: '/cb',
        state: 'st',
        successfulPageResponse: page,
      ).listenForSingleResponse(
        serverCompleter: completer,
        timeout: const Duration(seconds: 45),
      );
  final port = (await completer.future).port;

  final browser = await _Browser.open(
    chrome,
    'http://127.0.0.1:$port/cb?code=C-2&state=st',
  );
  addTearDown(browser.close);

  expect((await result)!.queryParameters['code'], 'C-2');
  final report = await reports.next;
  expect(report.href, 'http://127.0.0.1:$port/cb');
  expect(report.referer, isNull);
}

typedef _Report = ({String? href, String? historyLength, String? referer});

/// A server on another origin that the page reports to.
class _ReportServer {
  _ReportServer._(this._server) {
    _server.listen((request) {
      if (request.uri.path == '/report' && !_report.isCompleted) {
        _report.complete((
          href: request.uri.queryParameters['href'],
          historyLength: request.uri.queryParameters['historyLength'],
          referer: request.headers.value(HttpHeaders.refererHeader),
        ));
      }
      unawaited(request.response.close());
    });
  }

  static Future<_ReportServer> start() async =>
      _ReportServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final _report = Completer<_Report>();

  Future<_Report> get next => _report.future.timeout(
    const Duration(seconds: 30),
    onTimeout: () => fail('the page never reported back'),
  );

  String reportScript() =>
      '''
<script>
new Image().src = 'http://127.0.0.1:${_server.port}/report?href=' +
  encodeURIComponent(window.location.href) +
  '&historyLength=' + window.history.length;
</script>''';

  String reportingPage() =>
      '<html><head><meta charset="utf-8"></head><body>done'
      '${reportScript()}</body></html>';

  Future<void> close() => _server.close(force: true);
}

class _Browser {
  _Browser._(this._process, this._profile);

  static Future<_Browser> open(String chrome, String url) async {
    final profile = await Directory.systemTemp.createTemp('oidc-relay-');
    final process = await Process.start(chrome, [
      '--headless=new',
      '--disable-gpu',
      '--no-first-run',
      '--no-default-browser-check',
      '--user-data-dir=${profile.path}',
      // Linux CI runners cannot always set up Chrome's sandbox. The page is
      // served by this test.
      if (Platform.isLinux) '--no-sandbox',
      url,
    ]);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    return _Browser._(process, profile);
  }

  final Process _process;
  final Directory _profile;

  Future<void> close() async {
    if (Platform.isWindows) {
      await Process.run('taskkill', ['/PID', '${_process.pid}', '/T', '/F']);
    } else {
      _process.kill(ProcessSignal.sigkill);
    }
    await _process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () => -1,
    );
    try {
      await _profile.delete(recursive: true);
    } on FileSystemException {
      // A helper process can still hold a file for a moment; the directory
      // is in the system temp folder.
    }
  }
}

String _findChrome() {
  final fromEnv = Platform.environment['CHROME_EXECUTABLE'];
  final candidates = [
    ?fromEnv,
    if (Platform.isLinux) ...[
      '/usr/bin/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/bin/chromium',
      '/usr/bin/chromium-browser',
    ],
    if (Platform.isMacOS)
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    if (Platform.isWindows) ...[
      r'C:\Program Files\Google\Chrome\Application\chrome.exe',
      r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
      r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
    ],
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) {
      return path;
    }
  }
  fail(
    'No Chrome found for the relay browser test. Set CHROME_EXECUTABLE. '
    'Tried: ${candidates.join(', ')}',
  );
}
