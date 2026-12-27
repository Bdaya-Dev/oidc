/// Keeps the platform from failing a test by turning semantics on during it.
///
/// Flutter takes a `SemanticsHandle` when the platform turns semantics on, and
/// a test that ends with more handles than it started with fails. Patrol
/// ignores the platform's change from the start of each test body
/// (https://github.com/leancodepl/patrol/issues/1474), but Flutter counts the
/// handles before the body runs, so the first test of a process could still
/// fail. This ignores the change from before the count. Handles the app or a
/// test takes are counted as before.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Registers the guard for the tests declared after this call in the same
/// group. When the platform turns semantics on during a test, one
/// `OIDC_E2E_EVENT` line of type `platform_semantics_enabled` goes to [log].
void guardPlatformSemantics({
  void Function(String line)? log,
  Duration poll = const Duration(milliseconds: 250),
}) {
  Timer? timer;

  setUp(() {
    final dispatcher =
        TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher;
    // Replaces Flutter's own listener, which would take a handle.
    // ignore: cascade_invocations
    dispatcher.onSemanticsEnabledChanged = () {};
    if (dispatcher.semanticsEnabled) {
      return;
    }
    final sinceStart = Stopwatch()..start();
    timer = Timer.periodic(poll, (t) {
      if (!dispatcher.semanticsEnabled) {
        return;
      }
      t.cancel();
      final event = {
        'schema': 'oidc.e2e_event/1',
        'type': 'platform_semantics_enabled',
        'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
        'ms_since_test_start': sinceStart.elapsedMilliseconds,
      };
      (log ?? print)('OIDC_E2E_EVENT ${jsonEncode(event)}');
    });
  });

  tearDown(() => timer?.cancel());
}
