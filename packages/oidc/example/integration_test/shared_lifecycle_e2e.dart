// ignore_for_file: avoid_print
//
// Multi-manager lifecycle scenarios against the hosted OpenID conformance
// suite (e2e-gap-audit section (c)): several managers at once, overlapping
// logins and logouts, flowTimeoutSeconds, signInSilent on native,
// cancelInteraction()/dispose() while a flow is open, a start-up whose
// provider names a key URL that is refused, closing a partial Custom Tab, and
// closing the tab of a sign-in that started right after a cancel.
//
// The conformance plans certify one RP doing one flow at a time. Every
// scenario here instead runs one or more managers, each against its OWN
// instance of a plain happy-path module, so the suite's per-instance verdict
// says whether that manager's flow really reached the OP. A scenario that
// needs a flow which never redirects points its manager at an instance that
// is stopped AFTER the manager read its discovery document (a stopped instance
// no longer serves discovery): the suite answers the authorization request
// with an error page ("Illegal test state change"), so the browser stays open
// and no redirect ever arrives.
//
// On iOS a scenario whose sign-out timed out runs once more when the suite's
// log proves that the simulator lost the page (conformance/sign_out_repeat.dart).
//
// Shared by both runners, like shared_e2e.dart.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/example_store.dart';

import 'conformance/api.dart';
import 'conformance/browser.dart' show conformanceBrowser;
import 'conformance/interrupted_platform.dart';
import 'conformance/lifecycle.dart';
import 'conformance/manager.dart';
import 'conformance/sign_out_repeat.dart';
import 'conformance/web_storage_stub.dart'
    if (dart.library.js_interop) 'conformance/web_storage_web.dart';
import 'conformance/windows_token_file_stub.dart'
    if (dart.library.io) 'conformance/windows_token_file_io.dart';
import 'helpers.dart';
import 'shared_e2e.dart';

const _clientId = 'my_client';
const _clientSecret = 'my_client_secret';

/// Upper bound for one interactive flow that is expected to complete (the
/// iOS CI simulator alone can take ~50 s to start its browser).
const _flowBound = Duration(seconds: 150);

/// How long a flow that should end at once (cancelled, disposed) may take.
const _promptBound = Duration(seconds: 20);

/// The short flowTimeoutSeconds the timeout scenario uses.
const lifecycleTimeoutSeconds = 8;

/// The top edge of a closed tab's close button in physical pixels, and whether
/// the device's Chrome opens a partial tab when asked to.
typedef ClosedCustomTab = ({double top, bool canBePartial});

/// Waits for a Custom Tab, leaves it open for a few seconds, and closes it with
/// its close button. Calls [beforeTap] right before it taps the button.
typedef CloseCustomTab =
    Future<ClosedCustomTab> Function({required void Function() beforeTap});

