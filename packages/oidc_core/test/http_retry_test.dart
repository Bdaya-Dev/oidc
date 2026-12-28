@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
// The retry and timeout clients are internal; the client-level tests use them
// directly.
import 'package:oidc_core/src/utils/jwks_http_client.dart';
import 'package:oidc_core/src/utils/retry_http_client.dart';
import 'package:oidc_core/src/utils/timeout_http_client.dart';
import 'package:test/test.dart';

// OidcUserManagerSettings.httpRetry: off by default. When set, the discovery
// and JWKS GETs are sent again after a timeout or a connection failure, with
// capped exponential backoff. Nothing else is retried: no POST, no other GET,
// and no complete HTTP response, 5xx included.

final _signingKey = JsonWebKey.generate('RS256');
const _issuer = 'https://op.example.com';
final Uri _discoveryUri = Uri.parse(
  '$_issuer/.well-known/openid-configuration',
);
const _clientAuth = OidcClientAuthentication.none(clientId: 'client-1');

class _M extends OidcUserManagerBase {
  _M({
    required super.clientCredentials,
    required super.store,
    required super.settings,
    required super.discoveryDocument,
    super.httpClient,
  });

  _M.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  }) : super.lazy();

  void seed(OidcUser user) => userSubject.add(user);

  http.Client? get requestClientForTest => requestClient;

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

/// Short delays and no jitter, so the manager-level tests run quickly.
final _fastRetry = OidcHttpRetrySettings(
  initialDelay: const Duration(milliseconds: 20),
  jitter: false,
);

OidcUserManagerSettings _settings({
  Duration? httpTimeout,
  OidcHttpRetrySettings? httpRetry,
  bool userInfo = false,
}) => OidcUserManagerSettings(
  redirectUri: Uri.parse('com.example.app://cb'),
  userInfoSettings: OidcUserInfoSettings(sendUserInfoRequest: userInfo),
  httpTimeout: httpTimeout,
  httpRetry: httpRetry,
);

const _wellKnown = '/.well-known/openid-configuration';

Map<String, dynamic> _opJson([String issuer = _issuer]) => {
  'issuer': issuer,
  'authorization_endpoint': '$_issuer/authorize',
  'token_endpoint': '$_issuer/token',
  'userinfo_endpoint': '$_issuer/userinfo',
  'jwks_uri': '$_issuer/jwks',
  'grant_types_supported': ['authorization_code', 'refresh_token'],
  'id_token_signing_alg_values_supported': ['RS256'],
};

var _idTokenCount = 0;

/// A new id_token on every call (its `jti` differs), so a refreshed id_token
/// is never the same string as the old one and is verified again.
String _idToken() {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return (JsonWebSignatureBuilder()
        ..jsonContent = {
          'jti': 'id-${_idTokenCount++}',
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'exp': now + 3600,
          'iat': now,
        }
        ..addRecipient(_signingKey, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
}

/// A signed-in user. By default its access token has expired, so the
/// manager goes to the token endpoint. With [expired] false it is valid for an
/// hour, so nothing refreshes it in the background.
Future<OidcUser> _expiredUser({
  JsonWebKeyStore? keystore,
  http.Client? httpClient,
  bool expired = true,
}) => OidcUser.fromIdToken(
  keystore: keystore,
  allowedAlgorithms: keystore == null ? null : const ['RS256'],
  httpClient: httpClient,
  token: OidcToken(
    creationTime: expired
        ? clock.now().subtract(const Duration(hours: 2))
        : clock.now(),
    expiresIn: expired ? const Duration(minutes: 5) : const Duration(hours: 1),
    idToken: _idToken(),
    accessToken: 'at-expired',
    refreshToken: 'rt-1',
    tokenType: 'Bearer',
  ),
);

/// What [_OpClient] does with one request: answer, stall, throw, answer with a
/// status, or break off after the headers.
sealed class _Step {
  const _Step();
}

class _Answer extends _Step {
  const _Answer();
}

class _Stall extends _Step {
  const _Stall();
}

class _Throw extends _Step {
  const _Throw(this.error);
  final Object error;
}

class _Status extends _Step {
  const _Status(this.code);
  final int code;
}

class _BreakOff extends _Step {
  const _BreakOff(this.code);
  final int code;
}

/// A small OP on [_issuer]. For each path, [script] lists what the first,
/// second, ... request to it gets; once the list runs out, requests are
/// answered normally. Every request is recorded in [sent].
class _OpClient extends http.BaseClient {
  _OpClient([Map<String, List<_Step>>? script, this.idTokens = true])
    : script = script ?? {};

  /// Whether a token answer has an id_token.
  final bool idTokens;

  final Map<String, List<_Step>> script;
  final sent = <http.BaseRequest>[];
  final _counts = <String, int>{};

  int count(String path) => sent.where((r) => r.url.path == path).length;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sent.add(request);
    final path = request.url.path;
    final n = _counts[path] = (_counts[path] ?? 0) + 1;
    final steps = script[path] ?? const [];
    final step = n <= steps.length ? steps[n - 1] : const _Answer();
    switch (step) {
      case _Stall():
        return Completer<http.StreamedResponse>().future;
      case _Throw(:final error):
        // The script throws whatever the test hands it, errors included.
        // ignore: only_throw_errors
        throw error;
      case _Status(:final code):
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":"server_error"}')),
          code,
          request: request,
        );
      case _BreakOff(:final code):
        return http.StreamedResponse(
          () async* {
            yield utf8.encode('{"keys":');
            throw http.ClientException(
              'Connection closed while receiving data',
              request.url,
            );
          }(),
          code,
          request: request,
        );
      case _Answer():
        break;
    }
    final body = switch (path) {
      _ when path.endsWith(_wellKnown) => jsonEncode(
        _opJson(
          request.url.origin +
              path.substring(0, path.length - _wellKnown.length),
        ),
      ),
      '/token' => jsonEncode({
        'access_token': 'at-2',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt-2',
        if (idTokens) 'id_token': _idToken(),
      }),
      '/jwks' => jsonEncode({
        'keys': [_signingKey.toJson()],
      }),
      '/userinfo' => jsonEncode({'sub': 'user-1'}),
      _ => null,
    };
    return http.StreamedResponse(
      Stream.value(utf8.encode(body ?? 'no route for $path')),
      body == null ? 404 : 200,
      headers: {'content-type': 'application/json'},
      request: request,
    );
  }
}

