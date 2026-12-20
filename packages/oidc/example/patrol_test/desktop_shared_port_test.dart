// Patrol entrypoint for the desktop shared-loopback-port scenarios (see
// ../integration_test/desktop_shared_port_e2e.dart). Picked up by the linux and
// windows `patrol test` runs, which execute every file in patrol_test/.
//
// The same directory is also run on android/iOS, where the scenarios cannot
// apply (no loopback listener), and without an OIDC_CONFORMANCE_TOKEN (nothing
// to create plans with). There each test is registered as skipped rather than
// omitted, so the file never leaves patrol with an empty main().
//
// CONFORMANCE_SHARD: the scenarios are not tied to one plan, so one shard owns
// them (`rest`, or an unsharded run); the other shards register them skipped.

import 'package:patrol_plus/patrol.dart';

import '../integration_test/desktop_shared_port_e2e.dart';
import '../integration_test/helpers.dart';
import '../integration_test/shared_e2e.dart' show oidcConformanceToken;

const _shard = String.fromEnvironment('CONFORMANCE_SHARD', defaultValue: 'all');

void main() {
  final run =
      canRunDesktopSharedPort(
        platformName: getPlatformName(),
        token: oidcConformanceToken,
      ) &&
      desktopSharedPortRunsInShard(_shard);

  for (final scenario in DesktopSharedPortScenario.values) {
    patrolTest('Desktop shared loopback port: ${scenario.title}', skip: !run, (
      $,
    ) async {
      await runDesktopSharedPortScenario(scenario);
    });
  }
}
