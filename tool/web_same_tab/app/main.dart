// The app under test for flows.spec.mjs: a web app that signs in and out in
// its own tab, and writes what it knows onto `<body>` for the test to read.
// tabs.spec.mjs opens it in several tabs, and session.spec.mjs uses its
// restore and refresh buttons.
// The root workspace resolves these imports; the packages are not dependencies
// of the workspace itself.
// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';
import 'dart:js_interop';

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:web/web.dart' as web;

Future<void> main() async {
  final body = web.document.body!;
  final response = await web.window.fetch('/config.json'.toJS).toDart;
  final config =
      jsonDecode((await response.text().toDart).toDart) as Map<String, dynamic>;
  final redirectUri = Uri.parse('${web.window.location.origin}/redirect.html');
  final manager = OidcUserManagerWeb.lazy(
    discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse(config['issuer'] as String),
    ),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'same-tab-app',
    ),
    store: const OidcWebStore(),
    settings: OidcUserManagerSettings(
      redirectUri: redirectUri,
      postLogoutRedirectUri: redirectUri,
      scope: ['openid', 'offline_access'],
      options: const OidcPlatformSpecificOptions(
        web: OidcPlatformSpecificOptions_Web(
          navigationMode:
              OidcPlatformSpecificOptions_Web_NavigationMode.samePage,
        ),
      ),
    ),
  );

  void showUser(OidcUser? user) {
    body.setAttribute('data-user', user?.claims.subject ?? '');
    body.setAttribute('data-access-token', user?.token.accessToken ?? '');
    if (user == null) body.setAttribute('data-had-nobody', 'true');
  }

  void showError(Object error) {
    body.setAttribute(
      'data-error',
      error is OidcException
          ? error.errorResponse?.error ?? error.message
          : error.toString(),
    );
  }

  // Listens before init(): the cache-first start checks the session after it.
  manager.events().listen((event) {
    if (event is OidcStoredSessionKeptEvent) {
      body.setAttribute('data-kept', event.reason.name);
    }
  });

  try {
    await manager.init();
    if (manager.failedRedirectSignIn case final failure?) {
      showError(failure.error);
    }
  } on Object catch (e) {
    showError(e);
  }
  showUser(manager.currentUser);
  manager.userChanges().listen(showUser);

  // The page the person was on, which the redirect page has to return to.
  Uri here() => Uri.parse(web.window.location.href);

  void onClick(String id, Future<void> Function() action) {
    (web.document.getElementById(id)! as web.HTMLButtonElement).onClick.listen((
      _,
    ) async {
      try {
        await action();
      } on Object catch (e) {
        showError(e);
      }
    });
  }

  onClick('login', () async {
    await manager.loginAuthorizationCodeFlow(originalUri: here());
  });
  onClick('logout', () => manager.logout(originalUri: here()));
  onClick('restore', () async {
    await manager.restoreSession();
  });
  onClick('refresh-twice', () async {
    final users = await Future.wait([
      manager.refreshToken(),
      manager.refreshToken(),
    ]);
    body.setAttribute(
      'data-refreshed',
      users.map((user) => user?.token.accessToken).join(' '),
    );
  });
  body.setAttribute('data-ready', 'true');
}
