@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Apps copy `redirect.html`, so what its script writes to the console ships
/// with them.
const _redirectPage = '../example/web/redirect.html';
const _state = 'secret-state-page-4f2a';
const _otherState = 'secret-state-page-b8c3';
const _indexKey = 'oidc.keys.response.state';

/// Loads the real page, then runs its script again with the console captured:
/// the first run can't be observed from outside. [setUp] is a script that runs
/// in the page in between.
Future<String> _consoleOutput(String query, {String? setUp}) async {
  final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
    ..style.visibility = 'hidden'
    ..src = '$_redirectPage$query';
  web.document.body!.append(iframe);
  // `remove` is an external interop member and can't be torn off.
  // ignore: unnecessary_lambdas
  addTearDown(() => iframe.remove());
  await iframe.onLoad.first;

  final frameDocument = iframe.contentDocument!;
  final logged = <String>[];
  final console = iframe.contentWindow!.getProperty<JSObject>('console'.toJS);
  void capture(JSAny? first, [JSAny? second]) {
    final json = web.window.getProperty<JSObject>('JSON'.toJS);
    for (final value in [first, second]) {
      if (value != null) {
        logged.add(json.callMethod<JSString>('stringify'.toJS, value).toDart);
      }
    }
  }

  for (final method in ['log', 'info', 'warn', 'error']) {
    console.setProperty(method.toJS, capture.toJS);
  }

  final scripts = frameDocument.querySelectorAll('script');
  final sources = [
    ?setUp,
    for (var i = 0; i < scripts.length; i++) scripts.item(i)!.textContent,
  ];
  for (final source in sources) {
    final copy = frameDocument.createElement('script')..textContent = source;
    frameDocument.body!.append(copy);
  }
  return logged.join('\n');
}

void main() {
  tearDown(() {
    web.window.localStorage
      ..removeItem(_indexKey)
      ..removeItem('oidc.state.$_state')
      ..removeItem('oidc.response.state.$_state');
  });

  test('an unknown state is reported without its value', () async {
    final output = await _consoleOutput('?code=c&state=$_state');

    expect(output, contains('state not found'));
    expect(output, isNot(contains(_state)));
  });

  test('a corrupt key index is reported without its content', () async {
    web.window.localStorage.setItem('oidc.state.$_state', '{}');

    // The index has one name for every test file, and they share this origin's
    // localStorage, so only this page reads a corrupt one.
    final output = await _consoleOutput(
      '?code=c&state=$_state',
      setUp:
          '''
        const read = Storage.prototype.getItem;
        Storage.prototype.getItem = function (key) {
          return key === '$_indexKey'
              ? '{"key":"$_otherState"}'
              : read.call(this, key);
        };
      ''',
    );

    expect(output, contains('parsedKeys is not an array'));
    expect(output, isNot(contains(_otherState)));
  });
}
