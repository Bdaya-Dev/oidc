// What a user sees on Windows when the token file can't be read: a manager over
// the default store with the real file, from one app start to the next.
@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/open_token_file_io.dart';

import '../../test/support/signed_in_app.dart';
import 'windows_app.dart';

void main() {
  late WindowsApp windows;

  setUp(() => windows = WindowsApp());

  for (final mode in OidcInitMode.values) {
    for (final registersClient in [false, true]) {
      final variant =
          '${mode.name}${registersClient ? ', registered client' : ''}';

      Future<SignedInApp> signedIn() async {
        final app = SignedInApp(
          mode,
          registersClient: registersClient,
          newStore: () =>
              OidcDefaultStore()..testTokenFile = openWindowsTokenFile(),
        );
        await app.start();
        addTearDown(() => app.manager.dispose());
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        return app;
      }

      void expectKept(SignedInApp app) {
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
      }

      test('a locked file at start-up costs no session, $variant', () async {
        final app = await signedIn();
        final other = windows.tokenFile.openSync(mode: FileMode.append)
          ..lockSync();
        await app.restart();
        expectKept(app);

        other.closeSync();
        final user = await app.manager.restoreSession();
        expect(user?.token.refreshToken, 'rt-1');
        expect(app.manager.keptSession, isNull);

        await app.restart();
        expect(await app.signedInWith(), 'rt-1');
        expect(app.registrations, registersClient ? 1 : 0);
      });

      test('a file that Windows cannot decrypt is kept until the user signs in '
          'again, $variant', () async {
        final app = await signedIn();
        final whole = windows.tokenFile.readAsBytesSync();
        final damaged = [...whole]..last ^= 1;
        windows.tokenFile.writeAsBytesSync(damaged);
        await app.restart();
        expectKept(app);
        expect(await app.manager.restoreSession(), isNull);
        expect(windows.tokenFile.readAsBytesSync(), damaged);

        // If Windows can decrypt it again, the session is back.
        windows.tokenFile.writeAsBytesSync(whole);
        expect(
          (await app.manager.restoreSession())?.token.refreshToken,
          'rt-1',
        );

        windows.tokenFile.writeAsBytesSync(damaged);
        await app.restart();
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.registrations, registersClient ? 2 : 0);
      });

      test('after a sign-out, nobody is signed in, $variant', () async {
        final app = await signedIn();
        await app.manager.forgetUser();
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(app.manager.keptSession, isNull);
      });
    }
  }
}
