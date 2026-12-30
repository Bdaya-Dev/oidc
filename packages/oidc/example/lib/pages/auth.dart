// ignore_for_file: avoid_redundant_argument_values

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;

class AuthPage extends StatefulWidget {
  const AuthPage({super.key});

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final userNameController = TextEditingController();
  final passwordController = TextEditingController();

  OidcPlatformSpecificOptions_Web_NavigationMode webNavigationMode =
      OidcPlatformSpecificOptions_Web_NavigationMode.newPage;

  bool allowInsecureConnections = false;
  // The screenshot workflow sets this so iOS shows no consent alert.
  bool prefersEphemeral = const bool.fromEnvironment('OIDC_PREFERS_EPHEMERAL');

  OidcPlatformSpecificOptions _getOptions() {
    return OidcPlatformSpecificOptions(
      web: OidcPlatformSpecificOptions_Web(
        navigationMode: webNavigationMode,
        popupHeight: 800,
        popupWidth: 730,
      ),
      android: OidcNativeOptionsAndroid(
        allowInsecureConnections: allowInsecureConnections,
      ),
      ios: OidcNativeOptionsApple(
        prefersEphemeralWebBrowserSession: prefersEphemeral,
      ),
      macos: OidcNativeOptionsApple(
        prefersEphemeralWebBrowserSession: prefersEphemeral,
      ),
      windows: const OidcPlatformSpecificOptions_Native(),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app_state.currentManagerRx,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    //remember, you can only enter this route if there is no user.
    final manager = app_state.currentManagerRx.value;
    final currentRoute = GoRouterState.of(context);
    final originalUri =
        currentRoute.uri.queryParameters[OidcConstants_Store.originalUri];
    final parsedOriginalUri = originalUri == null
        ? null
        : Uri.tryParse(originalUri);
    return Scaffold(
      appBar: AppBar(title: const Text('Auth page')),
      body: Padding(
        padding: const EdgeInsets.all(8),
        child: ListView(
          children: [
            const Text('Resource owner grant'),
            TextField(
              controller: userNameController,
              decoration: const InputDecoration(labelText: 'username'),
            ),
            TextField(
              controller: passwordController,
              decoration: const InputDecoration(labelText: 'password'),
            ),
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  final result = await manager.loginPassword(
                    username: userNameController.text,
                    password: passwordController.text,
                  );

                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'loginPassword returned user id: ${result?.uid}',
                      ),
                    ),
                  );
                } catch (e) {
                  app_state.exampleLogger.severe(e.toString());
                  messenger.showSnackBar(
                    const SnackBar(content: Text('loginPassword failed!')),
                  );
                }
              },
              child: const Text('login with Resource owner grant'),
            ),
            const Divider(),
            if (kIsWeb) ...[
              Text(
                'Login Web Navigation Mode',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              DropdownButton<OidcPlatformSpecificOptions_Web_NavigationMode>(
                items: OidcPlatformSpecificOptions_Web_NavigationMode.values
                    .map((e) => DropdownMenuItem(value: e, child: Text(e.name)))
                    .toList(),
                value: webNavigationMode,
                onChanged: (value) {
                  if (value == null) {
                    return;
                  }
                  setState(() {
                    webNavigationMode = value;
                  });
                },
              ),
              const Divider(),
            ],
            ElevatedButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  final result = await manager.loginAuthorizationCodeFlow(
                    originalUri: parsedOriginalUri ?? Uri.parse('/'),
                    //store any arbitrary data, here we store the authorization
                    //start time.
                    extraStateData: DateTime.now().toIso8601String(),
                    options: _getOptions(),
                    //NOTE: you can pass more parameters here.
                  );
                  if (kIsWeb &&
                      webNavigationMode ==
                          OidcPlatformSpecificOptions_Web_NavigationMode
                              .samePage) {
                    //in samePage navigation, you can't know the result here.
                    return;
                  }
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'loginAuthorizationCodeFlow returned user id: ${result?.uid}',
                      ),
                    ),
                  );
                } catch (e) {
                  app_state.exampleLogger.severe(e.toString());
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'loginAuthorizationCodeFlow failed! ${e is OidcException ? e.message : ""}',
                      ),
                    ),
                  );
                }
              },
              child: const Text('Start Auth code flow'),
            ),
            const Divider(),
            ElevatedButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);

                final result = await manager.loginImplicitFlow(
                  responseType: OidcConstants_AuthorizationEndpoint_ResponseType
                      .idToken_Token,
                  originalUri: parsedOriginalUri ?? Uri.parse('/'),
                  //store any arbitrary data, here we store the authorization
                  //start time.
                  extraStateData: DateTime.now().toIso8601String(),
                );
                if (kIsWeb &&
                    webNavigationMode ==
                        OidcPlatformSpecificOptions_Web_NavigationMode
                            .samePage) {
                  //in samePage navigation, you can't know the result here.
                  return;
                }
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(
                      'loginImplicitFlow returned user id: ${result?.uid}',
                    ),
                  ),
                );
              },
              child: const Text('Start Implicit flow'),
            ),
          ],
        ),
      ),
    );
  }
}
