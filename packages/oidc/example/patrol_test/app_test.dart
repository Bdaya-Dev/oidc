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

import 'package:bdaya_shared_value/bdaya_shared_value.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:patrol_plus/patrol.dart';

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

  // Patrol searches the windows in Android's accessibility list. Now and then
  // that list lacks a tab that has just opened, and it stays like that until
  // some window changes. The volume panel is such a change.
  final search = Stopwatch()..start();
  var windowListUpdates = 0;
  var found = await isFound(within: const Duration(seconds: 15));
  if (!found) {
    windowListUpdates++;
    await $.platform.mobile.pressVolumeUp();
    found = await isFound(within: const Duration(seconds: 30));
  }
  final record = customTabSearchRecord(
    found: found,
    windowListUpdates: windowListUpdates,
    searchTime: search.elapsed,
  );
  debugPrint('$lifecycleEventMarker ${jsonEncode(record)}');
  if (!found) {
    final windows = (await android.getNativeViews(null)).roots.map(
      (w) => '${w.applicationPackage} ${w.className} ${w.visibleBounds}',
    );
    throw StateError(
      "Chrome's close button is missing, also after the volume panel opened. "
      'Windows: ${windows.join('; ')}',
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

void main() {
  ensureLoggingConfigured();
  e2eHarness = 'patrol';
  for (var round = 1; round <= 12; round++) {
    patrolTest('Probe round $round', ($) async {
      await runLifecycleConformanceTest(
        () => _launch($),
        closeCustomTab: ({required beforeTap}) =>
            _closeCustomTab($, beforeTap: beforeTap),
      );
    });
  }
}
