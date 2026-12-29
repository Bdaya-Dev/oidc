// What a user sees when Android's Keystore fails: a manager over the default
// store, from one app start to the next. A fake stands in for the plugin.
@TestOn('vm')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/android_plugin.dart';
import 'support/signed_in_app.dart';

class _App extends SignedInApp {
  _App(super.mode, {required super.registersClient})
    : super(newStore: OidcDefaultStore.new);

  final plugin = AndroidPlugin();

  /// What is in the encrypted file.
  Map<String, String> get stored => {...?plugin.files[ownFile]};

  @override
  Future<void> start() async {
    plugin.restartApp();
    await super.start();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(secureStorageChannel, null);
  });

  for (final mode in OidcInitMode.values) {
    for (final registersClient in [false, true]) {
      final variant =
          '${mode.name}${registersClient ? ', registered client' : ''}';

      /// An app whose user is signed in and whose tokens can't be read at the
      /// next start, which has run.
      Future<_App> startUnreadable(void Function(AndroidPlugin) fail) async {
        final app = _App(mode, registersClient: registersClient);
        messenger.setMockMethodCallHandler(
          secureStorageChannel,
          app.plugin.handle,
        );
        await app.start();
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        final before = app.stored;
        expect(before, isNotEmpty);

        fail(app.plugin);
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.stored, before);
        return app;
      }

      test('tokens that can be read again later sign the user in, '
          '$variant', () async {
        final app = await startUnreadable((p) => p.openFailures = 1 << 30);

        app.plugin.openFailures = 0;
        final user = await app.manager.restoreSession();
        expect(user?.token.refreshToken, 'rt-1');
        expect(app.manager.keptSession, isNull);

        await app.restart();
        expect(await app.signedInWith(), 'rt-1');
        expect(app.manager.clientCredentials.clientId, 'client-1');
        expect(app.registrations, registersClient ? 1 : 0);
        await app.manager.dispose();
      });

      test('after the key is lost, the user signs in once, '
          '$variant', () async {
        final app = await startUnreadable((p) => p.brokenKeys.add(ownFile));
        expect(await app.manager.restoreSession(), isNull);

        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        expect(app.manager.keptSession, isNull);

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(
          app.manager.clientCredentials.clientId,
          registersClient ? 'client-2' : 'client-1',
        );
        expect(app.registrations, registersClient ? 2 : 0);
        await app.manager.dispose();
      });

      test('after the key is lost, a sign-in that Android interrupts is '
          'finished at the next start, $variant', () async {
        final app = await startUnreadable((p) => p.brokenKeys.add(ownFile));
        await app.signInInterrupted();

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.redirects, isEmpty);

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.registrations, registersClient ? 2 : 0);
        await app.manager.dispose();
      });

      test('an interrupted sign-in whose secrets cannot be read costs no '
          'session, $variant', () async {
        final app = await startUnreadable((p) => p.openFailures = 1 << 30);
        app.plugin.openFailures = 0;
        await app.restart();
        await app.signInInterrupted();
        final before = app.stored;

        app.plugin.openFailures = 1 << 30;
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.stored, before);
        // Without a client there is nothing to finish it with, so it waits.
        expect(
          app.events.whereType<OidcInterruptedSignInFailedEvent>(),
          hasLength(registersClient ? 0 : 1),
        );
        expect(app.redirects, hasLength(registersClient ? 1 : 0));

        app.plugin.openFailures = 0;
        await app.restart();
        expect(await app.signedInWith(), registersClient ? 'rt-2' : 'rt-1');
        await app.manager.dispose();
      });
    }
  }
}
