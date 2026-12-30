// VM only: the migration does not run on web.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/memory_token_file.dart';

const _secret = 'secret-marker-2f7b';

/// Refuses writes, quoting what it was asked to write.
base class _FailingPrefs extends InMemorySharedPreferencesAsync {
  _FailingPrefs() : super.empty();

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async => throw FormatException('cannot write', value);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a failed migration is logged without the stored value', () async {
    SharedPreferences.setMockInitialValues({'oidc.state.k1': _secret});
    SharedPreferencesAsyncPlatform.instance = _FailingPrefs();
    final records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);

    // Android, iOS and macOS: a separate legacy store.
    final store = OidcDefaultStore()
      ..testTokenFile = MemoryTokenFile()
      ..testHostSharesPrefsFile = false;
    await store.init();

    final logged = records
        .map((r) => '${r.message} ${r.error ?? ''}')
        .join('\n');
    expect(logged, contains('failed to migrate'));
    expect(logged, isNot(contains(_secret)));
  });
}
