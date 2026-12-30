// ignore_for_file: avoid_print
//
// Harness-agnostic OIDC e2e logic, shared by both runners:
//   * `integration_test` (testWidgets) — used by the linux/windows CI jobs
//   * Patrol (patrolTest)               — used by android/iOS/macOS/web
//
// The ONLY coupling to the test harness is a `pumpAndSettle` callback, so the
// exact same conformance flow runs everywhere.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;

import 'conformance/api.dart';
import 'conformance/http_client.dart';
import 'conformance/manager.dart';
import 'conformance/sign_in_timing.dart';
import 'conformance/webfinger.dart';
import 'e2e_events/recorder.dart';
import 'helpers.dart';

/// A harness-agnostic "launch the example app (and settle)" hook. Each runner
/// provides its own: integration_test runs the app's `main()`; Patrol pumps a
/// widget via the PatrolTester instead, to avoid double-initializing the
/// Flutter engine (Patrol already bootstraps the app via `$dartRunMain`).
typedef LaunchApp = Future<void> Function();

const String oidcConformanceToken = String.fromEnvironment(
  'OIDC_CONFORMANCE_TOKEN',
);

final Logger _testLogger = Logger('oidc.conformance');

/// Test-only: the module whose first attempt is made to stall (see its use in
/// [runOidcConformanceTest]). Empty, the default, disables it.
const String conformanceForceStallModule = String.fromEnvironment(
  'CONFORMANCE_FORCE_STALL_MODULE',
);

/// The forced stall happens once per process, not once per matching module
/// variant.
bool _forcedStallUsed = false;

/// How many module attempts this process discarded and ran again
/// ([conformanceRerunReason]). Printed per plan, so a rerun is
/// never silent.
int conformanceRerunCount = 0;

/// The Config RP module whose correct outcome is `init()` throwing: the RP
/// must stop after fetching a discovery document with the wrong `issuer`.
const discoveryIssuerMismatchModule =
    'oidcc-client-test-discovery-issuer-mismatch';

/// Whether [planName] is one of the four logout profiles.
///
/// Matched on substring rather than an enumerated list: the logout plans also
/// ship `-rp-hybrid` and `-rp-implicit` variants that are not wired yet, and a
/// list would silently drive those as login-only when they are added -- the
/// same failure this predicate exists to remove.
bool isLogoutConformancePlan(String planName) =>
    planName.contains('-logout-') || planName.contains('-session-management-');

// There is deliberately no fragment gate any more. A fragment never reaches a
// server, so a bare loopback listener could not observe one and linux/windows
// skipped the hybrid and implicit plans. oidc_loopback_listener 1.1.0 serves a
// relay page that promotes `location.hash` into the query string -- the trick
// CLI OAuth tools use -- and oidc_desktop 1.1.0 turns it on exactly when the
// flow's response mode calls for it (responseArrivesInFragment). Every
// platform can now receive a fragment response, and a universally-true gate is
// dead code.

/// Whether [planName] is the third-party-initiated login profile.
///
/// In that flow the OP starts the login by sending the user's browser to the
/// RP's `initiate_login_uri` (OIDC Core §4). That is a front-channel redirect,
/// so nothing has to be reachable from the internet. This example app has no
/// route or deep link that receives it and starts a login, so the module waits
/// for a login that never begins. It is a coverage gap in this harness, not a
/// reachability limit.
///
/// Observed on linux at de71aa7: the plan created 1 module and the job log
/// simply ends there, with `dynamic` and `config` never reaching the runner --
/// this module consumed the remaining job budget. Everything before it passed
/// or skipped correctly.
bool isThirdPartyInitPlan(String planName) =>
    planName.contains('3rd-party-init');

/// Whether [planName] requires the RP to HOST a request object the suite
/// fetches, rather than to send one.
///
/// The Dynamic plan pins `request_type=request_uri` at plan level for every one
/// of its modules (`OIDCCClientDynamicTestPlan.java:41`), and the suite resolves
/// it by fetching:
///
///   callAndStopOnFailure(FetchRequestUriAndExtractRequestObject.class,
///                        "OIDCC-6.2")   -- AbstractOIDCCClientTest.java:1019
///
/// `ClientRequestType` has exactly three values -- `plain_http_request`,
/// `request_object`, `request_uri` -- and none is PAR, so pushing a signed
/// request object through the PAR endpoint does not satisfy it either. The RP
/// must serve the object at an https URL the suite can reach, and a CI runner
/// behind NAT cannot. That is the same inbound-reachability wall as
/// [isBackChannelLogoutPlan], not a missing library feature: request objects
/// BY VALUE are implemented (`oidc_core/lib/src/jar/`).
///
/// This gate is about the harness, not the library. `package:oidc` supports
/// dynamic client registration -- the other half of this profile -- and it is
/// exercised by the oidc_core suite.
bool planNeedsHostedRequestUri(String planName) =>
    planName == 'oidcc-client-dynamic-certification-test-plan';

/// Whether [planName] is the Back-Channel Logout profile.
///
/// Back-Channel Logout is the one logout profile with no browser in the loop:
/// the OP POSTs a logout token DIRECTLY to the RP's `backchannel_logout_uri`
/// (OpenID Connect Back-Channel Logout 1.0 section 2.5). That makes it the only
/// profile here whose transport runs inbound, from the public internet to the
/// RP.
///
/// A CI runner's RP listens on loopback behind NAT, so certification.openid.net
/// cannot reach it, and no `backchannel_logout_uri` value fixes that -- the URI
/// is missing from the plan request because there is no reachable value to put
/// there, not the other way round. On linux all eight of its modules therefore
/// ended in "The end session flow timed out after 30 seconds", while the plan
/// still reported success because the aggregate counted logins only.
///
/// Running it would need a publicly reachable tunnel to the runner. Until then
/// this is stated rather than scored.
bool isBackChannelLogoutPlan(String planName) =>
    planName.contains('back-channel-logout');

/// Whether the suite can compute a `session_state` for [redirectUri].
///
/// OpenID Connect Session Management derives `session_state` from the Client's
/// ORIGIN, and the suite builds that origin as `scheme://host` taken from
/// `redirect_uri` (`GenerateSessionState.java`, `getOrigin`). Every logout plan
/// inherits that condition through
/// `AbstractOIDCCClientLogoutTest.validateAuthorizationEndpointRequestParameters`,
/// so it runs on the AUTHORIZATION request, before any redirect is issued.
///
/// A private-use URI scheme in the RFC 8252 section 7.1 form
/// (`com.example.app:/oauth2redirect`, "only a single slash ('/') appears
/// after the scheme component") has no authority, so `URI.getHost()` returns
/// null and the suite throws an NPE it does not catch (its handler covers only
/// `URISyntaxException`). The module then never redirects, and the client
/// waits out `flowTimeoutSeconds`.
///
/// So the runs that need `session_state` ([planNeedsSessionState] and the
/// lifecycle suite) register the same scheme WITH an authority on android,
/// ios and macOS: `getPlatformRedirectUri(needsSessionState: true)`. The app
/// registers, and ASWebAuthenticationSession and Custom Tabs match, the
/// scheme only, so the library path is the same for both forms. Every login
/// plan keeps the RFC 8252 form, which stays the recommendation for real
/// apps. This check remains as the guard for a platform that still has no
/// host.
bool canGenerateSessionState(Uri redirectUri) => redirectUri.host.isNotEmpty;

/// Whether [planName]'s modules compute `session_state` on the authorization
/// request (see [canGenerateSessionState]): every logout-family plan.
bool planNeedsSessionState(String planName) =>
    isLogoutConformancePlan(planName);

/// Whether [planName] is the Front-Channel Logout profile.
bool isFrontChannelLogoutPlan(String planName) =>
    planName.contains('front-channel-logout');

/// Whether package:oidc handles Front-Channel Logout on [platform] (a
/// `getPlatformName()` value): only on the web.
///
/// OpenID Connect Front-Channel Logout 1.0 section 2: the OP renders the RP's
/// `frontchannel_logout_uri` in an iframe during logout, so the RP can clear
/// the session it keeps in that browser. On the web, `redirect.html` is that
/// page and the manager acts on the request. Every other platform's
/// `listenToFrontChannelLogoutRequests` returns an empty stream
/// (oidc_android, oidc_darwin, oidc_desktop): a native app keeps its session
/// in the app, not in the browser, and serves no page the OP could load. The
/// docs say so too (oidc-usage.md, oidc-session-management.md).
///
/// The suite cannot tell either: its front-channel modules end in REVIEW,
/// because an iframe's `onload` fires even when the page failed to load
/// (`AbstractOIDCCClientLogoutTest.handleFrontChannelLogoutCallbackHandler`).
/// On desktop that verdict came back with nothing listening on the
/// registered URI, so it proves nothing there.
bool platformSupportsFrontChannelLogout(String platform) => platform == 'Web';

/// Whether [planName] is an OpenID Connect Session Management RP profile
/// (`oidcc-client-rp-session-management-rp-basic`, plus the not-yet-wired
/// `-rp-hybrid`/`-rp-implicit` variants, matched the same way
/// [isLogoutConformancePlan] matches its own substring family).
bool isSessionManagementConformancePlan(String planName) =>
    planName.contains('-session-management-');

