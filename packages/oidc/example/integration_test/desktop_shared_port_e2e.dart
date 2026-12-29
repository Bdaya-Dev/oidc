// ignore_for_file: avoid_print
//
// Desktop (linux/windows) loopback scenarios against the OpenID conformance
// suite: several managers sharing ONE fixed loopback redirect port.
//
// Kept apart from shared_e2e.dart on purpose: that file drives whole plans one
// module at a time, while these scenarios need two suite module instances live
// at once and a hand-driven "browser". Nothing here is used by the plan
// runner, and nothing in the plan runner is changed for it.
//
// The "browser" is this harness, not a system browser: the launcher GETs the
// authorization URL against the suite (which answers 302 -> redirect_uri) and
// then GETs that redirect on the loopback listener. That keeps the timing
// under the test's control (concurrent, delayed, or never delivered), which a
// real browser cannot offer, while the OP, the listener and the manager are
// all the real ones.

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:logging/logging.dart';
import 'package:oidc/oidc.dart';

import 'conformance/api.dart';
import 'helpers.dart';
import 'shared_e2e.dart' show applicationTypeForPlatform, oidcConformanceToken;

final Logger _log = Logger('oidc.conformance.desktop_shared_port');

/// The scenarios, one `patrolTest` each.
enum DesktopSharedPortScenario {
  /// Two managers on the same fixed port, signing in one after the other. Then
  /// the native code that brings the app back in front of the browser must
  /// answer.
  backToBack('two managers sharing one loopback port sign in back-to-back'),

  /// Two managers on the same fixed port, with both flows pending at once.
  concurrent('two managers sharing one loopback port sign in concurrently'),

  /// A flow that never got its redirect must not stop the next sign-in.
  retryAfterAbandoned(
    'a retry on the same loopback port succeeds after an abandoned flow',
  ),

  /// On port 0, where every flow has its own listener, a retry, a
  /// cancelInteraction() and a dispose() each end the manager's abandoned flow
  /// with null and close its listener.
  portZeroAbandoned(
    'on port 0 a retry, cancelInteraction() and dispose() end an abandoned '
    'flow and free its listener',
  );

  const DesktopSharedPortScenario(this.title);

  /// The test title.
  final String title;
}

/// The plan every scenario creates: the certified basic profile.
const desktopSharedPortPlanName = 'oidcc-client-basic-certification-test-plan';

/// The module each scenario instantiates: the plain happy path, which waits
/// for one authorization request and finishes after the userinfo call.
const desktopSharedPortModuleName = 'oidcc-client-test';

/// Whether the scenarios can run on the current platform with this build's
/// configuration.
///
/// [platformName] is `getPlatformName()`'s value. They need the loopback
/// listener (linux and windows always; macOS through the opt-in
/// `loopbackSystemBrowser` navigation mode, which these scenarios select) and a
/// conformance token to create plans with.
bool canRunDesktopSharedPort({
  required String platformName,
  required String token,
}) =>
    token.isNotEmpty &&
    (platformName == 'linux' ||
        platformName == 'windows' ||
        platformName == 'macos');

/// The one fixed loopback redirect URI the scenarios register with the suite
/// and the managers listen on. macOS needs it spelled out because its default
/// redirect is a private-use scheme, which the loopback mode cannot use.
Uri desktopSharedPortRedirectUri() => Uri.parse('http://localhost:22434');

/// Whether this CI shard runs the scenarios. They are shard-independent work,
/// so exactly one shard owns them: `rest`, or an unsharded run (`all`).
bool desktopSharedPortRunsInShard(String requestedShard) {
  final tags = requestedShard.split(',').map((s) => s.trim()).toSet();
  return tags.contains('all') || tags.contains('rest');
}

