import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/main.dart';

void main() {
  testWidgets('a signed-in user leaves /auth, a signed-out one comes back', (
    tester,
  ) async {
    String enc(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final user = await OidcUser.fromIdToken(
      token: OidcToken(
        creationTime: DateTime.now(),
        idToken: '${enc({'alg': 'none'})}.${enc({'sub': 'a'})}.',
      ),
    );
    await tester.pumpWidget(buildExampleApp(initialLocation: '/auth'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Auth page'), findsOneWidget);
    app_state.cachedAuthedUser.value = user;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Protected Area'), findsOneWidget);
    app_state.cachedAuthedUser.value = null;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Auth page'), findsOneWidget);
  });
}