/// Whether this platform can satisfy OpenID Connect Session Management's
/// RP-side session-status check: hosting `check_session_iframe` in a frame
/// the RP controls, posting `"$clientId $sessionState"` into it, and reading
/// back the OP's postMessage result.
///
/// This is `true` ONLY on web (`package:oidc`'s decision, made and verified
/// with the user, oidc#467): two independent reasons, either one sufficient
/// on its own, rule out every other platform:
///
/// * RFC 8252 section 8.12 requires native apps to perform the authorization
///   request in an external user-agent (the system browser), explicitly
///   forbidding an embedded WebView for login. So on android/ios/macos/
///   linux/windows, package:oidc's login flow never runs inside any
///   app-controlled browser surface at all -- there is no WebView around,
///   embedded or otherwise, for the app to host a frame in.
/// * Even granting an embedded WebView purely for session monitoring (a
///   SEPARATE browser surface from the one that performed login), OpenID
///   Connect Session Management 1.0 section 3.2 computes `check_session_iframe`'s
///   answer from the OP SESSION COOKIE held by whichever user-agent is
///   loading it. That cookie lives in the EXTERNAL user-agent the §8.12 login
///   happened in (the system browser), not in any separate surface the app
///   might create -- a second, app-controlled WebView would carry no OP
///   session cookie and could only ever answer "changed"/"error", which is
///   not a meaningful session check, it is a permanently-broken one.
///
/// `monitorSessionStatus` reflects exactly this split today:
/// `oidc_web_core`'s implementation does the real iframe + postMessage dance
/// (the web page IS the browser the login ran in, so the cookie is right
/// there); `oidc_desktop`/`oidc_android`/`oidc_darwin` each return
/// `Stream.empty()`, tested explicitly in their own `library_surface_test.dart`
/// files. See `packages/oidc/README.md`'s Session Management section for the
/// native-platform alternatives (`OidcTokenRefreshFailedEvent`,
/// `OidcUserInfoFailedEvent`, back-channel logout, OpenID Connect Native SSO).
bool get supportsSessionManagement => kIsWeb;

/// The OIDC Registration 1.0 section 2 `application_type` this platform's RP
/// truthfully is.
///
/// The suite defaults an omitted value to `web`, and a web client "using the
/// OAuth Implicit Grant Type MUST only register URLs using the https scheme as
/// redirect_uris; they MUST NOT use localhost as the hostname" -- which is how
/// the first live run of the hybrid and implicit plans on linux produced 36
/// suite-side rejections of the loopback redirect before any browser was
/// involved.
///
/// Every non-web platform here is a native client, and the same section
/// sanctions exactly their redirect shapes: "Native Clients MUST only register
/// redirect_uris using custom URI schemes or loopback URLs using the http
/// scheme; loopback URLs use localhost or the IP loopback literals". Declaring
/// `native` is not a workaround for the check; it is the metadata that was
/// always true and simply never sent.
String applicationTypeForPlatform(String platform) =>
    platform.toLowerCase() == 'web' ? 'web' : 'native';

/// Whether [planName] uses `response_mode=form_post`.
bool isFormPostConformancePlan(String planName) =>
    planName.contains('-formpost-');

/// Whether an authorization response can be delivered as a form POST to
/// [redirectUri] on [platform].
///
/// `response_mode=form_post` has the browser deliver the response as an HTTP
/// POST body to the redirect URI. Per transport:
///   * loopback (linux/windows) -- YES since oidc_loopback_listener 1.1.0,
///     which reads an application/x-www-form-urlencoded body and folds it into
///     the returned Uri's query parameters. Earlier versions answered 405 to
///     every non-GET, and an earlier version of this predicate returned false
///     everywhere because of it.
///   * custom scheme (iOS/macOS/Android) -- NO: not an HTTP endpoint at all,
///     so no browser can POST to it. Caught by the scheme check.
///   * web -- NO: redirect.html reads location.hash/search in JS, and a page
///     script has no access to the request body that delivered it. This is why
///     [platform] is a parameter: the web page and the desktop listener are
///     both http(s), so the URI alone cannot tell them apart.
///
/// The predicate stays a real capability statement rather than
/// `scheme == http`: that earlier shortcut ran the formpost plans into the
/// listener's 405, burned flowTimeoutSeconds per module, and reported an
/// Android-specific failure message on Linux.
bool canReceiveFormPost(Uri redirectUri, String platform) {
  if (platform.toLowerCase() == 'web') {
    return false;
  }
  return redirectUri.isScheme('http') || redirectUri.isScheme('https');
}

bool _planIdsLogged = false;

/// Logs every RP plan id the suite actually publishes, once per run.
///
/// Plan ids have been the single biggest source of wasted CI round trips here:
/// a wrong one is an HTTP 400 at creation, and the logout profiles could not be
/// wired at all because their ids were never found in any public document --
/// openid.net names the four logout PROFILES but not their plan ids, and the
/// only concrete name findable elsewhere turned out to be an OP-side plan.
///
/// Guessing was refused, and that was right; but "unverifiable" was wrong. The
/// suite will simply list them, and CI holds the token that makes it answer.
/// Read the ids out of the CI log rather than searching for them again.
Future<void> _logAvailableClientPlanIds(Dio dio) async {
  if (_planIdsLogged) {
    return;
  }
  _planIdsLogged = true;
  try {
    final resp = await dio.get<List<dynamic>>('api/plan/available');
    final names =
        (resp.data ?? [])
            .whereType<Map<String, dynamic>>()
            .map((e) => e['planName'] as String?)
            .whereType<String>()
            .where((e) => e.contains('client'))
            .toList()
          ..sort();
    _testLogger.info('Available RP plan ids (${names.length}):');
    for (final name in names) {
      _testLogger.info('  PLAN_ID $name');
    }
  } on Object catch (e) {
    // Never fail a conformance run over a diagnostic.
    _testLogger.warning('Could not list available plans: $e');
  }
}

bool _loggingConfigured = false;

/// Configures hierarchical logging once, printing every record.
void ensureLoggingConfigured() {
  if (_loggingConfigured) {
    return;
  }
  hierarchicalLoggingEnabled = true;
  Logger.root.level = Level.ALL;
  Logger.root.onRecord.listen((record) {
    final buffer = StringBuffer()
      ..write('[${record.time.toIso8601String()}]')
      ..write('[${record.level.name}]')
      ..write('[${record.loggerName}] ')
      ..write(record.message);
    if (record.error != null) {
      buffer
        ..write(' | error: ')
        ..write(record.error);
    }
    if (record.stackTrace != null) {
      buffer.write('\n${record.stackTrace}');
    }
    print(buffer);
  });
  _loggingConfigured = true;
}

/// Describes a token by shape, never by value.
///
/// Every record reaches stdout via the root listener above and is archived with
/// the conformance logs; both are public artifacts, so bearer material must not
/// appear in either. The shape is what the assertion cares about anyway.
String _describeToken(OidcToken token) {
  final present = [
    if (token.accessToken != null) 'access',
    if (token.idToken != null) 'id',
    if (token.refreshToken != null) 'refresh',
  ];
  return 'tokens=[${present.join(', ')}] type=${token.tokenType} '
      'expiresIn=${token.expiresIn?.inSeconds}s '
      'scope=${token.scope?.join(' ')}';
}

/// Appends a failure line to [moduleFailures] when [verdict] (from
/// [pollConformanceModuleVerdict]) is not one this harness accepts for
/// [moduleName], and always logs what the suite reported.
///
/// [authDescription] is purely descriptive context for the log/failure
/// message (what the CLIENT observed -- logged in, no user, or not driven at
/// all for the discovery-only module) and plays no part in the verdict: the
/// decision is the suite's own `result`, not what package:oidc returned.
///
/// A rejected verdict also carries [describeSuiteLogForFailure]'s digest of
/// the module's suite log, fetched from [dio] only on that path: the failure
/// line is the one piece of output every platform's job log shows (iOS shows
/// nothing else), and "WAITING, no user" alone cannot say whether the suite
/// ever received the authorization request.
Future<void> _recordModuleVerdict({
  required Dio dio,
  required String planName,
  required String instanceId,
  required List<String> moduleFailures,
  required Logger logger,
  required String moduleName,
  required Map<String, dynamic> verdict,
  required String authDescription,
  int? clientLoginStartedAtMs,
}) async {
  final status = verdict['status'] as String?;
  final result = verdict['result'] as String?;
  // Set only when every poll inside pollConformanceModuleVerdict exhausted its
  // retries (or hit a non-transient error) -- see _pollSummaryTolerant in
  // api.dart. Surfaced here, not swallowed, so a transient-poll-induced
  // non-terminal status is distinguishable from a module that is genuinely
  // stuck.
  final pollError = verdict['pollError'] as String?;
  logger.info(
    'Suite verdict for $moduleName: status=$status result=$result '
    '(client: $authDescription)'
    '${pollError == null ? '' : ', last poll error: $pollError'}.',
  );
  final terminal = isTerminalConformanceStatus(status);
  final accepted = terminal && isAcceptableConformanceResult(result);
  e2eEvents().emit('module_verdict', {
    'plan': planName,
    'module': moduleName,
    'instance_id': instanceId,
    'status': status,
    'result': result,
    'accepted': accepted,
    'client': authDescription,
    'poll_error': pollError,
  });
  if (accepted) {
    return;
  }
  final suiteLog = describeSuiteLogForFailure(
    await fetchTestLogs(dio: dio, instanceId: instanceId),
    clientLoginStartedAtMs: clientLoginStartedAtMs,
  );
  if (!terminal) {
    moduleFailures.add(
      '$moduleName: suite status never reached FINISHED/INTERRUPTED within '
      'the poll timeout (last status=$status, result=$result; client: '
      '$authDescription)'
      '${pollError == null ? '' : ' -- the last poll of it failed: $pollError'}'
      '. $suiteLog',
    );
  } else {
    moduleFailures.add(
      '$moduleName: suite result was $result (status=$status; client: '
      '$authDescription). Acceptable results are PASSED, WARNING, REVIEW, '
      'SKIPPED. $suiteLog',
    );
  }
}

