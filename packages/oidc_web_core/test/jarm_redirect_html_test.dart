@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// Loads the real redirect pages with a JARM response. A JARM
// redirect carries `state` only inside the `response` JWT, so the page reads
// that claim (unverified) to find the flow's stored state and stores the
// response under it. The app then verifies the JWT and requires its `state`
// to equal the key (covered in oidc_core).

/// The page apps take now, which loads the package's script, and the
/// self-contained one an app may still hold.
const _redirectPages = [
  '../example/web/redirect.html',
  '../example/web/redirect_5x.html',
];

/// An unsigned-looking JWT is enough here: the page never verifies, it only
/// reads the payload as a lookup key.
String _jwtWithState(String state) {
  String seg(Map<String, Object?> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'state': state, 'code': 'c'})}.sig';
}

void _loadRedirectPage(String page, String queryOrFragment) {
  final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
    ..width = '0'
    ..height = '0'
    ..style.visibility = 'hidden'
    ..src = '$page$queryOrFragment';
  web.document.body!.append(iframe);
  // ignore: unnecessary_lambdas
  addTearDown(() => iframe.remove());
}

Future<String?> _awaitStoredResponse(String state) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (DateTime.now().isBefore(deadline)) {
    final stored = web.window.localStorage.getItem(
      'oidc.response.state.$state',
    );
    if (stored != null) {
      return stored;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  return null;
}

/// Removes the keys these tests write. Other test files share this origin's
/// localStorage and may run at the same time, so nothing here clears it all.
void _forget(String state) {
  for (final key in ['oidc.state.$state', 'oidc.response.state.$state']) {
    web.window.localStorage.removeItem(key);
  }
}

void main() {
  for (final page in _redirectPages) {
    group(page, () {
      for (final location in ['?', '#']) {
        test('stores a JARM response under the JWT state '
            '(${location == '?' ? 'query' : 'fragment'})', () async {
          final state = 'jarm-page-${location == '?' ? 'q' : 'f'}';
          addTearDown(() => _forget(state));
          final jwt = _jwtWithState(state);
          // A test file running alongside may clear localStorage between the
          // write and the page load; a few attempts make that race harmless.
          String? stored;
          for (var attempt = 0; attempt < 3 && stored == null; attempt++) {
            web.window.localStorage.setItem(
              'oidc.state.$state',
              jsonEncode({'options': <String, Object?>{}}),
            );
            _loadRedirectPage(page, '${location}response=$jwt');
            stored = await _awaitStoredResponse(state);
          }
          expect(stored, isNotNull);
          expect(stored, contains('response=$jwt'));
        });
      }

      test(
        'with a JWT present, its state is the key, not a plain state next to '
        'it (the same order as lookupState)',
        () async {
          addTearDown(() {
            _forget('plain-key');
            _forget('jwt-key');
          });
          final jwt = _jwtWithState('jwt-key');
          String? stored;
          for (var attempt = 0; attempt < 3 && stored == null; attempt++) {
            for (final key in ['plain-key', 'jwt-key']) {
              web.window.localStorage.setItem(
                'oidc.state.$key',
                jsonEncode({'options': <String, Object?>{}}),
              );
            }
            _loadRedirectPage(page, '?state=plain-key&response=$jwt');
            stored = await _awaitStoredResponse('jwt-key');
          }
          expect(stored, isNotNull);
          expect(
            web.window.localStorage.getItem('oidc.response.state.plain-key'),
            isNull,
          );
        },
      );

      test('a malformed response next to a plain state stores nothing (no '
          'fallback to the plain state, as lookupState)', () async {
        addTearDown(() => _forget('k'));
        web.window.localStorage.setItem(
          'oidc.state.k',
          jsonEncode({'options': <String, Object?>{}}),
        );
        _loadRedirectPage(page, '?state=k&response=a.b');
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(
          web.window.localStorage.getItem('oidc.response.state.k'),
          isNull,
        );
      });

      test('stores nothing when the JWT state has no stored flow', () async {
        addTearDown(() {
          _forget('known');
          _forget('unknown');
        });
        web.window.localStorage.setItem(
          'oidc.state.known',
          jsonEncode({'options': <String, Object?>{}}),
        );
        _loadRedirectPage(page, '?response=${_jwtWithState('unknown')}');
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(
          web.window.localStorage.getItem('oidc.response.state.known'),
          isNull,
        );
        expect(
          web.window.localStorage.getItem('oidc.response.state.unknown'),
          isNull,
        );
      });
    });
  }
}
