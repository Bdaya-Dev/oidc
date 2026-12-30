// What the default store does with its token file on Windows, in random
// histories: two copies of an app, two stores with two managers each, tokens of
// older versions, files that can't be read, and stops at any change. A simple
// model says which session a read may find. Everything is in memory; the real
// file has its own tests in testing/windows/.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/newer_token.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _token = 'currentToken';
const _info = 'userInfo';
const _registration = 'clientRegistration';

void main() {
  test('no history loses a session, mixes two or brings an old one '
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

/// The app was stopped.
class _Stopped implements Exception {}

/// What both copies of the app store, and what is wrong with it.
class _Device {
  _Device(this.random);

  final Random random;
  final Map<String, String> tokenFile = {};
  final Map<String, String> pluginFile = {};
  late final prefs = _Prefs(this);

  /// Why the plugin's file can't be read.
  TokenFileException? pluginTrouble;
  bool tokenFileLocked = false;
  bool prefsFail = false;

  /// The number of changes until both copies of the app are stopped.
  int? changesLeft;
  bool stopped = false;

  /// Every call takes a while, so that calls overlap in all kinds of ways.
  Future<void> call() async {
    for (var i = random.nextInt(4); i > 0; i--) {
      await Future<void>.value();
    }
    if (stopped) {
      throw _Stopped();
    }
  }

  void change(void Function() change) {
    if (stopped) {
      throw _Stopped();
    }
    if (changesLeft case final left?) {
      changesLeft = left - 1;
      if (left <= 0) {
        stopped = true;
        if (random.nextBool()) {
          change();
        }
        throw _Stopped();
      }
    }
    change();
  }
}

class _TokenFile implements TokenFile {
  _TokenFile(this.device);

  final _Device device;

  static const _locked = TokenFileException('locked');

  @override
  Future<Map<String, String>> read({bool patient = false}) async {
    await device.call();
    return device.tokenFileLocked ? throw _locked : {...device.tokenFile};
  }

  @override
  Future<Map<String, String>> readPluginFile() async {
    await device.call();
    return switch (device.pluginTrouble) {
      final trouble? => throw trouble,
      null => {...device.pluginFile},
    };
  }

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    await device.call();
    if (device.tokenFileLocked) {
      throw _locked;
    }
    if (!device.tokenFile.containsKey(unless)) {
      device.change(() {
        for (final MapEntry(:key, :value) in changes.entries) {
          if (value == null) {
            device.tokenFile.remove(key);
          } else {
            device.tokenFile[key] = value;
          }
        }
      });
    }
    return false;
  }
}

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs(this.device) : super.empty();

  final _Device device;

  Future<bool> _change(Future<bool> Function() change) async {
    await device.call();
    if (device.prefsFail) {
      throw PlatformException(code: 'io', message: 'read-only');
    }
    late Future<bool> result;
    device.change(() => result = change());
    return result;
  }

  @override
  Future<String?> getString(
    String key,
    SharedPreferencesOptions options,
  ) async {
    await device.call();
    return super.getString(key, options);
  }

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) async {
    await device.call();
    return super.getStringList(key, options);
  }

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) => _change(() => super.setString(key, value, options));

  @override
  Future<bool> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) => _change(() => super.setStringList(key, value, options));

  @override
  Future<bool> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) => _change(() => super.clear(parameters, options));
}

/// The session of one manager, and which user can be signed in: a number, or
/// `null` for nobody.
class _Session {
  _Session(this.prefix, this.managerId);

  final String prefix;
  final String? managerId;

  Set<int?> possible = {null};

  /// The users of whom a sign-out that broke off can have left something. It is
  /// no session without a token.
  Set<int> rest = {};

  /// The copies of the app that wrote to it while the plugin's file could not
  /// be read. An old session is back only at their next start.
  final Set<int> waits = {};

  /// Whether a sign-in or sign-out is running. Then a read finds the old or the
  /// new session, and says nothing about what later ones find.
  bool isChanging = false;

  /// Whether the last thing that happened was a complete sign-out.
  bool signedOut = false;

  String name(String key) => [prefix, managerId, key].nonNulls.join('.');

  @override
  String toString() => name('');
}

class _History {
  _History(this.random);

  final Random random;
  late final device = _Device(random);
  final List<String> log = [];
  final sessions = [
    for (final prefix in ['a', 'b'])
      for (final managerId in [null, 'm']) _Session(prefix, managerId),
  ];

  /// The values that each user's session has.
  final Map<int, Map<String, String>> copies = {};

