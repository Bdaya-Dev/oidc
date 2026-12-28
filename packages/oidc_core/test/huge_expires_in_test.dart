import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

/// The longest lifetime a parsed `expires_in` can have.
const _cap = Duration(days: 36500);

OidcToken _token(Object? expiresIn) => OidcToken.fromJson({
  'access_token': 'at',
  'token_type': 'Bearer',
  'expiresInReferenceDate': clock.now().toUtc().toIso8601String(),
  'expires_in': expiresIn,
});

void main() {
  // Every way a server or a stored record can spell a lifetime.
  final cases = <String, (Object?, Duration?)>{
    'an ordinary number': (3600, const Duration(hours: 1)),
    'a string': ('3600', const Duration(hours: 1)),
    'a fraction': (3600.9, const Duration(hours: 1)),
    'a fraction in a string': ('3600.9', const Duration(hours: 1)),
    'zero': (0, Duration.zero),
    'a negative number': (-60, const Duration(minutes: -1)),
    'a number past the DateTime range': (9000000000000, _cap),
    'a number that overflows a Duration': (9007199254740991, _cap),
    'a number that does not fit in 64 bits': (1e20, _cap),
    'such a number in a string': ('99999999999999999999', _cap),
    'a huge negative number': (-9007199254740991, -_cap),
    'infinity in a string': ('Infinity', _cap),
    'not a number': ('soon', null),
    'NaN in a string': ('NaN', null),
    'a boolean': (true, null),
    'nothing': (null, null),
  };

  group('expires_in as', () {
    cases.forEach((name, value) {
      final (input, expected) = value;
      test(name, () {
        final json = <String, dynamic>{
          'access_token': 'at',
          'expires_in': input,
        };

        expect(OidcTokenResponse.fromJson(json).expiresIn, expected);
        expect(OidcAuthorizeResponse.fromJson(json).expiresIn, expected);
        expect(_token(input).expiresIn, expected);
        expect(() => _token(input).calculateExpiresAt(), returnsNormally);
      });
    });
  });

  test('a huge lifetime leaves the token usable and starts no event', () {
    fakeAsync((async) {
      final events = <String>[];
      final manager = OidcTokenEventsManager(
        getExpiringNotificationTime: (_) => const Duration(minutes: 1),
      );
      manager.expiring.listen((_) => events.add('expiring'));
      manager.expired.listen((_) => events.add('expired'));
      final token = _token(9007199254740991);

      manager.load(token);

      // A browser timer holds about 24.8 days, so no single timer may be longer.
      expect(
        async.pendingTimers.map((timer) => timer.duration),
        everyElement(lessThanOrEqualTo(const Duration(days: 24))),
      );
      async.elapse(const Duration(days: 1));

      expect(events, isEmpty);
      expect(token.isAccessTokenExpired(), isFalse);
      unawaited(manager.dispose());
    });
  });

  test('a huge lifetime survives being stored and read back', () {
    final stored = _token(9007199254740991).toJson();

    expect(stored['expires_in'], _cap.inSeconds);
    expect(OidcToken.fromJson(stored).expiresIn, _cap);
  });

  test('a huge lifetime from getExpiresIn is capped too', () {
    final token = OidcToken.fromResponse(
      OidcTokenResponse.fromJson({'access_token': 'at', 'token_type': 'b'}),
      overrideExpiresIn: const Duration(days: 100000000),
      sessionState: null,
    );

    expect(token.expiresIn, _cap);
  });

  test('device and pushed authorization lifetimes are capped too', () {
    final device = OidcDeviceAuthorizationResponse.fromJson({
      'device_code': 'd',
      'user_code': 'u',
      'verification_uri': 'https://op.example.com/device',
      'expires_in': 9007199254740991,
    });
    final pushed = OidcPushedAuthorizationResponse.fromJson({
      'request_uri': 'urn:example:request',
      'expires_in': 9007199254740991,
    });

    expect(device.expiresIn, _cap);
    expect(pushed.expiresIn, _cap);
  });
}
