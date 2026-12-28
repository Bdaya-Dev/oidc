@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Where a same-tab sign-in ends: the page sends the tab back to the stored
/// `original_uri`, and only to an address of its own site.
/// The page apps take now, which loads the package's script, and the
/// self-contained one an app may still hold.
const _redirectPages = [
  '../example/web/redirect.html',
  '../example/web/redirect_5x.html',
];
const _state = 'state-original-uri';

/// Loads the real page, stores a pending same-tab request for [originalUri],
/// runs the page's script again, and returns where the frame went and what
/// was written to the console.
Future<({String destination, String console})> _return(
  String redirectPage,
  String originalUri,
) async {
  final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
    ..style.visibility = 'hidden'
    ..src = '$redirectPage?code=c&state=$_state';
  web.document.body!.append(iframe);
  // `remove` is an external interop member and can't be torn off.
  // ignore: unnecessary_lambdas
  addTearDown(() => iframe.remove());
  await iframe.onLoad.first;

  web.window.localStorage.setItem(
    'oidc.state.$_state',
    jsonEncode({
      'options': {'webLaunchMode': 'samePage'},
      'original_uri': originalUri,
    }),
  );

  final logged = <String>[];
  final console = iframe.contentWindow!.getProperty<JSObject>('console'.toJS);
  void capture(JSAny? message) => logged.add((message! as JSString).toDart);
  for (final method in ['log', 'info', 'warn', 'error']) {
    console.setProperty(method.toJS, capture.toJS);
  }

  final loaded = iframe.onLoad.first;
  final frameDocument = iframe.contentDocument!;
  final scripts = frameDocument.querySelectorAll('script');
  for (var i = 0; i < scripts.length; i++) {
    final original = scripts.item(i)! as web.HTMLScriptElement;
    final copy = frameDocument.createElement('script') as web.HTMLScriptElement;
    if (original.src.isEmpty) {
      copy.textContent = original.textContent;
      frameDocument.body!.append(copy);
    } else {
      copy.src = original.src;
      final run = copy.onLoad.first;
      frameDocument.body!.append(copy);
      // The script may have left the page by the time this completes.
      unawaited(run);
    }
  }
  await loaded;

  String destination;
  try {
    destination = iframe.contentWindow!.location.href;
  } on Object {
    destination = 'another site';
  }
  return (destination: destination, console: logged.join('\n'));
}

void main() {
  for (final redirectPage in _redirectPages) {
    group(redirectPage, () {
      final page = Uri.base.resolve(redirectPage);
      final startPage = page.resolve('./').toString();

      tearDown(() {
        web.window.localStorage
          ..removeItem('oidc.state.$_state')
          ..removeItem('oidc.response.state.$_state')
          ..removeItem('oidc.keys.response.state');
      });

      group('returns to an address of the same site', () {
        for (final (name, address) in [
          ('an absolute one', page.resolve('account?tab=1').toString()),
          ('a path', '/account'),
          ('a relative one', 'account'),
          ('a hash route', '/#/account'),
        ]) {
          test(name, () async {
            final result = await _return(redirectPage, address);

            expect(result.destination, page.resolve(address).toString());
            expect(result.console, isEmpty);
          });
        }
      });

      group('goes to the start page instead of', () {
        for (final (name, address) in [
          ('another site', 'https://elsewhere.invalid/landing'),
          ('another site without a scheme', '//elsewhere.invalid/landing'),
          ('another port of this host', page.replace(port: 1).toString()),
          ('a javascript address', 'javascript:void(0)'),
          ('a data address', 'data:text/html,landing'),
          // Its origin is this site's, its protocol isn't http(s).
          ('a blob address', 'blob:${page.origin}/landing'),
          // Same host and port, so only the whole origin tells them apart.
          (
            'another scheme',
            page.replace(scheme: 'https', port: page.port).toString(),
          ),
          ('a value that is no address', 'http://['),
        ]) {
          test(name, () async {
            final result = await _return(redirectPage, address);

            expect(result.destination, startPage);
            expect(result.console, contains('not an address of this site'));
            expect(result.console, isNot(contains(address)));
          });
        }
      });
    });
  }
}
