@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:test/test.dart';

// The listener's pages are loaded at a URL that carries the authorization
// response: `?code=...&state=...` for a code flow, `#id_token=...` for an
// implicit or hybrid flow. Anything those pages load or navigate to can leak
// that URL through the Referer header (RFC 9700 section 4.2), and the URL
// itself stays in the address bar, the session history and the HTTP cache
// (RFC 9700 section 4.3).
//
// The default success page meta-refreshes to an external site, so the
// listener must not rely on the browser's default referrer policy: it sends
// `Referrer-Policy: no-referrer` on every response, and its built-in pages
// repeat it in a meta tag. The fragment relay must not copy the fragment into
// a URL either, since a query string, unlike a fragment, is part of the
// Referer and of every server-side request log.

const _meta = '<meta name="referrer" content="no-referrer">';

Uri _uri(int port, {String path = '/cb', Map<String, String>? query}) => Uri(
  scheme: 'http',
  host: InternetAddress.loopbackIPv4.host,
  port: port,
  path: path,
  queryParameters: query,
);

void _expectNoLeakHeaders(http.Response resp, String what) {
  expect(
    resp.headers['referrer-policy'],
    'no-referrer',
    reason: '$what must send Referrer-Policy: no-referrer',
  );
  expect(
    resp.headers['cache-control'],
    'no-store',
    reason: '$what must not be cached under a token-bearing URL',
  );
}

