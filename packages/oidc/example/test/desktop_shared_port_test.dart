@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import '../integration_test/desktop_shared_port_e2e.dart';
import '../integration_test/helpers.dart';

void main() {
  group('canRunDesktopSharedPort', () {
    test('needs a desktop loopback platform and a token', () {
      expect(canRunDesktopSharedPort(platformName: 'linux', token: 't'), true);
      expect(
        canRunDesktopSharedPort(platformName: 'windows', token: 't'),
        true,
      );
      expect(canRunDesktopSharedPort(platformName: 'linux', token: ''), false);
      // macOS runs them through the opt-in loopbackSystemBrowser mode.
      expect(canRunDesktopSharedPort(platformName: 'macos', token: 't'), true);
      for (final p in ['android', 'ios', 'Web']) {
        expect(canRunDesktopSharedPort(platformName: p, token: 't'), false);
      }
    });
  });

  group('desktopSharedPortRunsInShard', () {
    test('exactly one CI shard owns the scenarios', () {
      const shards = ['basic', 'implicit', 'hybrid', 'rest'];
      expect(shards.where(desktopSharedPortRunsInShard), ['rest']);
      expect(desktopSharedPortRunsInShard('all'), isTrue);
      expect(desktopSharedPortRunsInShard('basic,rest'), isTrue);
    });
  });

  group('scenarios', () {
    test(
      'cover back-to-back, concurrent, retry-after-abandoned and port 0',
      () {
        expect(DesktopSharedPortScenario.values.map((s) => s.name), [
          'backToBack',
          'concurrent',
          'retryAfterAbandoned',
          'portZeroAbandoned',
        ]);
        expect(
          DesktopSharedPortScenario.values.map((s) => s.title).toSet(),
          hasLength(4),
        );
      },
    );

    test('the desktop redirect uri is a fixed port, not 0', () {
      // The whole point of the scenarios: managers must COLLIDE on one port.
      // (Only meaningful where the desktop branch applies; on the host running
      // this unit test it is the linux/windows literal.)
      final uri = getPlatformRedirectUri();
      if (uri.scheme == 'http') {
        expect(uri.port, isNot(0));
      }
    });
  });

  test('the manager builder wires the launcher and shared port', () {
    final redirect = Uri.parse('http://localhost:22434');
    Future<bool> launcher(Uri _) async => true;
    final manager = desktopSharedPortManager(
      'https://op.example.com/test/abc',
      redirectUri: redirect,
      launchUrl: launcher,
      flowTimeoutSeconds: 7,
    );
    final options = manager.settings.options!;
    expect(manager.settings.redirectUri, redirect);
    for (final native in [options.linux, options.windows]) {
      expect(native.flowTimeoutSeconds, 7);
      expect(native.launchUrl, same(launcher));
    }
    expect(manager.store, isA<OidcMemoryStore>());
  });
}