  /// The stores of both copies of the app, by prefix.
  late List<Map<String, OidcDefaultStore>> apps;

  bool oneIn(int n) => random.nextInt(n) == 0;
  T any<T>(List<T> list) => list[random.nextInt(list.length)];

  int newCopy({bool complete = false}) {
    final user = copies.length + 1;
    copies[user] = {
      _token: jsonEncode({
        'access_token': user,
        if (!oneIn(5))
          'expiresInReferenceDate': DateTime.utc(
            2026,
            1,
            1 + random.nextInt(28),
          ).toIso8601String(),
      }),
      if (complete || oneIn(2)) _info: '$user',
      if (complete || oneIn(2)) _registration: '$user',
    };
    return user;
  }

  Future<void> run() async {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance = device.prefs;
    for (final session in sessions) {
      await storeOldVersion(session);
    }
    await start();
    for (var i = 4 + random.nextInt(8); i > 0; i--) {
      await step();
    }

    device
      ..pluginTrouble = null
      ..tokenFileLocked = false
      ..prefsFail = false;
    await start();
    log.add('at the end:');
    for (final app in [0, 1, 0]) {
      for (final session in sessions) {
        await read(app, session, {_token, _info, _registration});
      }
    }
  }

  /// What versions before 3.0 can have left behind.
  Future<void> storeOldVersion(_Session session) async {
    final prefs = SharedPreferencesAsync();
    final inPlugin = oneIn(3) ? null : newCopy();
    final inPlaintext = oneIn(3) ? null : newCopy();
    final signedOut = oneIn(4);
    final prefix = session.name('secureTokens.');
    for (final MapEntry(:key, :value) in {...?copies[inPlugin]}.entries) {
      device.pluginFile['$prefix$key'] = value;
    }
    for (final MapEntry(:key, :value) in {...?copies[inPlaintext]}.entries) {
      await prefs.setString('$prefix$key', value);
    }
    await prefs.setStringList(session.name('keys.secureTokens'), [
      if (!signedOut) ...{
        ...?copies[inPlugin]?.keys,
        ...?copies[inPlaintext]?.keys,
      },
    ]);
    final pluginIsNewer =
        inPlugin != null &&
        (inPlaintext == null ||
            (isNewerToken(
                  copies[inPlugin]![_token]!,
                  copies[inPlaintext]![_token]!,
                ) ??
                false));
    session.possible = {
      if (signedOut) null else if (pluginIsNewer) inPlugin else inPlaintext,
    };
    if (inPlugin != null && inPlaintext != null) {
      // A client registration outlives a session, so it isn't lost if only the
      // older copy has one.
      final (newer, older) = pluginIsNewer
          ? (inPlugin, inPlaintext)
          : (inPlaintext, inPlugin);
      copies[newer] = {
        ...copies[newer]!,
        _registration:
            ?copies[newer]![_registration] ?? copies[older]![_registration],
      };
    }
    log.add(
      '$session plugin $inPlugin, plaintext $inPlaintext, '
      'signed out: $signedOut -> ${session.possible}',
    );
  }

  /// The user goes back to 2.x for a while and signs in there.
  Future<void> signInWithOldVersion(_Session session) async {
    final user = newCopy(complete: true);
    final prefs = SharedPreferencesAsync();
    await prefs.setStringList(session.name('keys.secureTokens'), [
      ...copies[user]!.keys,
    ]);
    for (final MapEntry(:key, :value) in copies[user]!.entries) {
      await prefs.setString(session.name('secureTokens.$key'), value);
    }
    session
      ..possible = {user}
      ..signedOut = false;
    log.add('2.x signs in $session as $user');
  }

  Future<void> start() async {
    log.add('start');
    device
      ..stopped = false
      ..changesLeft = null;
    for (final session in sessions) {
      session.waits.clear();
    }
    SharedPreferences.resetStatic();
    apps = [
      for (var i = 0; i < 2; i++)
        {
          for (final prefix in ['a', 'b'])
            prefix: OidcDefaultStore(storagePrefix: prefix)
              ..testUsesWindowsTokenFile = true
              ..testHostSharesPrefsFile = true
              ..testTokenFile = _TokenFile(device),
        },
    ];
    for (final app in apps) {
      for (final store in app.values) {
        await store.init();
      }
    }
  }