/// Sends through [inner] and counts how often it is closed.
class _ClosingClient extends http.BaseClient {
  _ClosingClient(this.inner, this.onClose);

  final http.Client inner;
  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);

  @override
  void close() => onClose();
}

http.ClientException _connectFailure([String m = 'Connection refused']) =>
    http.ClientException(m, _discoveryUri);

OidcRetryHttpClient _retry(
  http.Client inner, {
  int maxAttempts = 3,
  Duration initialDelay = const Duration(milliseconds: 100),
  Duration maxDelay = const Duration(seconds: 1),
  bool jitter = false,
  Random? random,
}) => OidcRetryHttpClient(
  retry: OidcHttpRetrySettings(
    maxAttempts: maxAttempts,
    initialDelay: initialDelay,
    maxDelay: maxDelay,
    jitter: jitter,
  ),
  inner: inner,
  random: random,
);

/// A loopback server whose first connections misbehave as [first] says, and
/// whose later connections get the discovery document.
class _FlakyServer {
  _FlakyServer._(this._socket, this.first) {
    _socket.listen((client) {
      final index = connections++;
      final mode = index < first.length ? first[index] : 'answer';
      final closed = Completer<void>();
      _closed.add(closed.future);
      var answered = false;
      client.listen(
        (_) {
          if (answered) return;
          answered = true;
          switch (mode) {
            case 'drop':
              client.destroy();
              if (!closed.isCompleted) closed.complete();
            case 'stall':
              break;
            case 'break off':
              client.write(
                'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n'
                'content-length: 1000\r\n\r\n{"issuer":',
              );
              unawaited(client.flush().then((_) => client.destroy()));
              if (!closed.isCompleted) closed.complete();
            default:
              final body = utf8.encode(
                jsonEncode(_opJson('http://127.0.0.1:${_socket.port}')),
              );
              client
                ..write(
                  'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n'
                  'content-length: ${body.length}\r\n'
                  'connection: close\r\n\r\n',
                )
                ..add(body);
              unawaited(client.flush().then((_) => client.close()));
          }
        },
        onDone: () {
          if (!closed.isCompleted) closed.complete();
          client.destroy();
        },
        onError: (Object _) {
          if (!closed.isCompleted) closed.complete();
        },
      );
    });
  }

  static Future<_FlakyServer> start(List<String> first) async => _FlakyServer._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    first,
  );

  final ServerSocket _socket;
  final List<String> first;
  final _closed = <Future<void>>[];
  int connections = 0;

  Uri get discovery => Uri.parse(
    'http://127.0.0.1:${_socket.port}/.well-known/openid-configuration',
  );

  Future<void> allClosed() => Future.wait(_closed);

  Future<void> close() => _socket.close();
}

/// Registers a test whose [body] runs in fake time. The clock is advanced
/// until [body] completes, so no test here waits on a real timer and none
/// depends on how fast the machine is.
void _fakeTest(
  String description,
  Future<void> Function(FakeAsync async) body,
) {
  test(description, () {
    fakeAsync((async) {
      var done = false;
      Object? error;
      StackTrace? stackTrace;
      unawaited(
        body(async).then(
          (_) => done = true,
          onError: (Object e, StackTrace st) {
            error = e;
            stackTrace = st;
            done = true;
          },
        ),
      );
      // Up to a fake day, a second at a time.
      for (var i = 0; !done && i < 24 * 60 * 60; i++) {
        async.elapse(const Duration(seconds: 1));
      }
      if (error case final e?) {
        Error.throwWithStackTrace(e, stackTrace!);
      }
      expect(done, isTrue, reason: 'the test did not finish in fake time');
    });
  });
}

