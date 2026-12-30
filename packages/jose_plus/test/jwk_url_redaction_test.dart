import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

// The loader's messages name the key set URL without its query, fragment or
// user info, any of which can carry a secret.

const _marker = 'SECRET-MARKER';

Uri _url([String base = 'https://op.example.com/jwks']) {
  final uri = Uri.parse(base);
  return Uri.parse(
    '${uri.scheme}://$_marker@${uri.authority}${uri.path}'
    '?token=$_marker#$_marker',
  );
}

Future<String> _messageOf(
  Uri uri,
  Future<http.Response> Function(http.Request) answer, {
  Duration? timeout,
  int maxBytes = 1024,
}) async {
  try {
    await DefaultJsonWebKeySetLoader(
      httpClient: MockClient(answer),
      timeout: timeout,
      maxBytes: maxBytes,
    ).readAsString(uri);
  } on JoseException catch (e) {
    return e.message;
  } on UnsupportedError catch (e) {
    return '${e.message}';
  }
  fail('expected a failure');
}

void main() {
  http.Response ok(String body, [int status = 200]) =>
      http.Response(body, status);

  final cases = <String, Future<String> Function()>{
    'an http URL': () => _messageOf(
          _url('http://op.example.com/jwks'),
          (_) async => ok('{}'),
        ),
    'an HTTP error': () => _messageOf(_url(), (_) async => ok('{}', 500)),
    'a body that is not JSON': () =>
        _messageOf(_url(), (_) async => ok('nope')),
    'a body that is not a key set': () =>
        _messageOf(_url(), (_) async => ok('{}')),
    'a body that is too large': () => _messageOf(
          _url(),
          (_) async => ok('x' * 2048),
        ),
    'a slow answer': () => _messageOf(_url(), (_) async {
          await Future<void>.delayed(const Duration(seconds: 1));
          return ok('{}');
        }, timeout: const Duration(milliseconds: 20)),
    'another scheme': () => _messageOf(
          _url('ftp://op.example.com/jwks'),
          (_) async => ok('{}'),
        ),
  };

  cases.forEach((name, run) {
    test('$name: the message does not carry the query', () async {
      expect(await run(), isNot(contains(_marker)));
    });
  });

  final uri = Uri.parse('https://user:pa55@op.example.com/keys?sig=s3cret#f');

  for (final (name, response) in [
    ('an HTTP error', http.Response('no', 500)),
    ('a body that is not JSON', http.Response('<html>', 200)),
    ('a body that is not a key set', http.Response('{}', 200)),
  ]) {
    test('$name is reported without the query of the URL', () async {
      final loader = DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async => response),
      );

      await expectLater(
        loader.readAsString(uri),
        throwsA(
          isA<JoseException>().having(
            (e) => '$e',
            'toString',
            allOf(
              contains('https://op.example.com/keys'),
              isNot(contains('s3cret')),
              isNot(contains('pa55')),
              isNot(contains('#f')),
            ),
          ),
        ),
      );
    });
  }
}
