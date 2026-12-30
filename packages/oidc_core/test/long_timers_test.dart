/// A browser timer holds at most 2^31-1 ms (about 24.8 days). These helpers wait
/// longer without asking a browser for more.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _browserTimerLimit = Duration(milliseconds: 0x7fffffff);
const _second = Duration(seconds: 1);

/// 25 and 45 days overflow to a negative delay. The last one is just past
/// 2^32 ms, which wraps round to a delay of under a second.
const _long = [
  Duration(days: 25),
  Duration(days: 45),
  Duration(seconds: 4294968),
];

/// Runs [body] with fake time, and fails when it asks for a timer that a browser
/// can't hold.
void _run(void Function(FakeAsync async) body) => fakeAsync((async) {
  runZoned(
    () => body(async),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        expect(duration, lessThanOrEqualTo(_browserTimerLimit));
        return parent.createTimer(zone, duration, callback);
      },
      createPeriodicTimer: (self, parent, zone, duration, callback) {
        expect(duration, lessThanOrEqualTo(_browserTimerLimit));
        return parent.createPeriodicTimer(zone, duration, callback);
      },
    ),
  );
}, initialTime: DateTime.utc(2030));

void main() {
  for (final delay in [_second, const Duration(days: 24), ..._long]) {
    group('${delay.inHours} h', () {
      test('a timer ends once, on time', () {
        _run((async) {
          var ends = 0;
          final timer = OidcInternalUtilities.startTimer(delay, () => ends++);

          async.elapse(delay - const Duration(milliseconds: 1));
          expect((ends, timer.isActive), (0, true));
          async.elapse(const Duration(milliseconds: 1));
          expect((ends, timer.isActive, timer.tick), (1, false, 1));
          async.elapse(delay * 2);
          expect(ends, 1);
          expect(async.pendingTimers, isEmpty);
        });
      });

      test('a cancelled timer never ends', () {
        _run((async) {
          final timer = OidcInternalUtilities.startTimer(
            delay,
            () => fail('it was cancelled'),
          );

          async.elapse(delay - const Duration(milliseconds: 1));
          timer.cancel();

          expect(timer.isActive, isFalse);
          expect(async.pendingTimers, isEmpty);
        });
      });

      test('a periodic timer goes on until it is cancelled', () {
        _run((async) {
          var ticks = 0;
          final timer = OidcInternalUtilities.startPeriodicTimer(
            delay,
            () => ticks++,
          );

          async.elapse(delay * 3);
          expect((ticks, timer.tick, timer.isActive), (3, 3, true));
          timer.cancel();
          expect(async.pendingTimers, isEmpty);
        });
      });

      test('a timeout ends the wait, on time', () {
        _run((async) {
          String? result;
          unawaited(
            OidcInternalUtilities.waitAtMost(
              delay,
              Completer<String>().future,
              onTimeout: () => 'too late',
            ).then((value) => result = value),
          );

          async.elapse(delay - const Duration(milliseconds: 1));
          expect(result, isNull);
          async.elapse(const Duration(milliseconds: 1));
          expect(result, 'too late');
        });
      });

      test('a timeout may give null where the result never is', () {
        _run((async) {
          final results = <bool?>[];
          for (final future in [Completer<bool>().future, Future.value(true)]) {
            unawaited(
              OidcInternalUtilities.waitAtMost<bool?>(
                delay,
                future,
                onTimeout: () => null,
              ).then(results.add),
            );
          }

          async.elapse(delay);

          expect(results, [true, null]);
        });
      });

      test('a failing timeout ends the wait with its error', () {
        _run((async) {
          Object? error;
          final late = Completer<String>();
          unawaited(
            OidcInternalUtilities.waitAtMost<String>(
              delay,
              late.future,
              onTimeout: () => throw const FormatException('too late'),
            ).then<void>((_) {}, onError: (Object e) => error = e),
          );

          async.elapse(delay);
          expect(error, isFormatException);
          // Nobody is told of what comes after that.
          late.completeError('later');
          async.flushMicrotasks();
        });
      });

      test('a result or an error in time cancels the timeout', () {
        _run((async) {
          final results = <Object>[];
          for (final future in [
            Future.value('in time'),
            Future<String>.error('failed in time'),
          ]) {
            unawaited(
              OidcInternalUtilities.waitAtMost(
                delay,
                future,
                onTimeout: () => fail('it was in time'),
              ).then(results.add, onError: results.add),
            );
          }

          async.flushMicrotasks();

          expect(results, unorderedEquals(['in time', 'failed in time']));
          expect(async.pendingTimers, isEmpty);
        });
      });
    });
  }

  test('a periodic timer can be cancelled from its own callback', () {
    _run((async) {
      var ticks = 0;
      late final Timer timer;
      timer = OidcInternalUtilities.startPeriodicTimer(_long.first, () {
        ticks++;
        timer.cancel();
      });

      async.elapse(_long.first * 3);

      expect(ticks, 1);
      expect(async.pendingTimers, isEmpty);
    });
  });
}
