import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform, sleep;
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:path_provider/path_provider.dart';

import 'apple_keychain.dart';
import 'file_lock.dart';
import 'newer_token.dart';
import 'token_file.dart';

/// The tokens on iOS and macOS. Without [dataProtectionKeychain], which is
/// always set on iOS, they are in the login keychain.
TokenFile openAppleTokenFile({required bool dataProtectionKeychain}) =>
    AppleTokenFile(
      SystemKeychain(dataProtection: dataProtectionKeychain),
      // All apps of the user share the login keychain, and the plugin's names
      // don't say whose an item is. So it is only searched if the app chose it.
      // The plugin can have used the other one then too.
      pluginKeychains: [
        const SystemKeychain(dataProtection: true),
        if (!dataProtectionKeychain)
          const SystemKeychain(dataProtection: false),
      ],
      unusedKeychain: dataProtectionKeychain && Platform.isMacOS
          ? const SystemKeychain(dataProtection: false)
          : null,
      lockPath: dataProtectionKeychain
          ? null
          : () async {
              final folder = await getApplicationSupportDirectory();
              return '${folder.path}/oidc_default_store.lock';
            },
    );

/// The [TokenFile] on iOS and macOS: one keychain item with all tokens. The
/// rules here:
///
/// - Only an item that doesn't exist is empty, and only if nothing was set aside.
///   Every error of the keychain can pass and never leads to a new item, except
///   that the item is damaged for good.
/// - A damaged item counts as set aside, and the next change does that: the store
///   has started over, so nobody in there looks signed out, and everybody can
///   sign in or out.
/// - Every content has a random stamp, and a change replaces only the content
///   that it started from. If another isolate was faster, it starts again.
/// - The data protection keychain does that in one step. The login keychain
///   doesn't: without a lock, half of the changes of four isolates got lost, and
///   a read missed an item that was being replaced. So every call holds a lock
///   file there. iOS has none: it can end an app that is suspended with a locked
///   file.
///
/// The calls run in a background isolate, because they block, on macOS also
/// while the system asks the user for permission.
final class AppleTokenFile implements TokenFile {
  /// Keeps the tokens in [keychain], and looks for the plugin's values in
  /// [pluginKeychains]. The last of them is the one that the app chose. Nothing
  /// in [unusedKeychain] is read. But the log says if a token there may be the
  /// current one, and if it is newer, none is taken over.
  ///
  /// Tests replace [service] and [inBackground].
  AppleTokenFile(
    Keychain keychain, {
    required List<Keychain> pluginKeychains,
    required Keychain? unusedKeychain,
    required Future<String> Function()? lockPath,
    String Function() service = _serviceOfApp,
    Future<T> Function<T>(Future<T> Function() job) inBackground = Isolate.run,
  }) : _items = _Items(keychain, pluginKeychains, unusedKeychain, service),
       _lockPath = lockPath,
       _inBackground = inBackground;

  final _Items _items;
  final Future<String> Function()? _lockPath;
  final Future<T> Function<T>(Future<T> Function() job) _inBackground;

  /// The service name of the plugin's items.
  static const pluginService = 'flutter_secure_storage_service';

  /// The account name of the item with the tokens.
  static const account = 'tokens';

  /// The account names of content that couldn't be read when the store started
  /// over have a number after this. The newest one has the highest.
  static const setAsideAccount = 'set aside ';

  /// The service name of the store's own items in the app with this [bundle]
  /// identifier.
  static String serviceOf(String bundle) => '$bundle.oidc_default_store';

  static String _serviceOfApp() => switch (bundleIdentifier()) {
    final bundle? => serviceOf(bundle),
    _ => throw const TokenFileException('The app has no bundle identifier.'),
  };

