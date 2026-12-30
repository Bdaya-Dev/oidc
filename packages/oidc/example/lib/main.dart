import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/failed_sign_in_notice.dart';
import 'package:oidc_example/pages/add_manager_dialog.dart';
import 'package:oidc_example/pages/auth.dart';
import 'package:oidc_example/pages/home.dart';
import 'package:oidc_example/pages/managers_page.dart';
import 'package:oidc_example/pages/secret_page.dart';

// you must run this app with --web-port 22433
void main() {
  usePathUrlStrategy();
  Logger.root.level = Level.ALL;
  if (!app_state.kIsCI) {
    Logger.root.onRecord.listen((record) {
      debugPrint('${record.level.name}: ${record.time}: ${record.message}');
    });
  }

  runApp(buildExampleApp());
}

/// The whole example app, so a test harness that has already started the
/// engine (Patrol on the desktop backends) can pump it without calling
/// [runApp] a second time.
///
/// [initialLocation] and [extraRoutes] are for the screenshot entry point
/// (screenshot_app.dart); the example itself passes neither.
Widget buildExampleApp({
  String? initialLocation,
  List<RouteBase> extraRoutes = const [],
}) {
  return MaterialApp.router(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true),
    scrollBehavior: const MaterialScrollBehavior().copyWith(
      dragDevices: {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      },
    ),
    routerConfig: GoRouter(
      initialLocation: initialLocation,
      // Runs the redirects again when somebody signs in or out.
      refreshListenable: app_state.cachedAuthedUser,
      routes: [
        ShellRoute(
          builder: (context, state, child) => ListenableBuilder(
            listenable: Listenable.merge([
              app_state.currentManagerRx,
              app_state.managersRx,
            ]),
            builder: (context, _) {
              final selectedManager = app_state.currentManagerRx.value;
              return FutureBuilder<void>(
                future: selectedManager.init(),
                builder: (context, asyncSnapshot) {
                  return Scaffold(
                    appBar: AppBar(
                      title: const Text('OIDC Example App'),
                      actions: [
                        if (asyncSnapshot.connectionState ==
                            ConnectionState.waiting)
                          const CircularProgressIndicator(),
                      ],
                    ),
                    drawer: Drawer(
                      child: ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          DrawerHeader(
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            child: const Text(
                              'OIDC Example',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                              ),
                            ),
                          ),
                          const Divider(),
                          const Padding(
                            padding: EdgeInsets.all(8),
                            child: Text(
                              'Select the manager',
                              style: TextStyle(fontSize: 16),
                            ),
                          ),
                          for (final manager in app_state.managersRx.value) ...[
                            ListTile(
                              selected: manager == selectedManager,
                              leading: const Icon(Icons.account_circle),
                              title: Text(manager.id ?? '<No Id>'),
                              onTap: () {
                                app_state.currentManagerRx.value = manager;
                              },
                            ),
                          ],
                          ListTile(
                            leading: const Icon(Icons.add),
                            title: const Text('Add a new manager'),
                            onTap: () async {
                              // This will add a new manager.
                              // Show the dialog
                              final newManager =
                                  await showDialog<OidcUserManager>(
                                    context: context,
                                    builder: (context) {
                                      return const AddManagerDialog();
                                    },
                                  );
                              if (newManager == null) {
                                return;
                              }
                              app_state.managersRx.value = [
                                ...app_state.managersRx.value,
                                newManager,
                              ];
                              app_state.currentManagerRx.value = newManager;
                            },
                          ),
                          const Divider(),
                          ListTile(
                            leading: const Icon(Icons.home),
                            title: const Text('Home'),
                            onTap: () {
                              context.go('/');
                              Navigator.pop(context);
                            },
                          ),
                          ListTile(
                            leading: const Icon(Icons.lock),
                            title: const Text('Secret Page'),
                            onTap: () {
                              context.go('/secret-route');
                              Navigator.pop(context);
                            },
                          ),
                          ListTile(
                            leading: const Icon(Icons.groups),
                            title: const Text('Multiple managers'),
                            onTap: () {
                              context.go('/managers');
                              Navigator.pop(context);
                            },
                          ),
                          ListTile(
                            leading: const Icon(Icons.login),
                            title: const Text('Login'),
                            onTap: () {
                              context.go('/auth');
                              Navigator.pop(context);
                            },
                          ),
                        ],
                      ),
                    ),
                    body: asyncSnapshot.connectionState == ConnectionState.done
                        ? Column(
                            children: [
                              FailedSignInNotice(manager: selectedManager),
                              Expanded(child: child),
                            ],
                          )
                        : null,
                  );
                },
              );
            },
          ),
          routes: [
            ...extraRoutes,
            GoRoute(path: '/', builder: (context, state) => const HomePage()),
            GoRoute(
              path: '/managers',
              builder: (context, state) => const ManagersPage(),
            ),
            GoRoute(
              path: '/secret-route',
              redirect: (context, state) {
                final user = app_state.cachedAuthedUser.value;

                if (user == null) {
                  return Uri(
                    path: '/auth',
                    queryParameters: {
                      // Note that this requires usePathUrlStrategy(); from `package:flutter_web_plugins/url_strategy.dart`
                      OidcConstants_Store.originalUri: state.uri.toString(),
                    },
                  ).toString();
                }
                return null;
              },
              builder: (context, state) => const SecretPage(),
            ),
            GoRoute(
              path: '/auth',
              redirect: (context, state) {
                //
                final user = app_state.cachedAuthedUser.value;
                if (user != null) {
                  final originalUri = state
                      .uri
                      .queryParameters[OidcConstants_Store.originalUri];
                  if (originalUri != null) {
                    return originalUri;
                  }
                  return '/secret-route';
                }
                return null;
              },
              builder: (context, state) => const AuthPage(),
            ),
          ],
        ),
      ],
    ),
    builder: (context, child) {
      /// A platform-agnostic way to initialize
      /// the app state before displaying the routes.
      return FutureBuilder(
        future: app_state.initApp(),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator.adaptive());
          }
          if (snapshot.hasError) {
            return Center(child: Text(snapshot.error.toString()));
          }
          return child!;
        },
      );
    },
  );
}
