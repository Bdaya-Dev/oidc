@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// The page stores the answer before it tells the app. The app deletes the
/// request when it is done with it, and an answer stored after that would be
/// left behind.
const _redirectPage = '../example/web/redirect.html';
const _state = 'state-stored-answer';
const _answerKey = 'oidc.response.state.$_state';

typedef _Sent = ({String message, String? stored});

/// Runs the script of the real page, and returns the messages it sent with what
/// was stored at that moment, and what it wrote to the console. [setUp] is a
/// script that runs in the page before.
Future<({List<_Sent> sent, String console, web.HTMLIFrameElement frame})> _run({
  String? setUp,
}) async {
  final storage = web.window.localStorage;
  final frame = web.HTMLIFrameElement()
    ..src = '$_redirectPage?error=access_denied&state=$_state';
  web.document.body!.append(frame);
  // `remove` is an external interop member and can't be torn off.
  // ignore: unnecessary_lambdas
  addTearDown(() => frame.remove());
  await frame.onLoad.first;
  storage.removeItem(_answerKey);

  final sent = <_Sent>[];
  final logged = <String>[];
  final page = frame.contentWindow! as JSObject;
  page
      .getProperty<JSObject>('BroadcastChannel'.toJS)
      .getProperty<JSObject>('prototype'.toJS)
      .setProperty(
        'postMessage'.toJS,
        ((JSString message) {
          sent.add((
            message: message.toDart,
            stored: storage.getItem(_answerKey),
          ));
        }).toJS,
      );
  final console = page.getProperty<JSObject>('console'.toJS);
  for (final method in ['log', 'info', 'warn', 'error']) {
    console.setProperty(
      method.toJS,
      ((JSString message) => logged.add(message.toDart)).toJS,
    );
  }

  final document = frame.contentDocument!;
  final scripts = document.querySelectorAll('script');
  final sources = [
    ?setUp,
    for (var i = 0; i < scripts.length; i++) scripts.item(i)!.textContent,
  ];
  for (final source in sources) {
    document.body!.append(
      document.createElement('script')..textContent = source,
    );
  }
  return (sent: sent, console: logged.join('\n'), frame: frame);
}

void main() {
  const store = OidcWebStore();
  final answer = Uri.base
      .resolve('$_redirectPage?error=access_denied&state=$_state')
      .toString();

  setUp(() => store.setStateData(state: _state, stateData: '{"options":{}}'));
  tearDown(() async {
    await store.setStateResponseData(state: _state, stateData: null);
    await store.setStateData(state: _state, stateData: null);
  });

  test('the answer is stored when the app hears of it', () async {
    final result = await _run();

    expect(result.sent, hasLength(1));
    expect(result.sent.single.message, contains('"type":"redirect"'));
    expect(result.sent.single.stored, answer);
    expect(result.console, isEmpty);
  });

  test('the app hears of an answer that can not be stored', () async {
    // Only in this page: the test files share the browser's storage.
    final result = await _run(
      setUp:
          '''
        Storage.prototype.setItem = () => {
          throw new Error('$_state');
        };
      ''',
    );

    expect(result.sent, hasLength(1));
    expect(result.sent.single.stored, isNull);
    expect(result.console, 'the answer could not be stored');
  });

  test('a window of the app stays when there is no such request', () async {
    await store.setStateData(state: _state, stateData: null);

    final result = await _run();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(result.sent, hasLength(1));
    expect(result.frame.contentWindow!.location.href, answer);
  });
}
