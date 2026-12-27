// Patrol entrypoint for the desktop shared-loopback-port scenarios (see
// ../integration_test/desktop_shared_port_e2e.dart). Picked up by the linux and
// windows `patrol test` runs, which execute every file in patrol_test/.
//
// The same directory is also run on android/iOS, where the scenarios cannot
// apply (no loopback listener), and without an OIDC_CONFORMANCE_TOKEN (nothing
// to create plans with). There the scenarios are NOT registered as skipped:
// the patrol desktop backend requests each test by name and waits 10 minutes
// for a result that a skipped test never reports. Instead one placeholder test
// passes at once, so the file never leaves patrol with an empty main().
//
// CONFORMANCE_SHARD: the scenarios are not tied to one plan, so one shard owns
// them (`rest`, or an unsharded run); the other shards register the placeholder.

import 'package:patrol_plus/patrol.dart';

import '../integration_test/desktop_shared_port_e2e.dart';
import '../integration_test/helpers.dart';
import '../integration_test/platform_semantics.dart';
import '../integration_test/shared_e2e.dart' show oidcConformanceToken;

const _shard = String.fromEnvironment('CONFORMANCE_SHARD', defaultValue: 'all');

void main() {
  guardPlatformSemantics();
  final run =
      canRunDesktopSharedPort(
        platformName: getPlatformName(),
        token: oidcConformanceToken,
      ) &&
      desktopSharedPortRunsInShard(_shard);

  if (!run) {
    patrolTest('Desktop shared loopback port: not run on this shard', (
      $,
    ) async {
      // Nothing to do: see the file comment.
    });
    return;
  }

  for (final scenario in DesktopSharedPortScenario.values) {
    patrolTest('Desktop shared loopback port: ${scenario.title}', ($) async {
      await runDesktopSharedPortScenario(scenario);
    });
  }
}
