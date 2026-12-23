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
      // relay page occupies, down to the bare path, and only then is the
      // form submitted to that same path. relay_browser_test.dart runs this
      // script in a real browser.
      final scrub = oidcFragmentRelayHtmlPage.indexOf(
        "window.history.replaceState(null, '', path);",
      );
      final action = oidcFragmentRelayHtmlPage.indexOf('form.action = path;');
      final submit = oidcFragmentRelayHtmlPage.indexOf('form.submit();');
      expect(
        oidcFragmentRelayHtmlPage,
        contains('var path = window.location.pathname;'),
      );
      expect(scrub, isNot(-1));
      expect(action, greaterThan(scrub));
      expect(submit, greaterThan(action));
    });

    test('the default success page scrubs the response from its own URL', () {
      // A code flow lands on the success page with `?code=...&state=...`;
      // only the path may stay in the address bar.
      expect(
        oidcDefaultHtmlPage,
        contains(
          "window.history.replaceState(null, '', window.location.pathname);",
        ),
      );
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

  // Any local page can POST to the loopback port, and the relay makes POST
  // the normal path for implicit and hybrid flows, so the listener bounds
  // what it reads.
  group('POST bodies are bounded', () {
    Future<(Future<Uri?>, int)> start() async {
      final completer = Completer<HttpServer>();
      final result =
          const OidcLoopbackListener(
            path: '/cb',
            captureFragment: true,
            state: 'st',
          ).listenForSingleResponse(
            serverCompleter: completer,
            timeout: const Duration(seconds: 10),
          );
      return (result, (await completer.future).port);
    }

    Future<int> postRaw(
      int port, {
      required String path,
      required List<int> body,
      bool chunked = false,
    }) async {
      final client = HttpClient();
      try {
        final req = await client.post(
          InternetAddress.loopbackIPv4.host,
          port,
          path,
        );
        req.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
        );
        if (chunked) {
          req.headers.chunkedTransferEncoding = true;
        } else {
          req.contentLength = body.length;
        }
        req.add(body);
        final resp = await req.close();
        await resp.drain<void>();
        return resp.statusCode;
      } finally {
        client.close(force: true);
      }
    }

    // Sends only the request head, declaring [declaredLength] body bytes that
    // never come, and returns the status the listener answers with. A
    // listener that reads the body first never answers.
    Future<int> postHeadOnly(
      int port, {
      required String path,
      required int declaredLength,
    }) async {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
      try {
        socket.write(
          'POST $path HTTP/1.1\r\n'
          'Host: 127.0.0.1:$port\r\n'
          'Content-Type: application/x-www-form-urlencoded\r\n'
          'Content-Length: $declaredLength\r\n'
          '\r\n',
        );
        await socket.flush();
        final head = await socket
            .cast<List<int>>()
            .transform(const SystemEncoding().decoder)
            .firstWhere((chunk) => chunk.startsWith('HTTP/1.1 '))
            .timeout(const Duration(seconds: 5));
        return int.parse(head.substring(9, 12));
      } finally {
        socket.destroy();
      }
    }

    List<int> oversized() =>
        'state=st&id_token=${'a' * (kOidcLoopbackMaxFormBodyBytes + 1)}'
            .codeUnits;

    test('a body over the cap gets 413 and does not end the flow', () async {
      final (result, port) = await start();
      for (final chunked in [false, true]) {
        expect(
          await postRaw(port, path: '/cb', body: oversized(), chunked: chunked),
          HttpStatus.requestEntityTooLarge,
          reason: chunked ? 'chunked' : 'with Content-Length',
        );
      }
      // The flow is still waiting and completes on a real response.
      await http.post(
        _uri(port),
        body: {'state': 'st', 'code': 'c', kOidcFragmentRelayMarker: '1'},
      );
      expect((await result)!.queryParameters['code'], 'c');
    });

    test('a body declared over the cap is refused before it is sent', () async {
      final (result, port) = await start();
      expect(
        await postHeadOnly(port, path: '/cb', declaredLength: 10 * 1024 * 1024),
        HttpStatus.requestEntityTooLarge,
      );
      OidcLoopbackListener.cancelAll();
      await result;
    });

    test('a POST to a path no flow listens on gets 404 before its body is '
        'read', () async {
      final (result, port) = await start();
      expect(
        await postHeadOnly(port, path: '/other', declaredLength: 1024),
        HttpStatus.notFound,
      );
      OidcLoopbackListener.cancelAll();
      await result;
    });

    test('a body at the cap is read', () async {
      final (result, port) = await start();
      const prefix = 'state=st&code=c&id_token=';
      final body =
          '$prefix${'a' * (kOidcLoopbackMaxFormBodyBytes - prefix.length)}';
      expect(body.length, kOidcLoopbackMaxFormBodyBytes);
      expect(
        await postRaw(port, path: '/cb', body: body.codeUnits),
        HttpStatus.ok,
      );
      expect((await result)!.queryParameters['code'], 'c');
    });
  });
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}
