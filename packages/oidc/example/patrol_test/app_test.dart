// Patrol entrypoint (patrolTest) — used by the android/iOS/web/linux/windows CI
// jobs. macOS runs the same shared flow via `flutter test integration_test`.
// On web, Patrol drives Chromium via Playwright (no flutter-drive/DWDS), which
// avoids Flutter's DWDS startup race (flutter/flutter#181357).
//
// IMPORTANT: Patrol already bootstraps the app (runs `main` via `$dartRunMain`),
// so we must NOT call the example's main()/runApp here (that double-initializes
// the Flutter engine -> "engine has already started initialization"). Instead we
// pump a minimal widget via the PatrolTester. The OIDC conformance flow is
// programmatic (HTTP + OidcUserManager, whose web redirect rides on the engine's
// browser plugins, not the widget tree), so a placeholder widget is sufficient.
//
// The placeholder MUST be wrapped with SharedValue.wrapApp(): on android/iOS the
// native `$dartRunMain` runs the real main() (which already wraps), but the
// linux/windows desktop backend does NOT run the real main(), so without this
// the conformance flow throws "SharedValue was not initalized" at the first
// app_state.*Rx update (shared_e2e.dart:193). Logic is shared in
// ../integration_test/shared_e2e.dart, so the Patrol and flutter-test harnesses
// run identical tests.
//
// CONFORMANCE_SHARD (CI sharding): the android/iOS/linux/windows CI jobs run
// every `patrol_test/*_test.dart` file in one `patrol test` invocation, so the
// 13 conformance plans below used to run sequentially in a single job -- the
// Hybrid RP plan alone takes ~262s, and all 13 together take ~13-14 minutes.
// `--dart-define=CONFORMANCE_SHARD=<tag>[,<tag>...]` lets a CI matrix split
// them across parallel jobs instead. Every call below goes through
// [_registerPlan], which tags the plan with one of [_knownShards]; a job that
// doesn't shard passes nothing and gets the 'all' default, which registers
// every plan exactly as before sharding existed.
//
// The value is a COMMA-SEPARATED SET of tags, not a single tag: android,
// linux and windows draw from GitHub's large general-purpose runner pool and
// shard 4 ways (one tag each). iOS shares Apple's much smaller "concurrent
// macOS jobs" pool (5 on most plans -- see
// https://docs.github.com/en/actions/reference/limits, "Usage limits") with
// the macOS job, so it shards only 2 ways, each requesting two tags at once
// (e.g. "hybrid,implicit"), to keep this workflow's own macOS-pool demand low
// enough that its shards don't queue behind each other.
//
// A skipped/absent plan must never look like a pass, so an unknown shard tag
// or an unknown --dart-define value throws immediately, and a requested set
// that selects zero plans fails loudly at the end of main() instead of
// letting `patrol test` report a quiet, empty green.

import 'dart:convert';
import 'dart:math';

import 'package:bdaya_shared_value/bdaya_shared_value.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:patrol_plus/patrol.dart';
import 'package:patrol_plus/src/platform/contracts/contracts.dart'
    show ConfigureRequest;
import 'package:patrol_plus/src/platform/contracts/mobile_automator_client.dart';

import '../integration_test/conformance/lifecycle.dart';
import '../integration_test/e2e_events/recorder.dart';
import '../integration_test/shared_e2e.dart';
import '../integration_test/shared_lifecycle_e2e.dart';
import '../integration_test/shared_registration.dart';

Future<void> _launch(PatrolIntegrationTester $) async {
  // Mirror the part of example main() the OIDC flow relies on, without
  // re-running runApp (Patrol already bootstrapped the engine). wrapApp() sets
  // the static SharedValue.didWrap flag and installs the StateManagerWidget, so
  // the conformance flow's app_state.managersRx/currentManagerRx updates work on
  // the desktop backend too. Idempotent where the real main() already wrapped.
  usePathUrlStrategy();
  await $.pumpWidgetAndSettle(
    SharedValue.wrapApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(body: Center(child: Text('OIDC conformance harness'))),
      ),
    ),
  );
}

