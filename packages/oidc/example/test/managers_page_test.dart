import 'package:bdaya_shared_value/bdaya_shared_value.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/flow_outcome.dart';
import 'package:oidc_example/pages/managers_page.dart';

void main() {
  group('describeFlowOutcome names each typed failure', () {
    String err(Object e) => describeFlowOutcome(action: 'login', error: e);

    test('timeout', () {
      expect(
        err(const OidcFlowTimeoutException(timeout: Duration(seconds: 10))),
        'login: timed out (OidcFlowTimeoutException, after 10s)',
      );
    });

    test('interaction in progress names the blocking owner', () {
      expect(
        err(const OidcInteractionInProgressException(blockingOwnerId: 'b')),
        contains('blocked by b'),
      );
      expect(
        err(const OidcInteractionInProgressException()),
        contains('OidcInteractionInProgressException'),
      );
    });

    test('superseded', () {
      expect(
        err(const OidcInteractionSupersededException(supersedingOwnerId: 'x')),
        'login: taken over by x (OidcInteractionSupersededException)',
      );
    });

    test('silent sign-in unavailable is told apart from interaction '
        'required', () {
      expect(
        err(const OidcSilentSignInUnavailableException()),
        contains('OidcSilentSignInUnavailableException'),
      );
      expect(
        err(const OidcInteractionRequiredException(message: 'm')),
        contains('(OidcInteractionRequiredException)'),
      );
    });

    test('a null result is a cancel for a login, done for a logout', () {
      expect(
        describeFlowOutcome(action: 'login'),
        'login: no result (cancelled or replaced)',
      );
      expect(describeFlowOutcome(action: 'logout'), 'logout: done');
    });

    test('native event labels carry the flow id and the TIMEOUT code', () {
      final e = OidcNativeBrowserEvent.fromMap(const {
        'type': 'timeout',
        'flowId': '4',
        'afterSeconds': 10,
      })!;
      expect(describeNativeEventForLog(e), 'flow 4 failed(TIMEOUT)');
    });
  });

  testWidgets('the managers page adds, lists and disposes managers', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1200, 3000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SharedValue.wrapApp(
        const MaterialApp(home: Scaffold(body: ManagersPage())),
      ),
    );
    expect(
      find.byKey(
        ValueKey('managers.card.${app_state.duendeManager.interactionOwnerId}'),
      ),
      findsOneWidget,
    );
    expect(find.text('Log in 0 at once'), findsOneWidget);

    await tester.tap(find.byKey(const Key('managers.add')));
    await tester.pump();

    expect(app_state.managersRx.$.map((m) => m.id), contains('duende-1'));
    expect(
      find.byKey(const ValueKey('managers.card.duende-1')),
      findsOneWidget,
    );
    expect(find.text('Log in 1 at once'), findsOneWidget, reason: 'selected');

    // The default manager cannot be disposed; the added one can.
    await tester.tap(find.text('Dispose'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('managers.card.duende-1')), findsNothing);
    expect(
      app_state.managersRx.$.map((m) => m.id),
      isNot(contains('duende-1')),
    );
  });
}