  @override
  Future<Map<String, String>> read({bool patient = false}) =>
      _run((items) => items.read());

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async {
    final (:values, :damaged, :elsewhere) = await _run(
      (items) => items.readPluginValues(prefix),
    );
    if (damaged > 0) {
      _logger.warning(
        'OidcDefaultStore: $damaged of the values that flutter_secure_storage '
        'has for this session are damaged for good. They count as missing.',
      );
    }
    if (elsewhere != _Elsewhere.nothing) {
      _logger.warning(
        'OidcDefaultStore: flutter_secure_storage has a token with the name of '
        'this session in the login keychain, which this app does not use. If '
        'an older version of the app set usesDataProtectionKeychain: false, '
        'pass macOsDataProtectionKeychain: false, or its users may have to '
        'sign in again.',
      );
    }
    if (elsewhere == _Elsewhere.newer && values.containsKey(_token(prefix))) {
      // The one that this app can read may be somebody else's by now.
      throw const TokenFileException(
        'The login keychain has a newer token with the same name.',
      );
    }
    return values;
  }

  /// Not for the other isolate, where nobody listens.
  static final _logger = Logger('Oidc.DefaultStore');

  static String _token(String prefix) =>
      '$prefix${OidcConstants_Store.currentToken}';

  @override
  Future<bool> removePluginValues(String prefix) =>
      _run((items) => items.removePluginValues(prefix));

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    final old = await _run(
      (items) => items.change(changes, unless, startOver: startOver),
    );
    if (old == _Old.lost) {
      _logger.warning(
        'OidcDefaultStore: the stored tokens are damaged for good and could '
        'not be kept aside, so they were deleted. Everybody who had a session '
        'in them has to sign in again.',
      );
    }
    return old == _Old.setAside;
  }

  Future<T> _run<T>(T Function(_Items items) job) async =>
      _inBackground(_job(job, _items, await _lockPath?.call()));

  // Static, so that nothing but its arguments is sent to the other isolate.
  static Future<T> Function() _job<T>(
    T Function(_Items items) job,
    _Items items,
    String? lockPath,
  ) => () async {
    try {
      return lockPath == null
          ? job(items)
          : await withFileLock(
              lockPath,
              const Duration(seconds: 10),
              () async => job(items),
            );
    } on KeychainException catch (e) {
      throw TokenFileException(
        e.status == KeychainException.missingEntitlement
            ? 'The app is not signed for the keychain (${e.status}). On macOS '
                  'that takes a team and Keychain Sharing, or else '
                  'macOsDataProtectionKeychain: false.'
            : 'The keychain answered with the error ${e.status}.',
      );
    }
  };
}

/// An item. One that is damaged has no data.
typedef _Found = ({Uint8List? data, Uint8List stamp});

typedef _SetAside = ({int number, Uint8List? data});

/// What a change did with the content before it.
enum _Old { used, setAside, lost }

/// The token in a keychain that isn't used, compared to the one that is. An
/// older one is [nothing].
enum _Elsewhere { nothing, sameAge, newer }

/// What the plugin has of a session, and how many of its values are damaged.
typedef _PluginValues = ({
  Map<String, String> values,
  int damaged,
  _Elsewhere elsewhere,
});

/// What the background isolate does.
final class _Items {
  const _Items(
    this._keychain,
    this._pluginKeychains,
    this._unusedKeychain,
    this._service,
  );

  final Keychain _keychain;
  final List<Keychain> _pluginKeychains;
  final Keychain? _unusedKeychain;
  final String Function() _service;

  /// Every failed attempt means that another change was stored, so this many in
  /// a row have another cause.
  static const _attempts = 100;

  /// How long to wait before another look at an item that seems to be damaged.
  static const _pause = Duration(milliseconds: 50);

  Map<String, String> read() {
    final service = _service();
    for (var i = 0; i < _attempts; i++) {
      final item = _tokens(service);
      if (_isDamaged(item)) {
        return _afterDamage;
      }
      final tokens = _decode(item);
      if (!tokens.containsKey(TokenFile.startedOver)) {
        return tokens;
      }
      final merged = withSetAside(tokens, _setAside(service).map(_tokensIn));
      // Another isolate deletes what was set aside after it has stored it here.
      final now = _read(_keychain, service, AppleTokenFile.account);
      if (listEquals(now?.stamp, item?.stamp)) {
        return merged;
      }
    }
    throw const TokenFileException('The keychain changes all the time.');
  }

