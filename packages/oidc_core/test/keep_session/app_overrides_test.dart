// What an app's own overrides, hooks and callbacks leave running, and what
// becomes of it after a sign-out.

import 'dart:async';
import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// A manager of an app with overrides of its own.
class _AppManager extends TestManager {
  _AppManager(TestManager of, OidcStore store, Uri discovery)
    : super.lazy(
        discoveryDocumentUri: discovery,
        clientCredentials: of.clientCredentials,
        store: store,
        settings: of.settings,
        httpClient: of.httpClient,
      );

  /// Gets every user that [createUserFromToken] makes.
  void Function(OidcUser user)? onCreated;

  /// How long the app waits for [validateAndSaveUser].
  Duration? validateWithin;

  void Function()? onLogin;

  /// What the app waits for before it signs in.
  Future<void>? beforeLogin;
  Future<void> Function()? onLoad;

  @override
  Future<void> loadCachedTokens({bool forceRebuild = false}) async {
    await onLoad?.call();
    return super.loadCachedTokens(forceRebuild: forceRebuild);
  }

  @override
  Future<OidcUser?> createUserFromToken({
    required OidcToken token,
    required String? nonce,
    required Map<String, dynamic>? attributes,
    required Map<String, dynamic>? userInfo,
    required OidcProviderMetadata metadata,
    OidcUser? currentUserOverride,
    bool validateAndSave = true,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
    bool ignoreCurrentUser = false,
  }) async {
    final user = await super.createUserFromToken(
      token: token,
      nonce: nonce,
      attributes: attributes,
      userInfo: userInfo,
      metadata: metadata,
      currentUserOverride: currentUserOverride,
      validateAndSave: validateAndSave,
      context: context,
      ignoreCurrentUser: ignoreCurrentUser,
    );
    if (user != null) onCreated?.call(user);
    return user;
  }

  @override
  Future<OidcUser?> validateAndSaveUser({
    required OidcUser user,
    required OidcProviderMetadata metadata,
    OidcIdTokenValidationContext context = const OidcIdTokenValidationContext(),
    bool reactToUserInfoUnauthorized = false,
  }) {
    final result = super.validateAndSaveUser(
      user: user,
      metadata: metadata,
      context: context,
      reactToUserInfoUnauthorized: reactToUserInfoUnauthorized,
    );
    return switch (validateWithin) {
      final limit? => result.timeout(limit, onTimeout: () => null),
      null => result,
    };
  }

  @override
  Future<OidcUser?> loginAuthorizationCodeFlow({
    OidcProviderMetadata? discoveryDocumentOverride,
    Uri? redirectUriOverride,
    Uri? originalUri,
    List<String>? scopeOverride,
    List<String>? promptOverride,
    List<String>? responseTypeOverride,
    List<String>? uiLocalesOverride,
    String? displayOverride,
    List<String>? acrValuesOverride,
    dynamic extraStateData,
    bool includeIdTokenHintFromCurrentUser = true,
    String? idTokenHintOverride,
    String? loginHint,
    Duration? maxAgeOverride,
    Map<String, dynamic>? extraParameters,
    Map<String, dynamic>? extraTokenParameters,
    Map<String, String>? extraTokenHeaders,
    OidcPlatformSpecificOptions? options,
  }) async {
    onLogin?.call();
    await beforeLogin;
    return super.loginAuthorizationCodeFlow(
      promptOverride: promptOverride,
      options: options,
    );
  }
}

/// Prepares [h] with such a manager, which isn't started yet.
Future<_AppManager> _prepare(Harness h, OidcInitMode mode) async {
  await h.prepare(mode);
  final manager = _AppManager(h.manager, h.store, h.wellKnown);
  h.manager = manager;
  manager.events().listen(h.events.add);
  manager.userChanges().listen(h.users.add);
  return manager;
}

/// How the session of a user that the app has kept ends.
final _endings = <String, Future<void> Function(Harness h)>{
  'a forgetUser()': (h) => h.manager.forgetUser(),
  'an invalid_grant': (h) async {
    h.scenario.refresh = Refresh.invalidGrant;
    await expectLater(h.manager.refreshToken(), throwsA(anything));
  },
  'a sign-out in another tab': (h) async {
    h.manager.web = true;
    await h.store.removeMany(
      OidcStoreNamespace.secureTokens,
      keys: {OidcConstants_Store.currentToken},
    );
    await h.manager.refreshToken();
  },
};

