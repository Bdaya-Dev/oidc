// Takes the screenshots for pub.dev and the READMEs. Not part of the regular
// CI: only the screenshots workflow runs it, against the throwaway provider in
// tool/screenshot_idp.dart (OIDC_ISSUER points at it).
//
// The test signs in through the real example app and, at each step, asks the
// provider to run the host-side capture command (GET <issuer>/capture/<name>),
// because only the host can photograph the browser sheet the app opens.
// The provider also captures its own page ("provider-page") while the browser
// is on it.
import 'dart:io';

import 'package:oidc_example/main.dart' show buildExampleApp;
import 'package:patrol_plus/patrol.dart';

const _issuer = String.fromEnvironment('OIDC_ISSUER');

Future<void> _capture(PatrolIntegrationTester $, String name) async {
  // Let the frame the shot should contain land before the host looks at it.
  await $.pump(const Duration(milliseconds: 800));
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse('$_issuer/capture/$name'));
    final response = await request.close();
    await response.drain<void>();
    if (response.statusCode != 200) {
      throw StateError('capture "$name" failed: ${response.statusCode}');
    }
  } finally {
    client.close();
  }
}

void main() {
  // Every other Patrol run picks this file up too (they run the whole
  // directory). It only means something with a screenshot provider behind
  // OIDC_ISSUER, so without one it is skipped.
  patrolTest('sign-in screenshots', skip: _issuer.isEmpty, ($) async {
    await $.pumpWidgetAndSettle(buildExampleApp());

    await $('Go to Auth Page').tap();
    await $('Start Auth code flow').waitUntilVisible();
    await _capture($, 'sign-in');

    // The browser takes over; the provider captures its own page, signs the
    // demo user in on a timer, and the redirect brings the app back here.
    await $('Start Auth code flow').tap(settlePolicy: SettlePolicy.noSettle);
    await $(
      'Protected Area',
    ).waitUntilVisible(timeout: const Duration(seconds: 120));
    await $.pump(const Duration(seconds: 2));
    await _capture($, 'signed-in');
  });
}
