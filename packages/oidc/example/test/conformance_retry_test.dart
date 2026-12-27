@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/conformance/api.dart';

// The hosted conformance suite occasionally drops a socket ("Connection closed
// before full header was received" on GET api/server), which used to fail a
// whole CI job. These tests pin which failures are retried and which are not:
// only connection-level errors and 502/503/504, never a 4xx or any
// non-transport error.
DioException _dioError(
  DioExceptionType type, {
  int? status,
  RequestOptions? requestOptions,
}) {
  final options = requestOptions ?? RequestOptions(path: 'api/server');
  return DioException(
    requestOptions: options,
    type: type,
    response: status == null
        ? null
        : Response<dynamic>(requestOptions: options, statusCode: status),
    message: 'boom',
  );
}

/// Replays [script] one entry per request: a status code answers, an
/// exception type fails the request.
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.script);

  final List<Object> script;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final step = script[calls++];
    if (step is DioExceptionType) {
      throw _dioError(step, requestOptions: options);
    }
    return ResponseBody.fromString(
      '{}',
      step as int,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Records each request's `extra` and answers 200 with [body] as JSON.
class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.seen, this.body);

  final List<Map<String, dynamic>> seen;
  final Object body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    seen.add(Map<String, dynamic>.of(options.extra));
    return ResponseBody.fromString(
      body as String,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('isRetryableConformanceTransportError', () {
    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
    ]) {
      test('retries $type', () {
        expect(isRetryableConformanceTransportError(_dioError(type)), isTrue);
      });
    }

    for (final status in [502, 503, 504]) {
      test('retries HTTP $status', () {
        expect(
          isRetryableConformanceTransportError(
            _dioError(DioExceptionType.badResponse, status: status),
          ),
          isTrue,
        );
      });
    }

    for (final status in [400, 401, 403, 404, 422, 429, 500, 501]) {
      test('does not retry HTTP $status', () {
        expect(
          isRetryableConformanceTransportError(
            _dioError(DioExceptionType.badResponse, status: status),
          ),
          isFalse,
        );
      });
    }

    for (final type in [
      DioExceptionType.sendTimeout,
      DioExceptionType.cancel,
      DioExceptionType.badCertificate,
      DioExceptionType.unknown,
      DioExceptionType.transformTimeout,
    ]) {
      test('does not retry $type', () {
        expect(isRetryableConformanceTransportError(_dioError(type)), isFalse);
      });
    }

    test('does not retry an assertion failure or a StateError', () {
      expect(
        isRetryableConformanceTransportError(TestFailure('expected 200')),
        isFalse,
      );
      expect(isRetryableConformanceTransportError(StateError('x')), isFalse);
    });
  });

  group('non-idempotent requests (POST, PUT)', () {
    test('does not retry connectionError or connectionTimeout', () {
      for (final method in ['POST', 'PUT']) {
        for (final type in [
          DioExceptionType.connectionError,
          DioExceptionType.connectionTimeout,
        ]) {
          expect(
            isRetryableConformanceTransportError(
              _dioError(type),
              method: method,
            ),
            isFalse,
            reason: '$method on $type',
          );
        }
      }
    });

    test('does not retry receiveTimeout or a 502/503/504', () {
      expect(
        isRetryableConformanceTransportError(
          _dioError(DioExceptionType.receiveTimeout),
          method: 'POST',
        ),
        isFalse,
      );
      for (final status in [502, 503, 504]) {
        expect(
          isRetryableConformanceTransportError(
            _dioError(DioExceptionType.badResponse, status: status),
            method: 'POST',
          ),
          isFalse,
        );
      }
    });

    test('GET and DELETE keep the full rule', () {
      for (final method in ['GET', 'DELETE']) {
        expect(
          isRetryableConformanceTransportError(
            _dioError(DioExceptionType.badResponse, status: 503),
            method: method,
          ),
          isTrue,
        );
      }
    });
  });

  group('poll helpers mark their reads as owning the retries', () {
    // Pins the call-site wiring: if a helper stopped passing
    // `pollOwnsRetries: true`, two retry layers would wrap the same read.
    Dio recording(List<Map<String, dynamic>> seen, Object body) {
      final dio = Dio(BaseOptions(baseUrl: 'https://suite.test/'))
        ..httpClientAdapter = _RecordingAdapter(seen, body);
      return dio;
    }

    test('pollConformanceModuleVerdict', () async {
      final seen = <Map<String, dynamic>>[];
      final dio = recording(seen, '{"status":"FINISHED","result":"PASSED"}');
      await pollConformanceModuleVerdict(dio: dio, instanceId: 'i');
      expect(seen, isNotEmpty);
      expect(seen.every((e) => e[conformancePollOwnsRetriesKey] == true), true);
    });

    test('waitForSuiteLogEntry', () async {
      final seen = <Map<String, dynamic>>[];
      final dio = recording(seen, '[{"msg":"x"}]');
      await waitForSuiteLogEntry(
        dio: dio,
        instanceId: 'i',
        matches: (_) => true,
      );
      expect(seen, isNotEmpty);
      expect(seen.every((e) => e[conformancePollOwnsRetriesKey] == true), true);
    });
  });

  test('conformanceRetryBackoff doubles from the initial delay', () {
    expect(conformanceRetryBackoff(1), const Duration(seconds: 1));
    expect(conformanceRetryBackoff(2), const Duration(seconds: 2));
    expect(conformanceRetryBackoff(3), const Duration(seconds: 4));
  });

  group('ConformanceRetryInterceptor', () {
    late List<String> logs;

    Dio build(List<Object> script, {int maxAttempts = 3}) {
      final dio = Dio(BaseOptions(baseUrl: 'https://suite.test/'))
        ..httpClientAdapter = _ScriptedAdapter(script);
      dio.interceptors.add(
        ConformanceRetryInterceptor(
          dio: dio,
          maxAttempts: maxAttempts,
          initialDelay: const Duration(milliseconds: 1),
          log: logs.add,
        ),
      );
      return dio;
    }

    _ScriptedAdapter adapterOf(Dio dio) =>
        dio.httpClientAdapter as _ScriptedAdapter;

    setUp(() => logs = []);

    test('recovers after two connection errors and logs each retry', () async {
      final dio = build([
        DioExceptionType.connectionError,
        DioExceptionType.connectionError,
        200,
      ]);
      final response = await dio.get<dynamic>('api/server');
      expect(response.statusCode, 200);
      expect(adapterOf(dio).calls, 3);
      expect(logs, hasLength(2));
      expect(logs, everyElement(startsWith('[e2e] retry GET')));
    });

    test('retries a 503 then succeeds', () async {
      final dio = build([503, 200]);
      // validateStatus makes a 503 a badResponse DioException.
      final response = await dio.get<dynamic>('api/server');
      expect(response.statusCode, 200);
      expect(adapterOf(dio).calls, 2);
    });

    test('gives up after maxAttempts and rethrows the last error', () async {
      final dio = build([
        DioExceptionType.connectionError,
        DioExceptionType.connectionError,
        DioExceptionType.connectionError,
        200,
      ]);
      await expectLater(
        dio.get<dynamic>('api/server'),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.connectionError,
          ),
        ),
      );
      expect(adapterOf(dio).calls, 3);
      expect(logs, hasLength(2));
    });

    test('does not retry a 404', () async {
      final dio = build([404, 200]);
      await expectLater(
        dio.get<dynamic>('api/plan/x'),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'status',
            404,
          ),
        ),
      );
      expect(adapterOf(dio).calls, 1);
      expect(logs, isEmpty);
    });

    test('does not retry a POST that got a 503', () async {
      final dio = build([503, 200]);
      await expectLater(
        dio.post<dynamic>('api/plan'),
        throwsA(isA<DioException>()),
      );
      expect(adapterOf(dio).calls, 1);
      expect(logs, isEmpty);
    });

    test('does not retry a POST after a connection error', () async {
      final dio = build([DioExceptionType.connectionError, 200]);
      await expectLater(
        dio.post<dynamic>('api/plan'),
        throwsA(isA<DioException>()),
      );
      expect(adapterOf(dio).calls, 1);
      expect(logs, isEmpty);
    });

    test('does not retry a PUT after a connection timeout', () async {
      final dio = build([DioExceptionType.connectionTimeout, 200]);
      await expectLater(
        dio.put<dynamic>('api/plan/x'),
        throwsA(isA<DioException>()),
      );
      expect(adapterOf(dio).calls, 1);
      expect(logs, isEmpty);
    });

    test(
      'leaves a poll request to the poll helper, which owns retries',
      () async {
        final dio = build([DioExceptionType.connectionError, 200]);
        await expectLater(
          dio.get<dynamic>('api/info/x', options: conformancePollOptions),
          throwsA(isA<DioException>()),
        );
        expect(adapterOf(dio).calls, 1);
        expect(logs, isEmpty);
      },
    );

    test('does not retry a FormData upload', () async {
      final dio = build([DioExceptionType.connectionError, 200]);
      await expectLater(
        dio.post<dynamic>('api/plan/x/certificationpackage', data: FormData()),
        throwsA(isA<DioException>()),
      );
      expect(adapterOf(dio).calls, 1);
      expect(logs, isEmpty);
    });
  });
}
