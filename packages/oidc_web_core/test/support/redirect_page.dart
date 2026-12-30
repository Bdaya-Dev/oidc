import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// The page apps take now, which loads the package's script, and the
/// self-contained one an app may still hold.
const redirectPages = [
  '../example/web/redirect.html',
  '../example/web/redirect_5x.html',
];

/// Collects what the scripts of [page] write to the console from now on, one
/// entry per value: a string as it is, an error with its message, and any other
/// object with its content.
List<String> captureConsole(web.Window page) {
  final logged = <String>[];
  void capture(JSAny? first, [JSAny? second, JSAny? third]) {
    for (final value in [first, second, third]) {
      if (value.isA<JSString>()) {
        logged.add((value! as JSString).toDart);
      } else if (value != null) {
        final json = globalContext.getProperty<JSObject>('JSON'.toJS);
        logged
          ..add(globalContext.callMethod<JSString>('String'.toJS, value).toDart)
          ..add('${json.callMethod<JSAny?>('stringify'.toJS, value)}');
      }
    }
  }

  final console = page.getProperty<JSObject>('console'.toJS);
  for (final method in ['log', 'info', 'warn', 'error']) {
    console.setProperty(method.toJS, capture.toJS);
  }
  return logged;
}

/// Runs the scripts of a loaded redirect page once more, after [setUp], and
/// completes when they have run. It never completes if a script of its own file
/// leaves the page first.
Future<void> runPageScripts(web.Document page, {String? setUp}) async {
  final scripts = page.querySelectorAll('script');
  if (setUp != null) {
    page.body!.append(page.createElement('script')..textContent = setUp);
  }
  for (var i = 0; i < scripts.length; i++) {
    final original = scripts.item(i)! as web.HTMLScriptElement;
    final copy = page.createElement('script') as web.HTMLScriptElement;
    if (original.src.isEmpty) {
      copy.textContent = original.textContent;
      page.body!.append(copy);
    } else {
      copy.src = original.src;
      final run = copy.onLoad.first;
      page.body!.append(copy);
      await run;
    }
  }
}
