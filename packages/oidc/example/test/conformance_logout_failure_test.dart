@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/conformance/api.dart';

// classifyLogoutFailure is the one place that decides how a failed logout
// compares with what the module expects; the harness uses it for both the
// failure list and the logout_end event, so the two cannot drift apart.
void main() {
  const module = 'oidcc-client-test-rp-init-logout-other-state';
  final timeout = OidcFlowTimeoutException(
    internalException: TimeoutException('t'),
  );
  const mismatch = OidcException("Didn't receive correct state value.");
  const other = OidcException('something else');

  test('timeout: the flow timeout is expected, anything else is not', () {
    final ok = classifyLogoutFailure(
      module,
      LogoutStateOutcome.timeout,
      timeout,
    );
    expect(ok.outcome, 'expected_failure');
    expect(ok.failure, isNull);
    expect(ok.note, contains('OidcFlowTimeoutException'));

    final bad = classifyLogoutFailure(
      module,
      LogoutStateOutcome.timeout,
      other,
    );
    expect(bad.outcome, 'unexpected');
    expect(bad.failure, contains('expected OidcFlowTimeoutException'));
  });

  test('stateMismatch: only the state-mismatch exception is expected', () {
    expect(
      classifyLogoutFailure(
        module,
        LogoutStateOutcome.stateMismatch,
        mismatch,
      ).outcome,
      'expected_failure',
    );
    // A flow timeout is an OidcException too, but not the mismatch.
    final viaTimeout = classifyLogoutFailure(
      module,
      LogoutStateOutcome.stateMismatch,
      timeout,
    );
    expect(viaTimeout.outcome, 'unexpected');
    expect(viaTimeout.failure, contains('state-mismatch'));
    expect(
      classifyLogoutFailure(
        module,
        LogoutStateOutcome.stateMismatch,
        other,
      ).outcome,
      'unexpected',
    );
  });

  test('returnsAtOnce: any failure is unexpected', () {
    final v = classifyLogoutFailure(
      module,
      LogoutStateOutcome.returnsAtOnce,
      mismatch,
    );
    expect(v.outcome, 'unexpected');
    expect(v.failure, contains('return at once'));
  });

  test('unconstrained: a failure is tolerated, not expected', () {
    final v = classifyLogoutFailure(
      module,
      LogoutStateOutcome.unconstrained,
      other,
    );
    expect(v.outcome, 'tolerated');
    expect(v.failure, isNull);
    expect(v.note, isNull);
  });
}