void main() {
  for (final mode in OidcInitMode.values) {
    // The start-up refresh replaces the user of the expired access token before
    // anybody is signed in.
    for (final MapEntry(key: how, value: end) in _endings.entries) {
      test('${mode.name}: after $how, a late saveUser() of the user that '
          'isLoadedTokenAcceptable got stores nothing', () async {
        await inFakeTime(() async {
          late Harness h;
          Future<void>? called;
          final profile = Completer<void>();
          h = Harness(
            Scenario(
              storedKeys: true,
              accessTokenExpired: true,
              isLoadedTokenAcceptable: (user, _) {
                called ??= profile.future.then(
                  (_) => h.manager.saveUser(user.setAttributes({'a': 1})),
                );
                return null;
              },
            ),
          );
          await h.start(mode);
          expect(h.signedIn, isTrue);
          await end(h);
          expect(h.signedIn, isFalse);
          profile.complete();
          await called;
          expect(await h.storedRefreshToken(), isNull);
          await h.restart(mode);
          expect(h.signedIn, isFalse);
          await h.manager.dispose();
        });
      });
    }

    test('${mode.name}: after a forgetUser(), a late saveUser() of a user that '
        'createUserFromToken() made stores nothing', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true, accessTokenExpired: true));
        final manager = await _prepare(h, mode);
        final late = <Future<void>>[];
        final profile = Completer<void>();
        manager.onCreated = (user) => late.add(
          profile.future.then(
            (_) => manager.saveUser(user.setAttributes({'a': 1})),
          ),
        );
        await manager.init();
        await h.settle();
        expect(h.signedIn, isTrue);
        await manager.forgetUser();
        profile.complete();
        await Future.wait(late);
        expect(await h.storedRefreshToken(), isNull);
        await h.restart(mode);
        expect(h.signedIn, isFalse);
        await h.manager.dispose();
      });
    });

    test('${mode.name}: a session that isLoadedTokenAcceptable turned away '
        'is not stored by a late saveUser()', () async {
      await inFakeTime(() async {
        late Harness h;
        Future<void>? called;
        final profile = Completer<void>();
        h = Harness(
          Scenario(
            storedKeys: true,
            isLoadedTokenAcceptable: (user, _) {
              called ??= profile.future.then((_) => h.manager.saveUser(user));
              return false;
            },
          ),
        );
        await h.start(mode);
        expect(await h.sessionKept, isFalse);
        profile.complete();
        await called;
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });
  }

  test('a session that is kept without being used can still be saved by a late '
      'saveUser()', () async {
    await inFakeTime(() async {
      late Harness h;
      Future<void>? called;
      final profile = Completer<void>();
      h = Harness(
        Scenario(
          storedKeys: true,
          accessTokenExpired: true,
          refresh: Refresh.status503,
          isLoadedTokenAcceptable: (user, _) {
            called ??= profile.future.then(
              (_) => h.manager.saveUser(user.setAttributes({'a': 1})),
            );
            return null;
          },
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      expect(h.signedIn, isFalse);
      expect(h.manager.keptSession, isNotNull);
      profile.complete();
      await called;
      final attributes = await h.store.get(
        OidcStoreNamespace.secureTokens,
        key: OidcConstants_Store.currentUserAttributes,
      );
      expect(jsonDecode(attributes!), {'a': 1});
      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.dispose();
    });
  });

  for (final signsIn in [false, true]) {
    for (final signsOut in [true, false]) {
      final work = signsIn ? 'sign-in' : 'refresh';
      final outcome = signsOut
          ? 'signs nobody in after a forgetUser()'
          : 'still saves';
      test('a validateAndSaveUser() of a $work that the app stopped waiting '
          'for $outcome', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              userInfo: UserInfo.ok,
              httpTimeout: null,
            ),
          )..signInSubject = 'user-1';
          final manager = await _prepare(h, OidcInitMode.blockingValidate);
          await manager.init();
          await h.settle();
          if (signsIn) await manager.forgetUser();
          manager.validateWithin = const Duration(seconds: 3);
          final answer = Completer<void>();
          h.onRequest = (request) async {
            if (request.url.path == '/userinfo') await answer.future;
          };
          final user = signsIn ? h.signInAsOther() : manager.refreshToken();
          expect(await user, isNull);
          if (signsOut) await manager.forgetUser();
          answer.complete();
          await h.settle();
          expect(h.signedIn, !signsOut);
          expect(
            await h.storedRefreshToken(),
            signsOut
                ? isNull
                : signsIn
                ? 'rt-pw'
                : 'rt-2',
          );
          await manager.dispose();
        });
      });
    }
  }

  test('a listener that loginAuthorizationCodeFlow() started in a '
      'signInSilent() can sign in after a later sign-out', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(refreshToken: null));
      final manager = await _prepare(h, OidcInitMode.blockingValidate);
      await manager.init();
      await h.settle();
      manager.web = true;
      final taps = StreamController<void>();
      addTearDown(taps.close);
      Future<OidcUser?>? signIn;
      manager.onLogin = () {
        manager.onLogin = null;
        taps.stream.listen((_) => signIn = h.signInAsOther());
      };
      await manager.signInSilent();
      await manager.forgetUser();
      taps.add(null);
      await wait(const Duration(seconds: 1));
      expect((await signIn)?.uid, 'user-2');
      expect(h.signedIn, isTrue);
      await manager.dispose();
    });
  });

  test('a logout() that goes through while loginAuthorizationCodeFlow() waits '
      'in a signInSilent() ends that too', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(refreshToken: null));
      final manager = await _prepare(h, OidcInitMode.blockingValidate);
      await manager.init();
      await h.settle();
      final page = Completer<void>();
      OidcEndSessionResponse signedOut(OidcEndSessionRequest request) =>
          OidcEndSessionResponse.fromJson({'state': request.state});
      OidcAuthorizeResponse signedIn(OidcAuthorizeRequest request) {
        h
          ..codeNonce = request.nonce
          ..codeClaims = {'sub': 'user-1'};
        return OidcAuthorizeResponse.fromJson({
          'code': 'code',
          'state': request.state,
        });
      }

      manager
        ..web = true
        ..endSessionGate = page
        ..onEndSession = signedOut
        ..onAuthorize = signedIn;
      final logout = manager.logout(
        postLogoutRedirectUriOverride: Uri.parse('app://cb'),
      );
      await wait(const Duration(seconds: 1));
      final ready = Completer<void>();
      manager.beforeLogin = ready.future;
      final silent = manager.signInSilent();
      await wait(const Duration(seconds: 1));
      page.complete();
      await logout;
      expect(h.signedIn, isFalse);
      ready.complete();
      expect(await silent, isNull);
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(await h.storedRefreshToken(), isNull);
      await manager.dispose();
    });
  });

  test('a hook of a signInSilent() can sign the user out, and somebody else '
      'in', () async {
    await inFakeTime(() async {
      late Harness h;
      var ran = false;
      OidcUser? user;
      h = Harness(
        Scenario(
          refreshToken: null,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (!ran) {
                  ran = true;
                  await h.manager.forgetUser();
                  final nonce = h.manager.nonce;
                  h.manager.nonce = null;
                  user = await h.signInAsOther();
                  h.manager.nonce = nonce;
                }
                return request;
              },
            ),
          ),
        ),
      )..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      h.manager
        ..web = true
        ..authorizationGate = (Completer()..complete());
      expect(await h.manager.signInSilent(), isNull);
      expect(user?.token.accessToken, 'at-pw');
      expect(h.signedIn, isTrue);
      await h.manager.dispose();
    });
  });

  test('a check that fails while a sign-out is still deleting does not report '
      'the session as kept', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      final manager = await _prepare(h, OidcInitMode.cacheFirst);
      final gate = Completer<void>();
      Future<void>? signOut;
      manager.onLoad = () async {
        manager.inOverride = () => gate.future;
        signOut = manager.forgetUser();
        await wait(const Duration(seconds: 1));
        throw StateError('app');
      };
      await manager.init();
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(h.kept, isEmpty);
      expect(manager.keptSession, isNull);
      expect(await h.sessionKept, isTrue);
      gate.complete();
      await signOut;
      expect(h.kept, isEmpty);
      expect(await h.sessionKept, isFalse);
      expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
      await manager.dispose();
    });
  });
}
