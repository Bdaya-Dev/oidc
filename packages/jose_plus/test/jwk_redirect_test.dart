import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');

final _jwks = json.encode({
  'keys': [
    {'kty': 'oct', 'alg': 'A128KW', 'k': 'GawgguFyGrWKav7AX4VKUg'},
  ],
});

/// What a client that reports where its response came from returns.
class _ResponseFrom extends StreamedResponse implements BaseResponseWithUrl {
  _ResponseFrom(this.url, super.stream, super.statusCode);

  @override
  final Uri url;
}

/// Answers every request with the key set, as if it came from [url]. `MockClient`
/// would drop the URL.
class _AnswersFrom extends BaseClient {
  _AnswersFrom(this.url);

  final Uri url;
  int calls = 0;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    calls++;
    return _ResponseFrom(url, Stream.value(utf8.encode(_jwks)), 200);
  }
}

/// Answers each URL with a redirect to its entry in [redirects], and any other
/// URL with the key set.
class _Redirecting extends BaseClient {
  _Redirecting(this.redirects, {this.status = 302});

  final Map<String, String> redirects;
  final int status;
  final sent = <BaseRequest>[];

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    sent.add(request);
    final location = redirects['${request.url}'];
    return location == null
        ? StreamedResponse(Stream.value(utf8.encode(_jwks)), 200)
        : StreamedResponse(const Stream.empty(), status,
            headers: {'location': location});
  }

  List<String> get urls => [for (final r in sent) '${r.url}'];
}

Matcher _refused(String target) => throwsA(isA<JoseException>().having(
    (e) => e.message, 'message', allOf(contains(target), contains('https'))));

void main() {
  final start = Uri.parse('https://op.example.com/a/jwks');

  Future<String> read(Client client) =>
      DefaultJsonWebKeySetLoader(httpClient: client).readAsString(start);

  group('DefaultJsonWebKeySetLoader redirects', () {
    test('follows redirects itself, except in a browser', () async {
      final client = _Redirecting({});
      await read(client);
      expect(client.sent.single.followRedirects, _web);
    });

    for (final status in [301, 302, 303, 307, 308]) {
      test('follows a $status from https to https', () async {
        final client = _Redirecting(
          {'$start': 'https://cdn.example.net/jwks'},
          status: status,
        );
        expect(await read(client), _jwks);
        expect(client.urls, ['$start', 'https://cdn.example.net/jwks']);
      });
    }

    test('resolves a relative Location against the current URL', () async {
      final client = _Redirecting({
        '$start': '../b/jwks',
        'https://op.example.com/b/jwks': 'keys',
      });
      expect(await read(client), _jwks);
      expect(client.urls.last, 'https://op.example.com/b/keys');
    });

    for (final target in [
      'http://op.example.com/jwks',
      'http://127.0.0.1:8080/jwks',
      'http://localhost/jwks',
      'data:application/json,$_jwks',
      'ftp://op.example.com/jwks',
    ]) {
      test('refuses an https URL redirecting to $target', () async {
        final client = _Redirecting({'$start': target});
        await expectLater(read(client), _refused(Uri.parse(target).scheme));
        expect(client.urls, ['$start']);
      });
    }

    test('follows 5 redirects and no more', () async {
      Map<String, String> chain(int length) => {
            '$start': 'https://op.example.com/1',
            for (var i = 1; i < length; i++)
              'https://op.example.com/$i': 'https://op.example.com/${i + 1}',
          };
      expect(await read(_Redirecting(chain(5))), _jwks);
      final client = _Redirecting(chain(6));
      await expectLater(
        read(client),
        throwsA(isA<JoseException>().having(
            (e) => e.message, 'message', contains('more than 5 times'))),
      );
      expect(client.sent, hasLength(6));
    });

    test('a redirect without a Location is an HTTP error', () async {
      await expectLater(
        read(MockClient((_) async => Response('', 302))),
        throwsA(isA<JoseException>()
            .having((e) => e.message, 'message', contains('302'))),
      );
    });

    // In a browser, and with a client that follows redirects although asked
    // not to, only the URL the response came from can be checked.
    test('refuses a response that came from an http URL', () async {
      final client = _AnswersFrom(Uri.parse('http://op.example.com/jwks'));
      final loader = DefaultJsonWebKeySetLoader(httpClient: client);
      await expectLater(loader.readAsString(start), _refused('http://'));
      await expectLater(loader.readAsString(start), _refused('http://'));
      expect(client.calls, 2);
    });
  });
}