/// Builds a manager for [issuer] on the shared fixed loopback port.
///
/// A memory store keeps the managers from sharing persisted state, so each one
/// behaves as an independent app instance would.
OidcUserManager desktopSharedPortManager(
  String issuer, {
  required Uri redirectUri,
  required Future<bool> Function(Uri url) launchUrl,
  int flowTimeoutSeconds = 60,
}) {
  final native = OidcPlatformSpecificOptions_Native(
    flowTimeoutSeconds: flowTimeoutSeconds,
    launchUrl: launchUrl,
  );
  // macOS only takes the loopback path in this navigation mode.
  final apple = OidcNativeOptionsApple(
    navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
    flowTimeoutSeconds: flowTimeoutSeconds,
    launchUrl: launchUrl,
  );
  return OidcUserManager.lazy(
    discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse(issuer),
    ),
    clientCredentials: const OidcClientAuthentication.clientSecretBasic(
      clientId: 'my_client',
      clientSecret: 'my_client_secret',
    ),
    store: OidcMemoryStore(),
    settings: OidcUserManagerSettings(
      redirectUri: redirectUri,
      options: OidcPlatformSpecificOptions(
        linux: native,
        windows: native,
        macos: apple,
      ),
      scope: const [OidcConstants_Scopes.openid, OidcConstants_Scopes.profile],
    ),
  );
}

/// A "browser" for the loopback flow: returns at once like a launched browser,
/// then in the background follows the authorization request to the redirect
/// and delivers it to the loopback listener after [delay].
Future<bool> Function(Uri url) browserLauncher(
  Dio http, {
  Duration delay = Duration.zero,
}) => (url) async {
  unawaited(() async {
    try {
      final authz = await http.getUri<void>(
        url,
        options: Options(followRedirects: false, validateStatus: (_) => true),
      );
      final location = authz.headers.value('location');
      if (location == null) {
        _log.severe(
          'authorization request got ${authz.statusCode}, no redirect',
        );
        return;
      }
      await Future<void>.delayed(delay);
      // Straight to the loopback listener, as a browser would.
      await Dio().getUri<void>(
        url.resolve(location),
        options: Options(followRedirects: false, validateStatus: (_) => true),
      );
    } on Object catch (e, st) {
      _log.severe('browser stand-in failed', e, st);
    }
  }());
  return true;
};

/// A launcher that opens nothing: the user closed the browser tab.
Future<bool> abandonedBrowser(Uri url) async => true;

typedef _Prepared = ({String instanceId, String issuer});