  Future<void> step() async {
    switch (random.nextInt(8)) {
      case 0:
        await start();
        for (final session in sessions) {
          if (session.signedOut &&
              !device.prefsFail &&
              !device.tokenFileLocked) {
            await signInWithOldVersion(session);
            // Both copies of the app find the plaintext at the same time.
            await Future.wait([
              read(0, session, {_token, _info, _registration}),
              if (oneIn(2)) signIn(1, session) else read(1, session, {_token}),
            ]);
          }
        }
      case 1:
        device.pluginTrouble = any([
          null,
          const TokenFileException('locked'),
          const TokenFileException('damaged', unreadable: true),
        ]);
        log.add("plugin's file: ${device.pluginTrouble}");
      case 2:
        device
          ..tokenFileLocked = oneIn(3)
          ..prefsFail = oneIn(3);
        log.add(
          'locked: ${device.tokenFileLocked}, prefs fail: ${device.prefsFail}',
        );
      case 3:
        device.changesLeft = random.nextInt(6);
        log.add('stops after ${device.changesLeft} changes');
      default:
        final (app, session) = (random.nextInt(2), any(sessions));
        // A call of the other copy at the same time. Two writes to one session
        // could end in any order, so one of them is a read then.
        final other = any(sessions);
        await Future.wait([
          any([
            () => read(app, session, {
              any([_token, _info, _registration]),
            }),
            () => signIn(app, session),
            () => signOut(app, session),
          ])(),
          if (oneIn(2))
            if (other != session && oneIn(2))
              signIn(1 - app, other)
            else
              read(1 - app, other, {_token, _info}),
        ]);
        if (device.stopped) {
          await start();
        }
    }
  }

  Future<void> read(int app, _Session session, Set<String> keys) async {
    // A write at the same time can make both the old and the new one right.
    final before = session.possible;
    final wasChanging = session.isChanging;
    final Map<String, String> found;
    try {
      found = await apps[app][session.prefix]!.getMany(
        _tokens,
        keys: keys,
        managerId: session.managerId,
      );
    } catch (e) {
      log.add('$app read $session -> $e');
      if (!device.stopped &&
          !device.tokenFileLocked &&
          !device.prefsFail &&
          device.pluginTrouble == null) {
        rethrow;
      }
      return;
    }
    log.add('$app read $session $keys -> $found');
    final possible = {...before, ...session.possible};
    final right = {
      for (final user in possible)
        if (jsonEncode({
              for (final key in keys)
                if (copies[user]?[key] case final value?) key: value,
            }) ==
            jsonEncode(found))
          user,
    };
    final isRest =
        !found.containsKey(_token) &&
        session.rest.any(
          (user) => found.entries.every((e) => copies[user]![e.key] == e.value),
        );
    if (right.isEmpty &&
        !isRest &&
        !(found.isEmpty && session.waits.contains(app))) {
      throw StateError('$session: found $found, possible: $possible');
    }
    if (found.containsKey(_token) &&
        !wasChanging &&
        !session.isChanging &&
        identical(before, session.possible) &&
        right.isNotEmpty) {
      session.possible = right;
    }
  }

  /// As the manager does it: something for the sign-in first, then the session.
  Future<void> signIn(int app, _Session session) async {
    final user = newCopy(complete: true);
    final before = session.possible;
    final store = apps[app][session.prefix]!;
    log.add('$app signs in $session as $user');
    final hadTrouble = device.pluginTrouble != null;
    if (hadTrouble) {
      session.waits.add(app);
    }
    // While the write runs, a read can find either.
    session
      ..isChanging = true
      ..possible = {...before, user, if (hadTrouble) null}
      ..signedOut = false;
    try {
      await store.setMany(
        _tokens,
        values: {'nonce': '$user'},
        managerId: session.managerId,
      );
      await store.setMany(
        _tokens,
        values: copies[user]!,
        managerId: session.managerId,
      );
      session
        ..possible = {user}
        ..rest = {};
      log.add('$app has signed in $session as $user');
    } catch (e) {
      log.add('$app sign-in failed: $e');
    } finally {
      session.isChanging = false;
    }
  }

  Future<void> signOut(int app, _Session session) async {
    log.add('$app signs out $session');
    session
      ..isChanging = true
      ..possible = {...session.possible, null}
      ..rest = {...session.rest, ...session.possible.nonNulls};
    final store = apps[app][session.prefix]!;
    try {
      await store.removeMany(
        _tokens,
        keys: {
          ...await store.getAllKeys(_tokens, managerId: session.managerId),
          _token,
          _info,
          _registration,
        },
        managerId: session.managerId,
      );
      session
        ..possible = {null}
        ..rest = {}
        ..signedOut = true;
      log.add('$app has signed out $session');
    } catch (e) {
      log.add('$app sign-out failed: $e');
    } finally {
      session.isChanging = false;
    }
  }
}
