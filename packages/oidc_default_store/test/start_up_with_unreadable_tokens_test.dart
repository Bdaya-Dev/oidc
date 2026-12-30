// What a user sees when secure storage is locked, or its key is lost: a manager
// over the default store, from one app start to the next.
@TestOn('vm')
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'support/memory_token_file.dart';
import 'support/signed_in_app.dart';

class _App extends SignedInApp {
  _App(super.mode, this.file, {required super.registersClient})
    : super(newStore: () => OidcDefaultStore()..testTokenFile = file);

  final MemoryTokenFile file;
}

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs() : super.empty();

  /// Whether no token can be deleted.
  bool keepsTokens = false;

  // SharedPreferencesAsync.remove() ends up here.
  @override
  Future<bool> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) =>
      keepsTokens &&
          parameters.filter.allowList!.any((k) => k.contains('secureTokens'))
      ? throw PlatformException(code: 'io', message: 'read-only')
      : super.clear(parameters, options);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Prefs prefs;

  setUp(() {
    prefs = _Prefs();
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferences.setMockInitialValues({});
  });

  for (final mode in OidcInitMode.values) {
    for (final registersClient in [false, true]) {
      final variant =
          '${mode.name}${registersClient ? ', registered client' : ''}';

      /// An app whose user is signed in and whose tokens can't be read at the
      /// next start, which has run.
      Future<_App> startUnreadable(TokenFileException trouble) async {
        final app = _App(
          mode,
          MemoryTokenFile(),
          registersClient: registersClient,
        );
        await app.start();
        expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
        final before = app.file.tokens;
        expect(before, isNotEmpty);

        app.file.trouble = trouble;
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.file.tokens, before);
        return app;
      }

      test('tokens that can be read again later sign the user in, '
          '$variant', () async {
        final app = await startUnreadable(MemoryTokenFile.locked);

        app.file.trouble = null;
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
        final app = await startUnreadable(MemoryTokenFile.damaged);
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
        final app = await startUnreadable(MemoryTokenFile.damaged);
        await app.signInInterrupted();

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.redirects, isEmpty);

        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        expect(app.registrations, registersClient ? 2 : 0);
        await app.manager.dispose();
      });

      test('a listed session that is nowhere is kept, and an interrupted '
          'sign-in can be finished, $variant', () async {
        for (final comesBack in [true, false]) {
          await SharedPreferencesAsync().clear();
          final app = _App(
            mode,
            MemoryTokenFile(),
            registersClient: registersClient,
          );
          await app.start();
          expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
          final hidden = app.file.values;
          app.file.values = {};
          await app.restart();
          expect(app.manager.currentUser, isNull);
          expect(
            app.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.storeUnavailable,
          );
          expect(app.file.values, isEmpty);

          if (comesBack) {
            app.file.values = hidden;
            final user = await app.manager.restoreSession();
            expect(user?.token.refreshToken, 'rt-1');
          } else {
            await app.signInInterrupted();
            for (var run = 0; run < 2; run++) {
              await app.restart();
              expect(await app.signedInWith(), 'rt-2');
            }
          }
          expect(app.registrations, registersClient ? (comesBack ? 1 : 2) : 0);
          await app.manager.dispose();
        }
      });

      test(
        'an older copy that can never be deleted stops neither the start nor '
        'a sign-in, $variant',
        () async {
          final app = _App(
            mode,
            MemoryTokenFile(),
            registersClient: registersClient,
          );
          await app.start();
          expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
          // As if an older version had stored the session with
          // flutter_secure_storage, next to an older one in plaintext.
          final session = app.file.tokens;
          app.file
            ..pluginValues.addAll(session)
            ..values = {};
          await SharedPreferencesAsync().remove('oidc.secureTokens taken over');
          await SharedPreferencesAsync().setString(
            'oidc.secureTokens.currentToken',
            '{"expiresInReferenceDate":"2020-01-01T00:00:00.000Z"}',
          );
          prefs.keepsTokens = true;

          await app.restart();
          expect(app.manager.currentUser, isNull);
          expect(
            app.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.storeUnavailable,
          );
          expect(app.file.pluginValues, session);

          expect(await app.manager.loginAuthorizationCodeFlow(), isNotNull);
          await app.restart();
          expect(await app.signedInWith(), 'rt-2');
          await app.manager.dispose();
        },
      );

      test('an interrupted sign-in whose secrets cannot be read waits for the '
          'next start, $variant', () async {
        final app = await startUnreadable(MemoryTokenFile.locked);
        app.file.trouble = null;
        await app.restart();
        await app.signInInterrupted();
        final before = app.file.tokens;

        app.file.trouble = MemoryTokenFile.locked;
        await app.restart();
        expect(app.manager.currentUser, isNull);
        expect(
          app.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.storeUnavailable,
        );
        expect(app.file.tokens, before);
        expect(app.events.whereType<OidcRedirectSignInFailedEvent>(), isEmpty);
        expect(app.redirects, hasLength(1));

        app.file.trouble = null;
        await app.restart();
        expect(await app.signedInWith(), 'rt-2');
        await app.manager.dispose();
      });
    }
  }
}
