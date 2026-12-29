import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/failed_sign_in_notice.dart';

void main() {
  OidcRedirectSignInFailedEvent failure({
    String? code,
    bool isTemporary = false,
  }) => OidcRedirectSignInFailedEvent.now(
    error: code == null
        ? StateError('app')
        : OidcException.serverError(
            errorResponse: OidcErrorResponse.fromJson({'error': code}),
          ),
    isTemporary: isTemporary,
  );

  test('the text names the reason', () {
    expect(
      describeFailedSignIn(failure(code: 'server_error', isTemporary: true)),
      contains('try again'),
    );
    expect(
      describeFailedSignIn(failure(code: 'access_denied')),
      contains('cancelled'),
    );
    expect(
      describeFailedSignIn(failure(code: 'invalid_grant')),
      contains('invalid_grant'),
    );
    expect(describeFailedSignIn(failure()), 'The sign-in failed.');
  });

  testWidgets('shows a failure from init(), and one that comes later', (
    tester,
  ) async {
    final manager = _Manager()
      ..failedRedirectSignIn = failure(code: 'access_denied');
    Future<void> show(OidcUserManager manager) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FailedSignInNotice(manager: manager)),
      ),
    );

    await show(manager);
    expect(find.textContaining('cancelled'), findsOneWidget);

    manager
      ..failedRedirectSignIn = null
      ..users.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);

    final later = failure(code: 'invalid_grant');
    manager
      ..failedRedirectSignIn = later
      ..all.add(later);
    await tester.pumpAndSettle();
    expect(find.textContaining('invalid_grant'), findsOneWidget);

    final other = _Manager();
    await show(other);
    expect(find.byType(ListTile), findsNothing);
    expect(manager.all.hasListener, isFalse);
    expect(manager.users.hasListener, isFalse);
  });
}

class _Manager extends Fake implements OidcUserManager {
  final all = StreamController<OidcEvent>.broadcast(sync: true);
  final users = StreamController<OidcUser?>.broadcast(sync: true);

  @override
  OidcRedirectSignInFailedEvent? failedRedirectSignIn;

  @override
  OidcUser? get currentUser => null;

  @override
  Stream<OidcEvent> events() => all.stream;

  @override
  Stream<OidcUser?> userChanges() => users.stream;
}
