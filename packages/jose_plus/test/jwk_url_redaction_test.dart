import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

void main() {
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
