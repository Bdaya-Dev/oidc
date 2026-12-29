@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
// The retry and timeout clients are internal; these tests compose them the way
// the manager does.
import 'package:oidc_core/src/utils/retry_http_client.dart';
import 'package:oidc_core/src/utils/timeout_http_client.dart';
import 'package:test/test.dart';

const _issuer = 'https://op.example.com';
final Uri _jwksUri = Uri.parse('$_issuer/jwks');
final _oldKey = JsonWebKey.generate('RS256');
final _newKey = JsonWebKey.generate('RS256');

String _jwksOf(JsonWebKey key) => jsonEncode({
  'keys': [key.toJson()],
});

String _signed(JsonWebKey key, Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(key, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

Future<OidcUser> _verify(
  JsonWebKey signer, {
  required JsonWebKeyStore keystore,
  http.Client? httpClient,
  OidcStore? cacheStore,
}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return OidcUser.fromIdToken(
    token: OidcToken(
      creationTime: clock.now(),
      idToken: _signed(signer, {
        'iss': _issuer,
        'sub': 'user-1',
        'aud': 'client-1',
        'exp': now + 3600,
        'iat': now,
      }),
      accessToken: 'at',
      tokenType: 'Bearer',
    ),
    keystore: keystore,
    allowedAlgorithms: const ['RS256'],
    httpClient: httpClient,
    cacheStore: cacheStore,
  );
}

/// Parses a JARM response, which verifies it with one JWKS fetch (no refetch).
Future<OidcAuthorizeResponse> _jarm(
  http.Client client, {
  Uri? jwksUri,
}) => OidcEndpoints.parseAuthorizeResponse(
  responseUri: Uri.parse('https://app.example.com/cb').replace(
    queryParameters: {
      OidcConstants_AuthParameters.response: _signed(_newKey, {
        'iss': _issuer,
        'aud': 'client-1',
        'exp': clock.now().millisecondsSinceEpoch ~/ 1000 + 300,
        'code': 'c1',
        'state': 's1',
      }),
    },
  ),
  keyStore: JsonWebKeyStore()..addKeySetUrl(jwksUri ?? _jwksUri),
  allowedAlgorithms: const ['RS256'],
  expectedAudience: 'client-1',
  client: client,
);

/// Answers the n-th request with `answers[n - 1]`, and later ones with the
/// last entry.
class _Jwks extends http.BaseClient {
  _Jwks(this.answers);

  final List<Future<http.StreamedResponse> Function()> answers;
  int count = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final i = count++;
    return answers[i < answers.length ? i : answers.length - 1]();
  }
}

Future<http.StreamedResponse> Function() _answer(
  String body, {
  int status = 200,
  Duration after = Duration.zero,
}) => () async {
  if (after > Duration.zero) await Future<void>.delayed(after);
  return http.StreamedResponse(Stream.value(utf8.encode(body)), status);
};

Future<http.StreamedResponse> _stall() =>
    Completer<http.StreamedResponse>().future;

OidcRetryHttpClient _retry(http.Client inner, {int maxAttempts = 2}) =>
    OidcRetryHttpClient(
      retry: OidcHttpRetrySettings(
        maxAttempts: maxAttempts,
        initialDelay: Duration.zero,
        jitter: false,
      ),
      inner: inner,
    );

/// Runs [body] in fake time and returns the fake time it took.
///
/// Verifying a token cancels a key stream, and that cancel completes on a
/// root-zone future, so fake time alone would never finish it. Each step
/// therefore also yields to the real event loop before moving the clock.
Future<Duration> _inFakeTime(Future<void> Function() body) async {
  final fake = FakeAsync();
  var done = false;
  Object? error;
  StackTrace? stackTrace;
  fake.run(
    (_) => unawaited(
      body().then(
        (_) => done = true,
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      ),
    ),
  );
  Future<void> settle() async {
    for (var i = 0; i < 50 && !done; i++) {
      fake.flushMicrotasks();
      await Future<void>.delayed(Duration.zero);
    }
  }

  await settle();
  var seconds = 0;
  while (!done && seconds < 120) {
    fake.elapse(const Duration(seconds: 1));
    seconds++;
    await settle();
  }
  if (error case final e?) {
    Error.throwWithStackTrace(e, stackTrace!);
  }
  expect(done, isTrue, reason: 'still waiting after 120 s of fake time');
  return Duration(seconds: seconds);
}

String get _key => _jwksUri.toString();

Map<String, String> _entry(Uri uri, String body) => {
  '$uri': body,
  '$uri::oidc_jwks_fetched_at': clock
      .now()
      .toUtc()
      .millisecondsSinceEpoch
      .toString(),
};

Future<OidcMemoryStore> _seeded(Uri uri, String body) async {
  final store = OidcMemoryStore();
  await store.init();
  await store.setMany(
    OidcStoreNamespace.discoveryDocument,
    values: _entry(uri, body),
  );
  return store;
}

Future<String?> _stored(OidcStore store) async => (await store.getMany(
  OidcStoreNamespace.discoveryDocument,
  keys: {_key},
))[_key];

/// Reads fine, but every write fails.
class _ReadOnlyStore extends OidcMemoryStore {
  bool readOnly = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) {
    if (readOnly) throw StateError('disk full');
    return super.setMany(namespace, values: values, managerId: managerId);
  }
}