  /// The item with the tokens, or `null` if there is none for certain.
  _Found? _tokens(String service) {
    final item = _read(_keychain, service, AppleTokenFile.account);
    if (item == null) {
      _checkEntitlement(service);
    }
    return item;
  }

  static bool _isDamaged(_Found? item) => item != null && item.data == null;

  /// What there is once a damaged item is set aside. Nothing that was set aside
  /// before it counts, because a session can have ended in there.
  static Map<String, String> get _afterDamage => withSetAside({}, [null]);

  /// The tokens in [item]. If it is missing, what was set aside counts as after
  /// starting over: the system deletes an item that is damaged, and the user can
  /// delete one, too.
  static Map<String, String> _decode(_Found? item) =>
      item == null ? {TokenFile.startedOver: ''} : decodeTokens(item.data!);

  /// [Keychain.read] for an item that can be damaged. In the login keychain, one
  /// that another program is replacing can look like that for a moment, so it
  /// takes several [looks].
  static _Found? _read(
    Keychain keychain,
    String service,
    String account, {
    int looks = 3,
  }) {
    for (var look = 1; ; look++) {
      try {
        return keychain.read(service, account);
      } on KeychainException catch (e) {
        if (!e.isDamaged) {
          rethrow;
        }
      }
      if (look == looks) {
        final entry = keychain.look(service, account);
        return entry == null ? null : (data: null, stamp: entry.stamp);
      }
      sleep(_pause);
    }
  }

  /// If the app isn't signed for the keychain, macOS 26 finds nothing instead of
  /// saying so. It only refuses a change, so this deletes something that never
  /// exists.
  void _checkEntitlement(String service) =>
      _keychain.delete(service, 'no item');

  _Old change(
    Map<String, String?> changes,
    String? unless, {
    required bool startOver,
  }) {
    final service = _service();
    var old = _Old.used;
    for (var i = 0; i < _attempts; i++) {
      final item = _tokens(service);
      final setAside = _setAside(service);
      final next = (setAside.firstOrNull?.number ?? 0) + 1;
      if (_isDamaged(item)) {
        if (changedTokens(_afterDamage, changes, unless: unless) == null) {
          return old;
        }
        // Also without [startOver]: a sign-out has to work, and [read] keeps the
        // store from moving older values here.
        old = _moveDamaged(service, _setAsideName(next), item!.stamp);
        continue;
      }
      Map<String, String> current;
      // What nobody needs any more once the change is stored.
      Iterable<_SetAside> done;
      var startedOver = false;
      try {
        current = _decode(item);
        if (current.containsKey(TokenFile.startedOver)) {
          current = withSetAside(current, setAside.map(_tokensIn));
        }
        // Without the mark, the item has all of it, perhaps since an earlier
        // change that could not delete it.
        done = current.containsKey(TokenFile.startedOver)
            ? [
                ...setAside.takeWhile((older) => _tokensIn(older) != null),
                ...setAside.skip(3),
              ]
            : setAside;
      } on TokenFileException {
        if (!startOver) {
          rethrow;
        }
        // The app can have stopped after this step the last time. The same
        // content further back is another one: what came in between must not
        // count as newer.
        final content = (data: item!.data!, stamp: item.stamp);
        final isKept = listEquals(setAside.firstOrNull?.data, content.data);
        if (!isKept && !_keychain.add(service, _setAsideName(next), content)) {
          continue;
        }
        current = withSetAside({}, [null]);
        done = setAside.skip(isKept ? 3 : 2);
        startedOver = true;
      }
      final changed = changedTokens(current, changes, unless: unless);
      if (changed == null && !startedOver) {
        return old;
      }
      if (_put(service, encodeTokens(changed ?? current), item)) {
        try {
          for (final (:number, data: _) in done) {
            _keychain.delete(service, _setAsideName(number));
          }
        } on KeychainException {
          // The change is stored, and the next one tries again.
        }
        return startedOver ? _Old.setAside : old;
      }
    }
    throw const TokenFileException('The keychain did not take the change.');
  }

