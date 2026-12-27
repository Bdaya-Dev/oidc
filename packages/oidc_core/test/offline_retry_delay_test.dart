// Pure checks of the default offline retry delay. No platform restriction:
// these also run in the browser, where dart2js compiles `<<` to a 32-bit JS
// shift, so the cap must hold there too.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

void main() {
  group('defaultOfflineRefreshRetryDelay', () {
    test('follows the documented schedule for the first failures', () {
      expect(defaultOfflineRefreshRetryDelay(1), const Duration(seconds: 30));
      expect(defaultOfflineRefreshRetryDelay(2), const Duration(minutes: 1));
      expect(defaultOfflineRefreshRetryDelay(3), const Duration(minutes: 2));
      expect(defaultOfflineRefreshRetryDelay(4), const Duration(minutes: 4));
      expect(defaultOfflineRefreshRetryDelay(5), const Duration(minutes: 5));
    });

    test('stays at the 5 minute cap however many failures pile up', () {
      for (final failures in [
        6,
        31,
        32,
        33,
        39,
        40,
        41,
        58,
        63,
        64,
        65,
        1000,
        // Largest exact integers on every platform (2^31 - 1, 2^53 - 1).
        2147483647,
        9007199254740991,
      ]) {
        expect(
          defaultOfflineRefreshRetryDelay(failures),
          const Duration(minutes: 5),
          reason: 'after $failures consecutive failures',
        );
      }
    });

    test('never returns less than the base delay', () {
      for (var failures = -2; failures <= 200; failures++) {
        final delay = defaultOfflineRefreshRetryDelay(failures);
        expect(
          delay.inMicroseconds,
          inInclusiveRange(
            const Duration(seconds: 30).inMicroseconds,
            const Duration(minutes: 5).inMicroseconds,
          ),
          reason: 'after $failures consecutive failures (got $delay)',
        );
      }
    });
  });
}
