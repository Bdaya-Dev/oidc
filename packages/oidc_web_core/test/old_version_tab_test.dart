// After an update, a tab can still run the version before, 1.2.2. It can't read
// the tokens that this version stores, and it still writes its own.
@TestOn('browser')
library;

import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:test/test.dart';

import 'support/tab.dart';
import 'support/web_crypto_1_2_2.dart';

const _prefix = 'old-version-tab';
const _tokens = OidcStoreNamespace.secureTokens;
const _registration = 'client_registration.https://op.example.com';

void main() {
  late Provider provider;

  setUp(() {
    provider = Provider(_prefix)..forgetStored();
    OidcWebCrypto.debugReset();
  });
  tearDown(() {
    provider.forgetStored();
    OidcWebCrypto.debugReset();
  });

  /// Stores [value] as 1.2.2 does.
  Future<void> saveInOldTab(String key, String value) async => provider.putRaw(
    key,
    await WebCrypto122.encrypt(value, recordKey: _prefix),
  );

  Future<Map<String, dynamic>> stored(String key) async =>
      jsonDecode((await provider.store.get(_tokens, key: key))!)
          as Map<String, dynamic>;

  test('it finds no session, so it has none to sign out', () async {
    final tab = await provider.openTab();
    await tab.loginPassword(username: 'user', password: 'pass');

    for (final key in sessionKeys) {
      expect(
        await WebCrypto122.read(provider.raw(key)!, recordKey: _prefix),
        isNull,
        reason: key,
      );
    }
  });

  test('a token that it refreshed is the one that counts', () async {
    final tab = await provider.openTab();
    await tab.loginPassword(username: 'user', password: 'pass');
    final token = await stored(OidcConstants_Store.currentToken);
    await saveInOldTab(
      OidcConstants_Store.currentToken,
      jsonEncode({
        ...token,
        ...provider.tokensFor({'client_id': 'client'}),
      }),
    );

    // Converting it for the next read doesn't bring the older one back.
    final reloaded = await provider.openTab();
    expect(reloaded.currentUser?.token.refreshToken, 'rt2');
    // The open tab takes it over, too, and doesn't use its own old one.
    final requests = provider.tokenRequests.length;
    await tab.refreshToken();
    expect(tab.currentUser?.token.refreshToken, 'rt2');
    expect(provider.tokenRequests, hasLength(requests));
  });

  test('a client that it registers replaces the one of the session. The open '
      'tab goes on, and the next page load needs a new sign-in', () async {
    provider = Provider(_prefix, registersClients: true);
    final tab = await provider.openTab();
    await tab.loginPassword(username: 'user', password: 'pass');
    final registration = await stored(_registration);
    await saveInOldTab(
      _registration,
      jsonEncode({
        ...registration,
        'registration': {
          ...registration['registration'] as Map<String, dynamic>,
          'client_id': 'of the old tab',
        },
      }),
    );

    await tab.refreshToken();
    expect(provider.tokenRequests.last, ('client-1', 'rt1'));
    expect(tab.currentUser?.token.refreshToken, 'rt2');

    final reloaded = await provider.openTab();
    expect(reloaded.currentUser, isNull);
    expect(
      await reloaded.loginPassword(username: 'user', password: 'pass'),
      isNotNull,
    );
    expect(provider.tokenRequests.last, ('of the old tab', null));
    expect((await provider.openTab()).currentUser, isNotNull);
    expect(provider.registrations, 1);
  });
}
