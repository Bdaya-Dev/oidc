import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_example/example_store.dart';

void main() {
  test('the example uses the default store unless CI says otherwise', () {
    expect(createExampleStore(), isA<OidcDefaultStore>());
  });

  test('a new memory store finds what an earlier one stored, like the default '
      'store after a restart', () async {
    const token = {'token': 'x'};
    await createExampleStore(
      choice: 'memory',
    ).setMany(OidcStoreNamespace.secureTokens, values: token);

    final next = createExampleStore(choice: 'memory');
    expect(next, isA<OidcMemoryStore>());
    expect(
      await next.getMany(OidcStoreNamespace.secureTokens, keys: {'token'}),
      token,
    );
  });

  test('a misspelled choice does not fall back to the keychain', () {
    expect(() => createExampleStore(choice: 'Memory'), throwsArgumentError);
  });
}