/// Runs [scenario] against the live suite.
///
/// Creates its own plan and deletes it afterwards, so a failing scenario
/// cannot leave later ones attached to a half-used plan.
Future<void> runDesktopSharedPortScenario(
  DesktopSharedPortScenario scenario,
) async {
  final platform = getPlatformName();
  final redirectUri = desktopSharedPortRedirectUri();
  if (redirectUri.port == 0) {
    throw StateError(
      'the shared-port scenarios need a FIXED redirect port, got $redirectUri',
    );
  }
  final dio = Dio(
    BaseOptions(
      baseUrl: 'https://www.certification.openid.net/',
      headers: {
        'Authorization': 'Bearer $oidcConformanceToken',
        'Accept': 'application/json',
      },
    ),
  );
  final browser = Dio();

  final (path, body) = prepareTestPlanRequest(
    clientId: 'my_client',
    clientSecret: 'my_client_secret',
    planName: desktopSharedPortPlanName,
    description: 'package:oidc shared loopback port ($scenario) on $platform',
    redirectUri: redirectUri.toString(),
    requestType: 'plain_http_request',
    clientRegistration: 'static_client',
    applicationType: applicationTypeForPlatform(platform),
    postLogoutRedirectUri: redirectUri.toString(),
  );
  final plan = (await dio.post<Map<String, dynamic>>(path, data: body)).data!;
  final planId = plan['id'] as String;
  final managers = <OidcUserManager>[];
  final instanceIds = <String>[];
  try {
    final module = (plan['modules'] as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .firstWhere((m) => m['testModule'] == desktopSharedPortModuleName);
    final variant = module['variant'] as Map<String, dynamic>? ?? const {};

    Future<_Prepared> prepare() async {
      final instance = await createTestModuleInstance(
        dio: dio,
        planId: planId,
        moduleName: desktopSharedPortModuleName,
        clientAuthType:
            variant['client_auth_type'] as String? ?? 'client_secret_basic',
        responseType: variant['response_type'] as String? ?? 'code',
        responseMode: variant['response_mode'] as String? ?? 'default',
        variantFromPlan: moduleVariantComesFromPlan(desktopSharedPortPlanName),
      );
      final id = instance['id'] as String;
      instanceIds.add(id);
      await _waitForSetup(dio, id);
      return (instanceId: id, issuer: instance['url'] as String);
    }

    Future<OidcUserManager> managerFor(
      _Prepared p,
      Future<bool> Function(Uri) launcher, {
      int flowTimeoutSeconds = 60,
      Uri? redirectOverride,
    }) async {
      final m = desktopSharedPortManager(
        p.issuer,
        redirectUri: redirectOverride ?? redirectUri,
        launchUrl: launcher,
        flowTimeoutSeconds: flowTimeoutSeconds,
      );
      managers.add(m);
      await m.init();
      return m;
    }

    switch (scenario) {
      case DesktopSharedPortScenario.portZeroAbandoned:
        final p = await prepare();
        final launched = <Uri>[];
        final m = await managerFor(p, (url) async {
          launched.add(url);
          return true;
        }, redirectOverride: Uri.parse('http://localhost:0'));

        /// Starts a login whose browser never answers and returns the call
        /// plus the loopback port it listens on.
        Future<(Future<OidcUser?>, int)> startAbandoned() async {
          final seen = launched.length;
          final call = m.loginAuthorizationCodeFlow();
          unawaited(call.then<OidcUser?>((_) => null, onError: (_) => null));
          for (var i = 0; i < 100 && launched.length == seen; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          if (launched.length == seen) {
            throw StateError('the flow never launched its browser');
          }
          final port = Uri.parse(
            launched.last.queryParameters['redirect_uri']!,
          ).port;
          if (port == 0) {
            throw StateError('the loopback listener kept port 0');
          }
          return (call, port);
        }

        Future<void> expectEnded(
          Future<OidcUser?> call,
          int port,
          String how,
        ) async {
          final result = await call.timeout(const Duration(seconds: 10));
          if (result != null) {
            throw StateError('$how: the flow returned a user');
          }
          if (await _isListening(port)) {
            throw StateError('$how: the old listener on port $port is open');
          }
          print('[e2e-shared-port] port 0: $how ended the abandoned flow');
        }

        // 1. A retry from the same manager.
        final (first, firstPort) = await startAbandoned();
        final (second, secondPort) = await startAbandoned();
        await expectEnded(first, firstPort, 'a same-manager retry');
        // 2. cancelInteraction() on the retry.
        await m.cancelInteraction();
        await expectEnded(second, secondPort, 'cancelInteraction()');
        // 3. dispose() on a third attempt.
        final (third, thirdPort) = await startAbandoned();
        await m.dispose();
        await expectEnded(third, thirdPort, 'dispose()');
      case DesktopSharedPortScenario.backToBack:
        final a = await prepare();
        final b = await prepare();
        final ma = await managerFor(a, browserLauncher(browser));
        final mb = await managerFor(b, browserLauncher(browser));
        _expectUser(await ma.loginAuthorizationCodeFlow(), 'first manager');
        _expectUser(await mb.loginAuthorizationCodeFlow(), 'second manager');
        await _expectVerdict(dio, a.instanceId);
        await _expectVerdict(dio, b.instanceId);
        await _expectAppToFrontAnswers(platform);

      case DesktopSharedPortScenario.concurrent:
        final a = await prepare();
        final b = await prepare();
        // Opposite delays so the redirects arrive in the reverse of the order
        // the flows started: first-come-first-served routing would hand each
        // manager the other's response.
        final ma = await managerFor(
          a,
          browserLauncher(browser, delay: const Duration(seconds: 2)),
        );
        final mb = await managerFor(b, browserLauncher(browser));
        final results = await Future.wait([
          ma.loginAuthorizationCodeFlow(),
          mb.loginAuthorizationCodeFlow(),
        ]);
        _expectUser(results[0], 'first (slower) manager');
        _expectUser(results[1], 'second (faster) manager');
        await _expectVerdict(dio, a.instanceId);
        await _expectVerdict(dio, b.instanceId);

      case DesktopSharedPortScenario.retryAfterAbandoned:
        final abandoned = await prepare();
        final retry = await prepare();
        // Same manager, same port: first attempt's browser never delivers a
        // redirect and there is no timeout, so the flow stays pending.
        var attempt = 0;
        final live = browserLauncher(browser);
        final m = await managerFor(
          retry,
          (url) => ++attempt == 1 ? abandonedBrowser(url) : live(url),
        );
        // A second manager with its own abandoned flow on the same port.
        final other = await managerFor(abandoned, abandonedBrowser);
        final stale = other.loginAuthorizationCodeFlow();
        // Observe so a later timeout is not reported as unhandled.
        unawaited(stale.then<void>((_) {}, onError: (_) {}));
        final first = m.loginAuthorizationCodeFlow();
        unawaited(first.then<void>((_) {}, onError: (_) {}));
        await Future<void>.delayed(const Duration(seconds: 1));
        // The retry: this must neither wait for nor be confused by the two
        // pending flows, and, being the same manager, it supersedes its own
        // abandoned attempt: that call ends with null at once.
        _expectUser(
          await m.loginAuthorizationCodeFlow().timeout(
            const Duration(seconds: 50),
          ),
          'retry after an abandoned flow',
        );
        final firstResult = await first.timeout(const Duration(seconds: 5));
        if (firstResult != null) {
          throw StateError(
            'the abandoned attempt should end with null once the same '
            'manager retries, got $firstResult',
          );
        }
        // The other manager's flow is a different owner: the retry left it
        // alone, and only its own cancelInteraction() ends it.
        var staleDone = false;
        unawaited(stale.then<void>((_) => staleDone = true, onError: (_) {}));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (staleDone) {
          throw StateError('the retry cancelled another manager flow');
        }
        await other.cancelInteraction();
        final staleResult = await stale.timeout(const Duration(seconds: 5));
        if (staleResult != null) {
          throw StateError('cancelInteraction should end the flow with null');
        }
        await _expectVerdict(dio, retry.instanceId);
    }
  } finally {
    for (final m in managers) {
      try {
        await m.dispose();
      } on Object catch (e) {
        _log.warning('dispose failed: $e');
      }
    }
    for (final id in instanceIds) {
      try {
        await cancelTest(dio: dio, instanceId: id);
      } on Object catch (_) {}
    }
    try {
      await deletePlan(dio: dio, planId: planId);
    } on Object catch (e) {
      _log.warning('could not delete plan $planId: $e');
    }
  }
}

/// Calls the native code that brings the app to the front.
///
/// Every sign-in calls it too, but only logs when it fails. Here an error, a
/// missing answer or, on Linux and Windows, an app without a window ends the
/// scenario. It can't tell whether a user would see the window in front: the
/// desktop decides that and doesn't say.
Future<void> _expectAppToFrontAnswers(String platform) async {
  const limit = Duration(seconds: 10);
  if (platform == 'macos') {
    await OidcAppleHostApi().bringAppToFrontApple().timeout(limit);
  } else {
    final hasWindow = await MethodChannel(
      'com.bdayadev.oidc/$platform',
    ).invokeMethod<bool>('bringAppToFront').timeout(limit);
    if (hasWindow != true) {
      throw StateError('the native code on $platform found no app window');
    }
  }
  print('[e2e-shared-port] the native code was asked to show the app');
}

Future<bool> _isListening(int port) async {
  try {
    final s = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 1),
    );
    s.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

void _expectUser(OidcUser? user, String who) {
  if (user == null) {
    throw StateError('$who did not get a user back from the loopback flow');
  }
  print('[e2e-shared-port] $who signed in');
}

Future<void> _expectVerdict(Dio dio, String instanceId) async {
  final verdict = await pollConformanceModuleVerdict(
    dio: dio,
    instanceId: instanceId,
  );
  final status = verdict['status'] as String?;
  final result = verdict['result'] as String?;
  print('[e2e-shared-port] $instanceId status=$status result=$result');
  if (!isTerminalConformanceStatus(status) ||
      !isAcceptableConformanceResult(result)) {
    throw StateError(
      'suite verdict for $instanceId was status=$status result=$result',
    );
  }
}

Future<void> _waitForSetup(Dio dio, String instanceId) async {
  await for (final logs
      in monitorTestLogs(dio: dio, instanceId: instanceId).timeout(
        const Duration(minutes: 2),
        onTimeout: (sink) => sink.addError(
          TimeoutException('$instanceId: no "Setup Done" within 2 minutes'),
        ),
      )) {
    if (logs.any((l) => l['msg'] == 'Setup Done')) {
      return;
    }
  }
}
