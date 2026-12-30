import 'dart:async';

import 'package:oidc_default_store/src/memory_token_file.dart' as lib;
import 'package:oidc_default_store/src/token_file.dart';

/// A [TokenFile] in memory, and what can go wrong with a real one.
class MemoryTokenFile extends lib.MemoryTokenFile {
  MemoryTokenFile({
    Map<String, String>? pluginValues,
    this.keepsPluginValues = false,
  }) : pluginValues = pluginValues ?? {};

  static const locked = TokenFileException('locked');
  static const damaged = TokenFileException('damaged', unreadable: true);

  /// What an earlier version stored with `flutter_secure_storage`.
  final Map<String, String> pluginValues;

  /// Whether [removePluginValues] does nothing.
  bool keepsPluginValues;

  /// Why [values] can't be read or changed. A change that starts over ends it
  /// if it is [damaged].
  TokenFileException? trouble;

  /// The contents that a change has set aside, the newest first.
  List<Map<String, String>> setAside = [];

  /// Whether [setAside] can be read again.
  bool canReadSetAside = false;

  /// Why [pluginValues] can't be read. If it is [damaged], they count as missing
  /// and can be removed.
  TokenFileException? pluginTrouble;

  /// The names in [pluginValues] whose values are damaged for good.
  Set<String> damagedPluginNames = {};

  /// Why [pluginValues] can't be removed.
  TokenFileException? pluginRemovalTrouble;

  /// How often [removePluginValues] and [readPluginValues] were called.
  int removals = 0;
  int pluginReads = 0;

  /// Runs at the start of every call.
  FutureOr<void> Function()? beforeCall;

  /// Has to make every change. It can throw before or after that.
  void Function(void Function() change)? onChange;

  /// How often [change] was allowed to start over.
  int mayStartOver = 0;

  /// The tokens in [values]. The names of the marks have a space.
  Map<String, String> get tokens => {
    for (final MapEntry(:key, :value) in values.entries)
      if (!key.contains(' ')) key: value,
  };

  void _change(void Function() change) =>
      onChange == null ? change() : onChange!(change);

  Map<String, String> _merged() => withSetAside(values, [
    for (final older in setAside)
      if (canReadSetAside) older else null,
  ]);

  @override
  Future<Map<String, String>> read({bool patient = false}) async {
    await beforeCall?.call();
    return trouble == null ? _merged() : throw trouble!;
  }

  @override
  Future<Map<String, String>> readPluginValues(String prefix) async {
    pluginReads++;
    await beforeCall?.call();
    if (pluginTrouble case final trouble?) {
      return trouble.unreadable ? {} : throw trouble;
    }
    if (damagedPluginNames.contains('${prefix}currentToken')) {
      throw const TokenFileException('damaged token');
    }
    return {
      for (final MapEntry(:key, :value) in pluginValues.entries)
        if (isNameOf(prefix, key) && !damagedPluginNames.contains(key))
          key: value,
    };
  }

  @override
  Future<bool> removePluginValues(String prefix) async {
    removals++;
    if (keepsPluginValues) {
      return false;
    }
    await beforeCall?.call();
    if (pluginTrouble case final trouble? when !trouble.unreadable) {
      throw trouble;
    }
    final names = [
      for (final name in pluginValues.keys)
        if (isNameOf(prefix, name)) name,
    ];
    for (final name in names) {
      if (pluginRemovalTrouble case final trouble?) {
        throw trouble;
      }
      _change(() => pluginValues.remove(name));
    }
    return names.isEmpty;
  }

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    await beforeCall?.call();
    if (startOver) {
      mayStartOver++;
    }
    final startsOver = startOver && (trouble?.unreadable ?? false);
    if (trouble != null && !startsOver) {
      throw trouble!;
    }
    final current = startsOver ? withSetAside({}, [null]) : _merged();
    final changed = changedTokens(current, changes, unless: unless);
    if (changed != null || startsOver) {
      _change(() {
        if (startsOver) {
          setAside = [values, ...setAside.take(2)];
          canReadSetAside = false;
          trouble = null;
        } else if (canReadSetAside) {
          setAside = [];
        }
        values = changed ?? current;
      });
    }
    return startsOver;
  }
}