/// A short label for a native browser-layer event, for a failure line.
String describeNativeBrowserEvent(OidcNativeBrowserEvent event) =>
    switch (event) {
      OidcBrowserOpeningEvent() => 'opening',
      OidcBrowserOpenedEvent() => 'opened',
      OidcBrowserRedirectReceivedEvent() => 'redirectReceived',
      OidcBrowserFlowCancelledEvent() => 'cancelled',
      // flowTimeoutSeconds expiry on darwin/android arrives as a failed event
      // whose raw code is TIMEOUT (and the login throws
      // OidcFlowTimeoutException).
      final OidcBrowserFlowFailedEvent e =>
        'failed(${e.error.kind.name}: ${e.error.message})',
      OidcBrowserNativeWarningEvent() => 'warning',
    };

/// The hosted OpenID conformance suite.
const conformanceBaseUrl = 'https://www.certification.openid.net/';

/// How long the suite-log read for the sign_in_timing records may take.
const _signInTimingLogRead = Duration(seconds: 20);

/// A [Dio] for the conformance suite's REST API, authenticated with
/// [oidcConformanceToken] (and routed through the CORS proxy on web).
Dio createConformanceDio() {
  const baseUrl = conformanceBaseUrl;

  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl,
      headers: {
        'Authorization': 'Bearer $oidcConformanceToken',
        'Accept': 'application/json',
      },
    ),
  );
  if (kIsWeb) {
    // The suite sends no CORS headers, so a browser has to go through a
    // CORS-proxying Cloudflare Worker instead of calling it directly. That
    // worker's calling convention is a single query parameter:
    // `.../corsproxy/?apiurl=<the FULL target URL, own path and query
    // included, percent-encoded as one value>`.
    //
    // This used to be done by baking a half-finished `apiurl=<bare origin>`
    // into [BaseOptions.baseUrl] and relying on dio's `RequestOptions.uri`
    // getter -- a plain `baseUrl + path` STRING CONCATENATION, not URI
    // resolution (see package:dio's `lib/src/options.dart`) -- to extend
    // that value as each call's `path` was appended. That only produces a
    // correct `apiurl` for a `path` with no leading `/` and no query string
    // of its own: a leading `/` lands right after the baseUrl's already
    // percent-encoded trailing slash (`%2F`) and decodes to a literal
    // double slash, and an embedded `?`/`&` -- which every endpoint that
    // takes its own query parameters has, being built via
    // `Uri(path: ..., queryParameters: {...})` -- breaks OUT of the
    // `apiurl` value and starts new top-level query parameters on the
    // proxy request that the worker has no use for and drops.
    //
    // `POST api/plan` (`conformance/api.dart`'s `prepareTestPlanRequest`)
    // hit both: its path has a leading `/` AND its own `planName`/`variant`
    // query, so the worker actually proxied to
    // `https://www.certification.openid.net//api/plan?planName=...` with
    // `variant` silently dropped. The suite's router does not recognize
    // that double-slash path as the authenticated REST endpoint and falls
    // back to its default web handling: a 302 to `login.html`, which the
    // browser refuses to follow cross-origin (`net::ERR_FAILED`), surfacing
    // here as "Creating the plan test plan failed with status null".
    // `api/server`, `api/currentuser` and `api/plan/available` all pass a
    // bare relative path with no leading slash and no query of its own, so
    // the same string concatenation happens to land on the right value --
    // which is exactly why only plan *creation* was failing.
    //
    // Fixed by not pre-baking `apiurl` at all: let dio resolve this
    // request's OWN baseUrl+path+queryParameters first -- against the
    // suite's bare origin, which carries no dangling query, that
    // composition is correct for any path, leading slash or embedded query
    // or not -- then wrap the single resulting absolute URL as the proxy's
    // `apiurl` value via [Uri.replace], which percent-encodes it correctly
    // regardless of what it contains.
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          // A retried request (ConformanceRetryInterceptor re-fetches the
          // already rewritten options) must not be wrapped a second time.
          if (options.extra['e2eProxied'] == true) {
            return handler.next(options);
          }
          options.extra['e2eProxied'] = true;
          final target = options.uri;
          options
            ..baseUrl = ''
            ..queryParameters = {}
            ..path =
                Uri.parse('https://cors-proxy.bdaya-dev.workers.dev/corsproxy/')
                    .replace(queryParameters: {'apiurl': target.toString()})
                    .toString();
          handler.next(options);
        },
      ),
    );
  }
  // Added after the web proxy rewrite so a retry re-dispatches the final
  // request; see [ConformanceRetryInterceptor].
  dio.interceptors.add(ConformanceRetryInterceptor(dio: dio));
  return dio;
}

/// Smoke path used when no conformance token is supplied: just initialize the
/// example's default manager.
Future<void> runManagerSmokeTest(LaunchApp launchApp) async {
  _testLogger.info('Running smoke test path (no OIDC token supplied).');
  print('Starting test: Simple manager initializes correctly');
  await launchApp();
  print('App launched');

  if (!app_state.currentManagerRx.value.didInit) {
    print('Initializing manager...');
    await app_state.currentManagerRx.value.init();
    print('Manager initialization complete');
  }

  expect(app_state.currentManagerRx.value.didInit, true);
  print('Verified that manager is initialized');
  print(conformanceSmokeDoneEvent(platform: getPlatformName()));
}

/// Skips the current plan with [reason], after recording a `plan_skipped`
/// event, so that a reader of the events can tell an allowed skip from a plan
/// that never ran.
void _skipPlan(String planName, String reasonCode, String reason) {
  e2eEvents().emit('plan_skipped', {
    'plan': planName,
    'reason_code': reasonCode,
    'reason': reason,
  });
  markTestSkipped(reason);
}

