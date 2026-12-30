// What the default store does with its token file, in random histories: two
// copies of an app, two stores with two managers each, tokens of older versions,
// storage that can't be read, and stops at any change. A simple model says which
// session a read may find. Everything is in memory; the real file on Windows has
// its own tests in testing/windows/.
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

import 'support/memory_token_file.dart';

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
  late final tokenFile = MemoryTokenFile(keepsPluginValues: random.nextBool())
    ..beforeCall = call
    ..onChange = change;
  late final prefs = _Prefs(this);

  bool prefsFail = false;

  /// The number of changes until both copies of the app are stopped.
  int? changesLeft;
  bool stopped = false;

  /// Whether a session can be in a content that can't be read now.
  bool get hidesSessions =>
      tokenFile.trouble != null ||
      (tokenFile.setAside.isNotEmpty && !tokenFile.canReadSetAside);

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

  /// Whether a sign-in or sign-out is running. Then a read finds the old or the
  /// new session, and says nothing about what later ones find.
  bool isChanging = false;

  /// Whether the last thing that happened was a complete sign-out.
  bool signedOut = false;

  /// Whether the store has lost its content after it had taken the session over.
  /// Until a sign-in or sign-out, a read throws then or finds nothing.
  bool isLost = false;

  /// Who is signed in if the values of the plugin are damaged for good before
  /// the store has taken the session over.
  int? withoutPlugin;

  /// The users whose session can lack a value: it is the older of two copies, and
  /// deleting it broke off. Its token goes last.
  final Set<int> mayLack = {};

  /// Something that can delete the older copy has failed.
  void brokeOff() => mayLack.addAll([?withoutPlugin]);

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
      ..prefsFail = false
      ..tokenFile.trouble = null
      ..tokenFile.canReadSetAside = true
      ..tokenFile.pluginTrouble = null;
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
      device.tokenFile.pluginValues['$prefix$key'] = value;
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
      if (!signedOut) {
        session.withoutPlugin = copies.length + 1;
        copies[session.withoutPlugin!] = copies[inPlaintext]!;
      }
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
      ..withoutPlugin = null
      ..signedOut = false;
    log.add('2.x signs in $session as $user');
  }

  Future<void> start() async {
    log.add('start');
    device
      ..stopped = false
      ..changesLeft = null;
    SharedPreferences.resetStatic();
    apps = [
      for (var i = 0; i < 2; i++)
        {
          for (final prefix in ['a', 'b'])
            prefix: OidcDefaultStore(storagePrefix: prefix)
              ..testHostSharesPrefsFile = true
              ..testTokenFile = device.tokenFile,
        },
    ];
    for (final store in apps[1].values) {
      store.testAsAnotherCopy();
    }
    for (final app in apps) {
      for (final store in app.values) {
        await store.init();
      }
    }
  }

  /// As on a new phone: the preferences and the plugin's values are there, the
  /// store's own content isn't.
  Future<void> loseContent() async {
    // A start without trouble writes the notes that are missing because the app
    // was stopped or could not write.
    final file = device.tokenFile..trouble = null;
    device.prefsFail = false;
    await start();
    for (final session in sessions) {
      await read(0, session, {_token});
    }
    final inPrefs = await SharedPreferencesAsync().getKeys();
    bool isNoted(_Session session) =>
        inPrefs.contains(session.name('secureTokens taken over'));
    for (final session in sessions.where((session) => !isNoted(session))) {
      final mark = importMark(session.name('secureTokens.'));
      if (file.values.containsKey(mark)) {
        throw StateError('$session has a mark and no note');
      }
      // This start could not see that one.
      if (file.setAside.any((content) => content.containsKey(mark))) {
        return;
      }
    }
    log.add('the content is lost');
    file
      ..values = {}
      ..setAside = [];
    for (final session in sessions.where(isNoted)) {
      session
        ..isLost = true
        ..possible = {if (session.possible.contains(null)) null}
        ..withoutPlugin = null
        ..rest = {};
    }
    await start();
  }

  Future<void> step() async {
    switch (random.nextInt(9)) {
      case 0:
        await start();
        for (final session in sessions) {
          if (session.signedOut &&
              !session.isLost &&
              !device.prefsFail &&
              device.tokenFile.trouble == null) {
            await signInWithOldVersion(session);
            // Both copies of the app find the plaintext at the same time.
            await Future.wait([
              read(0, session, {_token, _info, _registration}),
              if (oneIn(2)) signIn(1, session) else read(1, session, {_token}),
            ]);
          }
        }
      case 1:
        device.tokenFile.pluginTrouble = any([
          null,
          MemoryTokenFile.locked,
          MemoryTokenFile.damaged,
        ]);
        log.add("plugin's values: ${device.tokenFile.pluginTrouble}");
        if (device.tokenFile.pluginTrouble == MemoryTokenFile.damaged) {
          for (final session in sessions) {
            if (session.withoutPlugin case final user?) {
              session.possible = {...session.possible, user};
            }
          }
        }
      case 2:
        final file = device.tokenFile;
        file
          ..trouble = any([
            null,
            MemoryTokenFile.locked,
            // A fourth content that is set aside would cost the first one.
            if (file.setAside.length < 3) MemoryTokenFile.damaged,
          ])
          ..canReadSetAside = oneIn(3);
        device.prefsFail = oneIn(3);
        log.add(
          'own: ${file.trouble}, set aside: ${file.setAside.length}, readable: '
          '${file.canReadSetAside}, prefs fail: ${device.prefsFail}',
        );
        if (file.trouble == MemoryTokenFile.damaged && oneIn(2)) {
          // The store starts over.
          await signIn(random.nextInt(2), any(sessions));
          if (device.stopped) {
            await start();
          }
        }
      case 3:
        device.changesLeft = random.nextInt(6);
        log.add('stops after ${device.changesLeft} changes');
      case 4:
        await loseContent();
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
            () => cancelSignIn(app, session),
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
    final wasLost = session.isLost;
    final Map<String, String> found;
    try {
      found = await apps[app][session.prefix]!.getMany(
        _tokens,
        keys: keys,
        managerId: session.managerId,
      );
    } catch (e) {
      log.add('$app read $session -> $e');
      session.brokeOff();
      if (!device.stopped &&
          !wasLost &&
          !device.hidesSessions &&
          !device.prefsFail &&
          device.tokenFile.pluginTrouble == null) {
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
                jsonEncode(found) ||
            session.mayLack.contains(user) &&
                keys.contains(_token) == found.containsKey(_token) &&
                found.entries.every((e) => copies[user]![e.key] == e.value))
          user,
    };
    final isRest =
        !found.containsKey(_token) &&
        session.rest.any(
          (user) => found.entries.every((e) => copies[user]![e.key] == e.value),
        );
    // The list can have the token and not the other keys.
    final isOther = wasLost && found.isEmpty && !keys.contains(_token);
    if (right.isEmpty && !isRest && !isOther) {
      throw StateError('$session: found $found, possible: $possible');
    }
    if (found.containsKey(_token) &&
        !wasChanging &&
        !session.isChanging &&
        identical(before, session.possible) &&
        right.isNotEmpty) {
      session
        ..possible = right
        ..withoutPlugin = null;
    }
  }

  /// As the manager does it: something for the sign-in first, then the session.
  Future<void> signIn(int app, _Session session) async {
    final user = newCopy(complete: true);
    final before = session.possible;
    final store = apps[app][session.prefix]!;
    log.add('$app signs in $session as $user');
    final hadTrouble =
        device.hidesSessions || device.tokenFile.pluginTrouble != null;
    // While the write runs, a read can find either.
    session
      ..isChanging = true
      ..possible = {...before, user, if (hadTrouble || session.isLost) null}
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
        ..withoutPlugin = null
        ..rest = {}
        ..isLost = false;
      log.add('$app has signed in $session as $user');
    } catch (e) {
      session.brokeOff();
      // Before the new session is stored, the earlier one can have ended.
      final values = device.tokenFile.values;
      final hasEnded =
          values.containsKey(importMark(session.name('secureTokens.'))) &&
          !values.containsKey(session.name('secureTokens.$_token'));
      if (!hasEnded && !before.contains(null)) {
        session.possible = session.possible.difference({null});
      }
      log.add('$app sign-in failed: $e');
    } finally {
      session.isChanging = false;
    }
  }

  /// The user begins to sign in and cancels it. No session changes by that.
  Future<void> cancelSignIn(int app, _Session session) async {
    log.add('$app begins to sign in $session, and cancels it');
    final store = apps[app][session.prefix]!;
    try {
      await store.set(
        _tokens,
        key: 'nonce',
        value: 'cancelled',
        managerId: session.managerId,
      );
      await store.remove(_tokens, key: 'nonce', managerId: session.managerId);
    } catch (e) {
      session.brokeOff();
      log.add('$app could not cancel: $e');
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
        ..withoutPlugin = null
        ..rest = {}
        ..isLost = false
        ..signedOut = true;
      log.add('$app has signed out $session');
    } catch (e) {
      session.brokeOff();
      log.add('$app sign-out failed: $e');
    } finally {
      session.isChanging = false;
    }
  }
}