class _Manager extends OidcUserManagerBase {
  _Manager(OidcProviderMetadata discovery, {super.keyStore})
    : super(
        discoveryDocument: discovery,
        clientCredentials: const OidcClientAuthentication.none(
          clientId: 'client-1',
        ),
        store: OidcMemoryStore(),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('https://app.example.com/cb'),
        ),
      );

  /// What the manager does when it takes a new discovery document.
  void use(OidcProviderMetadata discovery) {
    currentDiscoveryDocument = discovery;
    setupKeyStore();
  }

  @override
  bool get isWeb => false;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}

OidcProviderMetadata _discovery(String jwksPath) =>
    OidcProviderMetadata.fromJson({
      'issuer': _issuer,
      'jwks_uri': '$_issuer$jwksPath',
    });

void main() {
  group('jwks_uri must use https', () {
    final insecure = Uri.parse('http://op.example.com/jwks');

    test('the rejection sends nothing, even through the retry', () async {
      final jwks = _Jwks([_answer(_jwksOf(_newKey))]);
      await expectLater(
        _jarm(_retry(jwks), jwksUri: insecure),
        throwsA(isA<OidcException>()),
      );
      expect(jwks.count, 0);
    });

    test('a stored copy of an http key set is not served', () async {
      final store = await _seeded(insecure, _jwksOf(_newKey));
      final jwks = _Jwks([_answer(_jwksOf(_newKey))]);
      await expectLater(
        OidcJwksStoreLoader(
          store: store,
          httpClient: jwks,
        ).readAsString(insecure),
        throwsA(
          isA<OidcKeySetUrlRefusedException>()
              .having((e) => e.uri, 'uri', insecure)
              .having(
                (e) => e.internalException,
                'internalException',
                isA<JoseException>(),
              ),
        ),
      );
      expect(jwks.count, 0);
    });

    test('loopback http still works', () async {
      final jwks = _Jwks([_answer(_jwksOf(_newKey))]);
      final resp = await _jarm(
        jwks,
        jwksUri: Uri.parse('http://127.0.0.1:8080/jwks'),
      );
      expect(resp.code, 'c1');
      expect(jwks.count, 1);
    });

    test('https works', () async {
      final jwks = _Jwks([_answer(_jwksOf(_newKey))]);
      expect((await _jarm(jwks)).code, 'c1');
      expect(jwks.count, 1);
    });
  });

  group('JWKS timeout', () {
    test('cuts off a stalled first attempt, and the retry succeeds', () async {
      final jwks = _Jwks([_stall, _answer(_jwksOf(_newKey))]);
      final took = await _inFakeTime(() async {
        expect((await _jarm(_retry(jwks))).code, 'c1');
      });
      expect(took, const Duration(seconds: 10));
      expect(jwks.count, 2);
    });

    test('bounds each attempt, not the whole fetch', () async {
      final jwks = _Jwks([_stall, _stall, _answer(_jwksOf(_newKey))]);
      final took = await _inFakeTime(() async {
        expect((await _jarm(_retry(jwks, maxAttempts: 3))).code, 'c1');
      });
      expect(took, const Duration(seconds: 20));
      expect(jwks.count, 3);
    });

    for (final store in [false, true]) {
      test('applies to id_token verification '
          '${store ? 'with' : 'without'} a store', () async {
        final jwks = _Jwks([_stall, _answer(_jwksOf(_newKey))]);
        await _inFakeTime(() async {
          final user = await _verify(
            _newKey,
            keystore: JsonWebKeyStore()..addKeySetUrl(_jwksUri),
            httpClient: _retry(jwks),
            cacheStore: store ? OidcMemoryStore() : null,
          );
          expect(user.claims.subject, 'user-1');
        });
        expect(jwks.count, 2);
      });
    }

    test('applies without a retry', () async {
      final jwks = _Jwks([_stall]);
      final took = await _inFakeTime(() async {
        await expectLater(_jarm(jwks), throwsA(isA<OidcException>()));
      });
      expect(took, const Duration(seconds: 10));
      expect(jwks.count, 1);
    });

    test('httpTimeout replaces it: a slower answer is accepted', () async {
      final jwks = _Jwks([
        _answer(_jwksOf(_newKey), after: const Duration(seconds: 15)),
      ]);
      await _inFakeTime(() async {
        final client = OidcTimeoutHttpClient(
          timeout: const Duration(seconds: 30),
          inner: jwks,
        );
        expect((await _jarm(_retry(client))).code, 'c1');
      });
      expect(jwks.count, 1);
    });

    test('bounds each redirect, not the whole fetch', () async {
      final jwks = _Jwks([
        () async {
          await Future<void>.delayed(const Duration(seconds: 5));
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': '$_issuer/moved'},
          );
        },
        _answer(_jwksOf(_newKey), after: const Duration(seconds: 5)),
      ]);
      final took = await _inFakeTime(() async {
        final client = OidcTimeoutHttpClient(
          timeout: const Duration(seconds: 6),
          inner: jwks,
        );
        expect((await _jarm(_retry(client, maxAttempts: 1))).code, 'c1');
      });
      expect(took, const Duration(seconds: 10));
      expect(jwks.count, 2);
    });

    test('a shorter httpTimeout applies to each attempt', () async {
      final jwks = _Jwks([_stall, _answer(_jwksOf(_newKey))]);
      final took = await _inFakeTime(() async {
        final client = OidcTimeoutHttpClient(
          timeout: const Duration(seconds: 3),
          inner: jwks,
        );
        expect((await _jarm(_retry(client))).code, 'c1');
      });
      expect(took, const Duration(seconds: 3));
      expect(jwks.count, 2);
    });
  });

  group('JWKS size cap', () {
    final tooBig = _jwksOf(_newKey).padRight(1024 * 1024 + 1);

    test('an oversized key set fails and is sent once', () async {
      final jwks = _Jwks([_answer(tooBig), _answer(_jwksOf(_newKey))]);
      await expectLater(
        _jarm(_retry(jwks, maxAttempts: 3)),
        throwsA(isA<OidcException>()),
      );
      expect(jwks.count, 1);
    });

    for (final withTimeout in [false, true]) {
      test('stops downloading over the cap '
          '${withTimeout ? 'with' : 'without'} httpTimeout', () async {
        var chunks = 0;
        Stream<List<int>> body() async* {
          for (var i = 0; i < 100; i++) {
            chunks++;
            yield List.filled(256 * 1024, 32);
          }
        }

        http.Client client = MockClient.streaming(
          (_, _) async => http.StreamedResponse(body(), 200),
        );
        if (withTimeout) {
          client = OidcTimeoutHttpClient(
            timeout: const Duration(seconds: 30),
            inner: client,
          );
        }
        await expectLater(
          _jarm(_retry(client)),
          throwsA(isA<OidcException>()),
        );
        expect(chunks, lessThan(10));
      });
    }
  });

  group('a JWKS 5xx through the retry (composition)', () {
    for (final status in [500, 503]) {
      test('$status goes out once, is not cached, and the next fetch is '
          'served', () async {
        final jwks = _Jwks([
          _answer('{"keys":[]}', status: status),
          _answer(_jwksOf(_newKey)),
        ]);
        final loader = DefaultJsonWebKeySetLoader(
          httpClient: OidcRetryHttpClient.safeGetsOf(
            _retry(jwks, maxAttempts: 3),
          ),
        );
        await expectLater(
          loader.readAsString(_jwksUri),
          throwsA(isA<JoseException>()),
        );
        expect(jwks.count, 1);
        expect(await loader.readAsString(_jwksUri), _jwksOf(_newKey));
        expect(jwks.count, 2);
      });

      test('$status keeps the stored keys until a good fetch', () async {
        final store = await _seeded(_jwksUri, _jwksOf(_oldKey));
        final jwks = _Jwks([
          _answer('{"keys":[]}', status: status),
          _answer(_jwksOf(_newKey)),
        ]);
        final loader = OidcJwksStoreLoader(
          store: store,
          httpClient: OidcRetryHttpClient.safeGetsOf(
            _retry(jwks, maxAttempts: 3),
          ),
        );
        expect(await loader.readAsString(_jwksUri), _jwksOf(_oldKey));
        expect(jwks.count, 1);
        expect(await _stored(store), _jwksOf(_oldKey));
        expect(await loader.readAsString(_jwksUri), _jwksOf(_newKey));
        expect(jwks.count, 2);
        expect(await _stored(store), _jwksOf(_newKey));
      });
    }
  });

  group('a jwks_uri that discovery no longer names', () {
    final errors = <String, Future<http.StreamedResponse> Function()>{
      '500': _answer('<html>gone</html>', status: 500),
      'a JSON error': _answer('{"error":"gone"}'),
    };

    http.Client op(Future<http.StreamedResponse> Function() old) =>
        MockClient.streaming((request, _) {
          return request.url.path == '/old'
              ? old()
              : _answer(_jwksOf(_newKey))();
        });

    for (final MapEntry(key: name, value: old) in errors.entries) {
      test('answering $name does not block verification', () async {
        final manager = _Manager(_discovery('/old'))
          ..use(_discovery('/old'))
          ..use(_discovery('/new'));
        final user = await _verify(
          _newKey,
          keystore: manager.keyStore,
          httpClient: op(old),
        );
        expect(user.claims.subject, 'user-1');
      });
    }

    test('its keys are no longer trusted', () async {
      final manager = _Manager(_discovery('/old'))
        ..use(_discovery('/old'))
        ..use(_discovery('/new'));
      await expectLater(
        _verify(
          _oldKey,
          keystore: manager.keyStore,
          httpClient: op(_answer(_jwksOf(_oldKey))),
        ),
        throwsA(anything),
      );
    });

    test('keys the app added itself are kept', () async {
      final manager = _Manager(
        _discovery('/new'),
        keyStore: JsonWebKeyStore()..addKey(_oldKey),
      )..use(_discovery('/new'));
      final user = await _verify(
        _oldKey,
        keystore: manager.keyStore,
        httpClient: op(_stall),
      );
      expect(user.claims.subject, 'user-1');
    });
  });

  group('a failed store write', () {
    test('after a key rotation uses the fetched keys, and logs that the '
        'write failed', () async {
      JsonWebKey withKid(String kid) => JsonWebKey.fromJson({
        ...JsonWebKey.generate('RS256').toJson(),
        'kid': kid,
      })!;
      final keyA = withKid('kid-a');
      final keyB = withKid('kid-b');
      final store = _ReadOnlyStore();
      await store.init();
      await store.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: _entry(_jwksUri, _jwksOf(keyA)),
      );
      store.readOnly = true;

      final logs = <LogRecord>[];
      final sub = Logger.root.onRecord
          .where((r) => r.loggerName == 'Oidc.JwksStoreLoader')
          .listen(logs.add);
      addTearDown(sub.cancel);

      final user = await _verify(
        keyB,
        keystore: JsonWebKeyStore()..addKeySetUrl(_jwksUri),
        httpClient: _Jwks([_answer(_jwksOf(keyB))]),
        cacheStore: store,
      );
      expect(user.claims.subject, 'user-1');

      final record = logs.single;
      expect(record.level, greaterThanOrEqualTo(Level.WARNING));
      // The type only: a store's error can print the key it was given.
      expect(record.error, StateError);
      // It names the write as what failed, not the fetch.
      expect(
        record.message.toLowerCase(),
        allOf(
          contains('storing'),
          contains('failed'),
          isNot(contains('fetching')),
        ),
      );
    });
  });
}