void main() {
  group('OidcHttpRetrySettings', () {
    test('defaults: one retry after 500 ms, capped at 5 s, with jitter', () {
      final s = OidcHttpRetrySettings();
      expect(s.maxAttempts, 2);
      expect(s.initialDelay, const Duration(milliseconds: 500));
      expect(s.maxDelay, const Duration(seconds: 5));
      expect(s.jitter, isTrue);
    });

    test('settings that cannot work are rejected when they are built', () {
      // ArgumentError, not an assert, so release builds reject them too.
      var attempts = 0;
      var zero = Duration.zero;
      var negative = const Duration(milliseconds: -1);
      expect(
        () => OidcHttpRetrySettings(maxAttempts: attempts),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => OidcHttpRetrySettings(maxDelay: zero),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => OidcHttpRetrySettings(initialDelay: negative),
        throwsA(isA<ArgumentError>()),
      );
      attempts = 1;
      zero = const Duration(milliseconds: 1);
      negative = Duration.zero;
      expect(OidcHttpRetrySettings(maxAttempts: attempts).maxAttempts, 1);
      expect(OidcHttpRetrySettings(maxDelay: zero).maxDelay, zero);
      expect(
        OidcHttpRetrySettings(initialDelay: negative).initialDelay,
        Duration.zero,
      );
    });

    test('delayAfter stays at maxDelay for any attempt number', () {
      final s = OidcHttpRetrySettings(
        initialDelay: const Duration(seconds: 1),
        maxDelay: const Duration(days: 30),
      );
      for (final attempt in [1, 10, 40, 63, 64, 1000, 1 << 40]) {
        expect(
          s.delayAfter(attempt),
          lessThanOrEqualTo(const Duration(days: 30)),
          reason: 'attempt $attempt',
        );
      }
      expect(s.delayAfter(1 << 40), const Duration(days: 30));
    });

    test('the delay doubles per attempt and stops at maxDelay', () {
      final s = OidcHttpRetrySettings(
        initialDelay: const Duration(milliseconds: 100),
        maxDelay: const Duration(milliseconds: 250),
      );
      expect(
        [for (var a = 1; a <= 5; a++) s.delayAfter(a).inMilliseconds],
        [100, 200, 250, 250, 250],
      );
    });
  });

  group('the safe-GET view retries', () {
    _fakeTest(
      'a GET that times out (OidcHttpTimeoutException) and then succeeds',
      (_) async {
        final op = _OpClient({
          '/jwks': [const _Stall()],
        });
        // The retry sits outside the timeout, so each attempt gets its own
        // bound.
        final client = _retry(
          OidcTimeoutHttpClient(
            timeout: const Duration(milliseconds: 200),
            inner: op,
          ),
        );
        final res = await client.safeGets.get(Uri.parse('$_issuer/jwks'));
        expect(res.statusCode, 200);
        expect(op.count('/jwks'), 2);
      },
    );

    for (final (name, error) in <(String, Object)>[
      ('ClientException', _connectFailure()),
      ('SocketException', const SocketException('Connection reset')),
      ('TimeoutException', TimeoutException('stalled')),
    ]) {
      _fakeTest('a GET that fails with $name and then succeeds', (_) async {
        final op = _OpClient({
          '/jwks': [_Throw(error)],
        });
        final res = await _retry(
          op,
        ).safeGets.get(Uri.parse('$_issuer/jwks'));
        expect(res.statusCode, 200);
        expect(op.count('/jwks'), 2);
      });
    }

    _fakeTest('every attempt sends a new request with the same contents', (
      _,
    ) async {
      final op = _OpClient({
        '/jwks': [_Throw(_connectFailure()), _Throw(_connectFailure())],
      });
      final original = http.Request('GET', Uri.parse('$_issuer/jwks'))
        ..headers['x-test'] = 'kept'
        ..followRedirects = false;
      final res = await _retry(op).safeGets.send(original);
      expect(res.statusCode, 200);
      expect(op.sent, hasLength(3));
      // No attempt reuses a request that was already sent (finalized).
      expect(op.sent.toSet(), hasLength(3));
      for (final sent in op.sent) {
        expect(sent, isNot(same(original)));
        expect(sent.method, 'GET');
        expect(sent.url, original.url);
        expect(sent.headers['x-test'], 'kept');
        expect(sent.followRedirects, isFalse);
      }
    });
  });

  group('the safe-GET view does not retry', () {
    _fakeTest('a POST, even after a connection failure', (_) async {
      final failure = _connectFailure();
      final op = _OpClient({
        '/token': [_Throw(failure)],
      });
      await expectLater(
        _retry(op).safeGets.post(Uri.parse('$_issuer/token'), body: 'a=b'),
        throwsA(same(failure)),
      );
      expect(op.count('/token'), 1);
    });

    for (final code in [500, 502, 503, 504, 429, 404]) {
      _fakeTest('an HTTP $code response', (_) async {
        final op = _OpClient({
          '/jwks': [_Status(code)],
        });
        final res = await _retry(
          op,
        ).safeGets.get(Uri.parse('$_issuer/jwks'));
        expect(res.statusCode, code);
        expect(op.count('/jwks'), 1);
      });
    }

    for (final (name, error) in <(String, Object)>[
      ('RequestAbortedException', http.RequestAbortedException(_discoveryUri)),
      ('HandshakeException', const HandshakeException('bad certificate')),
      ('FormatException', const FormatException('not JSON')),
    ]) {
      _fakeTest('a GET that fails with $name', (_) async {
        final op = _OpClient({
          '/jwks': [_Throw(error)],
        });
        await expectLater(
          _retry(op).safeGets.get(Uri.parse('$_issuer/jwks')),
          throwsA(same(error)),
        );
        expect(op.count('/jwks'), 1);
      });
    }

    _fakeTest('a GET sent through the plain client instead of the view', (
      _,
    ) async {
      final op = _OpClient({
        '/userinfo': [_Throw(_connectFailure())],
      });
      await expectLater(
        _retry(op).get(Uri.parse('$_issuer/userinfo')),
        throwsA(isA<http.ClientException>()),
      );
      expect(op.count('/userinfo'), 1);
    });

    _fakeTest('with maxAttempts 1', (_) async {
      final op = _OpClient({
        '/jwks': [_Throw(_connectFailure())],
      });
      await expectLater(
        _retry(op, maxAttempts: 1).safeGets.get(Uri.parse('$_issuer/jwks')),
        throwsA(isA<http.ClientException>()),
      );
      expect(op.count('/jwks'), 1);
    });
  });

  group('a response that breaks off after its headers', () {
    for (final code in [200, 500]) {
      _fakeTest('is retried for a JWKS fetch (HTTP $code)', (_) async {
        final op = _OpClient({
          '/jwks': [_BreakOff(code)],
        });
        final res = await oidcJwksHttpClient(
          _retry(op),
        ).get(Uri.parse('$_issuer/jwks'));
        expect(res.statusCode, 200);
        expect(op.count('/jwks'), 2);
      });
    }

    test('is retried for a discovery fetch without an httpClient', () async {
      final server = await _FlakyServer.start(['break off']);
      addTearDown(server.close);
      final client = OidcRetryHttpClient(retry: _fastRetry);
      final res = await client.safeGets.get(server.discovery);
      expect(res.statusCode, 200);
      expect(server.connections, 2);
    });

    _fakeTest('is retried for a discovery fetch with httpTimeout', (_) async {
      final op = _OpClient({
        _wellKnown: [const _BreakOff(200)],
      });
      final client = _retry(
        OidcTimeoutHttpClient(timeout: const Duration(seconds: 5), inner: op),
      );
      final res = await client.safeGets.get(_discoveryUri);
      expect(res.statusCode, 200);
      expect(op.count(_wellKnown), 2);
    });

    _fakeTest("fails at once for a discovery fetch through the app's client "
        'without httpTimeout', (_) async {
      final op = _OpClient({
        _wellKnown: [const _BreakOff(200)],
      });
      await expectLater(
        _retry(op).safeGets.get(_discoveryUri),
        throwsA(isA<http.ClientException>()),
      );
      expect(op.count(_wellKnown), 1);
    });
  });

  _fakeTest('when attempts run out, the last error is thrown unchanged', (
    _,
  ) async {
    final errors = [
      _connectFailure('first'),
      _connectFailure('second'),
      _connectFailure('third'),
    ];
    final op = _OpClient({
      '/jwks': [for (final e in errors) _Throw(e)],
    });
    await expectLater(
      _retry(op).safeGets.get(Uri.parse('$_issuer/jwks')),
      throwsA(same(errors.last)),
    );
    expect(op.count('/jwks'), 3);
  });

  group('limits and lifecycle', () {
    _fakeTest('a delay of hours, with jitter, still retries', (_) async {
      // Random.nextInt only takes bounds up to 2^32, which is about 71 minutes
      // in microseconds; a jittered wait of hours must not trip over it.
      final op = _OpClient({
        '/jwks': [_Throw(_connectFailure())],
      });
      final res = await _retry(
        op,
        maxAttempts: 2,
        initialDelay: const Duration(hours: 3),
        maxDelay: const Duration(hours: 3),
        jitter: true,
      ).safeGets.get(Uri.parse('$_issuer/jwks'));
      expect(res.statusCode, 200);
      expect(op.count('/jwks'), 2);
    });

    test('a very large attempt count never throws a RangeError', () {
      fakeAsync((async) {
        final failure = _connectFailure();
        final op = _OpClient({
          '/jwks': [for (var i = 0; i < 64; i++) _Throw(failure)],
        });
        Object? error;
        unawaited(
          _retry(
                op,
                maxAttempts: 64,
                initialDelay: const Duration(seconds: 1),
                maxDelay: const Duration(days: 30),
                jitter: true,
              ).safeGets
              .get(Uri.parse('$_issuer/jwks'))
              .then<void>((_) {}, onError: (Object e) => error = e),
        );
        async.elapse(const Duration(days: 30 * 64));
        expect(error, same(failure));
        expect(op.count('/jwks'), 64);
        expect(async.pendingTimers, isEmpty);
      });
    });

    _fakeTest('an abortable GET is sent once', (_) async {
      final failure = _connectFailure();
      final op = _OpClient({
        '/jwks': [_Throw(failure)],
      });
      await expectLater(
        _retry(
          op,
        ).safeGets.send(
          http.AbortableRequest('GET', Uri.parse('$_issuer/jwks')),
        ),
        throwsA(same(failure)),
      );
      expect(op.count('/jwks'), 1);
    });

    _fakeTest(
      'with no inner client, each attempt uses its own client and closes it',
      (_) async {
        final op = _OpClient({
          '/jwks': [_Throw(_connectFailure())],
        });
        var created = 0;
        var closed = 0;
        final res = await http.runWithClient(
          () => OidcRetryHttpClient(
            retry: OidcHttpRetrySettings(jitter: false),
          ).safeGets.get(Uri.parse('$_issuer/jwks')),
          () {
            created++;
            return _ClosingClient(op, () => closed++);
          },
        );
        expect(res.statusCode, 200);
        expect(created, 2);
        expect(closed, 2);
      },
    );

    test('close() ends a backoff wait with the last error and sends nothing '
        'more', () {
      fakeAsync((async) {
        final failure = _connectFailure();
        final op = _OpClient({
          '/jwks': [for (var i = 0; i < 5; i++) _Throw(failure)],
        });
        final client = _retry(
          op,
          maxAttempts: 5,
          initialDelay: const Duration(seconds: 1),
        );
        Object? error;
        unawaited(
          client.safeGets
              .get(Uri.parse('$_issuer/jwks'))
              .then<void>((_) {}, onError: (Object e) => error = e),
        );
        async.flushMicrotasks();
        expect(op.count('/jwks'), 1);
        client.close();
        async.flushMicrotasks();
        // The wait ended at once, without its timer firing.
        expect(error, same(failure));
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(minutes: 1));
        expect(op.count('/jwks'), 1);

        // After close(), a GET is still sent, but only once.
        Object? later;
        unawaited(
          client.safeGets
              .get(Uri.parse('$_issuer/jwks'))
              .then<void>((_) {}, onError: (Object e) => later = e),
        );
        async.elapse(const Duration(minutes: 1));
        expect(later, same(failure));
        expect(op.count('/jwks'), 2);
      });
    });
  });

  test('safeGetsOf leaves other clients and null as they are', () {
    final plain = _OpClient();
    expect(OidcRetryHttpClient.safeGetsOf(plain), same(plain));
    expect(OidcRetryHttpClient.safeGetsOf(null), isNull);
    final retry = _retry(plain);
    expect(OidcRetryHttpClient.safeGetsOf(retry), same(retry.safeGets));
    expect(retry.safeGets, isNot(same(retry)));
  });

  group('backoff timing', () {
    test('waits 100, 200 and then the 250 ms cap between attempts', () {
      fakeAsync((async) {
        final op = _OpClient({
          '/jwks': [for (var i = 0; i < 4; i++) _Throw(_connectFailure())],
        });
        final client = _retry(
          op,
          maxAttempts: 4,
          maxDelay: const Duration(milliseconds: 250),
        );
        Object? error;
        unawaited(
          client.safeGets
              .get(Uri.parse('$_issuer/jwks'))
              .then<void>((_) {}, onError: (Object e) => error = e),
        );

        void at(int ms, int expectedAttempts) {
          async.elapse(Duration(milliseconds: ms));
          expect(op.count('/jwks'), expectedAttempts, reason: 'after +$ms ms');
        }

        at(0, 1);
        at(99, 1);
        at(1, 2); // 100 ms
        at(199, 2);
        at(1, 3); // +200 ms
        at(249, 3);
        at(1, 4); // +250 ms, the cap
        async.flushMicrotasks();
        expect(error, isA<http.ClientException>());
        // No timer is left behind once the attempts are used up.
        async.elapse(const Duration(seconds: 10));
        expect(op.count('/jwks'), 4);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('jitter waits between half of the delay and all of it', () {
      final waits = <int>{};
      for (var seed = 0; seed < 20; seed++) {
        fakeAsync((async) {
          final op = _OpClient({
            '/jwks': [_Throw(_connectFailure())],
          });
          final client = _retry(
            op,
            maxAttempts: 2,
            jitter: true,
            random: Random(seed),
          );
          unawaited(client.safeGets.get(Uri.parse('$_issuer/jwks')));
          async.flushMicrotasks();
          var waited = 0;
          while (op.count('/jwks') < 2 && waited <= 100) {
            async.elapse(const Duration(milliseconds: 1));
            waited++;
          }
          expect(waited, inInclusiveRange(50, 100), reason: 'seed $seed');
          waits.add(waited);
        });
      }
      // The waits differ, so installs that fail together spread out.
      expect(waits.length, greaterThan(1));
    });
  });

  // JWS signature verification in jose_plus never completes under fake_async,
  // so the tests that verify a token run in real time. They script errors
  // instead of stalls and wait zero between attempts, so no timer can race
  // and the speed of the machine doesn't matter.
  group('JWKS fetches', () {
    Future<OidcUser> verify(http.Client client, {OidcStore? cacheStore}) =>
        OidcUser.fromIdToken(
          token: OidcToken(
            creationTime: clock.now(),
            idToken: _idToken(),
            accessToken: 'at',
            tokenType: 'Bearer',
          ),
          keystore: JsonWebKeyStore()..addKeySetUrl(Uri.parse('$_issuer/jwks')),
          allowedAlgorithms: const ['RS256'],
          cacheStore: cacheStore,
          httpClient: client,
        );

    for (final withStore in [false, true]) {
      test(
        'id_token verification ${withStore ? 'with' : 'without'} a store '
        'retries a JWKS GET that failed to connect',
        () async {
          // Two failures in a row: OidcUser's own one-off JWKS refetch (for
          // a rotated `kid`) could hide a single failure, but not two.
          final op = _OpClient({
            '/jwks': [_Throw(_connectFailure()), _Throw(_connectFailure())],
          });
          final user = await verify(
            _retry(op, initialDelay: Duration.zero),
            cacheStore: withStore ? OidcMemoryStore() : null,
          );
          expect(user.claims.subject, 'user-1');
          expect(op.count('/jwks'), 3);
        },
      );
    }

    String signedJarm() =>
        (JsonWebSignatureBuilder()
              ..jsonContent = {
                'iss': _issuer,
                'aud': 'client-1',
                'exp': clock.now().millisecondsSinceEpoch ~/ 1000 + 300,
                'code': 'c1',
                'state': 's1',
              }
              ..addRecipient(_signingKey, algorithm: 'RS256'))
            .build()
            .toCompactSerialization();

    Future<OidcAuthorizeResponse> parseJarm(http.Client client) =>
        OidcEndpoints.parseAuthorizeResponse(
          responseUri: Uri.parse('https://app.example.com/cb').replace(
            queryParameters: {
              OidcConstants_AuthParameters.response: signedJarm(),
            },
          ),
          keyStore: JsonWebKeyStore()..addKeySetUrl(Uri.parse('$_issuer/jwks')),
          allowedAlgorithms: const ['RS256'],
          expectedAudience: 'client-1',
          client: client,
        );

    test('JARM verification retries a JWKS GET that timed out', () async {
      // The timeout client's own error, as it throws it for a stalled GET.
      // The stall itself is covered in fake time by the client-level test.
      final op = _OpClient({
        '/jwks': [
          _Throw(
            OidcHttpTimeoutException(
              method: 'GET',
              uri: Uri.parse('$_issuer/jwks'),
              timeout: const Duration(seconds: 20),
            ),
          ),
        ],
      });
      final resp = await parseJarm(_retry(op, initialDelay: Duration.zero));
      expect(resp.code, 'c1');
      expect(op.count('/jwks'), 2);
    });

    test('a JWKS 500 is sent once', () async {
      final op = _OpClient({
        '/jwks': [const _Status(500)],
      });
      await expectLater(
        parseJarm(_retry(op, initialDelay: Duration.zero)),
        throwsA(anything),
      );
      expect(op.count('/jwks'), 1);
    });

    test('signed metadata verification retries its JWKS GET', () async {
      final signed =
          (JsonWebSignatureBuilder()
                ..jsonContent = {'iss': _issuer}
                ..addRecipient(_signingKey, algorithm: 'RS256'))
              .build()
              .toCompactSerialization();
      for (final store in [null, OidcMemoryStore()]) {
        final op = _OpClient({
          '/jwks': [_Throw(_connectFailure())],
        });
        final merged = await OidcEndpoints.verifyAndMergeSignedMetadata(
          metadata: OidcProviderMetadata.fromJson({
            ..._opJson(),
            'signed_metadata': signed,
          }),
          expectedIssuer: Uri.parse(_issuer),
          allowedAlgorithms: const ['RS256'],
          cacheStore: store,
          client: _retry(op, initialDelay: Duration.zero),
        );
        expect(merged.issuer, Uri.parse(_issuer));
        expect(op.count('/jwks'), 2, reason: 'store: ${store != null}');
      }
    });
  });

  group('manager', () {
    test('httpRetry is off by default and the client is used as given', () {
      final client = _OpClient();
      final manager = _M(
        discoveryDocument: OidcProviderMetadata.fromJson(_opJson()),
        clientCredentials: _clientAuth,
        store: OidcMemoryStore(),
        settings: _settings(),
        httpClient: client,
      );
      expect(manager.settings.httpRetry, isNull);
      expect(manager.requestClientForTest, same(client));
    });

    _M lazy(
      http.Client? client,
      OidcUserManagerSettings settings, {
      Uri? uri,
    }) => _M.lazy(
      discoveryDocumentUri: uri ?? _discoveryUri,
      clientCredentials: _clientAuth,
      store: OidcMemoryStore(),
      settings: settings,
      httpClient: client,
    );

    const timeout = Duration(milliseconds: 200);

    _fakeTest('retry on: a stalled discovery GET is sent again and init() '
        'succeeds', (_) async {
      final op = _OpClient({
        _discoveryUri.path: [const _Stall()],
      });
      final manager = lazy(
        op,
        _settings(httpTimeout: timeout, httpRetry: _fastRetry),
      );
      await manager.init();
      expect(manager.discoveryDocument.issuer, Uri.parse(_issuer));
      expect(op.count(_discoveryUri.path), 2);
    });

    _fakeTest('retry off: the same stall fails init() after one request, as '
        'before', (_) async {
      final op = _OpClient({
        _discoveryUri.path: [const _Stall()],
      });
      final manager = lazy(op, _settings(httpTimeout: timeout));
      await expectLater(
        manager.init(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.internalException,
            'cause',
            isA<OidcHttpTimeoutException>(),
          ),
        ),
      );
      expect(op.count(_discoveryUri.path), 1);
    });

    _fakeTest('attempts run out: init() keeps the timeout as its cause', (
      _,
    ) async {
      final op = _OpClient({
        _discoveryUri.path: [const _Stall(), const _Stall()],
      });
      final manager = lazy(
        op,
        _settings(httpTimeout: timeout, httpRetry: _fastRetry),
      );
      await expectLater(
        manager.init(),
        throwsA(
          isA<OidcException>().having(
            (e) => e.internalException,
            'cause',
            isA<OidcHttpTimeoutException>().having(
              (e) => e.uri,
              'uri',
              _discoveryUri,
            ),
          ),
        ),
      );
      expect(op.count(_discoveryUri.path), 2);
    });

    for (final code in [500, 503]) {
      _fakeTest('a discovery $code is not retried', (_) async {
        final op = _OpClient({
          _discoveryUri.path: [_Status(code)],
        });
        final manager = lazy(op, _settings(httpRetry: _fastRetry));
        await expectLater(manager.init(), throwsA(isA<OidcException>()));
        expect(op.count(_discoveryUri.path), 1);
      });
    }

    test(
      'no httpClient: a stalled connection is retried on a new connection',
      () async {
        // Real sockets need real time, so this is the one test with a real
        // timeout. The assertions are on what the server saw, not on how long
        // anything took. The timeout only has to cut off the stalled first
        // connection; the second one is answered at once over loopback, so 2 s
        // leaves it a wide margin on a slow runner.
        final server = await _FlakyServer.start(['stall']);
        addTearDown(server.close);
        final manager = lazy(
          null,
          _settings(
            httpTimeout: const Duration(seconds: 2),
            httpRetry: _fastRetry,
          ),
          uri: server.discovery,
        );
        await manager.init();
        expect(manager.discoveryDocument.issuer?.host, '127.0.0.1');
        expect(server.connections, 2);
        // The stalled connection was closed, not left open.
        await server.allClosed();
      },
    );

    test(
      'no httpClient, no timeout: a dropped connection is retried',
      () async {
        final server = await _FlakyServer.start(['drop']);
        addTearDown(server.close);
        final manager = lazy(
          null,
          _settings(httpRetry: _fastRetry),
          uri: server.discovery,
        );
        await manager.init();
        expect(manager.discoveryDocument.issuer?.host, '127.0.0.1');
        expect(server.connections, 2);
      },
    );

    test('dispose() during a backoff wait: no request after it, init() fails '
        'with the original cause, and no timer is left', () {
      fakeAsync((async) {
        final failure = _connectFailure();
        final op = _OpClient({
          _discoveryUri.path: [for (var i = 0; i < 5; i++) _Throw(failure)],
        });
        final manager = lazy(
          op,
          _settings(
            httpRetry: OidcHttpRetrySettings(
              maxAttempts: 5,
              initialDelay: const Duration(seconds: 1),
              jitter: false,
            ),
          ),
        );
        Object? error;
        var done = false;
        unawaited(
          manager.init().then<void>(
            (_) => done = true,
            onError: (Object e) {
              error = e;
              done = true;
            },
          ),
        );
        async.flushMicrotasks();
        expect(op.count(_discoveryUri.path), 1);
        unawaited(manager.dispose());
        async
          ..flushMicrotasks()
          ..elapse(const Duration(minutes: 1));
        expect(op.count(_discoveryUri.path), 1);
        expect(done, isTrue);
        expect(
          error,
          isA<OidcException>().having(
            (e) => e.internalException,
            'cause',
            same(failure),
          ),
        );
        expect(async.pendingTimers, isEmpty);
      });
    });

    _M signedIn(_OpClient op, OidcUserManagerSettings settings) => _M(
      discoveryDocument: OidcProviderMetadata.fromJson(_opJson()),
      clientCredentials: _clientAuth,
      store: OidcMemoryStore(),
      settings: settings,
      httpClient: op,
    );

    _fakeTest('a token POST is never retried', (_) async {
      final failure = _connectFailure();
      final op = _OpClient({
        '/token': [for (var i = 0; i < 5; i++) _Throw(failure)],
      });
      final manager = signedIn(op, _settings(httpRetry: _fastRetry));
      await manager.init();
      // Not expired, so that no automatic refresh sends a request of its own.
      manager.seed(await _expiredUser(expired: false));
      await expectLater(manager.refreshToken(), throwsA(anything));
      // Longer than every retry of [_fastRetry] would take.
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(op.count('/token'), 1);
    });

    _fakeTest('a UserInfo GET is not retried', (_) async {
      // No id_token: verifying one cannot finish inside fakeAsync.
      final op = _OpClient({
        '/userinfo': [_Throw(_connectFailure())],
      }, false);
      final manager = signedIn(
        op,
        _settings(httpRetry: _fastRetry, userInfo: true),
      );
      await manager.init();
      manager.seed(await _expiredUser());
      try {
        await manager.refreshToken();
        // Let the refresh that runs beside this one finish too.
        await Future<void>.delayed(const Duration(seconds: 1));
      } on Object {
        // Whether the refresh fails is not the point; the request count is.
      }
      // One GET for each refresh: the seeded user has expired, so a second one
      // runs beside the manual refresh.
      expect(op.count('/userinfo'), op.count('/token'));
      expect(op.count('/userinfo'), isPositive);
    });

    test('the JWKS GET behind a refreshed id_token is retried', () async {
      // Two failures, so OidcUser's one-off refetch for a rotated `kid` cannot
      // hide a missing retry.
      final op = _OpClient({
        '/jwks': [_Throw(_connectFailure()), _Throw(_connectFailure())],
      });
      final manager = signedIn(
        op,
        _settings(
          httpRetry: OidcHttpRetrySettings(
            maxAttempts: 3,
            initialDelay: Duration.zero,
            jitter: false,
          ),
        ),
      );
      await manager.init();
      // A signed-in user verifies a refreshed id_token against its own key
      // store, which here is the manager's (jwks_uri). The seed is verified
      // through a separate, healthy client so the script above is untouched.
      manager.seed(
        await _expiredUser(
          keystore: manager.keyStore,
          httpClient: _OpClient(),
          expired: false,
        ),
      );
      final user = await manager.refreshToken();
      expect(user?.token.accessToken, 'at-2');
      expect(op.count('/jwks'), 3);
      expect(op.count('/token'), 1);
    });

    _fakeTest('several managers keep their own retry setting', (_) async {
      final op = _OpClient({
        '/a/.well-known/openid-configuration': [_Throw(_connectFailure())],
        '/b/.well-known/openid-configuration': [_Throw(_connectFailure())],
      });
      final withRetry = lazy(
        op,
        _settings(httpRetry: _fastRetry),
        uri: Uri.parse('$_issuer/a/.well-known/openid-configuration'),
      );
      final without = lazy(
        op,
        _settings(),
        uri: Uri.parse('$_issuer/b/.well-known/openid-configuration'),
      );
      final results = await Future.wait([
        withRetry.init().then((_) => 'ok', onError: (Object _) => 'failed'),
        without.init().then((_) => 'ok', onError: (Object _) => 'failed'),
      ]);
      expect(results, ['ok', 'failed']);
      expect(op.count('/a/.well-known/openid-configuration'), 2);
      expect(op.count('/b/.well-known/openid-configuration'), 1);
    });
  });
}