  /// Sets the damaged item with the tokens aside as [name]. It only gets that
  /// name, because nobody can copy what is in it.
  ///
  /// If the keychain can't do that, an empty item is set aside, so that nothing
  /// older counts, and the damaged one is deleted. It isn't updated: the login
  /// keychain copies the access rules then, and they can be what is damaged.
  _Old _moveDamaged(String service, String name, Uint8List stamp) {
    const account = AppleTokenFile.account;
    try {
      if (_keychain.rename(service, account, name, stamp: stamp)) {
        return _Old.setAside;
      }
    } on KeychainException {
      // An error that can pass comes again below.
    }
    if (listEquals(_keychain.look(service, account)?.stamp, stamp)) {
      _keychain
        ..add(service, name, (data: Uint8List(0), stamp: stamp))
        ..delete(service, account);
    }
    // Another isolate can have been faster, and the login keychain can have made
    // the empty item itself.
    return switch (_read(_keychain, service, name, looks: 1)) {
      null => _Old.used,
      (:final data?, stamp: _) when data.isEmpty => _Old.lost,
      _ => _Old.setAside,
    };
  }

  /// Stores [data] if the item with the tokens is still what [before] says.
  bool _put(String service, Uint8List data, _Found? before) {
    const account = AppleTokenFile.account;
    final random = Random.secure();
    final item = (
      data: data,
      stamp: Uint8List.fromList([
        for (var i = 0; i < 16; i++) random.nextInt(256),
      ]),
    );
    return before == null
        ? _keychain.add(service, account, item)
        : _keychain.replace(service, account, item, stamp: before.stamp);
  }

  /// What [change] has set aside, the newest first.
  List<_SetAside> _setAside(String service) {
    const start = AppleTokenFile.setAsideAccount;
    final numbers = [
      for (final name in _keychain.accounts(service))
        if (name.startsWith(start)) ?int.tryParse(name.substring(start.length)),
    ]..sort((a, b) => b - a);
    return [
      for (final number in numbers)
        // Nobody replaces these, so one look is enough. A damaged one would make
        // every read slow.
        if (_read(_keychain, service, _setAsideName(number), looks: 1)
            case final item?)
          (number: number, data: item.data),
    ];
  }

  static String _setAsideName(int number) =>
      '${AppleTokenFile.setAsideAccount}$number';

  static Map<String, String>? _tokensIn(_SetAside older) {
    try {
      return older.data == null ? null : decodeTokens(older.data!);
    } on TokenFileException {
      return null;
    }
  }

  /// With `usesDataProtectionKeychain: false`, version 10.0.0 of the plugin used
  /// the data protection keychain all the same, 10.1.0 to 10.2.0 the login
  /// keychain, and later ones both: they read the data protection one first, and
  /// add new values to the other one. So the two can hold one session together,
  /// or one each. Then only the newer one counts, or its token could get the
  /// user info of somebody else.
  ///
  /// A damaged token is an error in both, until a sign-in or sign-out ends the
  /// session: an older token, here or in plaintext, can be somebody else's.
  _PluginValues readPluginValues(String prefix) {
    const damagedToken = TokenFileException(
      'The token that flutter_secure_storage has for this session is damaged '
      'for good.',
    );
    final mark = '$_damagedToken$prefix';
    // This also notices a missing entitlement.
    if (read().containsKey(mark)) {
      throw damagedToken;
    }
    final token = AppleTokenFile._token(prefix);
    var values = <String, String>{};
    var damaged = 0;
    for (final keychain in _pluginKeychains) {
      final (others, damagedOnes) = _pluginValues(keychain, prefix, token);
      if (damagedOnes.contains(token)) {
        const service = AppleTokenFile.pluginService;
        if (_read(keychain, service, token, looks: 1) == null) {
          change({mark: ''}, importMark(prefix), startOver: false);
        }
        throw damagedToken;
      }
      damaged += damagedOnes.length;
      final first = values[token];
      final other = others[token];
      if (first == null || other == null || first == other) {
        values = {...others, ...values};
      } else if (isNewerToken(other, first) ?? false) {
        values = others;
      }
    }
    return (values: values, damaged: damaged, elsewhere: _elsewhere(token));
  }

