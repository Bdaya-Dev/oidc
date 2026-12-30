// Contents that were set aside because they couldn't be read, in random
// histories: three managers of one app sign in, renew their token and sign out,
// while each content can be read or not on its own. A simple model says who can
// be signed in. token_file_histories_test.dart has the tokens of older versions
// and two copies of the app at the same time.
@TestOn('vm')
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _token = 'currentToken';
const _info = 'userInfo';
const _client = 'client_registration.https://op.example.com';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no history signs a user out, mixes two sessions or brings an old one '
      'back', () async {
    const only = int.fromEnvironment('seed', defaultValue: -1);
    const count = int.fromEnvironment('histories', defaultValue: 200);
    for (var seed = 0; seed < count; seed++) {
      if (only >= 0 && seed != only) {
        continue;
      }
      final history = _History(Random(seed));
      try {
        await history.run();
      } catch (e, st) {
        fail('Seed $seed: $e\n${history.log.join('\n')}\n$st');
      }
    }
  });
}

class _Content {
  _Content(this.values);

  final Map<String, String> values;
  bool isReadable = true;
}

/// A [TokenFile] that stores a merged content and deletes the copies in two
/// steps, as the real ones do.
class _Place implements TokenFile {
  static const _damaged = TokenFileException('damaged', unreadable: true);

  _Content current = _Content({});

  /// The newest first.
  List<_Content> setAside = [];

  /// Whether merged copies stay: the app stops before it deletes them, or that
  /// fails.
  bool keepsCopies = false;

  /// Whether a change throws once it is stored.
  bool stopsAfterStoring = false;

  Map<String, String> _merged() => withSetAside(
    current.values,
    setAside.map((content) => content.isReadable ? content.values : null),
  );

  @override
  Future<Map<String, String>> read({bool patient = false}) async =>
      current.isReadable ? _merged() : throw _damaged;

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async => {};

  @override
  Future<bool> removePluginValues(String prefix) async => true;

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    if (!current.isReadable) {
      if (!startOver) {
        throw _damaged;
      }
      setAside = [current, ...setAside.take(2)];
      final empty = withSetAside({}, [null]);
      current = _Content(
        changedTokens(empty, changes, unless: unless) ?? empty,
      );
      return true;
    }
    final changed = changedTokens(_merged(), changes, unless: unless);
    if (changed != null) {
      current = _Content(changed);
      if (!keepsCopies) {
        setAside = [...setAside.skipWhile((content) => content.isReadable)];
      }
      if (stopsAfterStoring) {
        throw const TokenFileException('stopped');
      }
    }
    return false;
  }
}

class _History {
  _History(this.random);

  final Random random;
  final log = <String>[];
  final place = _Place();
  late OidcDefaultStore store;

  /// Who can be signed in, by manager. More than one after a change that threw.
  final possible = <String?, Set<String?>>{
    for (final id in [null, 'b', 'secureTokens']) id: {null},
  };

  /// The client registration that each user signed in with.
  final clientOf = <String, String>{};
  int renewals = 0;

  T any<T>(Iterable<T> list) => list.elementAt(random.nextInt(list.length));

  Future<void> start() async {
    log.add('start');
    store = await _open();
  }

  Future<OidcDefaultStore> _open() async {
    final store = OidcDefaultStore()..testTokenFile = place;
    await store.init();
    return store;
  }

  Future<void> run() async {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    await start();
    for (var i = 0; i < 14; i++) {
      await step();
      final reader = random.nextBool() ? store : await _open();
      for (final id in possible.keys) {
        await check(reader, id);
      }
    }
  }

  Future<void> step() async {
    final id = any(possible.keys);
    switch (random.nextInt(12)) {
      case 0 || 1 || 2:
        await signIn(id);
      case 3:
        await renew(id);
      case 4 || 5:
        await signOut(id);
      case 6:
        log.add('$id begins a sign-in and cancels it');
        await attempt(
          () => store.set(_tokens, key: 'nonce', value: 'n', managerId: id),
        );
      case 7 || 8:
        await start();
      case 9 || 10:
        damageOrRepair();
      case 11:
        place
          ..keepsCopies = random.nextBool()
          ..stopsAfterStoring = place.keepsCopies && random.nextBool();
        log.add(
          'copies stay: ${place.keepsCopies}, stops after storing: '
          '${place.stopsAfterStoring}',
        );
    }
  }

  void damageOrRepair() {
    final contents = [place.current, ...place.setAside];
    final n = random.nextInt(contents.length);
    contents[n].isReadable = !contents[n].isReadable;
    log.add('content $n can be read: ${contents[n].isReadable}');
  }

  Future<bool> attempt(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } on OidcException {
      log.add('  threw');
      return false;
    }
  }

  Future<void> save(String? id, String token, String user) => store.setMany(
    _tokens,
    values: {_token: token, _info: user},
    managerId: id,
  );

  /// As the manager does it: it registers a client if it finds none or can't
  /// read it, and saves the session at the end.
  Future<void> signIn(String? id) async {
    final user = 'u${clientOf.length}';
    log.add('$id signs in as $user');
    String? client;
    try {
      client = await store.get(_tokens, key: _client, managerId: id);
    } on OidcException {
      log.add('  its registration cannot be read');
    }
    clientOf[user] = client ?? 'client of $user';
    if (client == null &&
        !await attempt(
          () => store.set(
            _tokens,
            key: _client,
            value: clientOf[user]!,
            managerId: id,
          ),
        )) {
      return;
    }
    if (random.nextBool()) {
      damageOrRepair();
    }
    final isSaved = await attempt(() => save(id, user, user));
    possible[id] = {user, if (!isSaved) ...possible[id]!};
  }

  Future<void> renew(String? id) async {
    try {
      final values = await store.getMany(
        _tokens,
        keys: {_token, _client},
        managerId: id,
      );
      if (values[_token] case final token?) {
        final user = token.split('.').first;
        log.add('$id renews the token of $user');
        await attempt(() => save(id, '$user.${renewals++}', user));
      }
    } on OidcException {
      log.add('$id cannot renew');
    }
  }

  Future<void> signOut(String? id) async {
    log.add('$id signs out');
    final isDone = await attempt(
      () async => store.removeMany(
        _tokens,
        keys: {
          ...await store.getAllKeys(_tokens, managerId: id),
          _token,
          _info,
        },
        managerId: id,
      ),
    );
    possible[id] = {null, if (!isDone) ...possible[id]!};
  }

  Future<void> check(OidcDefaultStore reader, String? id) async {
    final Map<String, String> found;
    try {
      found = await reader.getMany(
        _tokens,
        keys: {_token, _info, _client},
        managerId: id,
      );
    } on OidcException {
      return;
    }
    final user = found[_token]?.split('.').first;
    if (found[_info] != user || !possible[id]!.contains(user)) {
      throw StateError('$id: found $found, possible: ${possible[id]}');
    }
    if (user != null && found[_client] != clientOf[user]) {
      throw StateError('$id: found $found, signed in with ${clientOf[user]}');
    }
    possible[id] = {user};
  }
}
