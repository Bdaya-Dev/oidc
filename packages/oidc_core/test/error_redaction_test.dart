import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _secret = 'secret-marker-4c0a';
final Uri _url = Uri.parse(
  'https://user:$_secret@op.example.com/authorize?state=$_secret#x=$_secret',
);

class _Unprintable {
  @override
  String toString() => throw StateError('no text');
}

void main() {
  group('OidcInternalUtilities.redactUrlsInText', () {
    test('drops query, fragment and user info from every URL', () {
      expect(
        OidcInternalUtilities.redactUrlsInText(
          'failed: $_url, then com.example.app:/cb?code=$_secret and '
          '/relative?sid=$_secret and ?state=$_secret&x=1',
        ),
        isNot(contains(_secret)),
      );
      expect(
        OidcInternalUtilities.redactUrlsInText('GET $_url failed'),
        'GET https://op.example.com/authorize failed',
      );
    });

    test('drops user info from a URL without a scheme', () {
      expect(
        OidcInternalUtilities.redactUrlsInText(
          'failed: //alice:$_secret@op.example.com/cb',
        ),
        'failed: //op.example.com/cb',
      );
    });

    test('leaves ordinary text alone', () {
      const text = 'Why? Because: the state #1 is at https://op.example.com/a.';
      expect(OidcInternalUtilities.redactUrlsInText(text), text);
    });
  });

  group('a secret behind an awkward character', () {
    const legal = ['-', '.', '_', '~', '!', r'$', '&', "'", '(', ')', '*', '+'];
    const delimiters = [',', ';', '=', ':', '@', '/', '?', '%20', '%FF'];
    const unencoded = [
      '"', '<', '>', '{', '}', '|', r'\', '^', '`', '[', ']', 'é', '汉', //
    ];

    for (final mark in ['?', '#']) {
      for (final char in [...legal, ...delimiters, ...unencoded, ' ']) {
        test('"$char" after $mark', () {
          for (final url in [
            'https://op.example.com/cb',
            'com.example.app:/cb',
            '/cb',
          ]) {
            for (final text in [
              '$url${mark}x=a${char}b&id_token_hint=$_secret',
              '$url${mark}x=a${char}b&unknown=$_secret',
              '$url${mark}login_hint=a${char}b&code=$_secret end',
              // Nothing tells a raw space in the last value from prose.
              if (char != ' ') '$url${mark}x=a$char$_secret',
              if (char != ' ') '$url${mark}x=a$char$_secret end',
            ]) {
              expect(
                OidcInternalUtilities.redactUrlsInText(text),
                isNot(contains(_secret)),
                reason: text,
              );
            }
          }
        });
      }
    }

    test('in the path or the user info', () {
      for (final text in [
        "https://op.example.com/o'brien?x=$_secret",
        'https://op.example.com/a"b?x=$_secret',
        "https://joe:pa'$_secret@op.example.com/a",
        'https://joe:pa"$_secret@op.example.com/a',
      ]) {
        expect(
          OidcInternalUtilities.redactUrlsInText(text),
          isNot(contains(_secret)),
          reason: text,
        );
      }
    });

    test('in code or state, which are hidden only in a query', () {
      for (final name in ['code', 'state']) {
        for (final text in [
          '(?$name=$_secret&x=1)',
          'cb?$name=$_secret',
          'cb#$name=$_secret',
          'the redirect https://app.example.com/cb?a=1&$name=$_secret failed',
          'the redirect https://app.example.com/cb#$name=$_secret failed',
        ]) {
          expect(
            OidcInternalUtilities.redactUrlsInText(text),
            isNot(contains(_secret)),
            reason: text,
          );
        }
      }
    });

    test('in a known parameter outside any URL', () {
      for (final name in [
        'nonce',
        'id_token',
        'id_token_hint',
        'access_token',
        'refresh_token',
        'code_verifier',
        'client_secret',
        'password',
        'login_hint',
        'session_state',
      ]) {
        for (final text in [
          '$name=$_secret',
          '($name=$_secret)',
          '(?$name=$_secret&x=1)',
          'got "$name=$_secret" back',
          'cb?$name=$_secret',
        ]) {
          expect(
            OidcInternalUtilities.redactUrlsInText(text),
            isNot(contains(_secret)),
            reason: text,
          );
        }
      }
    });

    test('leaves names that only resemble a parameter', () {
      const text =
          'Error Domain=NSURLErrorDomain Code=-1003 error_code=7 '
          'response_type=code';
      expect(OidcInternalUtilities.redactUrlsInText(text), text);
    });
  });

  group('long text', () {
    // Cleaning that grows with the square of the length takes minutes here.
    const limit = Duration(seconds: 5);

    for (final (name, unit) in [
      ('slashes', 'a/'),
      ('colons', 'a:'),
      ('schemes', '://a'),
      ('ampersands', '&a'),
      ('question marks', 'a?'),
      ('base64', 'QWxhZGRpbjpvcGVuK3Nlc2FtZQ+/'),
    ]) {
      test('of $name is cleaned in linear time', () {
        final text = unit * (200000 ~/ unit.length);
        final watch = Stopwatch()..start();
        OidcInternalUtilities.redactUrlsInText(text);
        expect(watch.elapsed, lessThan(limit));
      });
    }

    test('is cut short after it is cleaned', () {
      final clean = OidcInternalUtilities.redactUrlsInText(
        '${'word ' * 10000}https://op.example.com/a?x=$_secret',
      );
      expect(clean.length, lessThan(17000));
      expect(clean, endsWith('(truncated)'));
      expect(clean, isNot(contains(_secret)));
    });

    test('is not cut in the middle of a URL before it is cleaned', () {
      final clean = OidcInternalUtilities.redactUrlsInText(
        'https://joe:$_secret${'x' * 20000}@op.example.com/a',
      );
      expect(clean, isNot(contains(_secret)));
    });
  });

  group('never throws', () {
    for (final url in [
      'com.example.app:/cb?x=$_secret',
      'urn:ietf:wg:oauth:2.0:oob',
      'https:///authorize?x=$_secret',
      'authorize?x=%FF&state=$_secret',
      'a%3Ab?x=%FF',
      'https://[::1]:8080/a?x=%FF',
      '',
    ]) {
      test('for "$url"', () {
        expect(
          OidcInternalUtilities.redactUriForLog(Uri.parse(url)),
          isNot(contains(_secret)),
        );
        expect(
          OidcInternalUtilities.redactUrlsInText(url),
          isNot(contains(_secret)),
        );
      });
    }

    test('for text that is no URL at all', () {
      for (final text in ['%', '://@', '?#=&', '\u0000?=', 'a:' * 2000]) {
        expect(
          () => OidcInternalUtilities.redactUrlsInText(text),
          returnsNormally,
        );
      }
    });

    test('for an error that cannot print itself', () {
      expect(
        OidcInternalUtilities.errorForLog(_Unprintable()),
        '_Unprintable',
      );
    });
  });

  group('OidcInternalUtilities.errorForLog', () {
    test('keeps an error whose text is clean', () {
      final error = StateError('no such thing');
      expect(OidcInternalUtilities.errorForLog(error), same(error));
      expect(OidcInternalUtilities.errorForLog(null), isNull);
    });

    test('describes an error that prints a URL', () {
      final described = OidcInternalUtilities.errorForLog(
        http.ClientException('Connection closed', _url),
      );
      expect(described, isA<String>());
      expect('$described', contains('ClientException'));
      expect('$described', contains('https://op.example.com/authorize'));
      expect('$described', isNot(contains(_secret)));
    });

    test(
      'never prints the input a FormatException or ArgumentError quotes',
      () {
        for (final error in <Object>[
          const FormatException('Unexpected character', '{"t":"$_secret', 2),
          ArgumentError.value(_secret, 'value', 'bad value'),
        ]) {
          final described = OidcInternalUtilities.errorForLog(error);
          expect('$described', isNot(contains(_secret)));
        }
      },
    );
  });

  group('OidcException text', () {
    test('the message, extra and cause print no query or fragment', () {
      final exception = OidcException(
        'Failed to reach $_url',
        extra: {'discoveryDocumentUri': _url},
        internalException: http.ClientException('closed', _url),
      );
      expect(exception.toString(), isNot(contains(_secret)));
      expect(exception.internalException, isA<http.ClientException>());
    });

    test('a WebFinger identifier prints no query', () {
      expect(
        const OidcWebFingerIdentifier(
          resource: 'https://op.example.com/joe?t=$_secret',
          host: 'op.example.com',
        ).toString(),
        isNot(contains(_secret)),
      );
    });
  });

  // Cleaning one long word must not take time that grows with its square. The
  // limit is generous: at this size such a pattern takes many seconds.
  group('one long word is cleaned quickly', () {
    for (final part in ['code=', 'state=', 'code=state=', 'code=&state=']) {
      test('of repeated $part', () {
        final watch = Stopwatch()..start();
        OidcInternalUtilities.redactUrlsInText(part * (65536 ~/ part.length));

        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      });
    }
  });

  test('a claim source of an unknown kind is refused without its values', () {
    expect(
      () => OidcClaimSource.fromJson({'access_token': _secret, 'kind': 'x'}),
      throwsA(
        isA<ArgumentError>()
            .having((e) => '$e', 'toString', isNot(contains(_secret)))
            .having((e) => '$e', 'toString', contains('access_token, kind'))
            .having((e) => e.invalidValue, 'invalidValue', isNull),
      ),
    );
  });
}