void main() {
  group('every listener response carries the no-leak headers', () {
    test('the default success page', () async {
      final completer = Completer<HttpServer>();
      final result = const OidcLoopbackListener(
        path: '/cb',
      ).listenForSingleResponse(serverCompleter: completer);
      final port = (await completer.future).port;
      final resp = await http.get(
        _uri(port, query: {'code': 'c', 'state': 's'}),
      );
      expect(resp.statusCode, HttpStatus.ok);
      _expectNoLeakHeaders(resp, 'the success page');
      expect((await result)!.queryParameters['code'], 'c');
    });

    test('a custom success page', () async {
      // The meta tag cannot be added to an app's own page, so the header is
      // what protects it.
      final completer = Completer<HttpServer>();
      final result = const OidcLoopbackListener(
        path: '/cb',
        successfulPageResponse: '<html>custom</html>',
      ).listenForSingleResponse(serverCompleter: completer);
      final port = (await completer.future).port;
      final resp = await http.get(
        _uri(port, query: {'code': 'c', 'state': 's'}),
      );
      expect(resp.body, '<html>custom</html>');
      _expectNoLeakHeaders(resp, 'a custom success page');
      await result;
    });

    test('the fragment relay page', () async {
      final completer = Completer<HttpServer>();
      final result = const OidcLoopbackListener(
        path: '/cb',
        captureFragment: true,
      ).listenForSingleResponse(serverCompleter: completer);
      final port = (await completer.future).port;
      final resp = await http.get(_uri(port));
      expect(resp.body, contains(kOidcFragmentRelayMarker));
      _expectNoLeakHeaders(resp, 'the relay page');
      OidcLoopbackListener.cancelAll();
      await result;
    });

    test('the 404, 405 and expired pages', () async {
      final port = await _freePort();
      final boundA = Completer<HttpServer>();
      final boundB = Completer<HttpServer>();
      final a = OidcLoopbackListener(
        port: port,
        path: '/cb',
        state: 'A',
        notFoundResponse: 'nf',
        methodMismatchResponse: 'mm',
      ).listenForSingleResponse(serverCompleter: boundA);
      final b = OidcLoopbackListener(
        port: port,
        path: '/cb',
        state: 'B',
      ).listenForSingleResponse(serverCompleter: boundB);
      await boundA.future;
      await boundB.future;

      final notFound = await http.get(
        _uri(port, path: '/other', query: {'state': 'A', 'code': 'x'}),
      );
      expect(notFound.statusCode, HttpStatus.notFound);
      _expectNoLeakHeaders(notFound, 'the 404 page');

      final mismatch = await http.put(
        _uri(port, query: {'state': 'A', 'code': 'x'}),
      );
      expect(mismatch.statusCode, HttpStatus.methodNotAllowed);
      _expectNoLeakHeaders(mismatch, 'the 405 page');

      // Two flows waiting and a state neither expects: the expired page.
      final expired = await http.get(
        _uri(port, query: {'state': 'Z', 'code': 'x'}),
      );
      expect(expired.statusCode, HttpStatus.gone);
      _expectNoLeakHeaders(expired, 'the expired page');

      OidcLoopbackListener.cancelAll();
      await a;
      await b;
    });
  });

  group('the built-in pages repeat the policy in a meta tag', () {
    for (final (name, page) in [
      ('oidcDefaultHtmlPage', oidcDefaultHtmlPage),
      ('oidcFragmentRelayHtmlPage', oidcFragmentRelayHtmlPage),
      ('oidcExpiredHtmlPage', oidcExpiredHtmlPage),
    ]) {
      test(name, () {
        expect(page, contains(_meta));
        // The meta tag only governs what comes after it, so it must precede
        // the refresh and any script.
        final metaAt = page.indexOf(_meta);
        for (final later in ['http-equiv', '<script']) {
          final at = page.indexOf(later);
          if (at != -1) {
            expect(metaAt, lessThan(at), reason: '$name: meta before $later');
          }
        }
      });
    }
  });

  group('the fragment relay keeps the response out of every URL', () {
    test('the relay page POSTs the fragment instead of navigating to a URL '
        'built from it', () {
      // The old relay ran
      //   location.replace(location.pathname + '?' + hash)
      // which put access_token / id_token / code into the query string of a
      // new URL: into the Referer of whatever the success page loads next,
      // into the session history entry and into the HTTP cache key.
      expect(oidcFragmentRelayHtmlPage, isNot(contains('location.replace')));
      expect(oidcFragmentRelayHtmlPage, contains('method="post"'));
      expect(
        oidcFragmentRelayHtmlPage,
        contains('application/x-www-form-urlencoded'),
      );
      // The fragment the OP redirected to is scrubbed from the entry the
      // relay page occupies before anything else runs.
      expect(oidcFragmentRelayHtmlPage, contains('history.replaceState'));
    });

    test('the default success page scrubs the response from its own URL', () {
      // A code flow lands on the success page with `?code=...&state=...`.
      expect(oidcDefaultHtmlPage, contains('history.replaceState'));
    });

    test('a relayed POST completes the flow; the request URL carries no '
        'response parameter', () async {
      final completer = Completer<HttpServer>();
      final result = const OidcLoopbackListener(
        path: '/cb',
        captureFragment: true,
        state: 'st',
      ).listenForSingleResponse(serverCompleter: completer);
      final port = (await completer.future).port;

      // First hop: what the browser requests, fragment stripped.
      final first = await http.get(_uri(port));
      expect(first.body, contains(kOidcFragmentRelayMarker));

      // Second hop: what the relay page's form submits.
      final second = await http.post(
        _uri(port),
        body: {
          'access_token': 'at-1',
          'id_token': 'eyJ.a.b',
          'code': 'c-1',
          'state': 'st',
          kOidcFragmentRelayMarker: '1',
        },
      );
      expect(second.statusCode, HttpStatus.ok);
      expect(second.body, oidcDefaultHtmlPage);
      _expectNoLeakHeaders(second, 'the success page after the relay');

      final uri = (await result)!;
      expect(uri.queryParameters['access_token'], 'at-1');
      expect(uri.queryParameters['id_token'], 'eyJ.a.b');
      expect(uri.queryParameters['code'], 'c-1');
      expect(uri.queryParameters['state'], 'st');
      expect(uri.queryParameters, isNot(contains(kOidcFragmentRelayMarker)));
    });
  });
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}