/// Runs every scenario of this platform.
///
/// Android needs [closeCustomTab].
Future<void> runLifecycleConformanceTest(
  LaunchApp launchApp, {
  CloseCustomTab? closeCustomTab,
}) async {
  await launchApp();
  final dio = createConformanceDio();
  final platform = getPlatformName();
  // The redirect the logout plan can compute session_state from; on android,
  // ios and macOS that is the scheme with an authority. See
  // nativeConformanceRedirectUri.
  final redirectUri = getPlatformRedirectUri(needsSessionState: true);
  final plan = lifecyclePlanFor(
    canGenerateSessionState: canGenerateSessionState(redirectUri),
  );
  final nativeQueue = !kIsWeb && platformHasNativeFlowQueue(platform);
  final cancelsFlow = platformCancelsRunningFlow(platform);
  print(
    '[lifecycle] platform=$platform plan=${plan.planName} '
    'module=${plan.moduleName} logsOut=${plan.logsOut} '
    'nativeQueue=$nativeQueue',
  );

  final (path, body) = prepareTestPlanRequest(
    clientId: _clientId,
    clientSecret: _clientSecret,
    planName: plan.planName,
    description: 'package:oidc lifecycle (${plan.planName}) on $platform',
    redirectUri: redirectUri.toString(),
    requestType: 'plain_http_request',
    clientRegistration: 'static_client',
    applicationType: applicationTypeForPlatform(platform),
    extraVariant: {
      if (plan.clientAuthType != null) 'client_auth_type': plan.clientAuthType!,
    },
    postLogoutRedirectUri: redirectUri.toString(),
    frontChannelLogoutUri: getPlatformFrontChannelLogoutUri(
      suiteBase: Uri.parse(conformanceBaseUrl),
    ).toString(),
  );
  final planResponse = await dio.post<Map<String, dynamic>>(path, data: body);
  final planId = planResponse.data!['id'] as String;
  final moduleEntry = (planResponse.data!['modules'] as List<dynamic>? ?? [])
      .whereType<Map<String, dynamic>>()
      .where((m) => m['testModule'] == plan.moduleName)
      .firstOrNull;
  if (moduleEntry == null) {
    fail(
      '${plan.planName} has no ${plan.moduleName} module; it has '
      '${planResponse.data!['modules']}',
    );
  }
  final variant =
      moduleEntry['variant'] as Map<String, dynamic>? ?? <String, dynamic>{};

  // What the current attempt of a scenario made, for its repeat to put away.
  final attemptInstances = <String>[];
  var firstManager = 0;
  // Added to every manager's id while a scenario runs again: a manager with the
  // first attempt's id would start with the session that attempt left stored.
  var idSuffix = '';

  // An instance takes one token request with client_secret_basic, so one
  // finished sign-in; at the second request the suite ends the instance.
  Future<SuiteInstance> readyInstance() async {
    final instance = await createTestModuleInstance(
      dio: dio,
      planId: planId,
      moduleName: plan.moduleName,
      clientAuthType:
          variant['client_auth_type'] as String? ?? 'client_secret_basic',
      responseType: variant['response_type'] as String? ?? 'code',
      responseMode: variant['response_mode'] as String? ?? 'default',
      variantFromPlan: moduleVariantComesFromPlan(plan.planName),
      extraVariant: moduleVariantFor(plan.planName),
    );
    final id = instance['id'] as String;
    attemptInstances.add(id);
    await for (final logs in monitorTestLogs(
      dio: dio,
      instanceId: id,
    ).timeout(const Duration(minutes: 2))) {
      if (logs.any((l) => l['msg'] == 'Setup Done')) break;
    }
    return (id: id, issuer: instance['url'] as String);
  }

  final managers = <OidcUserManager>[];
  final disposed = <OidcUserManager>{};
  Future<OidcUserManager> startManager(OidcUserManager manager) async {
    managers.add(manager);
    app_state.managersRx.value = [...app_state.managersRx.value, manager];
    await manager.init();
    return manager;
  }

  Future<OidcUserManager> newManager(
    String id,
    String issuer, {
    JsonWebKeyStore? keyStore,
    OidcPlatformSpecificOptions? options,
    Uri? frontChannelLogoutUri,
  }) => startManager(
    conformanceManager(
      issuer,
      keyStore: keyStore,
      id: '$id$idSuffix',
      clientId: _clientId,
      clientSecret: _clientSecret,
      redirectUri: redirectUri,
      postLogoutRedirectUri: redirectUri,
      frontChannelLogoutUri:
          frontChannelLogoutUri ?? Uri(path: 'redirect.html'),
      options: options,
    ),
  );

  // init() shows the stored user before the session is checked, and
  // getAccessToken() waits for that check.
  Future<void> sessionChecked(OidcUserManager manager) async {
    await manager.getAccessToken().timeout(_flowBound);
    // The events of the check arrive one step later.
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> disposeManager(OidcUserManager manager) async {
    if (!disposed.add(manager)) return;
    app_state.managersRx.value = [
      ...app_state.managersRx.value.where((m) => m != manager),
    ];
    await manager.dispose();
  }

  /// The native flow ids each manager's own events() delivered.
  final flowIdsOf = <OidcUserManager, Set<String>>{};
  final eventSubs = <StreamSubscription<OidcEvent>>[];
  void watchNativeEvents(OidcUserManager manager) {
    final ids = flowIdsOf[manager] = <String>{};
    eventSubs.add(
      manager.events().listen((e) {
        if (e is OidcNativeBrowserEvent && e.flowId != null) {
          ids.add(e.flowId!);
        }
      }),
    );
  }

  String eventsDetail(OidcUserManager x, OidcUserManager y) =>
      'native events not per manager: ${x.id}=${flowIdsOf[x]} '
      '${y.id}=${flowIdsOf[y]}';

  // For two managers that both opened a browser.
  List<String> eventProblems(OidcUserManager x, OidcUserManager y) => [
    if (nativeQueue &&
        !nativeEventsStayedPerManager(flowIdsOf[x]!, flowIdsOf[y]!))
      eventsDetail(x, y),
  ];

  Future<String> verdictOf(String instanceId) async {
    final v = await pollConformanceModuleVerdict(
      dio: dio,
      instanceId: instanceId,
    );
    return '${v['status']}/${v['result']}';
  }

  bool accepted(String verdict) {
    final [status, result] = verdict.split('/');
    return isTerminalConformanceStatus(status) &&
        isAcceptableConformanceResult(result);
  }

  // Every native browser event, whichever manager owns it. A disposed
  // manager's own events() stream ends, but the platform keeps working on its
  // flow, and that is what a failed scenario's message has to show. The
  // lines are printed only for a scenario that failed or left a run open.
  var currentScenario = 'setup';
  var keepEvents = false;
  final scenarioEvents = <OidcNativeBrowserEvent>[];
  final nativeSub = OidcPlatform.instance.nativeBrowserEvents().listen(
    scenarioEvents.add,
  );

  // Whether an authorization request reached the instance; null when its log
  // can't be read.
  Future<bool?> reachedSuite(String instanceId) async {
    final log = await fetchTestLogs(dio: dio, instanceId: instanceId);
    return log.isEmpty ? null : suiteLogShowsAuthorizationRequest(log);
  }

  // For a sign-in that failed: says in the log and in the returned note
  // whether its authorization request reached the instance.
  Future<String> suiteNote(String instanceId) async {
    bool? reached;
    try {
      reached = await reachedSuite(instanceId);
    } on Object catch (e) {
      print('[lifecycle] could not read the log of $instanceId: $e');
    }
    final record = lifecycleSuiteRequestRecord(
      scenario: currentScenario,
      reached: reached,
    );
    print('OIDC_E2E_EVENT ${jsonEncode(record)}');
    return 'authorization request at the suite: ${reached ?? 'unknown'}';
  }

  // Every scenario signs out through signOut, so that a sign-out that timed out
  // can be looked up in the suite's log of its instance. `otherChecks` is what
  // the scenario checks besides the sign-out: see AttemptSignOuts.
  var signOuts = AttemptSignOuts();
  final endSessionAddresses = <Uri>[];
  if (platform == 'ios') watchEndSessionAddresses(endSessionAddresses.add);
  Future<void> signOut(
    OidcUserManager manager,
    SuiteInstance instance, {
    required List<String> Function() otherChecks,
  }) => signOuts.signOut(
    manager,
    instance,
    firstEvent: scenarioEvents.length,
    otherChecks: otherChecks,
  );

  // Whether the running scenario, which ended in [error], may run again. Only
  // iOS asks: everywhere else a sign-out timeout fails the scenario as it is.
  var signOutRepeats = 0;
  Future<SignOutRepeatReason?> signOutRepeat(Object error, int attempt) async {
    final failed = signOuts.endedIn(error);
    if (platform != 'ios' || failed == null || !isDistinctFlowTimeout(error)) {
      return null;
    }
    final problems = await signOuts.otherProblems(
      verdictOf: verdictOf,
      accepted: accepted,
    );
    // The status before the log: a request that arrives in between shows up
    // in the log.
    String? status;
    try {
      final summary = await getTestSummary(
        dio: dio,
        instanceId: failed.instance.id,
      );
      status = summary['status'] as String?;
    } on Object catch (e) {
      print('[lifecycle] could not read ${failed.instance.id}: $e');
    }
    final log = await fetchTestLogs(dio: dio, instanceId: failed.instance.id);
    final flow = timedOutSignOut(
      scenarioEvents.skip(failed.firstEvent),
      ownerId: failed.manager.id,
      flowTimeout: flowTimeoutFor(failed.manager.settings.options, platform),
    );
    final ownAddress = await handedOverOwnAddress(failed, endSessionAddresses);
    final reason = signOutRepeatReason(
      platform: platform,
      attempt: attempt,
      error: error,
      flow: flow,
      otherProblems: problems,
      ownAddress: ownAddress,
      suiteStatus: status,
      suiteLog: log,
    );
    final record = signOutTimeoutRecord(
      scenario: currentScenario,
      platform: platform,
      instanceId: failed.instance.id,
      attempt: attempt,
      reason: reason,
      flow: flow,
      ownAddress: ownAddress,
      suiteStatus: status,
      suiteLog: log,
    );
    print('OIDC_E2E_EVENT ${jsonEncode(record)}');
    for (final p in problems) {
      print('[lifecycle] $currentScenario: also $p');
    }
    if (reason != null) {
      signOutRepeats++;
      print('[lifecycle] $currentScenario runs again (${reason.id})');
    }
    return reason;
  }

  final outcomes = <LifecycleOutcome>[];
  Future<void> scenario(
    String name,
    Future<LifecycleOutcome> Function() body,
  ) async {
    print('[lifecycle] $name ...');
    currentScenario = name;
    var outcome = await runLifecycleScenario(
      name,
      body: body,
      startAttempt: (attempt) async {
        final oldInstances = [...attemptInstances];
        final oldManagers = managers.sublist(firstManager);
        attemptInstances.clear();
        firstManager = managers.length;
        scenarioEvents.clear();
        keepEvents = false;
        signOuts = AttemptSignOuts();
        endSessionAddresses.clear();
        if (attempt == 1) return;
        idSuffix = '-repeat';
        for (final id in oldInstances) {
          try {
            await cancelTest(dio: dio, instanceId: id);
          } on Object catch (e) {
            print('[lifecycle] could not stop instance $id: $e');
          }
        }
        for (final m in oldManagers) {
          await disposeManager(m);
        }
      },
      endAttempt: (outcome) {
        if (keepEvents || !outcome.passed) {
          for (final e in scenarioEvents) {
            print(lifecycleNativeEventLine(e, scenario: name));
          }
        }
      },
      repeatReason: signOutRepeat,
    );
    idSuffix = '';
    if (!outcome.passed) {
      outcome = LifecycleOutcome.failed(
        name,
        lifecycleFailureDetail(outcome.detail, scenarioEvents),
      );
    }
    print('[lifecycle] $outcome');
    outcomes.add(outcome);
  }

  // A manager whose authorization request the suite refuses with an error
  // page: a flow against it never redirects. The manager reads discovery
  // first (init), then its instance is stopped, because a stopped instance
  // does not serve discovery any more.
  Future<OidcUserManager> deadManager(
    String id, {
    OidcPlatformSpecificOptions? options,
  }) async {
    final dead = await readyInstance();
    final manager = await newManager(id, dead.issuer, options: options);
    await cancelTest(dio: dio, instanceId: dead.id);
    return manager;
  }

  // The manager's own discovery document, except that its sign-in page is
  // [page], which this app serves (web only).
  OidcProviderMetadata withSignInPage(OidcUserManager manager, Uri page) =>
      OidcProviderMetadata.fromJson({
        ...manager.discoveryDocument.src,
        'authorization_endpoint': Uri.base.resolveUri(page).toString(),
      });

  // A manager whose login never redirects, plus the discovery document its
  // login must be given (null when the manager's own already holds it open).
  //
  // Native and desktop stop the suite instance. A browser cannot (the DELETE
  // is blocked by CORS), so there the popup goes to a page that never
  // redirects instead: the manager keeps its live discovery document, except
  // for an authorization_endpoint that points at that page.
  Future<(OidcUserManager, OidcProviderMetadata?)> holdOpenManager(
    String id, {
    OidcPlatformSpecificOptions? options,
  }) async {
    if (!kIsWeb) {
      return (await deadManager(id, options: options), null);
    }
    final live = await readyInstance();
    final m = await newManager(id, live.issuer, options: options);
    return (m, withSignInPage(m, Uri(path: 'never_redirects.html')));
  }

  try {
    // L1: two managers, one after the other. The first manager is not the
    // newest one, which is exactly what the conformance plans never test.
    await scenario(LifecycleScenario.backToBack, () async {
      final ia = await readyInstance();
      final ib = await readyInstance();
      final a = await newManager('lifecycle-a', ia.issuer);
      final b = await newManager('lifecycle-b', ib.issuer);
      watchNativeEvents(a);
      watchNativeEvents(b);
      final userA = await a.loginAuthorizationCodeFlow().timeout(_flowBound);
      final tokenFileProblems = userA == null
          ? const <String>[]
          : await windowsTokenFileProblems(a, userA.token);
      if (plan.logsOut) {
        await signOut(
          a,
          ia,
          otherChecks: () => [
            ...tokenFileProblems,
            // If the scenario ends here, b never opened a browser.
            if (flowIdsOf[b]!.isNotEmpty) eventsDetail(a, b),
          ],
        ).timeout(_flowBound);
      }
      final userB = await b.loginAuthorizationCodeFlow().timeout(_flowBound);
      if (plan.logsOut) {
        await signOut(
          b,
          ib,
          otherChecks: () => eventProblems(a, b),
        ).timeout(_flowBound);
      }
      final va = await verdictOf(ia.id);
      final vb = await verdictOf(ib.id);
      final problems = [
        if (userA == null) 'manager a got no user',
        if (userB == null) 'manager b got no user',
        ...tokenFileProblems,
        if (!accepted(va)) 'instance a verdict $va',
        if (!accepted(vb)) 'instance b verdict $vb',
        if (plan.logsOut && a.currentUser != null) 'a still signed in',
        if (plan.logsOut && b.currentUser != null) 'b still signed in',
        ...eventProblems(a, b),
      ];
      return problems.isEmpty
          ? LifecycleOutcome.passed(LifecycleScenario.backToBack, 'a=$va b=$vb')
          : LifecycleOutcome.failed(
              LifecycleScenario.backToBack,
              problems.join('; '),
            );
    });

    // L2: two managers at once. On native the second waits for the first in
    // the queue; neither is cancelled.
    await scenario(LifecycleScenario.concurrent, () async {
      final ic = await readyInstance();
      final id = await readyInstance();
      final c = await newManager('lifecycle-c', ic.issuer);
      final d = await newManager('lifecycle-d', id.issuer);
      watchNativeEvents(c);
      watchNativeEvents(d);
      final users = await Future.wait([
        c.loginAuthorizationCodeFlow(),
        d.loginAuthorizationCodeFlow(),
      ]).timeout(_flowBound * 2);
      if (plan.logsOut) {
        await Future.wait([
          signOut(c, ic, otherChecks: () => eventProblems(c, d)),
          signOut(d, id, otherChecks: () => eventProblems(c, d)),
        ]).timeout(_flowBound * 2);
      }
      final vc = await verdictOf(ic.id);
      final vd = await verdictOf(id.id);
      final problems = [
        if (users[0] == null) 'manager c got no user (cancelled?)',
        if (users[1] == null) 'manager d got no user (cancelled?)',
        if (!accepted(vc)) 'instance c verdict $vc',
        if (!accepted(vd)) 'instance d verdict $vd',
        ...eventProblems(c, d),
      ];
      return problems.isEmpty
          ? LifecycleOutcome.passed(LifecycleScenario.concurrent, 'c=$vc d=$vd')
          : LifecycleOutcome.failed(
              LifecycleScenario.concurrent,
              problems.join('; '),
            );
    });

    // L3: Future.wait logout of three managers; the OP must see every
    // end-session (each instance only passes once it received one).
    await scenario(LifecycleScenario.logoutThree, () async {
      if (!plan.logsOut) {
        // Every platform the harness runs on registers a redirect with a host
        // here (getPlatformRedirectUri(needsSessionState: true)), so this is
        // a harness defect, never a reason to skip.
        return LifecycleOutcome.failed(
          LifecycleScenario.logoutThree,
          'the logout plan cannot run: $redirectUri has no host for the '
          'suite to compute session_state from',
        );
      }
      final instances = [for (var i = 0; i < 3; i++) await readyInstance()];
      final ms = [
        for (var i = 0; i < 3; i++)
          await newManager('lifecycle-logout-$i', instances[i].issuer),
      ];
      for (final m in ms) {
        await m.loginAuthorizationCodeFlow().timeout(_flowBound);
      }
      await Future.wait([
        for (var i = 0; i < 3; i++)
          signOut(ms[i], instances[i], otherChecks: () => const []),
      ]).timeout(_flowBound * 3);
      final verdicts = [for (final i in instances) await verdictOf(i.id)];
      final problems = [
        for (var i = 0; i < 3; i++) ...[
          if (!accepted(verdicts[i]))
            'instance $i verdict ${verdicts[i]} (no end-session seen?)',
          if (ms[i].currentUser != null) 'manager $i still signed in',
        ],
      ];
      return problems.isEmpty
          ? LifecycleOutcome.passed(
              LifecycleScenario.logoutThree,
              verdicts.join(', '),
            )
          : LifecycleOutcome.failed(
              LifecycleScenario.logoutThree,
              problems.join('; '),
            );
    });

    // L4: flowTimeoutSeconds against a flow that never redirects must throw
    // the distinct timeout, not return null like a closed browser.
    await scenario(LifecycleScenario.flowTimeout, () async {
      final (m, override) = await holdOpenManager(
        'lifecycle-timeout',
        options: conformanceOptionsWithFlowTimeout(lifecycleTimeoutSeconds),
      );
      Object? error;
      OidcUser? user;
      try {
        user = await m
            .loginAuthorizationCodeFlow(discoveryDocumentOverride: override)
            .timeout(_flowBound);
      } on Object catch (e) {
        error = e;
      }
      await disposeManager(m);
      return isDistinctFlowTimeout(error)
          ? LifecycleOutcome.passed(LifecycleScenario.flowTimeout, '$error')
          : LifecycleOutcome.failed(
              LifecycleScenario.flowTimeout,
              'expected OidcFlowTimeoutException, got '
              '${error ?? 'result $user'}',
            );
    });

    // L5: signInSilent with no refresh token opens no browser on native and
    // desktop: it throws, and the OP sees zero authorization requests.
    await scenario(LifecycleScenario.silentNoRefresh, () async {
      if (!silentSignInMustOpenNoBrowser(isWeb: kIsWeb)) {
        return const LifecycleOutcome.skipped(
          LifecycleScenario.silentNoRefresh,
          'the web renews with a hidden iframe instead',
        );
      }
      final instance = await readyInstance();
      final m = await newManager('lifecycle-silent', instance.issuer);
      Object? error;
      try {
        await m.signInSilent().timeout(_promptBound);
      } on Object catch (e) {
        error = e;
      }
      final log = await fetchTestLogs(dio: dio, instanceId: instance.id);
      final sawAuthorize = suiteLogShowsAuthorizationRequest(log);
      await cancelTest(dio: dio, instanceId: instance.id);
      await disposeManager(m);
      final problems = [
        if (error is! OidcSilentSignInUnavailableException)
          'expected OidcSilentSignInUnavailableException, got $error',
        if (sawAuthorize) 'the OP received an authorization request',
        if (log.isEmpty) 'the suite log could not be read',
      ];
      return problems.isEmpty
          ? const LifecycleOutcome.passed(
              LifecycleScenario.silentNoRefresh,
              'threw OidcSilentSignInUnavailableException, 0 authorize '
              'requests',
            )
          : LifecycleOutcome.failed(
              LifecycleScenario.silentNoRefresh,
              problems.join('; '),
            );
    });

    // L6/L7: cancelInteraction() and dispose() while a flow is open end it
    // with null at once, and the next manager's flow still works.
    // The web runs both once with a new tab and once with a popup window.
    for (final (viaDispose, popup) in [
      (false, false),
      (true, false),
      if (kIsWeb) (false, true),
      if (kIsWeb) (true, true),
    ]) {
      final name =
          (viaDispose
              ? LifecycleScenario.disposeMidFlow
              : LifecycleScenario.cancelMidFlow) +
          (popup ? ' (popup)' : '');
      await scenario(name, () async {
        if (!cancelsFlow) {
          return LifecycleOutcome.skipped(
            name,
            'cancelInteraction() does not end a running flow on this '
            'platform',
          );
        }
        final (m, override) = await holdOpenManager(
          '${viaDispose ? 'lifecycle-dispose' : 'lifecycle-cancel'}'
          '${popup ? '-popup' : ''}',
          // Long enough that only the cancel can end the flow.
          options: conformanceOptionsWithFlowTimeout(120, webPopup: popup),
        );
        if (kIsWeb && !viaDispose) {
          // The window is open already, and the request isn't ready yet.
          final unready = m.loginAuthorizationCodeFlow(
            discoveryDocumentOverride: override,
          );
          await m.cancelInteraction();
          // The sign-in page never redirects, so this throws if it was opened.
          await unready.timeout(_promptBound);
        }
        final opened = Completer<void>();
        final sub = m.events().listen((e) {
          if (e is OidcBrowserOpenedEvent && !opened.isCompleted) {
            opened.complete();
          }
        });
        final login = m.loginAuthorizationCodeFlow(
          discoveryDocumentOverride: override,
        );
        var sawOpened = true;
        if (nativeQueue) {
          try {
            await opened.future.timeout(const Duration(seconds: 60));
          } on TimeoutException {
            sawOpened = false;
          }
        } else {
          // The desktop loopback path and the web emit no browser events. Give
          // the flow time to bind its listener or open its popup.
          await Future<void>.delayed(const Duration(seconds: 5));
        }
        await sub.cancel();
        final stopwatch = Stopwatch()..start();
        if (viaDispose) {
          await disposeManager(m);
        } else {
          await m.cancelInteraction();
        }
        Object? error;
        OidcUser? user;
        try {
          user = await login.timeout(_promptBound);
        } on Object catch (e) {
          error = e;
        }
        stopwatch.stop();
        if (!viaDispose) await disposeManager(m);
        final problems = [
          if (error != null) 'the flow threw $error instead of returning null',
          if (user != null) 'the flow still logged in',
        ];
        if (viaDispose && problems.isEmpty) {
          final next = await readyInstance();
          final n = await newManager('lifecycle-after-dispose', next.issuer);
          final OidcUser? nextUser;
          try {
            nextUser = await n.loginAuthorizationCodeFlow().timeout(_flowBound);
          } on Object catch (e, st) {
            return LifecycleOutcome.failed(
              name,
              'the next manager threw $e; ${await suiteNote(next.id)}\n$st',
            );
          }
          if (nextUser == null) problems.add(await suiteNote(next.id));
          // The logout module only finishes once it saw the end-session call.
          if (plan.logsOut && nextUser != null) {
            await signOut(
              n,
              next,
              otherChecks: () => problems,
            ).timeout(_flowBound);
          }
          final v = await verdictOf(next.id);
          if (nextUser == null) problems.add('the next manager got no user');
          if (!accepted(v)) problems.add('the next instance verdict $v');
        }
        return problems.isEmpty
            ? LifecycleOutcome.passed(
                name,
                'ended after ${stopwatch.elapsedMilliseconds}ms'
                '${sawOpened ? '' : ' (no opened event seen within 60s)'}',
              )
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }

    // L8: a manager's cancelInteraction() hands the browser to the flow queued
    // behind it, with nobody closing a stale tab. On Android the cancelled
    // Custom Tab or Auth Tab must be dismissed for the app to resume; the
    // queued flow waits for that resume before it opens its own browser.
    await scenario(LifecycleScenario.handOver, () async {
      const name = LifecycleScenario.handOver;
      if (!nativeQueue) {
        return const LifecycleOutcome.skipped(
          name,
          'only the native browser queue has a flow waiting behind another',
        );
      }
      final (a, override) = await holdOpenManager(
        'lifecycle-handover-a',
        options: conformanceOptionsWithFlowTimeout(120),
      );
      final live = await readyInstance();
      final b = await newManager('lifecycle-handover-b', live.issuer);
      final aLogin = a.loginAuthorizationCodeFlow(
        discoveryDocumentOverride: override,
      );
      unawaited(aLogin.then<OidcUser?>((_) => null, onError: (_) => null));
      // Let A's browser open before B queues behind it.
      await Future<void>.delayed(const Duration(seconds: 10));
      final bLogin = b.loginAuthorizationCodeFlow();
      unawaited(bLogin.then<OidcUser?>((_) => null, onError: (_) => null));
      await Future<void>.delayed(const Duration(seconds: 2));
      await a.cancelInteraction();
      final problems = <String>[];
      OidcUser? aUser;
      try {
        aUser = await aLogin.timeout(_promptBound);
      } on Object catch (e) {
        problems.add('A threw $e instead of returning null');
      }
      if (aUser != null) problems.add('A still logged in');
      OidcUser? bUser;
      try {
        bUser = await bLogin.timeout(_flowBound);
      } on Object catch (e) {
        problems.add('B did not proceed after A was cancelled: $e');
      }
      if (bUser == null) {
        problems
          ..add('B got no user')
          ..add(await suiteNote(live.id));
      }
      if (plan.logsOut && bUser != null) {
        await signOut(b, live, otherChecks: () => problems).timeout(_flowBound);
      }
      final v = await verdictOf(live.id);
      if (!accepted(v)) problems.add('B instance verdict $v');
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, 'B signed in, verdict $v')
          : LifecycleOutcome.failed(name, problems.join('; '));
    });

    // L9 (#518): A is cancelled right after its browser opened, before its
    // sheet is on screen, and B signs in straight after. The cancel waits for
    // A's sheet and then cancels the presented session, which dismisses it;
    // B starts once it is gone. Three runs, each checked from one ordered
    // trace of native events recorded by the debug-only hook: the cancel
    // waited for the sheet, A settled before B started, B signed in, and
    // nothing is left on screen. At least one run must have reached the
    // cancel-before-the-sheet path. In one run B may time out under its own
    // sheet: tool/ios_sheet_runs.dart then fails the job unless the simulator
    // never started a web process for that sheet.
    await scenario(LifecycleScenario.cancelBeforeSheet, () async {
      const name = LifecycleScenario.cancelBeforeSheet;
      if (platform != 'ios') {
        return const LifecycleOutcome.skipped(
          name,
          'only iOS observes sheets and defers a cancel until one shows',
        );
      }
      const hooks = MethodChannel('dev.bdaya.oidc_darwin/test_hooks');
      Future<List<Map<String, Object?>>> take() async {
        final raw =
            await hooks.invokeListMethod<String>('takeCoordinatorTrace') ??
            const <String>[];
        return [
          for (final s in raw) (jsonDecode(s) as Map).cast<String, Object?>(),
        ];
      }

      Future<int> presented() async =>
          await hooks.invokeMethod<int>('presentedControllerCount') ?? 0;

      try {
        await hooks.invokeMethod<void>('startCoordinatorTrace');
      } on MissingPluginException {
        return const LifecycleOutcome.failed(
          name,
          'test hook missing: the iOS host is not a debug build',
        );
      }
      const runs = 3;
      final problems = <String>[];
      final lines = <String>[];
      final summaries = <Map<String, Object?>>[];
      var deferredRuns = 0;
      try {
        for (var i = 1; i <= runs; i++) {
          final run = 'run $i';
          final leftBefore = await presented();
          if (leftBefore != 0) {
            problems.add(
              '$run: $leftBefore controllers presented at the start',
            );
            break;
          }
          await take();
          final (a, override) = await holdOpenManager(
            'lifecycle-cancel-before-sheet-a$i',
            options: conformanceOptionsWithFlowTimeout(120),
          );
          final live = await readyInstance();
          final b = await newManager(
            'lifecycle-cancel-before-sheet-b$i',
            live.issuer,
            options: conformanceOptionsWithFlowTimeout(40),
          );
          final opened = Completer<void>();
          final sub = a.events().listen((e) {
            if (e is OidcBrowserOpenedEvent && !opened.isCompleted) {
              opened.complete();
            }
          });
          final aLogin = a.loginAuthorizationCodeFlow(
            discoveryDocumentOverride: override,
          );
          unawaited(aLogin.then<OidcUser?>((_) => null, onError: (_) => null));
          try {
            await opened.future.timeout(const Duration(seconds: 60));
          } on TimeoutException {
            problems.add('$run: A never reported its browser as opened');
          }
          await a.cancelInteraction();
          try {
            final user = await aLogin.timeout(_promptBound);
            if (user != null) problems.add('$run: A signed in');
          } on Object catch (e) {
            problems.add('$run: A threw $e instead of returning null');
          }
          final bWatch = Stopwatch()..start();
          OidcUser? bUser;
          Object? bError;
          try {
            bUser = await b.loginAuthorizationCodeFlow().timeout(_flowBound);
          } on Object catch (e) {
            bError = e;
          }
          bWatch.stop();
          // B's reply comes after its own settle gate, which gives up after
          // 2 s; allow its sheet a little longer to go. A sheet that stays is
          // the #518 failure.
          var left = await presented();
          final leftBy = DateTime.now().add(const Duration(seconds: 5));
          while (left != 0 && DateTime.now().isBefore(leftBy)) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            left = await presented();
          }
          final trace = await take();
          await sub.cancel();
          await disposeManager(a);
          await disposeManager(b);

          final summary = cancelBeforeSheetSummary(
            trace,
            bSignedIn: bUser != null,
            bMs: bWatch.elapsedMilliseconds,
            presentedAfter: left,
            bError: bError?.toString(),
            bReachedSuite: bUser == null ? await reachedSuite(live.id) : null,
          );
          if (summary['cancel_deferred'] == true) deferredRuns++;
          for (final (seq, e) in trace.indexed) {
            final line = jsonEncode({
              'schema': 'oidc.e2e_event/1',
              'type': 'cancel_before_sheet_trace',
              'run': run,
              'seq': seq + 1,
              'of': trace.length,
              'event': e,
            });
            print('OIDC_E2E_EVENT $line');
          }
          summaries.add(summary);
          final record = sheetRunRecord(
            type: 'cancel_before_sheet_run',
            run: i,
            of: runs,
            recordedAt: DateTime.now(),
            summary: summary,
          );
          print('OIDC_E2E_EVENT ${jsonEncode(record)}');
          keepEvents |= record['b_needs_launch_proof'] == true;
          final text = coordinatorTraceText(trace);
          for (var k = 0; k < text.length; k += 10) {
            final part = text.skip(k).take(10).join(', ');
            print('[lifecycle] L9 $run trace: $part');
          }
          lines.add(
            summary['cancel_deferred'] == true
                ? "$run: A's sheet seen ${summary['a_sheet_seen_ms']}ms after "
                      'the cancel request, settled after '
                      '${summary['a_settle_ms']}ms, B waited '
                      '${summary['b_wait_ms']}ms to open and signed in '
                      '${bUser != null} (${bWatch.elapsedMilliseconds}ms)'
                : "$run: A's sheet was up before the cancel, B signed in "
                      '${bUser != null} (${bWatch.elapsedMilliseconds}ms)',
          );
          for (final p in cancelBeforeSheetProblems(summary)) {
            problems.add('$run: $p');
          }
        }
      } finally {
        await hooks.invokeMethod<void>('stopCoordinatorTrace');
      }
      problems.addAll(launchProofProblems(summaries));
      if (problems.isEmpty && deferredRuns == 0) {
        problems.add(
          "no run reached the path: A's sheet was always up before the cancel",
        );
      }
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, lines.join('\n'))
          : LifecycleOutcome.failed(
              name,
              '${lines.join('\n')}\n${problems.join('; ')}',
            );
    });
    // L10: a flow that ends while its sheet is up but unseen. A debug-only
    // hook hides A's sheet from the presence poll. Once A's sheet is on screen
    // (read from the probe, not timed), a second hook fires A's flow timeout
    // through the same path as its timer. The timeout cancels A, and the
    // extra look A takes as it retires must still see the dismissing sheet,
    // so A is not left stale-risk and B's sheet counts as B's. Three runs,
    // each checked from one ordered trace of native events. B may time out
    // under its own sheet as in L9.
    await scenario(LifecycleScenario.unseenSheet, () async {
      const name = LifecycleScenario.unseenSheet;
      if (platform != 'ios') {
        return const LifecycleOutcome.skipped(name, 'only iOS observes sheets');
      }
      const hooks = MethodChannel('dev.bdaya.oidc_darwin/test_hooks');
      Future<List<Map<String, Object?>>> take() async {
        final raw =
            await hooks.invokeListMethod<String>('takeCoordinatorTrace') ??
            const <String>[];
        return [
          for (final s in raw) (jsonDecode(s) as Map).cast<String, Object?>(),
        ];
      }

      Future<int> presented() async =>
          await hooks.invokeMethod<int>('presentedControllerCount') ?? 0;

      try {
        await hooks.invokeMethod<void>('startCoordinatorTrace');
      } on MissingPluginException {
        return const LifecycleOutcome.failed(
          name,
          'test hook missing: the iOS host is not a debug build',
        );
      }
      const runs = 3;
      final problems = <String>[];
      final lines = <String>[];
      final summaries = <Map<String, Object?>>[];
      try {
        for (var i = 1; i <= runs; i++) {
          final run = 'run $i';
          final leftBefore = await presented();
          if (leftBefore != 0) {
            problems.add(
              '$run: $leftBefore controllers presented at the start',
            );
            break;
          }
          await take();
          await hooks.invokeMethod<void>('hideNextFlowSheetFromPoll');
          final (a, override) = await holdOpenManager(
            'lifecycle-unseen-sheet-a$i',
            options: conformanceOptionsWithFlowTimeout(120),
          );
          final live = await readyInstance();
          final b = await newManager(
            'lifecycle-unseen-sheet-b$i',
            live.issuer,
            options: conformanceOptionsWithFlowTimeout(40),
          );
          var aDone = false;
          Object? aError;
          final aLogin = a
              .loginAuthorizationCodeFlow(discoveryDocumentOverride: override)
              .then<void>(
                (_) {
                  aDone = true;
                },
                onError: (Object e) {
                  aDone = true;
                  aError = e;
                },
              );
          // A's sheet on screen, as the probe sees it.
          final sheetBy = DateTime.now().add(const Duration(seconds: 60));
          var up = await presented();
          while (up == 0 && !aDone && DateTime.now().isBefore(sheetBy)) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            up = await presented();
          }
          if (up == 0) {
            problems.add("$run: A's sheet never showed");
          }
          await hooks.invokeMethod<void>('fireFlowTimeoutNow');
          try {
            await aLogin.timeout(_promptBound);
          } on TimeoutException {
            problems.add("$run: A's login did not end after its timeout");
          }
          final aTimedOut = aError is OidcFlowTimeoutException;
          OidcUser? bUser;
          Object? bError;
          try {
            bUser = await b.loginAuthorizationCodeFlow().timeout(_flowBound);
          } on Object catch (e) {
            bError = e;
          }
          var left = await presented();
          final leftBy = DateTime.now().add(const Duration(seconds: 5));
          while (left != 0 && DateTime.now().isBefore(leftBy)) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            left = await presented();
          }
          final trace = await take();
          await disposeManager(a);
          await disposeManager(b);

          final summary = sheetSeenAtRetireSummary(
            trace,
            aTimedOut: aTimedOut,
            bSignedIn: bUser != null,
            presentedAfter: left,
            bError: bError?.toString(),
            bReachedSuite: bUser == null ? await reachedSuite(live.id) : null,
          );
          for (final (seq, e) in trace.indexed) {
            final line = jsonEncode({
              'schema': 'oidc.e2e_event/1',
              'type': 'unseen_sheet_trace',
              'run': run,
              'seq': seq + 1,
              'of': trace.length,
              'event': e,
            });
            print('OIDC_E2E_EVENT $line');
          }
          summaries.add(summary);
          final record = sheetRunRecord(
            type: 'unseen_sheet_run',
            run: i,
            of: runs,
            recordedAt: DateTime.now(),
            summary: summary,
          );
          print('OIDC_E2E_EVENT ${jsonEncode(record)}');
          keepEvents |= record['b_needs_launch_proof'] == true;
          final text = coordinatorTraceText(trace);
          for (var k = 0; k < text.length; k += 10) {
            final part = text.skip(k).take(10).join(', ');
            print('[lifecycle] L10 $run trace: $part');
          }
          final runProblems = sheetSeenAtRetireProblems(summary);
          lines.add(
            '$run: seen when A retired ${summary['a_seen_at_retire_after_timeout']}, '
            'stale sheets ${summary['stale_sheets']}, B signed in '
            '${bUser != null}',
          );
          for (final p in runProblems) {
            problems.add('$run: $p');
          }
        }
      } finally {
        await hooks.invokeMethod<void>('stopCoordinatorTrace');
      }
      problems.addAll(launchProofProblems(summaries));
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, lines.join('\n'))
          : LifecycleOutcome.failed(
              name,
              '${lines.join('\n')}\n${problems.join('; ')}',
            );
    });

    // L11: the app was ended while the user signed in in the browser. The next
    // manager with the same id finishes the sign-in from the redirect that the
    // platform kept: with the state, nonce and code verifier that the first one
    // left in the store, and with the code that the provider really issued.
    for (final afterInit in platform == 'android' ? [false, true] : <bool>[]) {
      final name = afterInit
          ? LifecycleScenario.interruptedAfterInit
          : LifecycleScenario.interruptedInit;
      await scenario(name, () async {
        final real = OidcPlatform.instance;
        final interrupted = InterruptedPlatform(real);
        OidcPlatform.instance = interrupted;
        try {
          final live = await readyInstance();
          final id = 'lifecycle-interrupted-$afterInit';
          final first = await newManager(id, live.issuer);
          unawaited(
            first.loginAuthorizationCodeFlow().then<void>(
              (_) {},
              onError: (_) {},
            ),
          );
          await interrupted.captured.timeout(_flowBound);
          await disposeManager(first);

          if (!afterInit) await interrupted.release();
          final next = await newManager(id, live.issuer);
          final problems = [
            if (afterInit && next.currentUser != null)
              'signed in without the redirect',
          ];
          if (afterInit) {
            final signedIn = next.userChanges().firstWhere((u) => u != null);
            await interrupted.release();
            await signedIn.timeout(_flowBound);
          }
          if (next.currentUser == null) problems.add('got no user');
          if (interrupted.kept != 0) problems.add('the redirect is still kept');
          if (plan.logsOut && next.currentUser != null) {
            await signOut(
              next,
              live,
              otherChecks: () => problems,
            ).timeout(_flowBound);
          }
          final v = await verdictOf(live.id);
          if (!accepted(v)) problems.add('instance verdict $v');
          return problems.isEmpty
              ? LifecycleOutcome.passed(name, v)
              : LifecycleOutcome.failed(name, problems.join('; '));
        } finally {
          OidcPlatform.instance = real;
          await interrupted.close();
        }
      });
    }

    // L12: a start-up whose discovery document names an http key URL. The
    // suite serves its keys over https, so the second manager gets the live
    // document with only the jwks_uri changed. `.invalid` never resolves (RFC
    // 6761). All three managers use the example's store.
    await scenario(LifecycleScenario.refusedKeyUrl, () async {
      const name = LifecycleScenario.refusedKeyUrl;
      const id = 'lifecycle-refused-key-url';
      final live = await readyInstance();
      final first = await newManager(id, live.issuer);
      final user = await first.loginAuthorizationCodeFlow().timeout(_flowBound);
      final document = first.discoveryDocument.src;
      await disposeManager(first);

      final refused = OidcUserManager(
        id: first.id,
        discoveryDocument: OidcProviderMetadata.fromJson({
          ...document,
          'jwks_uri': 'http://keys.invalid/jwks',
        }),
        clientCredentials: first.clientCredentials,
        store: createExampleStore(),
        httpClient: first.httpClient,
        settings: first.settings,
      );
      const reason = OidcStoredSessionKeptReason.keyUrlRefused;
      final events = <OidcStoredSessionKeptReason>[];
      eventSubs.add(
        refused.events().listen((e) {
          if (e is OidcStoredSessionKeptEvent) events.add(e.reason);
        }),
      );
      await startManager(refused);
      await sessionChecked(refused);
      final kept = refused.keptSession?.reason;
      final problems = [
        if (user == null) 'the sign-in got no user',
        if (refused.currentUser != null) 'signed in with a refused key URL',
        if (kept != reason) 'expected keptSession to say $reason, got $kept',
        if (!listEquals(events, [reason]))
          'expected one event with $reason, got $events',
      ];
      await disposeManager(refused);

      final next = await newManager(id, live.issuer);
      await sessionChecked(next);
      if (next.currentUser == null || next.currentUser?.uid != user?.uid) {
        problems.add(
          'the https key URL did not sign the user in: ${next.keptSession}',
        );
      }
      if (plan.logsOut && next.currentUser != null) {
        await signOut(
          next,
          live,
          otherChecks: () => problems,
        ).timeout(_flowBound);
      }
      final v = await verdictOf(live.id);
      if (!accepted(v)) problems.add('instance verdict $v');
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, v)
          : LifecycleOutcome.failed(name, problems.join('; '));
    });

    if (platform == 'android') {
      final screen =
          PlatformDispatcher.instance.views.first.physicalSize.height;

      // Closes the tab of [call], which has to wait until then and end without a
      // user. Returns the details to report, and adds what is wrong to
      // [problems].
      Future<String> closeTabOf(
        String what,
        Future<OidcUser?> call, {
        required bool askedForPartial,
        required List<String> problems,
      }) async {
        var ended = false;
        final sinceTap = Stopwatch();
        void onEnd() {
          ended = true;
          sinceTap.stop();
        }

        unawaited(call.then<void>((_) => onEnd(), onError: (_) => onEnd()));
        final ClosedCustomTab closed;
        try {
          closed = await closeCustomTab!(
            beforeTap: () {
              if (ended) {
                problems.add('the $what ended while its tab was open');
              }
              sinceTap.start();
            },
          );
        } on Object catch (e) {
          if (!ended) rethrow;
          throw StateError('the $what had already ended: $e');
        }
        final (:top, :canBePartial) = closed;
        final partial = top > screen * 0.2;
        if (askedForPartial && canBePartial && !partial) {
          problems.add(
            'the tab of the $what was not partial: its top was at $top of '
            '$screen',
          );
        }
        try {
          if (await call.timeout(_promptBound) != null) {
            problems.add('there is a user after the $what');
          }
        } on Object catch (e) {
          problems.add('the $what threw $e after its tab was closed');
        }
        return '$what: ${partial ? 'partial' : 'full'} tab, top at $top of '
            '$screen, ended ${sinceTap.elapsedMilliseconds}ms after the tap';
      }

      // L15: the app cancels a sign-in and starts the next one at once. The
      // cancel makes Android bring the app back to the front. When the second tab
      // opens before that, the app gets there only once the user closes that tab.
      // Which of the two comes first is up to the device; both must pass.
      await scenario(LifecycleScenario.closeRestartedTab, () async {
        const name = LifecycleScenario.closeRestartedTab;
        if (closeCustomTab == null) {
          return const LifecycleOutcome.skipped(
            name,
            'only Patrol can close a tab',
          );
        }
        final m = await deadManager(
          'lifecycle-restarted-tab',
          options: const OidcPlatformSpecificOptions(
            android: OidcNativeOptionsAndroid(
              // An Auth Tab reports its own end.
              useAuthTab: OidcAuthTabMode.never,
              flowTimeoutSeconds: 120,
            ),
          ),
        );
        // Completes once the next tab has had time to cover the app.
        Future<void> tabCoversApp() async {
          await m
              .events()
              .firstWhere((e) => e is OidcBrowserOpenedEvent)
              .timeout(const Duration(seconds: 60));
          await Future<void>.delayed(const Duration(seconds: 5));
        }

        var covered = tabCoversApp();
        final first = m.loginAuthorizationCodeFlow();
        unawaited(first.then<void>((_) {}, onError: (_) {}));
        await covered;

        final problems = <String>[];
        final int resumesBetween;
        final String closed;
        var resumes = 0;
        final lifecycle = AppLifecycleListener(onResume: () => resumes++);
        try {
          await m.cancelInteraction();
          if (await first.timeout(_promptBound) != null) {
            problems.add('the cancelled sign-in signed in');
          }
          covered = tabCoversApp();
          final second = m.loginAuthorizationCodeFlow();
          unawaited(second.then<void>((_) {}, onError: (_) {}));
          await covered;
          resumesBetween = resumes;
          closed = await closeTabOf(
            'second sign-in',
            second,
            askedForPartial: false,
            problems: problems,
          );
        } finally {
          lifecycle.dispose();
        }
        return problems.isEmpty
            ? LifecycleOutcome.passed(
                name,
                'the app was in front $resumesBetween times between the tabs; '
                '$closed',
              )
            : LifecycleOutcome.failed(name, problems.join('; '));
      });

      // L13: a Custom Tab that covers only the lower part of the app. Android
      // pauses the app behind it and never stops it, so the plugin learns of a
      // closed tab in another way than with a full one.
      await scenario(LifecycleScenario.closePartialTab, () async {
        const name = LifecycleScenario.closePartialTab;
        if (closeCustomTab == null) {
          return const LifecycleOutcome.skipped(
            name,
            'only Patrol can close a tab',
          );
        }
        final options = OidcPlatformSpecificOptions(
          android: OidcNativeOptionsAndroid(
            // An Auth Tab is never partial.
            useAuthTab: OidcAuthTabMode.never,
            partialCustomTabs: OidcPartialCustomTabs(
              initialHeightPx: (screen * 0.6).round(),
            ),
            flowTimeoutSeconds: 120,
          ),
        );
        final problems = <String>[];
        final details = <String>[];

        // A sign-in and a sign-out that finish. They also connect the plugin to
        // Chrome, which opens a partial tab only for a connected app.
        final live = await readyInstance();
        final a = await newManager(
          'lifecycle-partial-tab',
          live.issuer,
          options: options,
        );
        final user = await a.loginAuthorizationCodeFlow().timeout(_flowBound);
        if (user == null) {
          problems
            ..add('the sign-in got no user')
            ..add(await suiteNote(live.id));
        } else if (plan.logsOut) {
          await a.logout().timeout(_flowBound);
          if (a.currentUser != null) problems.add('still signed in');
        }
        final v = await verdictOf(live.id);
        if (!accepted(v)) problems.add('instance verdict $v');

        final b = await deadManager(
          'lifecycle-partial-tab-closed',
          options: options,
        );
        details.add(
          await closeTabOf(
            'sign-in',
            b.loginAuthorizationCodeFlow(),
            askedForPartial: true,
            problems: problems,
          ),
        );

        // The instance is stopped only after the sign-in, so that the sign-out
        // gets no redirect. Closing its tab signs the user out all the same.
        if (plan.logsOut) {
          final stopped = await readyInstance();
          final c = await newManager(
            'lifecycle-partial-tab-logout',
            stopped.issuer,
            options: options,
          );
          if (await c.loginAuthorizationCodeFlow().timeout(_flowBound) ==
              null) {
            problems
              ..add('the sign-in before the closed sign-out got no user')
              ..add(await suiteNote(stopped.id));
          } else {
            await cancelTest(dio: dio, instanceId: stopped.id);
            details.add(
              await closeTabOf(
                'sign-out',
                c.logout().then((_) => c.currentUser),
                askedForPartial: true,
                problems: problems,
              ),
            );
          }
        }
        return problems.isEmpty
            ? LifecycleOutcome.passed(name, details.join('; '))
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }

    // L16: the app is updated while a user is signed in. The tokens go back to
    // plaintext under the same names, as `OidcDefaultStore()` 2.x stored them.
    // The next manager with the same id finds the user, leaves no plaintext, and
    // its sign-out leaves no token.
    if (kIsWeb) {
      await scenario(LifecycleScenario.updateSignedIn, () async {
        const id = 'lifecycle-update';
        const prefix = 'oidc.$id.secureTokens.';
        final live = await readyInstance();
        final first = await newManager(id, live.issuer);
        final before = await first.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        await disposeManager(first);
        final tokens = await first.store.getMany(
          OidcStoreNamespace.secureTokens,
          keys: await first.store.getAllKeys(
            OidcStoreNamespace.secureTokens,
            managerId: id,
          ),
          managerId: id,
        );
        for (final MapEntry(:key, :value) in tokens.entries) {
          writeLocalStorage('$prefix$key', value);
        }

        final next = await newManager(id, live.issuer);
        await sessionChecked(next);
        final after = next.currentUser;
        final converted = readLocalStorage(prefix);
        final problems = [
          if (before == null) 'got no user',
          if (tokens.isEmpty) 'nothing was stored',
          if (after == null) 'nobody is signed in after the update',
          if (after?.uid != before?.uid) 'another user after the update',
          // Names only: the values are tokens.
          for (final MapEntry(key: name, :value) in converted.entries)
            if (!value.startsWith('oidcenc.v1.') || !value.endsWith('.name'))
              '$name is not in the new format',
        ];
        // The plan on the web always has a logout. A module without one ends
        // before the second manager can read its discovery document.
        await signOut(
          next,
          live,
          otherChecks: () => problems,
        ).timeout(_flowBound);
        final left = readLocalStorage(prefix).keys;
        if (left.isNotEmpty) problems.add('left after the sign-out: $left');
        final v = await verdictOf(live.id);
        if (!accepted(v)) problems.add('instance verdict $v');
        return problems.isEmpty
            ? LifecycleOutcome.passed(LifecycleScenario.updateSignedIn, v)
            : LifecycleOutcome.failed(
                LifecycleScenario.updateSignedIn,
                problems.join('; '),
              );
      });
    }

    // L14: a user who is signed in starts another sign-in, the app is ended,
    // and the user cancels that sign-in. The app starts, with the earlier
    // session and with the failure to show.
    //
    // The suite can't refuse a sign-in, so the redirect it sent is changed into
    // the one of a cancelled sign-in. Letting the exchange of the code fail
    // instead doesn't work: the suite takes one token request per instance, and
    // ends the instance at the second one.
    if (platform == 'android') {
      await scenario(LifecycleScenario.interruptedFailed, () async {
        const name = LifecycleScenario.interruptedFailed;
        const id = 'lifecycle-interrupted-failed';
        final real = OidcPlatform.instance;
        final interrupted = InterruptedPlatform(real);
        try {
          final live = await readyInstance();
          final first = await newManager(id, live.issuer);
          final earlier = await first.loginAuthorizationCodeFlow().timeout(
            _flowBound,
          );
          if (earlier == null) {
            return LifecycleOutcome.failed(
              name,
              'the first sign-in got no user; ${await suiteNote(live.id)}',
            );
          }
          OidcPlatform.instance = interrupted;
          unawaited(
            first.loginAuthorizationCodeFlow().then<void>(
              (_) {},
              onError: (_) {},
            ),
          );
          await interrupted.captured.timeout(_flowBound);
          await disposeManager(first);

          await interrupted.release(cancelled: true);
          final next = await newManager(id, live.issuer);
          final failure = next.failedRedirectSignIn;
          final problems = [
            if (failure == null) 'the failure is not shown',
            if (failure != null && failure.oauthErrorCode != 'access_denied')
              'failed for another reason: ${failure.error}',
            if (failure?.isTemporary ?? false)
              'the failure is called temporary',
            if (next.currentUser?.token.idToken != earlier.token.idToken)
              'the earlier session is not back',
            if (interrupted.kept != 0) 'the redirect is still kept',
          ];
          if (plan.logsOut && next.currentUser != null) {
            await signOut(
              next,
              live,
              otherChecks: () => problems,
            ).timeout(_flowBound);
          }
          final v = await verdictOf(live.id);
          if (!accepted(v)) problems.add('instance verdict $v');
          return problems.isEmpty
              ? LifecycleOutcome.passed(name, v)
              : LifecycleOutcome.failed(name, problems.join('; '));
        } finally {
          OidcPlatform.instance = real;
          await interrupted.close();
        }
      });
    }

    // L15: the user presses Cancel at the provider, in a new tab and in a
    // popup. The app gets that error once: nothing of the sign-in stays in the
    // store, and the next manager with the same id starts with nobody signed in
    // and signs in as usual. The conformance suite never answers with an error,
    // so a page of this app does (web/cancels_sign_in.html); the second sign-in
    // is the suite's.
    for (final popup in kIsWeb ? [false, true] : <bool>[]) {
      final name = popup
          ? LifecycleScenario.popup(LifecycleScenario.cancelledAtProvider)
          : LifecycleScenario.cancelledAtProvider;
      await scenario(name, () async {
        final id = 'lifecycle-cancelled-at-provider${popup ? '-popup' : ''}';
        final options = conformanceOptionsWithFlowTimeout(120, webPopup: popup);
        final live = await readyInstance();
        final first = await newManager(id, live.issuer, options: options);
        // Other scenarios leave requests that were never answered.
        Future<Set<String>> storedSignIns() async => {
          ...await first.store.getAllKeys(OidcStoreNamespace.state),
          ...await first.store.getAllKeys(OidcStoreNamespace.stateResponse),
        };
        final before = await storedSignIns();
        final page = Uri(
          path: 'cancels_sign_in.html',
          queryParameters: {'iss': '${first.discoveryDocument.issuer}'},
        );
        Object? error;
        try {
          await first
              .loginAuthorizationCodeFlow(
                discoveryDocumentOverride: withSignInPage(first, page),
              )
              .timeout(_flowBound);
        } on Object catch (e) {
          error = e;
        }
        await disposeManager(first);
        final left = (await storedSignIns()).difference(before);

        final next = await newManager(id, live.issuer, options: options);
        final problems = [
          if (error is! OidcException ||
              error.errorResponse?.error != 'access_denied')
            'expected access_denied, got $error',
          if (left.isNotEmpty) 'the store still has ${left.length} sign-in(s)',
          if (next.currentUser != null) 'the next start signed in',
        ];
        final user = await next.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        if (user == null) {
          problems.add('the next sign-in got no user');
        } else if (plan.logsOut) {
          await next.logout().timeout(_flowBound);
        }
        final v = await verdictOf(live.id);
        if (!accepted(v)) problems.add('instance verdict $v');
        return problems.isEmpty
            ? LifecycleOutcome.passed(name, v)
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }

    // L15 too: a sign-in that works ends an older one whose popup is still open.
    // The page of that popup (web/cancels_sign_in.html) waits until the request
    // is gone from the store, and only then comes back.
    if (kIsWeb) {
      const name = LifecycleScenario.newerSignIn;
      await scenario(name, () async {
        final live = await readyInstance();
        final manager = await newManager(
          'lifecycle-newer-sign-in',
          live.issuer,
        );
        Future<Set<String>> requests() =>
            manager.store.getAllKeys(OidcStoreNamespace.state);
        final before = await requests();
        final page = Uri(
          path: 'cancels_sign_in.html',
          queryParameters: {
            'iss': '${manager.discoveryDocument.issuer}',
            'when': 'ended',
          },
        );
        Object? olderEnd;
        final older = manager
            .loginAuthorizationCodeFlow(
              discoveryDocumentOverride: withSignInPage(manager, page),
              options: conformanceOptionsWithFlowTimeout(120, webPopup: true),
            )
            .then<void>(
              (user) => olderEnd = user == null ? 'nobody' : 'somebody',
              onError: (Object e) => olderEnd = e,
            );
        final storedBy = DateTime.now().add(_promptBound);
        while ((await requests()).difference(before).isEmpty &&
            DateTime.now().isBefore(storedBy)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        final open = (await requests()).difference(before);
        final endedBefore = olderEnd;

        final user = await manager.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        try {
          await older.timeout(_promptBound);
        } on TimeoutException {
          olderEnd = 'it did not end';
        }
        final problems = [
          if (open.length != 1)
            'the older sign-in stored ${open.length} requests, not one',
          if (endedBefore != null) 'the older sign-in ended early',
          if (user == null) 'the newer sign-in got no user',
          if (olderEnd != 'nobody')
            'expected nobody from the older sign-in, got $olderEnd',
          if (manager.currentUser?.token.idToken != user?.token.idToken)
            'the older sign-in changed the user',
          if ((await requests()).intersection(open).isNotEmpty)
            'the request of the older sign-in is still stored',
        ];
        if (plan.logsOut && user != null) {
          await manager.logout().timeout(_flowBound);
        }
        final v = await verdictOf(live.id);
        if (!accepted(v)) problems.add('instance verdict $v');
        return problems.isEmpty
            ? LifecycleOutcome.passed(name, v)
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }

    // L17: the provider loads the app's logout address while no manager with
    // that id runs. The next start leaves the session alone when the request
    // names another provider, and deletes it when it names the session. The
    // suite loads that address only during a logout() of the app, so another
    // manager opens it in a tab. It is the app's redirect page, which stores the
    // request for the next start.
    if (kIsWeb) {
      const name = LifecycleScenario.loggedOutWhileClosed;
      await scenario(name, () async {
        const id = 'lifecycle-logged-out-while-closed';
        final base = getPlatformFrontChannelLogoutUri(
          suiteBase: Uri.parse(conformanceBaseUrl),
        );
        // The other managers of this run have the plain address, and leave a
        // request alone that names this one.
        final address = base.replace(
          queryParameters: {
            ...base.queryParameters,
            OidcConstants_Store.managerId: id,
          },
        );
        final live = await readyInstance();
        Future<OidcUserManager> start() =>
            newManager(id, live.issuer, frontChannelLogoutUri: address);
        final opener = await newManager('$id-opener', live.issuer);

        Future<bool> isStored() async {
          final raw = await opener.store.getCurrentFrontChannelLogoutRequest();
          return raw != null &&
              Uri.parse(raw).queryParameters[OidcConstants_Store.managerId] ==
                  id;
        }

        // Loads the logout address with [session], which says whose it is.
        Future<void> logOutAtProvider(Map<String, String> session) async {
          final page = address.replace(
            queryParameters: {...address.queryParameters, ...session},
          );
          final tab = opener.loginAuthorizationCodeFlow(
            discoveryDocumentOverride: withSignInPage(opener, page),
            // Longer than the poll below, so the cancel ends the flow.
            options: conformanceOptionsWithFlowTimeout(120),
          );
          final storedBy = DateTime.now().add(_promptBound);
          while (!await isStored() && DateTime.now().isBefore(storedBy)) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          await opener.cancelInteraction();
          await tab.timeout(_promptBound);
        }

        final first = await start();
        final user = await first.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        if (user == null) {
          return LifecycleOutcome.failed(
            name,
            'the sign-in got no user; ${await suiteNote(live.id)}',
          );
        }
        final claims = user.parsedIdToken.claims;
        await disposeManager(first);

        final problems = <String>[];
        await logOutAtProvider({'iss': 'https://other.example.com'});
        if (!await isStored()) problems.add('the page stored no request');
        final kept = await start();
        // Ends when the session is checked.
        await kept.getAccessToken().timeout(_flowBound);
        if (kept.currentUser?.uid != user.uid) {
          problems.add('a logout by another provider ended the session');
        }
        await disposeManager(kept);

        await logOutAtProvider({'iss': '${claims.issuer}', 'sid': ?claims.sid});
        if (!await isStored()) problems.add('the page stored no 2nd request');
        final next = await start();
        final stored = await next.store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: id,
        );
        if (next.currentUser != null) problems.add('still signed in');
        if (stored != null) problems.add('the session is still stored');
        if (await isStored()) problems.add('the request is still stored');

        await disposeManager(next);

        // The suite answers one sign-in per instance.
        final other = await readyInstance();
        final later = await newManager(
          id,
          other.issuer,
          frontChannelLogoutUri: address,
        );
        final again = await later.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        if (again == null) {
          problems.add('the next sign-in got no user');
        } else if (plan.logsOut) {
          await later.logout().timeout(_flowBound);
        }
        final v = await verdictOf(other.id);
        if (!accepted(v)) problems.add('instance verdict $v');
        return problems.isEmpty
            ? LifecycleOutcome.passed(name, v)
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }

    // L18: somebody else signs in while a user is signed in. The suite has one
    // subject only, so the other person is the one of a second instance, which
    // is another issuer with keys of its own. Each instance gets one token
    // request, the only one it takes.
    if (accountSwitchPlatforms.contains(platform)) {
      await scenario(LifecycleScenario.accountSwitch, () async {
        const name = LifecycleScenario.accountSwitch;
        const id = 'lifecycle-account-switch';
        final ia = await readyInstance();
        final ib = await readyInstance();
        // Reads the other instance's discovery document, and nothing else.
        final reader = await newManager('$id-document', ib.issuer);
        final other = reader.discoveryDocument;
        // discoveryDocumentOverride doesn't bring the keys of that issuer.
        final first = await newManager(
          id,
          ia.issuer,
          keyStore: JsonWebKeyStore()..addKeySetUrl(other.jwksUri!),
        );
        final earlier = await first.loginAuthorizationCodeFlow().timeout(
          _flowBound,
        );
        if (earlier == null) {
          return LifecycleOutcome.failed(
            name,
            'the first sign-in got no user; ${await suiteNote(ia.id)}',
          );
        }

        // What the app is told, in this order.
        final told = <String>[];
        eventSubs.add(
          first.events().listen((e) {
            if (e is OidcPreLogoutEvent) {
              told.add('leaves ${e.currentUser?.claims.issuer}');
            }
          }),
        );
        final changes = first
            .userChanges()
            .skip(1)
            .listen((u) => told.add('user ${u?.claims.issuer}'));
        final user = await first
            .loginAuthorizationCodeFlow(discoveryDocumentOverride: other)
            .timeout(_flowBound);
        await Future<void>.delayed(Duration.zero);
        await changes.cancel();
        final expected = [
          'leaves ${earlier.claims.issuer}',
          'user ${other.issuer}',
        ];
        final problems = [
          if (user == null)
            'the second sign-in got no user; ${await suiteNote(ib.id)}',
          if (!listEquals(told, expected)) 'expected $expected, got $told',
        ];
        await disposeManager(first);

        // Only the second user is stored.
        final next = await newManager(id, ib.issuer);
        await next.getAccessToken().timeout(_flowBound);
        if (next.currentUser?.token.idToken != user?.token.idToken) {
          problems.add('the next start did not sign the second user in');
        }
        if (plan.logsOut && next.currentUser != null) {
          await signOut(
            next,
            ib,
            otherChecks: () => problems,
          ).timeout(_flowBound);
        }
        final v = await verdictOf(ib.id);
        if (!accepted(v)) problems.add('instance verdict $v');
        // The first user is never logged out there. A browser can't stop an
        // instance.
        if (!kIsWeb) await cancelTest(dio: dio, instanceId: ia.id);
        return problems.isEmpty
            ? LifecycleOutcome.passed(name, v)
            : LifecycleOutcome.failed(name, problems.join('; '));
      });
    }
  } finally {
    if (platform == 'ios') watchEndSessionAddresses(null);
    for (final sub in eventSubs) {
      await sub.cancel();
    }
    for (final m in managers) {
      await disposeManager(m);
    }
    await nativeSub.cancel();
  }

  print('[lifecycle] summary on $platform:');
  for (final o in outcomes) {
    print('[lifecycle]   $o');
  }
  for (final r in lifecycleRecords(
    platform,
    outcomes,
    signOutRepeats: signOutRepeats,
    browser: conformanceBrowser,
  )) {
    print('OIDC_E2E_EVENT ${jsonEncode(r)}');
  }
  final problems = [
    for (final o in outcomes)
      if (!o.passed) '$o',
    ...lifecycleOutcomeProblems(
      platform,
      outcomes,
      browser: conformanceBrowser,
    ),
  ];
  expect(
    problems,
    isEmpty,
    reason: 'lifecycle scenarios failed on $platform:\n${problems.join('\n')}',
  );
}
