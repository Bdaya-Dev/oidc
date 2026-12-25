// ignore_for_file: avoid_print
//
// Multi-manager lifecycle scenarios against the hosted OpenID conformance
// suite (e2e-gap-audit section (c)): several managers at once, overlapping
// logins and logouts, flowTimeoutSeconds, signInSilent on native, and
// cancelInteraction()/dispose() while a flow is open.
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
// Shared by both runners, like shared_e2e.dart.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;

import 'conformance/api.dart';
import 'conformance/lifecycle.dart';
import 'conformance/manager.dart';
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

Future<void> runLifecycleConformanceTest(LaunchApp launchApp) async {
  await launchApp();
  final dio = createConformanceDio();
  final platform = getPlatformName();
  final redirectUri = getPlatformRedirectUri();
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
    frontChannelLogoutUri: getPlatformFrontChannelLogoutUri().toString(),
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

  Future<({String id, String issuer})> readyInstance() async {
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
  Future<OidcUserManager> newManager(
    String id,
    String issuer, {
    OidcPlatformSpecificOptions? options,
  }) async {
    final manager = conformanceManager(
      issuer,
      id: id,
      clientId: _clientId,
      clientSecret: _clientSecret,
      redirectUri: redirectUri,
      postLogoutRedirectUri: redirectUri,
      frontChannelLogoutUri: Uri(path: 'redirect.html'),
      options: options,
    );
    managers.add(manager);
    app_state.managersRx.update((all) => all..add(manager));
    await manager.init();
    return manager;
  }

  Future<void> disposeManager(OidcUserManager manager) async {
    if (!disposed.add(manager)) return;
    app_state.managersRx.update((all) => all..remove(manager));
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

  final outcomes = <LifecycleOutcome>[];
  Future<void> scenario(
    String name,
    Future<LifecycleOutcome> Function() body,
  ) async {
    print('[lifecycle] $name ...');
    LifecycleOutcome outcome;
    try {
      outcome = await body();
    } on Object catch (e, st) {
      outcome = LifecycleOutcome.failed(name, 'threw $e\n$st');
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
    final override = OidcProviderMetadata.fromJson({
      ...m.discoveryDocument.src,
      'authorization_endpoint': Uri.base
          .resolve('never_redirects.html')
          .toString(),
    });
    return (m, override);
  }

  try {
    // L1: two managers, one after the other. The first manager is not the
    // newest one, which is exactly what the conformance plans never test.
    await scenario('two managers back to back', () async {
      final ia = await readyInstance();
      final ib = await readyInstance();
      final a = await newManager('lifecycle-a', ia.issuer);
      final b = await newManager('lifecycle-b', ib.issuer);
      watchNativeEvents(a);
      watchNativeEvents(b);
      final userA = await a.loginAuthorizationCodeFlow().timeout(_flowBound);
      if (plan.logsOut) await a.logout().timeout(_flowBound);
      final userB = await b.loginAuthorizationCodeFlow().timeout(_flowBound);
      if (plan.logsOut) await b.logout().timeout(_flowBound);
      final va = await verdictOf(ia.id);
      final vb = await verdictOf(ib.id);
      final problems = [
        if (userA == null) 'manager a got no user',
        if (userB == null) 'manager b got no user',
        if (!accepted(va)) 'instance a verdict $va',
        if (!accepted(vb)) 'instance b verdict $vb',
        if (plan.logsOut && a.currentUser != null) 'a still signed in',
        if (plan.logsOut && b.currentUser != null) 'b still signed in',
        if (nativeQueue &&
            !nativeEventsStayedPerManager(flowIdsOf[a]!, flowIdsOf[b]!))
          eventsDetail(a, b),
      ];
      return problems.isEmpty
          ? LifecycleOutcome.passed('two managers back to back', 'a=$va b=$vb')
          : LifecycleOutcome.failed(
              'two managers back to back',
              problems.join('; '),
            );
    });

    // L2: two managers at once. On native the second waits for the first in
    // the queue; neither is cancelled.
    await scenario('two managers concurrently', () async {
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
        await Future.wait([c.logout(), d.logout()]).timeout(_flowBound * 2);
      }
      final vc = await verdictOf(ic.id);
      final vd = await verdictOf(id.id);
      final problems = [
        if (users[0] == null) 'manager c got no user (cancelled?)',
        if (users[1] == null) 'manager d got no user (cancelled?)',
        if (!accepted(vc)) 'instance c verdict $vc',
        if (!accepted(vd)) 'instance d verdict $vd',
        if (nativeQueue &&
            !nativeEventsStayedPerManager(flowIdsOf[c]!, flowIdsOf[d]!))
          eventsDetail(c, d),
      ];
      return problems.isEmpty
          ? LifecycleOutcome.passed('two managers concurrently', 'c=$vc d=$vd')
          : LifecycleOutcome.failed(
              'two managers concurrently',
              problems.join('; '),
            );
    });

    // L3: Future.wait logout of three managers; the OP must see every
    // end-session (each instance only passes once it received one).
    await scenario('Future.wait logout of three managers', () async {
      if (!plan.logsOut) {
        return const LifecycleOutcome.skipped(
          'Future.wait logout of three managers',
          'the logout plan cannot run with a host-less redirect URI; the '
              'native queue is covered by the oidc_android/oidc_darwin unit '
              'tests (3-manager logout)',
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
      await Future.wait(ms.map((m) => m.logout())).timeout(_flowBound * 3);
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
              'Future.wait logout of three managers',
              verdicts.join(', '),
            )
          : LifecycleOutcome.failed(
              'Future.wait logout of three managers',
              problems.join('; '),
            );
    });

    // L4: flowTimeoutSeconds against a flow that never redirects must throw
    // the distinct timeout, not return null like a closed browser.
    await scenario('flowTimeoutSeconds is a distinct error', () async {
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
          ? LifecycleOutcome.passed(
              'flowTimeoutSeconds is a distinct error',
              '$error',
            )
          : LifecycleOutcome.failed(
              'flowTimeoutSeconds is a distinct error',
              'expected OidcFlowTimeoutException, got '
                  '${error ?? 'result $user'}',
            );
    });

    // L5: signInSilent with no refresh token opens no browser on native and
    // desktop: it throws, and the OP sees zero authorization requests.
    await scenario('signInSilent without a refresh token', () async {
      if (!silentSignInMustOpenNoBrowser(isWeb: kIsWeb)) {
        return const LifecycleOutcome.skipped(
          'signInSilent without a refresh token',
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
              'signInSilent without a refresh token',
              'threw OidcSilentSignInUnavailableException, 0 authorize '
                  'requests',
            )
          : LifecycleOutcome.failed(
              'signInSilent without a refresh token',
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
              ? 'dispose() mid-flow, then another manager signs in'
              : 'cancelInteraction() mid-flow') +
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
          final nextUser = await n.loginAuthorizationCodeFlow().timeout(
            _flowBound,
          );
          // The logout module only finishes once it saw the end-session call.
          if (plan.logsOut && nextUser != null) {
            await n.logout().timeout(_flowBound);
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
    await scenario('cancelInteraction() hands over to a queued flow', () async {
      const name = 'cancelInteraction() hands over to a queued flow';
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
      if (bUser == null) problems.add('B got no user');
      if (plan.logsOut && bUser != null) {
        await b.logout().timeout(_flowBound);
      }
      final v = await verdictOf(live.id);
      if (!accepted(v)) problems.add('B instance verdict $v');
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, 'B signed in, verdict $v')
          : LifecycleOutcome.failed(name, problems.join('; '));
    });

    // L9 (#518), a measurement. The debug-only hook makes a cancel that lands
    // before the sheet expire at the first poll and the cancelled flow settle
    // at once, and records every native event with all its fields. Three
    // variants, three runs each, one ordered trace per run:
    //   A alone, second cancel: when A's completion handler fires after the
    //     early cancel(), and whether cancel() again dismisses its late sheet.
    //   A then B, second cancel: whether B signs in once A's sheet is gone.
    //   A then B, no second cancel (what main does): whether B hangs.
    // B's outcome is data, not a pass condition. The scenario fails only when
    // the forced ordering was not reached or a run's trace is incomplete.
    await scenario('cancel before the sheet: late-sheet measurement', () async {
      const name = 'cancel before the sheet: late-sheet measurement';
      if (platform != 'ios') {
        return const LifecycleOutcome.skipped(
          name,
          'only iOS observes sheets and has the late-sheet path',
        );
      }
      const hooks = MethodChannel('dev.bdaya.oidc_darwin/test_hooks');
      const watchMs = 30000;
      // `deferred`: option (c) as it would ship, the cancel waits for the
      // sheet with no cap and the settle gate keeps its defaults. Otherwise
      // the forced #518 ordering.
      Future<void> configure({
        required bool recancel,
        required bool deferred,
      }) => hooks.invokeMethod<void>(
        'setCoordinatorTestConfig',
        deferred
            ? {
                'deferredCancelMaxMs': 600000,
                'measureLateSheet': true,
                'lateSheetWatchMs': watchMs,
              }
            : {
                'deferredCancelMaxMs': 0,
                'cleanTicks': 1,
                'minSettleNoSheetMs': 0,
                'measureLateSheet': true,
                'recancelLateSheet': recancel,
                'lateSheetWatchMs': watchMs,
              },
      );
      Future<List<Map<String, Object?>>> take() async {
        final raw =
            await hooks.invokeListMethod<String>('takeCoordinatorTrace') ??
            const <String>[];
        return [
          for (final s in raw) (jsonDecode(s) as Map).cast<String, Object?>(),
        ];
      }

      Future<Map<String, Object?>> cleanup() async =>
          await hooks.invokeMapMethod<String, Object?>(
            'dismissLeftoverSheets',
          ) ??
          const <String, Object?>{};

      try {
        await configure(recancel: true, deferred: false);
      } on MissingPluginException {
        return const LifecycleOutcome.failed(
          name,
          'test hook missing: the iOS host is not a debug build',
        );
      }
      const variants = [
        (
          label: 'A alone, second cancel',
          withB: false,
          recancel: true,
          deferred: false,
        ),
        (
          label: 'A then B, second cancel',
          withB: true,
          recancel: true,
          deferred: false,
        ),
        (
          label: 'A then B, no second cancel',
          withB: true,
          recancel: false,
          deferred: false,
        ),
        (
          label: 'option (c): cancel waits for the sheet',
          withB: true,
          recancel: false,
          deferred: true,
        ),
      ];
      const runsPerVariant = 3;
      const resolvedCodes = {
        'lateSheetGone',
        'lateSheetStillPresent',
        'noLateSheet',
      };
      final problems = <String>[];
      final summaries = <String>[];
      var n = 0;
      try {
        runs:
        for (final v in variants) {
          for (var i = 1; i <= runsPerVariant; i++) {
            n++;
            final run = '${v.label} #$i';
            final before = await cleanup();
            await configure(recancel: v.recancel, deferred: v.deferred);
            final trace = <Map<String, Object?>>[];
            final (a, override) = await holdOpenManager(
              'lifecycle-late-sheet-a$n',
              options: conformanceOptionsWithFlowTimeout(120),
            );
            OidcUserManager? b;
            if (v.withB) {
              final live = await readyInstance();
              b = await newManager(
                'lifecycle-late-sheet-b$n',
                live.issuer,
                options: conformanceOptionsWithFlowTimeout(40),
              );
            }
            final opened = Completer<void>();
            final sub = a.events().listen((e) {
              if (e is OidcBrowserOpenedEvent && !opened.isCompleted) {
                opened.complete();
              }
            });
            final aLogin = a.loginAuthorizationCodeFlow(
              discoveryDocumentOverride: override,
            );
            unawaited(
              aLogin.then<OidcUser?>((_) => null, onError: (_) => null),
            );
            try {
              await opened.future.timeout(const Duration(seconds: 60));
            } on TimeoutException {
              problems.add('$run: A never reported its browser as opened');
            }
            // A's session started; its sheet is not up yet.
            await a.cancelInteraction();
            try {
              await aLogin.timeout(_promptBound);
            } on Object catch (e) {
              problems.add('$run: A threw $e instead of returning null');
            }
            // A's login returns as soon as cancelInteraction() is called; the
            // native cancel lands up to a poll later. Wait for it, so A's
            // flow is known before anything is decided from the trace.
            // With option (c) the native cancel waits for the sheet, and B
            // must be requested at once to measure how long it waits.
            final aCancelBy = DateTime.now().add(
              v.deferred ? Duration.zero : const Duration(seconds: 5),
            );
            trace.addAll(await take());
            while (!trace.any((e) => e['type'] == 'cancelled') &&
                DateTime.now().isBefore(aCancelBy)) {
              trace.addAll(await take());
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            final aFlow = trace
                .where((e) => e['type'] == 'opened')
                .map((e) => e['flowId'])
                .firstOrNull;
            final bWatch = Stopwatch();
            OidcUser? bUser;
            Object? bError;
            if (b != null) {
              bWatch.start();
              try {
                bUser = await b.loginAuthorizationCodeFlow().timeout(
                  _flowBound,
                );
              } on Object catch (e) {
                bError = e;
              }
              bWatch.stop();
            }
            // Wait for the watch on A to report: its late sheet went, stayed
            // for the whole window, or never showed. With option (c) there is
            // no watch (A saw its sheet); wait for A to settle instead.
            final deadline = DateTime.now().add(
              const Duration(milliseconds: watchMs * 2 + 15000),
            );
            while (v.deferred) {
              trace.addAll(await take());
              final settled = trace.any(
                (e) => e['code'] == 'settled' && e['flowId'] == aFlow,
              );
              if (settled || DateTime.now().isAfter(deadline)) break;
              await Future<void>.delayed(const Duration(seconds: 1));
            }
            while (!v.deferred) {
              trace.addAll(await take());
              final forced = trace.any(
                (e) =>
                    e['code'] == 'deferredCancelExpired' &&
                    e['flowId'] == aFlow,
              );
              final resolved = trace.any(
                (e) =>
                    resolvedCodes.contains(e['code']) && e['flowId'] == aFlow,
              );
              if (!forced || resolved || DateTime.now().isAfter(deadline)) {
                break;
              }
              await Future<void>.delayed(const Duration(seconds: 1));
            }
            trace.addAll(await take());
            final cleanupAt = DateTime.now().millisecondsSinceEpoch;
            final after = await cleanup();
            trace.add({
              'type': 'cleanup',
              'flowId': aFlow,
              'timestampMs': cleanupAt,
              ...after,
            });
            // Does A's completion handler fire once its sheet is dismissed?
            // The coordinator keeps A's session alive until the next run.
            final completionBy = DateTime.now().add(const Duration(seconds: 5));
            while (DateTime.now().isBefore(completionBy)) {
              trace.addAll(await take());
              if (trace.any(
                (e) => e['code'] == 'sessionCompleted' && e['flowId'] == aFlow,
              )) {
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 250));
            }
            await sub.cancel();
            await disposeManager(a);
            if (b != null) await disposeManager(b);

            final summary = {
              'schema': 'oidc.e2e_event/1',
              'type': v.deferred ? 'deferred_cancel_run' : 'late_sheet_run',
              'run': run,
              ...(v.deferred ? deferredCancelRunSummary : lateSheetRunSummary)(
                trace,
                bSignedIn: b == null ? null : bUser != null,
                bMs: b == null ? null : bWatch.elapsedMilliseconds,
                bError: bError?.toString(),
              ),
              'presented_before_run': before['before'],
              'cleanup': after,
            };
            final text = lateSheetTraceText(trace);
            for (final (seq, e) in trace.indexed) {
              final line = jsonEncode({
                'schema': 'oidc.e2e_event/1',
                'type': 'late_sheet_trace',
                'run': run,
                'seq': seq + 1,
                'of': trace.length,
                'event': e,
              });
              print('OIDC_E2E_EVENT $line');
            }
            print('OIDC_E2E_EVENT ${jsonEncode(summary)}');
            for (var k = 0; k < text.length; k += 10) {
              final part = text.skip(k).take(10).join(', ');
              print('[lifecycle] L9 $run trace: $part');
            }
            summaries.add(
              v.deferred
                  ? '$run: sheet seen ${summary['a_sheet_seen_ms']}ms after '
                        'the cancel request, settled after '
                        '${summary['a_settle_ms']}ms (capped '
                        '${summary['a_settle_capped']}), B waited '
                        '${summary['b_wait_ms']}ms to open, B signed in '
                        '${bUser != null} (${bWatch.elapsedMilliseconds}ms)'
                  : '$run: A completion ${summary['a_completion_ms']}ms '
                        '(${summary['a_completion_state']}), late sheet '
                        '${summary['late_sheet_ms']}ms, ${summary['sheet_result']}'
                        '${summary['recancelled'] == true ? ' after second cancel' : ''}'
                        '${b == null ? '' : ', B signed in ${bUser != null} '
                                  '(${bWatch.elapsedMilliseconds}ms)'}',
            );
            if (v.deferred) {
              if (summary['a_flow'] == null) {
                problems.add(
                  "$run: DEFERRED PATH: A's sheet was up before the cancel",
                );
              } else if (summary['a_settle_ms'] == null) {
                problems.add('$run: A never settled');
              }
            } else if (summary['a_flow'] == null) {
              problems.add(
                "$run: LATE PATH: A's cancel did not land before its sheet",
              );
            } else if (b != null &&
                summary['b_started_after_a_settled'] != true) {
              problems.add(
                '$run: ORDER: B did not start right after A settled',
              );
            }
            if (summary['a_flow'] != null &&
                summary['sheet_result'] == 'unresolved') {
              problems.add('$run: the late-sheet watch never reported');
            }
            if ((after['after'] as num? ?? 0) > 0) {
              problems.add(
                '$run: a sheet survived cleanup; the remaining runs were '
                'skipped',
              );
              break runs;
            }
          }
        }
      } finally {
        await hooks.invokeMethod<void>(
          'setCoordinatorTestConfig',
          <String, Object?>{},
        );
      }
      return problems.isEmpty
          ? LifecycleOutcome.passed(name, summaries.join('\n'))
          : LifecycleOutcome.failed(
              name,
              '${summaries.join('\n')}\n${problems.join('; ')}',
            );
    });
  } finally {
    for (final sub in eventSubs) {
      await sub.cancel();
    }
    for (final m in managers) {
      await disposeManager(m);
    }
  }

  print('[lifecycle] summary on $platform:');
  for (final o in outcomes) {
    print('[lifecycle]   $o');
  }
  final failures = outcomes.where((o) => !o.passed).toList();
  expect(
    failures,
    isEmpty,
    reason: 'lifecycle scenarios failed on $platform:\n${failures.join('\n')}',
  );
}