/// Full OIDC conformance flow against certification.openid.net.
/// Runs one OpenID Connect RP certification plan end to end.
///
/// [planName] is a conformance-suite plan id. Each plan is driven as its own
/// test case rather than looped here, so a failure names the profile that broke
/// and one profile's outage cannot mask another's.
///
/// Plan ids, all four confirmed green against the live suite:
///   oidcc-client-basic-certification-test-plan    - 14 modules; the certified
///                                                   profile
///   oidcc-client-hybrid-certification-test-plan   - 48 modules; includes the
///                                                   invalid/missing c_hash
///                                                   negatives
///   oidcc-client-implicit-certification-test-plan - 27 modules
///   oidcc-client-config-certification-test-plan   -  6 modules; OP config
///                                                   from .well-known
///
/// The flow each module needs is read from that module's own `response_type`
/// variant rather than assumed, so hybrid and implicit need no special driving
/// here -- only their plan id.
///
/// The logout profiles ARE wired now, and they are two-step: log in, then
/// logout. See [isLogoutConformancePlan] -- driving only the login leaves every
/// module waiting for an end-session request that never arrives.
///
/// [clientRegistration], [requestType] and [clientAuthType] are the plan's
/// variant dimensions, and which ones a plan REQUIRES is not uniform. The
/// basic plan resolves `client_auth_type` to `client_secret_basic` on its own,
/// so omitting it works there. The config plan does not:
///
///   TestModule 'oidcc-client-test-discovery-openid-config' requires a value
///   for variant 'client_auth_type'
///
/// which is an HTTP 400 at plan creation, before any module runs. Pass
/// [clientAuthType] for any plan whose modules need it stated outright.
Future<void> runOidcConformanceTest(
  LaunchApp launchApp, {
  String planName = 'oidcc-client-basic-certification-test-plan',
  String? clientRegistration = 'static_client',
  String? requestType = 'plain_http_request',
  String? clientAuthType,
  Map<String, String> extraPlanVariant = const {},
}) async {
  _testLogger.info('Running OIDC conformance plan: $planName');
  await launchApp();
  _testLogger.info('Example app launched and settled.');

  final dio = createConformanceDio();
  _testLogger
    ..info('Dio client configured for conformance API.')
    ..info('Fetching server diagnostics (api/server)...');
  final serverInfo = await dio.get<Map<String, dynamic>>('api/server');
  _testLogger.info('Server info OK (status ${serverInfo.statusCode}).');
  expect(serverInfo.statusCode, 200);

  _testLogger.info('Fetching current user (api/currentuser)...');
  final currentUser = await dio.get<Map<String, dynamic>>('api/currentuser');
  _testLogger.info('Current user OK (status ${currentUser.statusCode}).');
  expect(currentUser.statusCode, 200);

  await _logAvailableClientPlanIds(dio);

  final platform = getPlatformName();
  _testLogger.info('Detected platform: $platform');

  if (isThirdPartyInitPlan(planName)) {
    _skipPlan(
      planName,
      'third_party_init',
      "$planName sends the user's browser to the RP's initiate_login_uri "
          '(OIDC Core §4). This example app has no route or deep link that '
          'receives it and starts a login, so the module waits for a login that '
          'never begins.',
    );
    return;
  }

  if (planNeedsHostedRequestUri(planName)) {
    _skipPlan(
      planName,
      'hosted_request_uri',
      '$planName pins request_type=request_uri for every module and the suite '
          'fetches that URI (FetchRequestUriAndExtractRequestObject, '
          'AbstractOIDCCClientTest.java:1019). The RP would have to serve a signed '
          'request object at an https URL reachable from '
          'certification.openid.net, which a CI runner behind NAT cannot. PAR does '
          'not substitute: ClientRequestType has no PAR value. Dynamic client '
          'registration itself IS implemented and covered by the oidc_core suite.',
    );
    return;
  }

  if (isBackChannelLogoutPlan(planName)) {
    _skipPlan(
      planName,
      'backchannel_logout',
      '$planName needs the OP to POST a logout token directly to the RP, and a '
          'CI runner listening on loopback is not reachable from '
          'certification.openid.net. Every module timed out waiting for that POST '
          'while the plan reported success, because the aggregate counted logins '
          'only. Unskip once the runner is publicly reachable.',
    );
    return;
  }

  if (isSessionManagementConformancePlan(planName) &&
      !supportsSessionManagement) {
    // Confirmed against the suite's own public log (oidc#467, CI run
    // 37273454165, linux instance LGM4mkXj5oBdTTq / windows instance
    // 4l3cX3OUWBhPQYg): the RP's observed request sequence was discovery ->
    // authorize -> token -> jwks -> userinfo -> end_session_endpoint, with
    // ZERO requests to check_session_iframe before or after logout, so the
    // module sits at status=WAITING forever -- no poll timeout fixes a
    // module waiting on an interaction that structurally never happens on
    // this platform. See [supportsSessionManagement] for why.
    _skipPlan(
      planName,
      'session_management_unsupported',
      '$planName needs the RP to host check_session_iframe in a frame it '
          'controls and read back its postMessage result. RFC 8252 section 8.12 '
          'requires $platform to run login in an external user-agent (no '
          'embedded WebView), and OpenID Connect Session Management 1.0 section '
          "3.2 ties check_session_iframe's answer to the OP session cookie held "
          'by THAT external user-agent -- a cookie this app has no access to and '
          'no frame to host against. package:oidc implements session-status '
          "monitoring for web only; see packages/oidc/README.md's Session "
          'Management section for native alternatives '
          '(OidcTokenRefreshFailedEvent, OidcUserInfoFailedEvent, back-channel '
          'logout, OpenID Connect Native SSO).',
    );
    return;
  }

  // The logout plans need a redirect the suite can compute session_state
  // from; see [canGenerateSessionState].
  final redirectUri = getPlatformRedirectUri(
    needsSessionState: planNeedsSessionState(planName),
  );

  if (isFrontChannelLogoutPlan(planName) &&
      !platformSupportsFrontChannelLogout(platform)) {
    // Not a skipped failure: package:oidc does not implement Front-Channel
    // Logout on this platform, so there is no client behaviour to observe.
    // The logout itself runs in the RP-initiated logout plan.
    _skipPlan(
      planName,
      'frontchannel_logout_web_only',
      "$planName has the OP load the RP's frontchannel_logout_uri in an "
          'iframe during logout (OpenID Connect Front-Channel Logout 1.0 section '
          '2). package:oidc handles that request on the web only; on $platform '
          'nothing serves the page, and the session lives in the app, not in that '
          "browser. The suite's REVIEW verdict for these modules cannot tell a "
          'loaded page from a failed one. The RP-initiated logout plan covers the '
          'logout itself.',
    );
    return;
  }

  if (isLogoutConformancePlan(planName) &&
      !canGenerateSessionState(redirectUri)) {
    // Not a client defect and not a skipped failure: the suite aborts before it
    // ever issues a redirect, so there is no client behaviour to observe.
    _skipPlan(
      planName,
      'session_state_unavailable',
      '$planName runs GenerateSessionState on the AUTHORIZATION request, which '
          'builds an origin as scheme://host from redirect_uri. $platform '
          'redirects to $redirectUri, which has no host, so the suite throws '
          'before issuing any redirect.',
    );
    return;
  }

  if (isFormPostConformancePlan(planName) &&
      !canReceiveFormPost(redirectUri, platform)) {
    // Not a skipped failure: nothing on this platform can observe a POST body,
    // so there is no outcome to test. Two distinct reasons share this gate:
    // a custom scheme is not an HTTP endpoint (no browser can POST to it), and
    // a web page script cannot read the request body that delivered it.
    _skipPlan(
      planName,
      'form_post_unsupported',
      '$planName delivers the response as a form POST, which $platform cannot '
          'receive: ${platform.toLowerCase() == 'web' ? 'redirect.html reads '
                    'location.hash/search, and a page script has no access to a '
                    'POST body' : '${redirectUri.scheme}: is not an '
                    'HTTP endpoint, so no browser can POST to it'}.',
    );
    return;
  }

  const clientId = 'my_client';
  const clientSecret = 'my_client_secret';
  _testLogger.fine('Client ID: $clientId, redirectUri: $redirectUri');

  final (path, body) = prepareTestPlanRequest(
    clientId: clientId,
    clientSecret: clientSecret,
    planName: planName,
    description: 'package:oidc $planName on $platform',
    alias: planNeedsAlias(planName)
        ? conformanceAlias(planName: planName, platform: platform)
        : null,
    redirectUri: redirectUri.toString(),
    requestType: requestType,
    clientRegistration: clientRegistration,
    applicationType: applicationTypeForPlatform(platform),
    extraVariant: {
      if (clientAuthType != null) 'client_auth_type': clientAuthType,
      ...extraPlanVariant,
    },
    postLogoutRedirectUri: redirectUri.toString(),
    frontChannelLogoutUri: getPlatformFrontChannelLogoutUri(
      suiteBase: Uri.parse(conformanceBaseUrl),
    ).toString(),
  );
  _testLogger.info('Submitting test plan request to $path...');

  // A 4xx here is a plan-configuration error, not a protocol failure: the
  // variant dimensions a plan accepts differ per plan, and one the plan does
  // not declare is rejected outright. Dio's own message reports the status
  // code and nothing else, so a wrong variant surfaces as a bare "status code
  // of 400" that names neither the plan nor the offending key. The suite does
  // say which dimension it rejected, in the response body — surface it, or the
  // next person debugging this has to re-run CI to learn what the server
  // already told us.
  final Response<Map<String, dynamic>> testPlanResponse;
  try {
    testPlanResponse = await dio.post<Map<String, dynamic>>(path, data: body);
  } on DioException catch (e) {
    final response = e.response;
    throw StateError(
      'Creating the "$planName" test plan failed with status '
      '${response?.statusCode}.\n'
      'Conformance suite response: ${response?.data}\n'
      'Request path: $path\n'
      'If this names a variant dimension, the plan disagrees with what this '
      'test sent: pass or drop it via `clientAuthType`, `clientRegistration`, '
      '`requestType`, or `extraPlanVariant`.\n'
      'Note the local guard in api.dart only checks that a dimension is '
      'PRESENT or ABSENT, never that its VALUE is one the plan accepts, so a '
      '4xx can still come from a wrong clientAuthType even when the guard is '
      'satisfied.',
    );
  }
  _testLogger.info('Test plan response status ${testPlanResponse.statusCode}.');
  expect(testPlanResponse.data, isMap);

  final testPlanData = testPlanResponse.data!;
  final testPlanId = testPlanData['id'] as String;
  final testPlanModules = testPlanData['modules'] as List<dynamic>? ?? [];
  _testLogger.info(
    'Test plan created: id=$testPlanId, modules=${testPlanModules.length}.',
  );
  e2eEvents().emit('plan_start', {
    'plan': planName,
    'plan_id': testPlanId,
    'modules': [
      for (final m in testPlanModules.whereType<Map<String, dynamic>>())
        m['testModule'] as String,
    ],
  });

  final archive = Archive();

  // The plan mixes positive modules with negative ones such as
  // oidcc-client-test-invalid-iss, where the OP returns a deliberately broken
  // response and a null result is the correct outcome. No single module can be
  // required to succeed, so the aggregate is asserted after the loop instead.
  var successfulLogins = 0;
  // Counted separately because counting logins alone made the logout plans
  // report success while every one of their logout calls threw: on linux all
  // eight back-channel modules ended with "The end session flow timed out after
  // 30 seconds", and the plan still passed. An assertion that cannot observe
  // the thing the plan exists to test is not a test of it.
  var successfulLogouts = 0;
  // Per-module suite verdicts this harness rejects, collected across the
  // whole plan rather than failing at the first one. Neither aggregate above
  // can see this: a negative module that WRONGLY logs in still increments
  // successfulLogins, so the plan stayed green through #447's CI even though
  // oidcc-client-test-missing-athash should have ended with no user (#467).
  // Asking the suite itself for each module's result (not just login/no-login
  // on the client side) is what catches that.
  final moduleFailures = <String>[];
  // Null when the plan has no discovery-issuer-mismatch module.
  bool? issuerMismatchRejected;
  // This plan's own reruns, for its conformance_plan_done event.
  var planReruns = 0;

  moduleLoop:
  for (final testPlanModule
      in testPlanModules.whereType<Map<String, dynamic>>()) {
    final moduleName = testPlanModule['testModule'] as String;
    final variant =
        testPlanModule['variant'] as Map<String, dynamic>? ??
        <String, dynamic>{};
    // Set when an earlier instance of this module was discarded because its
    // browser or token request never reached the suite
    // (conformanceRerunReason, api.dart). Carried into this module's verdict line so a rerun is never
    // invisible.
    String? rerunNote;

    // Each pass runs the module on its own fresh suite instance. Every path
    // ends the pass with `break` (or `continue moduleLoop`) except the one
    // rerun conformanceRerunReason allows.
    for (var attempt = 1; ; attempt++) {
      final testInstance = await createTestModuleInstance(
        dio: dio,
        planId: testPlanId,
        moduleName: moduleName,
        clientAuthType:
            variant['client_auth_type'] as String? ?? 'client_secret_basic',
        responseType: variant['response_type'] as String? ?? 'code',
        responseMode: variant['response_mode'] as String? ?? 'default',
        // Dynamic RP sends no variant at all: every dimension stated here becomes
        // an equality the plan's stored module entry must satisfy, and one it
        // recorded differently makes the attach match nothing.
        variantFromPlan: moduleVariantComesFromPlan(planName),
        // Module-level variants are NOT the same as plan-level ones. Dynamic RP
        // rejects client_registration at api/plan and requires it at api/runner.
        extraVariant: moduleVariantFor(planName),
      );

      final testInstanceId = testInstance['id'] as String;
      e2eEvents().emit('module_start', {
        'plan': planName,
        'module': moduleName,
        'instance_id': testInstanceId,
        'attempt': attempt,
      });
      final logger = Logger('oidc.conformance.$moduleName.$testInstanceId');
      final logsToWrite = <String>[];
      final sub = Logger.root.onRecord.listen((record) {
        final message =
            '[${record.time} ${record.level.name}][${record.loggerName}]: ${record.message}';
        logsToWrite.add(message);
      });
      final url = testInstance['url'] as String;
      logger
        ..info('Module starting. Variant: $variant')
        ..info('Test instance created: $testInstance')
        ..info('Test Instance ID: $testInstanceId, URL: $url')
        ..info(
          'Monitoring logs for test instance to wait for ready state: '
          '$testInstanceId',
        );
      final setupStopwatch = Stopwatch()..start();
      var pollCount = 0;
      monitorLogsLoop:
      await for (final logs
          in monitorTestLogs(dio: dio, instanceId: testInstanceId).timeout(
            const Duration(minutes: 2),
            onTimeout: (sink) => sink.addError(
              TimeoutException(
                '$moduleName ($testInstanceId): no new suite log entry for 2 '
                'minutes while waiting for "Setup Done"',
              ),
            ),
          )) {
        pollCount += 1;
        if (pollCount % 5 == 0) {
          logger.info(
            'Still waiting for setup... polls=$pollCount, elapsed=${setupStopwatch.elapsed}.',
          );
        }
        for (final log in logs) {
          logger.fine('Log: $log');
          if (log['msg'] == 'Setup Done') {
            logger.info('Test instance setup done: $testInstanceId');
            break monitorLogsLoop;
          }
        }
      }
      setupStopwatch.stop();
      logger.info(
        'Setup completed after ${setupStopwatch.elapsed} (polls=$pollCount).',
      );

      // The WebFinger modules do NOT issue at the URL above. The suite appends a
      // random per-run suffix to the issuer for exactly these two modules, and
      // hands the result out only through the WebFinger response -- so this
      // lookup is load-bearing: skip it and discovery goes to the wrong issuer.
      //
      // Resolved through the library rather than the harness's Dio on purpose.
      // These modules test whether the RELYING PARTY can do WebFinger; a lookup
      // written here would pass while package:oidc still could not.
      //
      // It runs AFTER the setup wait, not before: the suite's dispatcher refuses
      // a WebFinger lookup for a test still in CREATED state ("Please wait for
      // the test to be in WAITING state"), and every other suite request this
      // loop makes is already gated behind the same wait -- the manager is lazy,
      // so its discovery fetch happens at init() below.
      var issuer = url;
      final webFingerIdentifier = webFingerIdentifierFor(
        moduleName: moduleName,
        alias: conformanceAlias(planName: planName, platform: platform),
        host: Uri.parse(conformanceBaseUrl).host,
      );
      if (webFingerIdentifier != null) {
        logger.info('Resolving issuer via WebFinger: $webFingerIdentifier');
        // The suite is a live third party, so an unbounded lookup would hang
        // the job rather than fail it. The bound is ConformanceHttpClient's own
        // per-request timeout, and it is the only one: an outer Future.timeout
        // would abandon the request without aborting it. On a hang the client
        // closes the request and throws ConformanceHttpTimeoutException.
        final webFingerClient = ConformanceHttpClient();
        final Uri resolved;
        try {
          resolved = await resolveIssuerViaWebFinger(
            webFingerIdentifier,
            client: webFingerClient,
          );
        } on ConformanceHttpTimeoutException catch (e) {
          logger.severe('WebFinger lookup timed out: $e');
          rethrow;
        } finally {
          webFingerClient.close();
        }
        issuer = resolved.toString();
        logger.info('WebFinger resolved issuer: $issuer');
      }

      final manager = conformanceManager(
        issuer,
        clientId: clientId,
        clientSecret: clientSecret,
        redirectUri: redirectUri,
        postLogoutRedirectUri: redirectUri,
        frontChannelLogoutUri: Uri(path: 'redirect.html'),
        // See moduleFinishesBeforeUserinfo (api.dart): this one module's suite
        // instance finishes the moment the client has fetched discovery + jwks,
        // and the manager's own (otherwise-automatic) userinfo call arrives
        // after that, which the suite answers with an "Illegal test state
        // change" error that flips an otherwise-correct login to FAILED.
        sendUserInfoRequest: !moduleFinishesBeforeUserinfo(moduleName),
        // See requiresSessionManagementMonitoring (api.dart): OidcSessionManagementSettings.enabled
        // defaults to false, and this module needs it true to get ANY
        // check_session_iframe traffic at all -- the automatic post-login
        // monitor and the post-logout probe are both gated on it.
        sessionManagementEnabled: requiresSessionManagementMonitoring(
          moduleName,
        ),
      );
      app_state.managersRx.value = [...app_state.managersRx.value, manager];
      app_state.currentManagerRx.value = manager;

      logger.info('Initializing manager for test instance: $testInstanceId');
      // NOTE (merge with #469, test/467-per-module-conformance): this module's
      // correct outcome is init() itself throwing -- the RP must stop after
      // fetching discovery (OIDC Discovery §4.3) -- so it is the one module whose
      // init failure is caught here instead of aborting the whole plan.
      if (moduleName == discoveryIssuerMismatchModule) {
        var rejected = false;
        try {
          await manager.init();
          logger.severe(
            'init() accepted a discovery document with a bad issuer',
          );
        } on OidcException catch (e) {
          // Only the issuer rejection counts; anything else (e.g. the discovery
          // fetch failing) is a real failure and aborts as for other modules.
          if (!e.message.contains('Issuer mismatch')) {
            rethrow;
          }
          rejected = true;
          logger.info('Rejected at discovery, as the module requires: $e');
        }
        issuerMismatchRejected = rejected;
        e2eEvents().emit('discovery_check', {
          'plan': planName,
          'module': moduleName,
          'instance_id': testInstanceId,
          'rejected': rejected,
        });
        print('[e2e] $moduleName -> rejected at discovery: $rejected');
        if (rejected) {
          final verdict = await pollConformanceModuleVerdict(
            dio: dio,
            instanceId: testInstanceId,
          );
          await _recordModuleVerdict(
            dio: dio,
            planName: planName,
            instanceId: testInstanceId,
            moduleFailures: moduleFailures,
            logger: logger,
            moduleName: moduleName,
            verdict: verdict,
            authDescription: 'rejected at discovery (expected)',
          );
          await sub.cancel();
          app_state.currentManagerRx.value = app_state.managersRx.value.first;
          app_state.managersRx.value = [
            ...app_state.managersRx.value.where((m) => m != manager),
          ];
          // The audit found the harness never disposed a module's manager, so
          // dispose() and what it tears down were never exercised.
          await manager.dispose();
          if (!kIsWeb && Platform.isLinux && !Platform.isAndroid) {
            archive.addFile(
              ArchiveFile.bytes(
                '$moduleName.log',
                utf8.encode(logsToWrite.join('\n')),
              ),
            );
          }
          continue moduleLoop;
        }
      } else {
        await manager.init();
      }
      expect(manager.didInit, true);
      logger.info('Manager initialized');
      if (moduleName == 'oidcc-client-test-discovery-openid-config') {
        final verdict = await pollConformanceModuleVerdict(
          dio: dio,
          instanceId: testInstanceId,
        );
        await _recordModuleVerdict(
          dio: dio,
          planName: planName,
          instanceId: testInstanceId,
          moduleFailures: moduleFailures,
          logger: logger,
          moduleName: moduleName,
          verdict: verdict,
          authDescription: 'not driven (discovery-only module)',
        );
        app_state.currentManagerRx.value = app_state.managersRx.value.first;
        app_state.managersRx.value = [
          ...app_state.managersRx.value.where((m) => m != manager),
        ];
        // The audit found the harness never disposed a module's manager, so
        // dispose() and what it tears down were never exercised.
        await manager.dispose();
        await sub.cancel();
        continue moduleLoop;
      }
      // Recorded rather than discarded: swallowing the result here would let the
      // suite pass whether or not the browser can capture a redirect at all. Not
      // asserted per-module, since a negative module ends with no user by design.
      // Which flow to drive is the module's decision, not ours: the suite states
      // it in the variant, and the Basic/Config plans simply always say `code`.
      // Hardcoding the code flow is why the hybrid and implicit plans could not
      // be run at all -- every module would have been driven with the wrong
      // response_type and failed for a reason that had nothing to do with the
      // library.
      final responseTypes = (variant['response_type'] as String? ?? 'code')
          .split(' ')
          .where((e) => e.isNotEmpty)
          .toList();
      final hasCode = responseTypes.contains('code');
      final hasFrontChannelToken =
          responseTypes.contains('id_token') || responseTypes.contains('token');
      final flowName = hasCode
          ? (hasFrontChannelToken ? 'hybrid' : 'authorization code')
          : 'implicit';
      logger.info(
        'Starting login $flowName flow (${responseTypes.join(' ')})...',
      );
      // Extracted so [requiresSecondLoginForKeyRotation] modules can call it a
      // SECOND time below: the suite rotates its signing key only once a second
      // `authorize` request arrives, so without a second real interaction here
      // the module waits forever for one the harness never made (#467).
      // What the CLIENT saw, carried into the per-module failure line: on iOS
      // that line is the only output that reaches the job log (see
      // describeSuiteLogForFailure, api.dart).
      String? loginError;
      // What the login threw, for the rerun gate: a stalled browser and a
      // client error look the same from the suite's side.
      Object? loginException;
      int? loginStartedAtMs;
      final loginStopwatch = Stopwatch();
      // The native browser layer's own events (oidc_android / oidc_darwin; empty
      // elsewhere), timed from the login start: they show whether the browser
      // opened promptly, and whether the flow ended in a redirect or in
      // flowTimeoutSeconds' timeout.
      //
      // Subscribed for the whole module rather than per attempt: the native
      // event channel and the method reply that completes the login are
      // separate channels, so the final event can land just after the login's
      // Future does. It is cancelled once the verdict is recorded.
      final browserTimeline = <String>[];
      // The same events as data, per sign-in, for the sign_in_timing records.
      final signIns = SignInTimings();
      // The same events, kept whole for the rerun gate (summarizeNativeBrowserEvents).
      final nativeEvents = <OidcNativeBrowserEvent>[];
      var loginStartedAt = DateTime.now();
      final browserEvents = manager.events().listen((event) {
        if (event is! OidcNativeBrowserEvent) {
          return;
        }
        nativeEvents.add(event);
        final offset =
            event.at.difference(loginStartedAt).inMilliseconds / 1000;
        browserTimeline.add(
          '${describeNativeBrowserEvent(event)}@'
          '${offset >= 0 ? '+' : ''}${offset.toStringAsFixed(2)}s',
        );
        signIns.add(event);
      });
      // One sign_in_timing record per sign-in: when its authorization request
      // reached the suite, from the suite's own log, beside the browser's
      // events. print(), not logger: logger output is invisible in the iOS
      // job log.
      void printSignInTimings(
        List<Map<String, dynamic>> suiteLog, {
        bool rerun = false,
      }) {
        for (final record in signIns.records(
          platform: platform,
          module: moduleName,
          attempt: attempt,
          suiteLog: suiteLog,
          rerun: rerun,
        )) {
          print('OIDC_E2E_EVENT ${jsonEncode(record)}');
        }
      }

      Future<OidcUser?> attemptLogin() async {
        browserTimeline.clear();
        nativeEvents.clear();
        loginError = null;
        loginException = null;
        loginStartedAt = DateTime.now();
        loginStartedAtMs = loginStartedAt.millisecondsSinceEpoch;
        signIns.start(loginStartedAt);
        loginStopwatch
          ..reset()
          ..start();
        OidcUser? user;
        e2eEvents().emit('login_start', {
          'plan': planName,
          'module': moduleName,
          'instance_id': testInstanceId,
          'flow': flowName,
          'response_types': responseTypes,
        });
        try {
          if (!hasCode) {
            // No code comes back, so there is nothing to exchange. Deprecated in
            // the library and by the OAuth Security BCP, but the Implicit RP
            // profile is defined in terms of it.
            return user = await manager.loginImplicitFlow(
              responseType: responseTypes,
            );
          }
          if (hasFrontChannelToken) {
            return user = await manager.loginHybridFlow(
              responseType: responseTypes,
            );
          }
          return user = await manager.loginAuthorizationCodeFlow();
        } catch (e, stackTrace) {
          // Expected for the negative modules, whose broken responses the client
          // must reject, so record it rather than failing the run here.
          logger.severe('Login flow threw for $moduleName', e, stackTrace);
          loginError = '$e';
          loginException = e;
          return null;
        } finally {
          loginStopwatch.stop();
          signIns.end(
            clientMs: loginStopwatch.elapsed.inMilliseconds,
            loggedIn: user != null,
          );
        }
      }

      // Pairs every login_start with a login_end, including the key-rotation
      // module's second login.
      void emitLoginEnd(OidcUser? result, {bool forcedStall = false}) {
        e2eEvents().emit('login_end', {
          'plan': planName,
          'module': moduleName,
          'instance_id': testInstanceId,
          'outcome': forcedStall
              ? 'forced_stall'
              : result != null
              ? 'ok'
              : loginException != null
              ? 'threw'
              : 'null_user',
          'duration_ms': loginStopwatch.elapsed.inMilliseconds,
          ...describeError(forcedStall ? null : loginException),
          'browser_events': List<String>.of(browserTimeline),
        });
      }

      // CONFORMANCE_FORCE_STALL_MODULE (test-only, off by default): the first
      // attempt of the first matching module never opens the browser, so the
      // suite sees no authorization request: exactly what a stalled iOS
      // browser leaves behind. It exists to prove the rerun path end to end
      // in CI.
      final forceStall =
          attempt == 1 &&
          !_forcedStallUsed &&
          conformanceForceStallModule.isNotEmpty &&
          moduleName == conformanceForceStallModule;
      final OidcUser? authResult;
      if (forceStall) {
        _forcedStallUsed = true;
        final stalledAt = DateTime.now();
        loginStartedAtMs = stalledAt.millisecondsSinceEpoch;
        loginStopwatch.reset();
        signIns
          ..start(stalledAt)
          ..end(clientMs: 0, loggedIn: false);
        loginException = ConformanceForcedStall(moduleName);
        loginError = '$loginException';
        print('[e2e] $moduleName -> $loginError');
        authResult = null;
      } else {
        authResult = await attemptLogin();
      }
      emitLoginEnd(authResult, forcedStall: forceStall);
      if (authResult == null && attempt <= maxModuleReruns) {
        // Did the browser reach the suite at all? Only the suite's own log can
        // say, and only a "no" from it lets this instance be discarded (see
        // conformanceRerunReason for why that cannot hide a verdict).
        // The status first: a FINISHED/INTERRUPTED instance has a verdict
        // and is never discarded, so its log need not even be read.
        Map<String, dynamic> summary;
        try {
          summary = await getTestSummary(dio: dio, instanceId: testInstanceId);
        } on Object catch (e) {
          summary = {'pollError': '$e'};
        }
        final suiteStatus = summary['status'] as String?;
        final suiteLog = suiteStatus == 'WAITING'
            ? await fetchTestLogs(dio: dio, instanceId: testInstanceId)
            : const <Map<String, dynamic>>[];
        final nativeFlow = summarizeNativeBrowserEvents(nativeEvents);
        final gaveUp = clientGaveUp(
          timeoutEventAtMs: nativeFlow.timeoutAtMs,
          loginStartedAtMs: loginStartedAtMs,
          loginElapsed: loginStopwatch.elapsed,
        );
        final rerunReason = conformanceRerunReason(
          loggedIn: false,
          attempt: attempt,
          suiteStatus: suiteStatus,
          suiteLog: suiteLog,
          clientError: loginException,
          clientGaveUpAtMs: gaveUp?.atMs,
          clientReceivedRedirect: nativeFlow.receivedRedirect,
          loginStartedAtMs: loginStartedAtMs,
          flowTimeout: flowTimeoutFor(manager.settings.options, platform),
          tokenEndpoint: manager.discoveryDocument.tokenEndpoint,
        );
        if (rerunReason != null) {
          final arrival = switch (rerunReason) {
            ConformanceRerunReason.lateRequest =>
              'the authorization request arriving only after the client '
                  'gave up (${gaveUp?.source})',
            ConformanceRerunReason.noRequest =>
              'NO authorization request arriving',
            ConformanceRerunReason.lostTokenRequest =>
              'the authorization request but NO token request arriving',
          };
          rerunNote =
              'RERUN: instance $testInstanceId (suite status=$suiteStatus, '
              'result=${summary['result']}) was discarded because its suite '
              'log shows $arrival (client: no user '
              'after ${loginStopwatch.elapsed.inMilliseconds}ms'
              '${loginError == null ? '' : ', login threw: $loginError'}'
              '; browser events [${browserTimeline.join(', ')}])';
          // print(), not logger: logger output is invisible in the iOS job log.
          print(
            '[e2e] $moduleName -> $rerunNote; running it once more on a '
            'fresh instance',
          );
          // A rerun must be visible on the run itself, not only in its log:
          // tool/conformance_reruns.dart reads this event back from the job's
          // log on every platform, annotates it, and holds the job to its
          // rerun budget.
          conformanceRerunCount++;
          planReruns++;
          e2eEvents().emit('module_rerun', {
            'plan': planName,
            'module': moduleName,
            'instance_id': testInstanceId,
            'reason': rerunNote,
          });
          print(
            conformanceRerunEvent(
              module: moduleName,
              plan: planName,
              platform: platform,
              instanceId: testInstanceId,
              attempt: attempt,
              reason: rerunReason,
              loginStartedAtMs: loginStartedAtMs,
              firstRequestAtMs: firstAuthorizationRequestAtMs(suiteLog),
              gaveUp: gaveUp,
              flowTimeout: flowTimeoutFor(manager.settings.options, platform),
              requestPhase: switch (loginException) {
                ConformanceHttpTimeoutException(:final phase) => phase,
                _ => null,
              },
            ),
          );
          logger.warning(rerunNote);
          printSignInTimings(suiteLog, rerun: true);
          try {
            // Stop the abandoned instance rather than leave it WAITING on the
            // suite.
            await cancelTest(dio: dio, instanceId: testInstanceId);
          } on Object catch (e) {
            logger.warning('Could not stop instance $testInstanceId: $e');
          }
          await browserEvents.cancel();
          await sub.cancel();
          app_state.currentManagerRx.value = app_state.managersRx.value.first;
          app_state.managersRx.value = [
            ...app_state.managersRx.value.where((m) => m != manager),
          ];
          // The audit found the harness never disposed a module's manager, so
          // dispose() and what it tears down were never exercised.
          await manager.dispose();
          continue;
        }
      }
      if (authResult != null) {
        successfulLogins++;
        // oidcc-client-test-signing-key-rotation (see
        // requiresSecondLoginForKeyRotation, api.dart) only rotates its signing
        // key, and only finishes, once it sees a SECOND full authorization
        // interaction. package:oidc_core already self-heals a rotated key on
        // its own (one rate-limited, cache-busting jwks refetch on a kid miss --
        // OIDC Core §10.1.1); the harness just has to actually issue the second
        // login the module is waiting for.
        if (requiresSecondLoginForKeyRotation(moduleName)) {
          logger.info(
            'Signing-key-rotation module: issuing a second login to trigger '
            'the key rotation and re-verification...',
          );
          final secondAuthResult = await attemptLogin();
          emitLoginEnd(secondAuthResult);
          logger.info(
            secondAuthResult == null
                ? 'Second login for $moduleName did not complete; the suite '
                      'verdict below will most likely be non-terminal.'
                : 'Second login completed: '
                      '${_describeToken(secondAuthResult.token)}',
          );
        }
        // oidcc-client-test-session-management (see
        // requiresSessionManagementMonitoring, api.dart) will not finish unless
        // the suite observes a check_session_iframe postMessage round trip
        // BEFORE logout, and `listenToUserSessionIfSupported`'s automatic
        // monitor runs on its own schedule (iframe load, then
        // sessionManagementSettings.interval) -- calling logout() immediately
        // after login, as every other module does, would very likely race it.
        // Poll the suite's own log for its confirmation instead of guessing a
        // sleep duration that either races the monitor or wastes every other
        // module's time budget.
        if (requiresSessionManagementMonitoring(moduleName)) {
          logger.info(
            'Session management module: waiting for the suite to observe the '
            'pre-logout check_session_iframe round trip...',
          );
          final sawPreLogoutCheck = await waitForSuiteLogEntry(
            dio: dio,
            instanceId: testInstanceId,
            matches: (entry) =>
                isSessionCheckPostMessageLogEntry(entry['msg'] as String?),
          );
          logger.info(
            sawPreLogoutCheck
                ? 'Suite confirmed the pre-logout check_session_iframe round '
                      'trip.'
                : 'Suite log never showed the pre-logout check_session_iframe '
                      'round trip within the wait budget; logging out anyway so '
                      'the suite verdict below names the real failure instead '
                      'of the harness hanging silently.',
          );
        }
        // The logout profiles are two-step: log in, THEN initiate logout, and the
        // module only completes once it observes the end-session request. This
        // harness drove the login and stopped, so every logout module sat waiting
        // for a logout that never came, timed out at flowTimeoutSeconds, and
        // reported no user -- four plans failing for one missing call, not four
        // separate defects.
        //
        // postLogoutRedirectUri and frontChannelLogoutUri were already configured
        // on the plan request, which is exactly why this looked wired.
        if (isLogoutConformancePlan(planName)) {
          logger.info('Logout profile: initiating RP-initiated logout...');
          // The `-other-state` and `-no-state` modules send an end-session
          // response whose state is foreign or missing. What a correct client
          // does with it depends on whether it can tell whose response it is;
          // see [expectedLogoutStateOutcome].
          final expected = expectedLogoutStateOutcome(
            moduleName,
            platform: getPlatformName(),
          );
          try {
            await manager.logout();
            if (expected == LogoutStateOutcome.timeout ||
                expected == LogoutStateOutcome.stateMismatch) {
              moduleFailures.add(
                '$moduleName: logout returned although the end-session '
                'response carried a missing or foreign state; expected '
                '${expected.name}',
              );
            } else if (expected == LogoutStateOutcome.returnsAtOnce) {
              print(
                '[e2e] $moduleName logout returned at once, as expected for a '
                'response without state',
              );
            }
            successfulLogouts++;
            logger.info('Logout completed.');
            e2eEvents().emit('logout_end', {
              'plan': planName,
              'module': moduleName,
              'instance_id': testInstanceId,
              'outcome':
                  expected == LogoutStateOutcome.timeout ||
                      expected == LogoutStateOutcome.stateMismatch
                  ? 'unexpected'
                  : 'ok',
              'expected': expected.name,
            });
          } catch (e, stackTrace) {
            // One classification feeds both the failure list and the event.
            final verdict = classifyLogoutFailure(moduleName, expected, e);
            if (verdict.note case final note?) {
              print('[e2e] $note');
            }
            if (verdict.failure case final failure?) {
              moduleFailures.add(failure);
            }
            // Some logout modules deliberately break the end-session response;
            // record it rather than failing the whole plan here, matching how the
            // login step treats its own negative modules.
            logger.severe('Logout threw for $moduleName', e, stackTrace);
            e2eEvents().emit('logout_end', {
              'plan': planName,
              'module': moduleName,
              'instance_id': testInstanceId,
              'outcome': verdict.outcome,
              'expected': expected.name,
              ...describeError(e),
            });
          }
        }
      }
      // print(), not logger: logger output goes into the certification archive
      // rather than CI stdout. patrol also drops test stdout unless --verbose.
      print(
        '[e2e] $moduleName -> authResult ${authResult == null ? 'NULL' : 'ok'}',
      );
      // The instance's suite log when the sign-in returned no user: the
      // failure diagnosis below reads it, and the sign_in_timing records
      // reuse it.
      List<Map<String, dynamic>>? moduleSuiteLog;
      if (authResult == null) {
        // "No user returned" is all the client can say, and it is not enough: a
        // login that silently timed out and a negative module the client
        // correctly rejected produce the identical line. The suite knows which
        // happened -- ask it, rather than inferring from the client side.
        //
        // This is what the logout modules needed: each spent ~33s in
        // loginAuthorizationCodeFlow and returned nothing, with no exception, so
        // there was no way to tell whether the OP was waiting on the client or
        // the client was waiting on the OP.
        try {
          final status = await getTestStatus(
            dio: dio,
            instanceId: testInstanceId,
          );
          // Log the WHOLE payload. The first version of this read
          // status['status'] and status['result'] -- key names invented rather
          // than looked up -- and printed "status=null result=null" for every
          // module. A diagnostic added to stop guessing that was itself a guess.
          // Print what the endpoint actually returns, then read real keys off a
          // real response.
          logger.info('Suite status for $moduleName: $status');
        } on Object catch (e) {
          logger.warning('Could not read suite status for $moduleName: $e');
        }
        // `status` says WHETHER the suite issued a response; its log says WHY it
        // did not. The harness already fetches this endpoint via monitorTestLogs
        // and stops at "Setup Done", so every entry the suite wrote DURING the
        // module was retrieved and discarded -- which is how 75 web fragment
        // modules failed with nothing but a client-side timeout to go on.
        //
        // Tail only: the head is the setup chatter already seen, and the
        // refusal, when there is one, is the last thing written.
        final suiteLog = moduleSuiteLog = await fetchTestLogs(
          dio: dio,
          instanceId: testInstanceId,
        );
        if (suiteLog.isEmpty) {
          logger.info('Suite log for $moduleName: empty.');
        } else {
          final tail = suiteLog.length <= 12
              ? suiteLog
              : suiteLog.sublist(suiteLog.length - 12);
          logger.info(
            'Suite log tail for $moduleName (${tail.length} of '
            '${suiteLog.length} entries):',
          );
          for (final entry in tail) {
            logger.info(
              '  [${entry['result'] ?? '-'}] ${entry['msg']}'
              '${entry['error'] == null ? '' : ' | error: ${entry['error']}'}',
            );
          }
        }
      }
      // Ask the suite itself whether THIS module is one it considers passed,
      // regardless of what the client observed. authResult alone cannot tell a
      // negative module that correctly saw no user from one that WRONGLY logged
      // in -- successfulLogins only counts the latter case as a win -- and a
      // module that is supposed to log in could still fail a suite-side check
      // (e.g. a required requirement) after the client's own flow looked clean.
      // See #467.
      final verdict = await pollConformanceModuleVerdict(
        dio: dio,
        instanceId: testInstanceId,
      );
      // After the verdict, so the extra read never delays it, and bounded: the
      // records are diagnostics and must not hold up the module's cleanup.
      printSignInTimings(
        moduleSuiteLog ??
            await fetchTestLogs(
              dio: dio,
              instanceId: testInstanceId,
            ).timeout(_signInTimingLogRead, onTimeout: () => const []),
      );
      await _recordModuleVerdict(
        dio: dio,
        planName: planName,
        instanceId: testInstanceId,
        moduleFailures: moduleFailures,
        logger: logger,
        moduleName: moduleName,
        verdict: verdict,
        clientLoginStartedAtMs: loginStartedAtMs,
        authDescription:
            '${authResult == null ? 'no user' : 'logged in'} after '
            '${loginStopwatch.elapsed.inMilliseconds}ms'
            '${loginError == null ? '' : ', login threw: $loginError'}'
            '; browser events [${browserTimeline.join(', ')}]'
            '${rerunNote == null ? '' : '; $rerunNote'}',
      );
      if (rerunNote != null) {
        print(
          '[e2e] $moduleName -> rerun on $testInstanceId: suite status='
          '${verdict['status']} result=${verdict['result']}',
        );
      }
      logger
        ..info(
          authResult == null
              ? 'No user returned (expected for a negative module).'
              : 'Login successful: ${_describeToken(authResult.token)}',
        )
        ..info('Cleaning up manager for test instance: $testInstanceId');
      await browserEvents.cancel();
      await sub.cancel();
      app_state.currentManagerRx.value = app_state.managersRx.value.first;
      app_state.managersRx.value = [
        ...app_state.managersRx.value.where((m) => m != manager),
      ];
      // The audit found the harness never disposed a module's manager, so
      // dispose() and what it tears down were never exercised.
      await manager.dispose();
      if (!kIsWeb && Platform.isLinux && !Platform.isAndroid) {
        final strToWrite = logsToWrite.join('\n');
        final data = utf8.encode(strToWrite);
        archive.addFile(ArchiveFile.bytes('$moduleName.log', data));
      }
      break;
    }
  }

  // Written before the plan's assertions, so a plan that fails one still has
  // its plan_end; a missing plan_end means the module loop itself stopped.
  e2eEvents().emit('plan_end', {
    'plan': planName,
    'plan_id': testPlanId,
    'module_count': testPlanModules.length,
    'successful_logins': successfulLogins,
    'successful_logouts': successfulLogouts,
    'rejected_modules': moduleFailures.length,
  });

  expect(
    issuerMismatchRejected,
    isNot(false),
    reason:
        '$discoveryIssuerMismatchModule: init() must reject a discovery '
        'document whose issuer does not match (OIDC Discovery §4.3).',
  );

  // Individual modules may legitimately end with no user, but a platform that
  // cannot capture the browser redirect at all scores zero here.
  print(
    '[e2e] successful logins: $successfulLogins / ${testPlanModules.length}',
  );
  print('[e2e] module reruns so far in this process: $conformanceRerunCount');
  print(
    conformancePlanDoneEvent(
      plan: planName,
      planId: testPlanId,
      platform: platform,
      modules: testPlanModules.length,
      reruns: planReruns,
    ),
  );
  expect(
    successfulLogins,
    greaterThan(0),
    reason:
        'no module of $planName completed a login on ${getPlatformName()}. '
        'Two very different causes produce this, and the per-module suite '
        'status dumped above distinguishes them: either the redirect never '
        'reached the app, or the suite aborted before issuing one (a module '
        'whose status carries an error stack and no '
        'authorization_endpoint_response_redirect never redirected at all). '
        'Do not assume the former -- this message previously blamed the '
        "Android intent-filter, and the real cause was the suite's "
        'GenerateSessionState throwing on a host-less redirect_uri, on macOS '
        'as much as on Android.',
  );

  // The per-module gate the aggregate above cannot be: successfulLogins only
  // ever moves in the direction a negative module must NOT move, so a
  // negative module that wrongly logs in stays invisible to it as long as any
  // other module in the plan still passes. Asking the suite for each module's
  // own result closes that gap (#467) -- including for the implicit-flow
  // oidcc-client-test-missing-athash module that PR #447's CI let through.
  expect(
    moduleFailures,
    isEmpty,
    reason:
        'The conformance suite itself rejected these $planName modules on '
        '${getPlatformName()} (status/result read from GET api/info/{id}; '
        'acceptable results are PASSED, WARNING, REVIEW, SKIPPED -- the same '
        'set certification.openid.net itself accepts -- FAILED and a '
        'non-terminal status after the poll timeout are not):\n'
        '${moduleFailures.join('\n')}',
  );

  // The logout plans exist to exercise logout, so a login-only gate cannot
  // report on them. Kept separate from the login gate above so a failure says
  // which half broke.
  if (isLogoutConformancePlan(planName)) {
    print(
      '[e2e] successful logouts: $successfulLogouts / ${testPlanModules.length}',
    );
    expect(
      successfulLogouts,
      greaterThan(0),
      reason:
          'every logout in $planName threw on ${getPlatformName()}, so the '
          'plan proves nothing about logout even though its logins succeeded. '
          'Check the end-session redirect: back-channel modules need a '
          'backchannel_logout_uri the OP can reach, and front-channel modules '
          'need a frontchannel_logout_uri this platform can actually serve.',
    );
  }

  if (!kIsWeb && Platform.isLinux && !Platform.isAndroid) {
    try {
      print('Creating archive of client logs...');

      final ms = OutputMemoryStream();
      ZipEncoder().encodeStream(archive, ms);
      final bytes = ms.getBytes();
      print('Sending certification package request to server...');
      final resultLogs = await publishCertificationPackage(
        dio: dio,
        planId: testPlanId,
        clientSideData: bytes,
      );
      if (resultLogs == null) {
        print('No Logs returned from server');
      } else {
        var outputFile = File('client-logs/final.zip').absolute;
        outputFile = await outputFile.create(recursive: true);
        outputFile = await outputFile.writeAsBytes(resultLogs);
        print('Saving logs archive at: ${outputFile.path}');
      }
    } catch (e, stackTrace) {
      _testLogger.severe(
        'Failed to publish certification package',
        e,
        stackTrace,
      );
      print('failed to zip test logs: $e');
    }
  }
  print('OIDC Conformance Test completed');
  _testLogger.info('OIDC Conformance Test completed successfully.');
}