  /// The mark of a session whose token in the plugin was damaged and is gone. The
  /// data protection keychain deletes a damaged item soon after a read, and
  /// without the mark the next read would take an older token.
  static const _damagedToken = 'damaged token: ';

  /// The [token] that the plugin has in the keychain that isn't used. It can be
  /// another app's, which can use the same names. Without both dates nobody
  /// knows, so it doesn't count as newer.
  _Elsewhere _elsewhere(String token) {
    const service = AppleTokenFile.pluginService;
    try {
      final other = _unusedKeychain?.look(service, token);
      if (other == null) {
        return _Elsewhere.nothing;
      }
      final own = _pluginKeychains.last.look(service, token);
      if (own == null) {
        return _Elsewhere.newer;
      }
      final (there, here) = (other.changed, own.changed);
      if (there == null ||
          here == null ||
          (there - here).abs() <= _sameChange) {
        return _Elsewhere.sameAge;
      }
      return there > here ? _Elsewhere.newer : _Elsewhere.nothing;
    } on KeychainException {
      return _Elsewhere.nothing;
    }
  }

  /// With `usesDataProtectionKeychain: false`, one call of the plugin can change
  /// both keychains, one after the other. These seconds are far more than that
  /// takes, so less counts as the same age.
  static const _sameChange = 60;

  /// What the plugin has in [keychain], and the names of what is damaged. An item
  /// that isn't found although it is listed takes another look: an older copy of
  /// the app can be writing it, or it is damaged, and the data protection
  /// keychain is deleting it. The [token] counts as damaged if that takes long.
  (Map<String, String> values, Set<String> damaged) _pluginValues(
    Keychain keychain,
    String prefix,
    String token,
  ) {
    final listed = <String>{};
    for (var looks = 1; ; looks++) {
      final values = <String, String>{};
      final missing = <String>{};
      for (final name in _pluginNames(keychain, prefix)) {
        listed.add(name);
        final item = _read(keychain, AppleTokenFile.pluginService, name);
        if (item == null) {
          missing.add(name);
        }
        try {
          if (item?.data case final data?) {
            values[name] = utf8.decode(data);
          }
        } on FormatException {
          // Nothing that the plugin could read either.
        }
      }
      if (missing.isEmpty || (looks == 3 && missing.contains(token))) {
        return (values, listed.difference(values.keys.toSet()));
      }
      if (looks == 3) {
        throw const TokenFileException('Another program changes the keychain.');
      }
      sleep(_pause);
    }
  }

  bool removePluginValues(String prefix) {
    var isClean = true;
    for (final keychain in _pluginKeychains) {
      for (final name in _pluginNames(keychain, prefix)) {
        try {
          keychain.delete(AppleTokenFile.pluginService, name);
          isClean = false;
        } on KeychainException catch (e) {
          // Another app that uses the plugin and the same names. There is
          // nothing for this app to delete then, now or later.
          if (e.status != KeychainException.invalidOwner) {
            rethrow;
          }
        }
      }
    }
    return isClean;
  }

  /// The names in [keychain] that belong to [prefix], whatever the access level
  /// and the access control of the items.
  List<String> _pluginNames(Keychain keychain, String prefix) {
    try {
      return [
        for (final name in keychain.accounts(AppleTokenFile.pluginService))
          if (isNameOf(prefix, name)) name,
      ];
    } on KeychainException catch (e) {
      if (e.status == KeychainException.missingEntitlement &&
          keychain != _pluginKeychains.last) {
        // Not the one that the app chose, and it can't have stored anything
        // there.
        return [];
      }
      rethrow;
    }
  }
}
