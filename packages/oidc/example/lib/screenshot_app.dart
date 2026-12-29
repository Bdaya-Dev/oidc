// The entry point of the screenshot workflow: the example app, opened on a
// sign-in screen with one button that starts the authorization code flow. The
// normal example (main.dart) has no way to reach it.
//
//   flutter build web -t lib/screenshot_app.dart
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/main.dart' show buildExampleApp;

const _path = '/screenshot-sign-in';

void main() {
  usePathUrlStrategy();
  runApp(buildScreenshotApp());
}

/// The example app with the screenshot sign-in screen as its first page.
Widget buildScreenshotApp() {
  return buildExampleApp(
    initialLocation: _path,
    extraRoutes: [
      GoRoute(
        path: _path,
        // The same step /auth takes once somebody is signed in.
        redirect: (context, state) =>
            app_state.cachedAuthedUser.of(context) == null
            ? null
            : '/secret-route',
        builder: (context, state) => const _SignInScreen(),
      ),
    ],
  );
}

class _SignInScreen extends StatelessWidget {
  const _SignInScreen();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FilledButton.icon(
        onPressed: () async {
          // The screenshot workflow sets this on iOS: an ephemeral session
          // shows no consent alert, which nothing in the test would tap.
          const ephemeral = bool.fromEnvironment('OIDC_PREFERS_EPHEMERAL');
          await app_state.currentManagerRx.$.loginAuthorizationCodeFlow(
            options: const OidcPlatformSpecificOptions(
              ios: OidcNativeOptionsApple(
                prefersEphemeralWebBrowserSession: ephemeral,
              ),
            ),
          );
        },
        icon: const Icon(Icons.login),
        label: const Text('Sign in'),
      ),
    );
  }
}