/// A [CloseCustomTab]. Android only.
Future<ClosedCustomTab> _closeCustomTab(
  PatrolIntegrationTester $, {
  required void Function() beforeTap,
}) async {
  const button = AndroidSelector(
    resourceName: 'com.android.chrome:id/close_button',
  );
  final android = $.platform.android;
  Future<bool> isFound({required Duration within}) async {
    final waiting = Stopwatch()..start();
    while ((await android.getNativeViews(button)).roots.isEmpty) {
      if (waiting.elapsed > within) return false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return true;
  }

  Future<List<String>> windows() async => [
    for (final w in (await android.getNativeViews(null)).roots)
      '${w.applicationPackage} ${w.className} ${w.visibleBounds}',
  ];

  // Now and then Patrol doesn't find the button of an open tab. It searches the
  // windows in Android's accessibility list, so the tab is probably missing
  // there. The volume panel is a new window, which should make Android build
  // the list again.
  final search = Stopwatch()..start();
  List<String>? windowsBeforePanel;
  // The search that failed twice.
  bool found;
  try {
    await android.waitUntilVisible(
      button,
      timeout: const Duration(seconds: 15),
    );
    found = true;
  } on Object catch (e) {
    found = false;
    _probe('not_visible', {'error': '$e'});
  }
  final miss = <String, Object?>{
    'missing': !found,
    'search_ms': search.elapsedMilliseconds,
  };
  if (!found) {
    // The host sees this line and dumps what Android knows.
    debugPrint('PROBE_DUMP 15 s without the button');
    miss['windows_at_15s'] = await windows();
    miss['other_search_found'] = await isFound(within: Duration.zero);
    // Does it come back by itself?
    found = await isFound(within: const Duration(seconds: 60) - search.elapsed);
    miss['back_by_itself'] = found;
    miss['waited_ms'] = search.elapsedMilliseconds;
    if (!found) {
      debugPrint('PROBE_DUMP 60 s without the button');
      windowsBeforePanel = await windows();
      miss['windows_at_60s'] = windowsBeforePanel;
      final panel = Stopwatch()..start();
      await $.platform.mobile.pressVolumeUp();
      miss['pressed_ms'] = panel.elapsedMilliseconds;
      found = await isFound(within: const Duration(seconds: 15));
      miss['back_after_panel'] = found;
      miss['back_after_panel_ms'] = panel.elapsedMilliseconds;
      miss['windows_after_panel'] = await windows();
      debugPrint('PROBE_DUMP after the panel');
      if (!found) {
        const config = MobileAutomatorConfig();
        final client = MobileAutomatorClient(
          http.Client(),
          Uri.http('${config.host}:${config.port}'),
        );
        for (final dontSuppress in [false, true]) {
          await client.configure(
            ConfigureRequest(
              findTimeoutMillis: 10000,
              androidDontSuppressAccessibilityServices: dontSuppress,
            ),
          );
        }
        found = await isFound(within: const Duration(seconds: 10));
        miss['back_after_reconnect'] = found;
        miss['windows_after_reconnect'] = await windows();
        debugPrint('PROBE_DUMP after the new connection');
      }
    }
  }
  _probe('search', miss);
  final record = customTabSearchRecord(
    found: found,
    windowsBeforePanel: windowsBeforePanel,
    searchTime: search.elapsed,
  );
  debugPrint('$lifecycleEventMarker ${jsonEncode(record)}');
  if (!found) {
    throw StateError(
      "Chrome's close button is missing, also after the volume panel opened. "
      'Windows: ${(await windows()).join('; ')}',
    );
  }
  // Longer than the second the plugin waits before it takes a tab for closed.
  await Future<void>.delayed(const Duration(seconds: 3));
  final top = (await android.getNativeViews(
    button,
  )).roots.first.visibleBounds.minY;
  beforeTap();
  await android.tap(button);
  return (
    top: top,
    // The API 35 image has Chrome 124. The API 33 image has Chrome 109, which
    // opens the tab at full height until it has been restarted once. Its window
    // is translucent all the same, so the app is only paused there too.
    canBePartial: await $.platform.mobile.getOsVersion() >= 35,
    foundAfterPanel: windowsBeforePanel != null,
  );
}

/// The raw value of `--dart-define=CONFORMANCE_SHARD=<tag>[,<tag>...]`. See
/// the file doc comment above for why this exists and its syntax.
const String _requestedShard = String.fromEnvironment(
  'CONFORMANCE_SHARD',
  defaultValue: 'all',
);

/// Every shard tag a CI matrix is allowed to request, besides the 'all'
/// (unsharded) default.
const Set<String> _knownShards = {'basic', 'implicit', 'hybrid', 'rest'};

/// [_requestedShard] split on commas, or null for the 'all' (unsharded)
/// default. Validated once at the top of [main]: every element must be a
/// known shard tag, so a typo'd --dart-define value fails immediately rather
/// than silently matching nothing.
final Set<String>? _requestedShardSet = _requestedShard == 'all'
    ? null
    : _requestedShard.split(',').map((s) => s.trim()).toSet();

/// How many plans [_requestedShardSet] selected so far. Checked at the end of
/// [main] -- see [_registerPlan].
int _selectedPlanCount = 0;

/// Registers conformance plan [name] (tagged with [shard]) as a patrolTest.
///
/// Every conformance patrolTest call in [main] MUST go through this function
/// instead of calling `patrolTest` directly, so a plan can never silently end
/// up assigned to no shard. An unrecognized [shard] throws immediately (a
/// typo at the call site), which fails the whole process loudly rather than
/// quietly dropping a plan from every CI job that shards.
void _registerPlan(
  String shard,
  String name,
  Future<void> Function(PatrolIntegrationTester $) body,
) {
  if (!_knownShards.contains(shard)) {
    throw StateError(
      'Conformance plan "$name" is tagged with unknown shard "$shard" - '
      'expected one of $_knownShards.',
    );
  }
  if (_requestedShardSet != null && !_requestedShardSet!.contains(shard)) {
    return;
  }
  _selectedPlanCount++;
  patrolTest(name, body);
}

var _probeLines = 0;

/// Android cuts a log line after 1023 characters, so this prints parts.
void _probe(String type, Map<String, Object?> fields) {
  final id = ++_probeLines;
  final text = jsonEncode({'type': type, ...fields});
  final parts = (text.length / 800).ceil();
  for (var i = 0; i < parts; i++) {
    final part = text.substring(i * 800, min(text.length, (i + 1) * 800));
    debugPrint('PROBE $id ${i + 1}/$parts $part');
  }
}

/// Seconds since the epoch after which no new round starts.
const _deadline = int.fromEnvironment('PROBE_DEADLINE');

void main() {
  ensureLoggingConfigured();
  e2eHarness = 'patrol';
  if (_deadline == 0) throw StateError('PROBE_DEADLINE is missing');
  patrolTest('Probe 00: Basic RP', ($) async {
    await runOidcConformanceTest(() => _launch($));
  });
  for (var round = 1; round <= 24; round++) {
    final name = 'Probe ${'$round'.padLeft(2, '0')}: up to the partial tab';
    patrolTest(name, ($) async {
      if (DateTime.now().millisecondsSinceEpoch ~/ 1000 > _deadline) {
        _probe('skipped', {'round': round});
        return;
      }
      _probe('start', {'round': round});
      await runLifecycleConformanceTest(
        () => _launch($),
        closeCustomTab: ({required beforeTap}) =>
            _closeCustomTab($, beforeTap: beforeTap),
      );
    });
  }
}

// ignore: unused_element
void _originalMain() {
  // Before any test can replace it.
  final registered = OidcPlatform.instance;
  ensureLoggingConfigured();
  e2eHarness = 'patrol';

  // Every shard, with or without the conformance token: it needs no server.
  if (registersOidcDarwin) {
    patrolTest(
      oidcDarwinRegistrationTest,
      ($) async => expectOidcDarwinRegistered(registered),
    );
  }

  if (_requestedShardSet != null &&
      _requestedShardSet!.any((tag) => !_knownShards.contains(tag))) {
    throw StateError(
      'Unknown CONFORMANCE_SHARD "$_requestedShard" - expected "all" or a '
      'comma-separated set drawn from $_knownShards.',
    );
  }

  if (oidcConformanceToken.isEmpty) {
    // Unaffected by CONFORMANCE_SHARD: every shard job still proves it can
    // start the app when no live conformance run is possible (e.g. a
    // dependabot PR, which gets a secret store without
    // OIDC_CONFORMANCE_TOKEN). Running this in every shard is cheap (it is a
    // single smoke test) and keeps that guarantee regardless of which shard
    // a given job was assigned.
    patrolTest('Simple manager initializes correctly', ($) async {
      await runManagerSmokeTest(() => _launch($));
    });
  } else {
    _registerPlan('basic', 'OIDC Conformance: Basic RP', ($) async {
      await runOidcConformanceTest(() => _launch($));
    });

    // Not a certification plan: several managers at once against the same
    // suite (queue, concurrent logins/logouts, flowTimeoutSeconds, native
    // signInSilent, cancelInteraction()/dispose() mid-flow). See
    // shared_lifecycle_e2e.dart. In the 'basic' shard, which is the shortest.
    _registerPlan('basic', 'OIDC Lifecycle: multiple managers', ($) async {
      await runLifecycleConformanceTest(
        () => _launch($),
        closeCustomTab: ({required beforeTap}) =>
            _closeCustomTab($, beforeTap: beforeTap),
      );
    });

    // Config RP exercises the OP configuration the README lists as implemented
    // (OpenID Connect Discovery). Only the Basic plan was ever run, so that
    // claim has never been verified by the suite. A separate test so a Config
    // failure names itself instead of surfacing as a Basic regression.
    // Hybrid and Implicit exercise response types the Basic/Config plans never
    // request. The flow is chosen per-module from the suite's own variant, so
    // these need no special driving -- only the plan id.
    _registerPlan('hybrid', 'OIDC Conformance: Hybrid RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-hybrid-certification-test-plan',
      );
    });

    _registerPlan('implicit', 'OIDC Conformance: Implicit RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-implicit-certification-test-plan',
      );
    });

    // The four logout profiles, discovered from the suite's own api/plan/available
    // rather than guessed. Note the shape: they do NOT use the
    // `-certification-test-plan` suffix the other profiles use, which is why no
    // amount of searching produced them and why every guessed id would have
    // 400ed. Each is pinned to the `-rp-basic` variant, matching the profile
    // this library is certified against.
    _registerPlan('rest', 'OIDC Conformance: RP-Initiated Logout', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-rp-initiated-logout-rp-basic',
        clientAuthType: 'client_secret_basic',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Front-Channel Logout', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-front-channel-logout-rp-basic',
        clientAuthType: 'client_secret_basic',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Back-Channel Logout', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-back-channel-logout-rp-basic',
        clientAuthType: 'client_secret_basic',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Session Management', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-rp-session-management-rp-basic',
        clientAuthType: 'client_secret_basic',
      );
    });

    // Form Post and 3rd-party-init, from the suite's published list. Variant
    // rules are unknown for these; they omit clientAuthType, matching the
    // plans they most resemble. A wrong choice is named by the plan-creation
    // diagnostic and pinned in api.dart, not rediscovered.
    _registerPlan('rest', 'OIDC Conformance: Form Post Basic RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-formpost-basic-certification-test-plan',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Form Post Hybrid RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-formpost-hybrid-certification-test-plan',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Form Post Implicit RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-formpost-implicit-certification-test-plan',
      );
    });

    _registerPlan('rest', 'OIDC Conformance: 3rd Party-Init Login RP', (
      $,
    ) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-test-3rd-party-init-login-test-plan',
        extraPlanVariant: {'response_type': 'code'},
        clientAuthType: 'client_secret_basic',
      );
    });

    // Dynamic RP: the client registers itself at the OP rather than being
    // pre-provisioned, so this is the one plan that does NOT take
    // static_client. `dynamic_client` is the documented counterpart already
    // named in the harness's own variant comment, not a guess at a new value.
    _registerPlan('rest', 'OIDC Conformance: Dynamic RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-dynamic-certification-test-plan',
        clientRegistration: null,
        clientAuthType: 'client_secret_basic',
        requestType: null,
      );
    });

    _registerPlan('rest', 'OIDC Conformance: Config RP', ($) async {
      await runOidcConformanceTest(
        () => _launch($),
        planName: 'oidcc-client-config-certification-test-plan',
        // The discovery module rejects the plan outright without this; the
        // Basic plan defaults it, this one does not.
        clientAuthType: 'client_secret_basic',
      );
    });

    if (_requestedShard != 'all' && _selectedPlanCount == 0) {
      throw StateError(
        'CONFORMANCE_SHARD "$_requestedShard" selected zero conformance '
        'plans out of 13 known plans - check the shard tag on each '
        '_registerPlan call above. A skipped/absent plan must never look '
        'like a pass.',
      );
    }
  }
}
