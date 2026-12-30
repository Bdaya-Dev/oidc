// The tests of apple_token_file_test.dart. The real keychains are tested in the
// example of package:oidc, integration_test/shared_apple_keychain.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/apple_keychain.dart';
import 'package:oidc_default_store/src/apple_token_file.dart';
import 'package:oidc_default_store/src/file_lock.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _service = 'app.oidc_default_store';
const _tokens = '$_service/${AppleTokenFile.account}';
const _aside = '$_service/${AppleTokenFile.setAsideAccount}';
const _plugin = AppleTokenFile.pluginService;

String _serviceForTests() => _service;

/// A token as the store finds its date.
String _createdOn(int day) => jsonEncode({
  OidcConstants_Store.expiresInReferenceDate: DateTime.utc(
    2026,
    1,
    day,
  ).toIso8601String(),
});

/// A keychain in memory.
final class _FakeKeychain implements Keychain {
  final Map<String, KeychainItem> items = {};

  /// What a method answers instead, by its name and that of the item.
  final Map<(String method, String name), int> answers = {};

  /// Runs once, right before the next change.
  void Function()? beforeChange;

  /// Runs once, right after the next listing of the service.
  final Map<String, void Function()> afterListing = {};

  /// When items were changed, by their name. The others have no date.
  final Map<String, double> changed = {};

  /// Damaged items of the data protection keychain. It lists them, but doesn't
  /// find them, and deletes them then.
  final Set<String> damaged = {};

  void _call(String method, String name) {
    if (answers[(method, name)] case final status?) {
      throw KeychainException(status);
    }
  }

  void store(String name, String data) =>
      items[name] = (data: utf8.encode(data), stamp: Uint8List(1));

  String? operator [](String name) => switch (items[name]) {
    final item? => utf8.decode(item.data),
    _ => null,
  };

  @override
  List<String> accounts(String service) {
    _call('accounts', service);
    final names = [
      for (final name in items.keys)
        if (name.startsWith('$service/')) name.substring(service.length + 1),
    ];
    afterListing.remove(service)?.call();
    return names;
  }

  @override
  KeychainEntry? look(String service, String account) {
    final name = '$service/$account';
    _call('look', name);
    return switch (items[name]) {
      final item? => (stamp: item.stamp, changed: changed[name]),
      _ => null,
    };
  }

  @override
  KeychainItem? read(String service, String account) {
    final name = '$service/$account';
    _call('read', name);
    if (damaged.remove(name)) {
      items.remove(name);
    }
    return items[name];
  }

  void _runBeforeChange() {
    final run = beforeChange;
    beforeChange = null;
    run?.call();
  }

  @override
  bool add(String service, String account, KeychainItem item) {
    final name = '$service/$account';
    _call('add', name);
    _runBeforeChange();
    if (items.containsKey(name)) {
      return false;
    }
    items[name] = item;
    return true;
  }

  @override
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  }) {
    final name = '$service/$account';
    _call('replace', name);
    _runBeforeChange();
    if (!_isSame(items[name]?.stamp, stamp)) {
      return false;
    }
    items[name] = item;
    return true;
  }

  static bool _isSame(Uint8List? a, Uint8List b) =>
      a != null && base64Encode(a) == base64Encode(b);

  @override
  bool rename(
    String service,
    String account,
    String newAccount, {
    required Uint8List stamp,
  }) {
    final name = '$service/$account';
    final newName = '$service/$newAccount';
    _call('rename', name);
    _runBeforeChange();
    if (!_isSame(items[name]?.stamp, stamp) || items.containsKey(newName)) {
      return false;
    }
    items[newName] = items.remove(name)!;
    if (_removeDamage(name) case final status?) {
      answers[('read', newName)] = status;
    }
    return true;
  }

  @override
  void delete(String service, String account) {
    final name = '$service/$account';
    _call('delete', name);
    items.remove(name);
    _removeDamage(name);
  }

  /// The error of the damaged item [name], which goes with the item.
  int? _removeDamage(String name) =>
      KeychainException(answers[('read', name)] ?? 0).isDamaged
      ? answers.remove(('read', name))
      : null;
}

Matcher _throwsFailure({required bool unreadable, Object text = anything}) =>
    throwsA(
      isA<TokenFileException>()
          .having((e) => e.unreadable, 'unreadable', unreadable)
          .having((e) => '$e', 'text', text),
    );

void main() {
  late _FakeKeychain keychain;
  late AppleTokenFile file;

  AppleTokenFile open({
    Keychain? tokens,
    List<Keychain>? pluginKeychains,
    Keychain? unusedKeychain,
    Future<String> Function()? lockPath,
  }) => AppleTokenFile(
    tokens ?? keychain,
    pluginKeychains: pluginKeychains ?? [keychain],
    unusedKeychain: unusedKeychain,
    lockPath: lockPath,
    service: () => _service,
    // The fake is in this isolate.
    inBackground: <T>(job) => job(),
  );

  setUp(() {
    keychain = _FakeKeychain();
    file = open();
  });

  group('the tokens', () {
    test('are empty only if there is no item', () async {
      expect(await file.read(), isEmpty);
      await file.change({'a': '1', 'b': 'ä'});
      expect(await file.read(), {'a': '1', 'b': 'ä'});
      expect(await open().read(), {'a': '1', 'b': 'ä'});
      await file.change({'a': null, 'b': null});
      expect(await file.read(), isEmpty);
    });

    // Locked before the first unlock, no keychain daemon, a write that failed,
    // no entitlement, refused by the user, no access to a login keychain that is
    // locked or to an item of another build, an item that is being replaced.
    for (final status in [
      -25308,
      -25291,
      -25315,
      -25320,
      -34018,
      -128,
      -25293,
      -67701,
    ]) {
      test('stay as they are after the error $status', () async {
        await file.change({'a': '1'});
        final before = keychain.items[_tokens];

        keychain.answers[('read', _tokens)] = status;
        await expectLater(
          file.read(),
          _throwsFailure(unreadable: false, text: contains('$status')),
        );
        await expectLater(
          file.change({'a': '2'}, startOver: true),
          _throwsFailure(unreadable: false),
        );
        keychain.answers.clear();
        expect(keychain.items, {_tokens: before});

        keychain.answers[('replace', _tokens)] = status;
        await expectLater(
          file.change({'a': '2'}, startOver: true),
          _throwsFailure(unreadable: false),
        );
        expect(keychain.items, {_tokens: before});
      });
    }

    test('without an entitlement name the parameter for macOS', () async {
      keychain.answers[('read', _tokens)] =
          KeychainException.missingEntitlement;
      await expectLater(
        file.read(),
        _throwsFailure(
          unreadable: false,
          text: contains('macOsDataProtectionKeychain: false'),
        ),
      );
    });

    test(
      'are not taken for empty if macOS finds nothing because the app has no '
      'entitlement',
      () async {
        final unsigned = open(tokens: _Unsigned());
        await expectLater(
          unsigned.read(),
          _throwsFailure(
            unreadable: false,
            text: contains('macOsDataProtectionKeychain: false'),
          ),
        );
        await expectLater(
          unsigned.change({'a': null}),
          _throwsFailure(unreadable: false),
        );
        await expectLater(
          open(
            tokens: _Unsigned(),
            pluginKeychains: [_Unsigned()],
          ).readPluginValues('oidc.'),
          _throwsFailure(unreadable: false),
        );
      },
    );

    test('get a new stamp with every change', () async {
      await file.change({'a': '1'});
      final first = keychain.items[_tokens]!.stamp;
      await file.change({'a': '2'});
      expect(first, hasLength(16));
      expect(keychain.items[_tokens]!.stamp, isNot(first));
    });

    test('are not written for a change without an effect', () async {
      await file.change({'a': '1'});
      final before = keychain.items[_tokens];
      await file.change({'a': '1', 'b': null});
      await file.change({'b': '2'}, unless: 'a');
      expect(keychain.items, {_tokens: before});
    });
  });

  group('a change that another isolate gets in front of', () {
    /// What the other isolate does right before the item is changed.
    void otherChanges(Map<String, String> tokens) =>
        keychain.beforeChange = () => keychain.items[_tokens] = (
          data: encodeTokens(tokens),
          stamp: Uint8List(2),
        );

    test('keeps what that one stored, with and without an item '
        'before', () async {
      otherChanges({'b': '2'});
      await file.change({'a': '1'});
      expect(await file.read(), {'a': '1', 'b': '2'});

      otherChanges({'a': '1', 'b': '3'});
      await file.change({'a': '4'});
      expect(await file.read(), {'a': '4', 'b': '3'});
    });

    test('does nothing if that one stored the value of `unless`', () async {
      otherChanges({'mark': ''});
      await file.change({'a': '1', 'mark': ''}, unless: 'mark');
      expect(await file.read(), {'mark': ''});
    });

    test('stores its tokens if that one deleted the item', () async {
      await file.change({'a': '1'});
      keychain.beforeChange = keychain.items.clear;
      await file.change({'b': '2'});
      expect(await file.read(), {'b': '2'});
    });

    test('fails if that never ends', () async {
      await file.change({'a': '1'});
      await expectLater(
        open(tokens: _NeverReplaces(keychain)).change({'a': '2'}),
        _throwsFailure(unreadable: false),
      );
      expect(await file.read(), {'a': '1'});
    });
  });

  group('content that is not a list of tokens', () {
    setUp(() => keychain.store(_tokens, 'x'));

    test('is an error that does not pass, and stays', () async {
      await expectLater(file.read(), _throwsFailure(unreadable: true));
      await expectLater(
        file.change({'a': '1'}),
        _throwsFailure(unreadable: true),
      );
      expect(keychain.items.keys, [_tokens]);
      expect(keychain[_tokens], 'x');
    });

    /// What was set aside, by its number.
    Map<String, String> aside() => {
      for (final name in keychain.items.keys)
        if (name.startsWith(_aside))
          name.substring(_aside.length): keychain[name]!,
    };

    test('is set aside when the store starts over, at most three '
        'times', () async {
      expect(await file.change({'a': '1'}, startOver: true), isTrue);
      expect(await file.read(), {'a': '1', TokenFile.startedOver: ''});
      expect(aside(), {'1': 'x'});
      expect(await file.change({'a': '2'}, startOver: true), isFalse);
      expect(aside(), {'1': 'x'});

      for (final content in ['y', 'z', '?']) {
        keychain.store(_tokens, content);
        final startedOver = await file.change({'a': '1'}, startOver: true);
        expect(startedOver, isTrue);
      }
      expect(aside(), {'2': 'y', '3': 'z', '4': '?'});
      expect(await file.read(), {'a': '1', TokenFile.startedOver: ''});
    });

    test('is not replaced before it is set aside', () async {
      keychain.answers[('add', '${_aside}1')] = -25308;
      await expectLater(
        file.change({'a': '1'}, startOver: true),
        _throwsFailure(unreadable: false),
      );
      expect(keychain[_tokens], 'x');
    });

    test('is set aside once if the app stopped before it was '
        'replaced', () async {
      keychain
        ..store('${_aside}1', 'v')
        ..store('${_aside}2', 'w')
        ..answers[('replace', _tokens)] = -25308;
      await expectLater(
        file.change({'a': '1'}, startOver: true),
        _throwsFailure(unreadable: false),
      );
      keychain.answers.clear();
      expect(await file.change({'a': '1'}, startOver: true), isTrue);
      expect(aside(), {'1': 'v', '2': 'w', '3': 'x'});
    });

    test('is set aside too if it is empty or half of a list, because a session '
        'can have ended in there', () async {
      final older = jsonEncode({'b.x': 'older', importMark('b.'): ''});
      for (final content in ['', '{"a":"1"']) {
        keychain.items.clear();
        keychain
          // The same content was set aside before, but something newer came
          // after that.
          ..store('${_aside}1', content)
          ..store('${_aside}2', older)
          ..store(_tokens, content);
        await expectLater(file.read(), _throwsFailure(unreadable: true));
        expect(await file.change({'a': '1'}, startOver: true), isTrue);
        expect(aside(), {'1': content, '2': older, '3': content});
        expect(await file.read(), {'a': '1', TokenFile.startedOver: ''});
      }
    });

    test('is set aside once if another isolate does it too', () async {
      keychain.beforeChange = () => keychain
        ..store('${_aside}1', 'x')
        ..items[_tokens] = (
          data: encodeTokens({'b': '2', TokenFile.startedOver: ''}),
          stamp: Uint8List(2),
        );
      expect(await file.change({'a': '1'}, startOver: true), isFalse);
      expect(await file.read(), {
        'a': '1',
        'b': '2',
        TokenFile.startedOver: '',
      });
      expect(aside(), {'1': 'x'});
    });

    group('because the item is damaged', () {
      setUp(() => keychain.answers[('read', _tokens)] = -25304);

      // It fails its integrity check in the login keychain, a cryptographic
      // failure there, damage in the other keychain.
      for (final status in [-25304, -67808, -26275]) {
        test('is set aside by the next change after the error '
            '$status', () async {
          keychain
            ..store(_tokens, '{"a":"1","b":"2"}')
            ..answers[('read', _tokens)] = status;
          final before = {...keychain.items};
          expect(await file.read(), {TokenFile.startedOver: ''});
          expect(await file.change({'a': null}), isFalse);
          expect(keychain.items, before);

          expect(await file.change({'c': '3'}), isTrue);
          expect(await file.read(), {'c': '3', TokenFile.startedOver: ''});
          expect(aside(), {'1': '{"a":"1","b":"2"}'});

          // With another name it passes the check again.
          keychain.answers.clear();
          expect(await file.read(), {'a': '1', 'b': '2', 'c': '3'});
        });
      }

      test('is set aside at most three times', () async {
        for (final content in ['1', '2', '3', '4', '5']) {
          keychain
            ..store(_tokens, content)
            ..answers[('read', _tokens)] = -25304;
          expect(await file.change({'a': content}), isTrue);
          await file.change({'b': content});
        }
        expect(aside(), {'3': '3', '4': '4', '5': '5'});
      });

      test('is deleted if it cannot get another name, and the log says so, '
          'but nothing older counts then', () async {
        final log = <LogRecord>[];
        final records = Logger.root.onRecord.listen(log.add);
        addTearDown(records.cancel);
        for (final status in [-25293, null]) {
          log.clear();
          keychain.items.clear();
          keychain
            ..store('${_aside}1', '{"b":"2"}')
            ..store(_tokens, 'x')
            ..answers[('read', _tokens)] = -25304;
          if (status != null) {
            keychain.answers[('rename', _tokens)] = status;
          } else {
            keychain.answers.remove(('rename', _tokens));
          }
          final tokens = status == null ? _NeverRenames(keychain) : keychain;
          expect(await open(tokens: tokens).change({'a': '1'}), isFalse);
          expect(await file.read(), {'a': '1', TokenFile.startedOver: ''});
          expect(aside(), {'1': '{"b":"2"}', '2': ''});
          expect(log.single.level, Level.WARNING);
          expect(log.single.message, contains('sign in again'));
        }
      });

      test('is not called lost if another isolate gave it the new name '
          'first', () async {
        final log = <LogRecord>[];
        final records = Logger.root.onRecord.listen(log.add);
        addTearDown(records.cancel);
        keychain.beforeChange = () => keychain.rename(
          _service,
          AppleTokenFile.account,
          '${AppleTokenFile.setAsideAccount}1',
          stamp: keychain.items[_tokens]!.stamp,
        );
        expect(await file.change({'a': '1'}), isTrue);
        expect(await file.read(), {'a': '1', TokenFile.startedOver: ''});
        expect(aside(), {'1': 'x'});
        expect(log, isEmpty);
      });

      test('is not called lost if another isolate has replaced it '
          'since', () async {
        final log = <LogRecord>[];
        final records = Logger.root.onRecord.listen(log.add);
        addTearDown(records.cancel);
        keychain.beforeChange = () => keychain
          ..answers.clear()
          ..items[_tokens] = (
            data: encodeTokens({'b': '2'}),
            stamp: Uint8List(2),
          );
        expect(await file.change({'a': '1'}), isFalse);
        expect(await file.read(), {'a': '1', 'b': '2'});
        expect(aside(), isEmpty);
        expect(log, isEmpty);
      });

      test('stays if the keychain refuses everything', () async {
        final before = {...keychain.items};
        keychain
          ..answers[('rename', _tokens)] = -25293
          ..answers[('add', '${_aside}1')] = -25293;
        await expectLater(
          file.change({'a': '1'}, startOver: true),
          _throwsFailure(unreadable: false, text: contains('-25293')),
        );
        expect(keychain.items, before);
      });

      test('is not what an item counts as that another program is replacing '
          'for a moment', () async {
        final sometimes = _DamagedForAMoment(keychain..answers.clear());
        keychain.store(_tokens, '{"a":"1"}');
        expect(await open(tokens: sometimes).read(), {'a': '1'});
      });
    });

    group('and was set aside', () {
      setUp(() => file.change({'a': '1'}, startOver: true));

      test('comes back too if the item is gone, and is not deleted '
          'unread', () async {
        keychain.items.clear();
        keychain
          ..store('${_aside}1', '{"b":"2"}')
          ..store('${_aside}2', '{"c":"3"}');
        expect(await file.read(), {'b': '2', 'c': '3'});
        await file.change({'d': '4'});
        expect(await file.read(), {'b': '2', 'c': '3', 'd': '4'});
        expect(aside(), isEmpty);

        keychain.items.clear();
        keychain
          ..store('${_aside}1', '{"b":"2"}')
          ..store('${_aside}2', 'x');
        expect(await file.read(), {TokenFile.startedOver: ''});
        await file.change({'d': '4'});
        expect(await file.read(), {'d': '4', TokenFile.startedOver: ''});
        expect(aside(), hasLength(2));
      });

      test('does not stop a sign-in if it is damaged', () async {
        keychain.answers[('read', '${_aside}1')] = -25304;
        await file.change({'a': '2'}, startOver: true);
        expect(await file.read(), {'a': '2', TokenFile.startedOver: ''});
        expect(aside(), hasLength(1));
      });

      test('comes back once it can be read, and goes with the next '
          'change', () async {
        Map<String, String> session(String value) => {
          'b.x': value,
          importMark('b.'): '',
        };
        // By number: by letter, 9 would come after 10.
        keychain
          ..store('${_aside}1', '{"c":"3"}')
          ..store('${_aside}9', jsonEncode(session('older')))
          ..store('${_aside}10', jsonEncode(session('newer')));
        final all = {'a': '1', ...session('newer'), 'c': '3'};
        expect(await file.read(), all);
        expect(aside(), hasLength(3));

        await file.change({'d': '4'});
        expect(aside(), isEmpty);
        expect(await file.read(), {...all, 'd': '4'});
      });

      test('stays, with all that is older, while it cannot be read', () async {
        keychain
          ..store('${_aside}1', '{"b":"oldest"}')
          ..store('${_aside}2', 'x')
          ..store('${_aside}3', '{"c":"3"}');
        for (var run = 0; run < 2; run++) {
          expect(await file.read(), {
            'a': '1',
            'c': '3',
            TokenFile.startedOver: '',
          });
          await file.change({'d': '4'});
          await file.change({'d': null});
        }
        expect(aside().keys, ['1', '2']);
      });

      test('goes with a later change if it could not be deleted, and does not '
          'count until then', () async {
        keychain
          ..store('${_aside}1', '{"b":"2"}')
          ..answers[('delete', '${_aside}1')] = -25308;
        expect(await file.change({'c': '3'}), isFalse);
        await file.change({'b': null});
        expect(await file.read(), {'a': '1', 'c': '3'});
        expect(aside(), hasLength(1));

        keychain.answers.clear();
        await file.change({'d': '4'});
        expect(aside(), isEmpty);
        expect(await file.read(), {'a': '1', 'c': '3', 'd': '4'});
      });

      test('is not missed by a read while another isolate moves it back', () {
        keychain
          ..store('${_aside}1', '{"b":"2"}')
          ..afterListing[_service] = () {
            keychain.items
              ..remove('${_aside}1')
              ..[_tokens] = (
                data: encodeTokens({'a': '1', 'b': '2'}),
                stamp: Uint8List(2),
              );
          };
        expect(file.read(), completion({'a': '1', 'b': '2'}));
      });
    });
  });

  group("the plugin's values", () {
    setUp(() {
      keychain
        ..store('$_plugin/oidc.a', '1')
        ..store('$_plugin/oidc.b', 'ä')
        ..store('$_plugin/other', '3')
        ..store('other service/oidc.a', '4');
    });

    test('are not those of a manager whose id has the name of the '
        'namespace', () async {
      const other = '$_plugin/oidc.x.secureTokens.a';
      keychain.store(other, '5');
      expect(await file.readPluginValues('oidc.'), hasLength(2));
      await file.removePluginValues('oidc.');
      expect(keychain.items, contains(other));
    });

    test('are those with the prefix, and stay', () async {
      final before = {...keychain.items};
      expect(await file.readPluginValues('oidc.'), {
        'oidc.a': '1',
        'oidc.b': 'ä',
      });
      expect(keychain.items, before);
    });

    test('leave out one that is damaged for good, and the log says '
        'so', () async {
      const damaged = '$_plugin/oidc.a';
      final log = <LogRecord>[];
      final records = Logger.root.onRecord.listen(log.add);
      addTearDown(records.cancel);
      for (final damage in <void Function()>[
        // No text, which the plugin could not read either.
        () => keychain.items[damaged] = (
          data: Uint8List.fromList([0xff]),
          stamp: Uint8List(0),
        ),
        () => keychain.answers[('read', damaged)] = -25304,
        () => keychain.answers[('read', damaged)] = -67808,
        () => keychain.answers[('read', damaged)] = -26275,
        () => keychain.damaged.add(damaged),
      ]) {
        log.clear();
        keychain
          ..answers.clear()
          ..store(damaged, '1');
        expect(await file.readPluginValues('oidc.'), hasLength(2));
        expect(log, isEmpty);

        damage();
        expect(await file.readPluginValues('oidc.'), {'oidc.b': 'ä'});
        expect(log.single.level, Level.WARNING);
        expect(log.single.message, contains('1 of the values'));
      }
    });

    test('are an error if one of them is, or is gone since it was '
        'listed', () async {
      for (final status in [-25308, -25293, -128]) {
        keychain.answers[('read', '$_plugin/oidc.b')] = status;
        await expectLater(
          file.readPluginValues('oidc.'),
          _throwsFailure(unreadable: false, text: contains('$status')),
        );
      }
      keychain.answers.clear();
      await expectLater(
        open(
          pluginKeychains: [_NeverReads(keychain)],
        ).readPluginValues('oidc.'),
        _throwsFailure(unreadable: false),
      );
    });

    test('are removed with the prefix only, until there are none', () async {
      expect(await file.removePluginValues('oidc.'), isFalse);
      expect(keychain.items.keys, ['$_plugin/other', 'other service/oidc.a']);
      expect(await file.removePluginValues('oidc.'), isTrue);
    });

    test('are not removed quietly if the keychain refuses', () async {
      keychain.answers[('delete', '$_plugin/oidc.b')] = -25308;
      await expectLater(
        file.removePluginValues('oidc.'),
        _throwsFailure(unreadable: false),
      );
    });

    test('of another app do not stop the removal, and are nothing to '
        'remove', () async {
      keychain.answers[('delete', '$_plugin/oidc.a')] =
          KeychainException.invalidOwner;
      expect(await file.removePluginValues('oidc.'), isFalse);
      expect(keychain.items, contains('$_plugin/oidc.a'));
      expect(keychain.items, isNot(contains('$_plugin/oidc.b')));
      expect(await file.removePluginValues('oidc.'), isTrue);
    });

    group('in the login keychain, if the app does not use that', () {
      const token = '$_plugin/oidc.${OidcConstants_Store.currentToken}';
      late _FakeKeychain unused;
      late List<LogRecord> log;

      setUp(() {
        keychain.items.clear();
        unused = _FakeKeychain()
          ..store(token, 'x')
          // It would ask the user.
          ..answers[('read', token)] = -128;
        file = open(unusedKeychain: unused);
        log = [];
        final records = Logger.root.onRecord.listen(log.add);
        addTearDown(records.cancel);
      });

      test('are not read, but the log names the parameter', () async {
        expect(await file.readPluginValues('oidc.'), isEmpty);
        expect(log.single.level, Level.WARNING);
        expect(
          log.single.message,
          contains('macOsDataProtectionKeychain: false'),
        );
        await file.removePluginValues('oidc.');
        expect(unused.items, contains(token));
      });

      test('are an error if the token there is newer, because the older one '
          'can be of another user', () async {
        keychain
          ..store(token, 'older')
          ..changed[token] = 1000;
        unused.changed[token] = 1061;
        await expectLater(
          file.readPluginValues('oidc.'),
          _throwsFailure(unreadable: false, text: contains('newer')),
        );
        expect(
          log.single.message,
          contains('macOsDataProtectionKeychain: false'),
        );
        expect(keychain[token], 'older');
      });

      test('are not mentioned if the token there is older', () async {
        keychain
          ..store(token, 'newer')
          ..changed[token] = 1061;
        unused.changed[token] = 1000;
        expect(await file.readPluginValues('oidc.'), hasLength(1));
        expect(log, isEmpty);
      });

      test('do not count if the token there is as old or nobody knows, but the '
          'log names the parameter', () async {
        keychain.store(token, 'here');
        for (final (here, there) in [
          (1000.0, 1000.0),
          // One call of the plugin can change both.
          (1000.0, 1002.0),
          (1002.0, 1000.0),
          (null, 1000.0),
          (1000.0, null),
          (null, null),
        ]) {
          log.clear();
          for (final (keychain, date) in [(keychain, here), (unused, there)]) {
            keychain.changed.clear();
            if (date != null) {
              keychain.changed[token] = date;
            }
          }
          expect((await file.readPluginValues('oidc.')).values, ['here']);
          expect(
            log.single.message,
            contains('macOsDataProtectionKeychain: false'),
            reason: '$here, $there',
          );
        }
      });

      test('are not mentioned if the token is of another session, or the '
          'search fails', () async {
        expect(await file.readPluginValues('oidc.b.'), isEmpty);
        unused.answers[('look', token)] = -25308;
        expect(await file.readPluginValues('oidc.'), isEmpty);
        expect(log, isEmpty);
      });
    });

    group('with two keychains', () {
      late _FakeKeychain other;

      setUp(() {
        other = _FakeKeychain()
          ..store('$_plugin/oidc.b', 'first')
          ..store('$_plugin/oidc.c', '5');
        file = open(pluginKeychains: [other, keychain]);
      });

      test(
        'come from both, and the first one wins, as in the plugin',
        () async {
          expect(await file.readPluginValues('oidc.'), {
            'oidc.a': '1',
            'oidc.b': 'first',
            'oidc.c': '5',
          });
          await file.removePluginValues('oidc.');
          expect(other.items, isEmpty);
          expect(keychain.items, hasLength(2));
        },
      );

      group('that both have a token', () {
        const token = '$_plugin/oidc.${OidcConstants_Store.currentToken}';

        const first = {'oidc.b': 'first', 'oidc.c': '5'};
        const last = {'oidc.a': '1', 'oidc.b': 'ä'};

        Future<Map<String, String>> readWith(
          String firstToken,
          String lastToken,
        ) async {
          other.store(token, firstToken);
          keychain.store(token, lastToken);
          return await file.readPluginValues('oidc.')
            ..remove('oidc.${OidcConstants_Store.currentToken}');
        }

        test('come only from the one with the newer token, or they could be of '
            'two users', () async {
          expect(await readWith(_createdOn(2), _createdOn(1)), first);
          expect(await readWith(_createdOn(1), _createdOn(2)), last);
        });

        test('come only from the first one if the tokens have no '
            'date', () async {
          expect(await readWith('x', 'y'), first);
        });

        test(
          'are an error if either token is damaged, until it can be read, or '
          'for good if the keychain has deleted it',
          () async {
            for (final (isDeleted, damage)
                in <(bool, void Function(_FakeKeychain damaged))>[
                  (
                    false,
                    (damaged) => damaged.answers[('read', token)] = -25304,
                  ),
                  (true, (damaged) => damaged.damaged.add(token)),
                ]) {
              for (final damaged in [other, keychain]) {
                keychain.items.remove(_tokens);
                for (final each in [other, keychain]) {
                  each
                    ..answers.clear()
                    ..store(token, _createdOn(1));
                }
                expect(
                  await file.readPluginValues('oidc.'),
                  contains('oidc.c'),
                );

                damage(damaged);
                for (var run = 0; run < 2; run++) {
                  await expectLater(
                    file.readPluginValues('oidc.'),
                    _throwsFailure(
                      unreadable: false,
                      text: contains('damaged'),
                    ),
                  );
                }
                expect(await file.readPluginValues('x.'), isEmpty);
                if (!isDeleted) {
                  damaged.answers.clear();
                  expect(
                    await file.readPluginValues('oidc.'),
                    contains('oidc.c'),
                  );
                }
              }
            }
          },
        );

        test('are an error too if the keychain takes long to delete the '
            'damaged token', () async {
          other.store(token, _createdOn(1));
          keychain.store(token, _createdOn(2));
          final failure = _throwsFailure(
            unreadable: false,
            text: contains('damaged'),
          );
          final slow = open(pluginKeychains: [other, _NeverReads(keychain)]);
          await expectLater(slow.readPluginValues('oidc.'), failure);
          keychain.items.remove(token);
          await expectLater(file.readPluginValues('oidc.'), failure);
        });

        test('come from both if it is the same token', () async {
          expect(await readWith(_createdOn(1), _createdOn(1)), {
            ...last,
            ...first,
          });
        });
      });

      test('come from the last one if the app has no entitlement for the '
          'first', () async {
        other.answers[('accounts', _plugin)] =
            KeychainException.missingEntitlement;
        expect(await file.readPluginValues('oidc.'), {
          'oidc.a': '1',
          'oidc.b': 'ä',
        });
        await file.removePluginValues('oidc.');
        expect(keychain.items, hasLength(2));
      });

      test('are an error if either gives another one', () async {
        other.answers[('accounts', _plugin)] = -25308;
        await expectLater(
          file.readPluginValues('oidc.'),
          _throwsFailure(unreadable: false),
        );
        other.answers.clear();
        keychain.answers[('accounts', _plugin)] =
            KeychainException.missingEntitlement;
        await expectLater(
          file.readPluginValues('oidc.'),
          _throwsFailure(unreadable: false),
        );
      });
    });
  });

  group('the store finds the current session in the plugin, and an older one '
      'of somebody else in plaintext', () {
    const namespace = OidcStoreNamespace.secureTokens;
    const token = OidcConstants_Store.currentToken;
    const keys = {token, 'userInfo'};
    const inPlugin = '$_plugin/oidc.secureTokens.';

    Map<String, String> session(int day) => {
      token: _createdOn(day),
      'userInfo': 'user of day $day',
    };

    Future<Map<String, String>> start() async {
      final store = OidcDefaultStore()..testTokenFile = file;
      await store.init();
      return store.getMany(namespace, keys: keys);
    }

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      SharedPreferences.setMockInitialValues({});
      final prefs = SharedPreferencesAsync();
      await prefs.setStringList('oidc.keys.secureTokens', [...keys]);
      for (final MapEntry(:key, :value) in session(1).entries) {
        await prefs.setString('oidc.secureTokens.$key', value);
      }
      for (final MapEntry(:key, :value) in session(2).entries) {
        keychain.store('$inPlugin$key', value);
      }
    });

    test('and takes over the current one', () async {
      expect(await start(), session(2));
      expect(keychain.items.keys, [_tokens]);
    });

    test('and does not call the current token damaged if another isolate takes '
        'it over during the read', () async {
      keychain.afterListing[_plugin] = () => keychain.items
        ..clear()
        ..[_tokens] = (
          data: encodeTokens({
            for (final MapEntry(:key, :value) in session(2).entries)
              'oidc.secureTokens.$key': value,
            importMark('oidc.secureTokens.'): '',
          }),
          stamp: Uint8List(2),
        );
      for (var run = 0; run < 2; run++) {
        expect(await start(), session(2));
        expect(keychain[_tokens], isNot(contains('damaged')));
      }
    });

    for (final (reason, call, status) in [
      ('the token is locked', ('read', '$inPlugin$token'), -25308),
      ('another value is locked', ('read', '${inPlugin}userInfo'), -25308),
      ('the names are locked', ('accounts', _plugin), -25308),
      (
        'the app has no entitlement',
        ('accounts', _plugin),
        KeychainException.missingEntitlement,
      ),
    ]) {
      test('and decides nothing while $reason', () async {
        final before = {...keychain.items};
        keychain.answers[call] = status;
        await expectLater(start(), throwsA(isA<OidcException>()));
        expect(keychain.items, before);

        keychain.answers.clear();
        expect(await start(), session(2));
      });
    }

    for (final (keychainName, damage) in <(String, void Function())>[
      ('login', () => keychain.answers[('read', '$inPlugin$token')] = -25304),
      // It deletes the item.
      ('data protection', () => keychain.damaged.add('$inPlugin$token')),
    ]) {
      test('and does not take over the older one if the current token is '
          'damaged in the $keychainName keychain', () async {
        damage();
        for (var run = 0; run < 3; run++) {
          await expectLater(start(), throwsA(isA<OidcException>()));
        }

        final store = OidcDefaultStore()..testTokenFile = file;
        await store.init();
        await store.setMany(namespace, values: session(3));
        for (var run = 0; run < 2; run++) {
          expect(await start(), session(3));
        }
        await store.removeMany(namespace, keys: keys);
        expect(await start(), isEmpty);
      });

      test('and can sign out if the current token is damaged in the '
          '$keychainName keychain', () async {
        damage();
        await expectLater(start(), throwsA(isA<OidcException>()));
        final store = OidcDefaultStore()..testTokenFile = file;
        await store.init();
        await store.removeMany(namespace, keys: keys);
        for (var run = 0; run < 2; run++) {
          expect(await start(), isEmpty);
        }
      });
    }

    test('and a damaged item is no sign-out, and not in the way of a '
        'sign-in', () async {
      for (final key in keys) {
        await SharedPreferencesAsync().remove('oidc.secureTokens.$key');
      }
      for (final (day, item) in [(3, '$inPlugin$token'), (4, _tokens)]) {
        keychain.answers[('read', item)] = -25304;
        await expectLater(start(), throwsA(isA<OidcException>()));
        expect(keychain.items, contains(item));

        final store = OidcDefaultStore()..testTokenFile = file;
        await store.init();
        await store.setMany(namespace, values: session(day));
        expect(await start(), session(day));
      }
    });

    test('and a damaged item is not in the way of a sign-out, and signs '
        'nobody else out', () async {
      expect(await start(), session(2));
      final store = OidcDefaultStore()..testTokenFile = file;
      await store.init();
      await store.setMany(namespace, values: session(3), managerId: 'other');

      keychain.answers[('read', _tokens)] = -25304;
      await store.removeMany(namespace, keys: keys);
      expect(await start(), isEmpty);
      await expectLater(
        store.getMany(namespace, keys: keys, managerId: 'other'),
        throwsA(isA<OidcException>()),
      );
      expect(await start(), isEmpty);

      // The item passes its check again, with its new name.
      keychain.answers.clear();
      expect(await start(), isEmpty);
      expect(
        await store.getMany(namespace, keys: keys, managerId: 'other'),
        session(3),
      );
    });
  });

  group('an app whose tokens of 2.x are in the login keychain uses the data '
      'protection keychain first, and the login keychain in a later '
      'release', () {
    const namespace = OidcStoreNamespace.secureTokens;
    const token = OidcConstants_Store.currentToken;
    const keys = {token, 'userInfo'};
    late _FakeKeychain login;

    Map<String, String> session(int day) => {
      token: _createdOn(day),
      'userInfo': 'user of day $day',
    };

    Future<OidcDefaultStore> start({required bool dataProtection}) async {
      final store = OidcDefaultStore()
        ..testTokenFile = dataProtection
            ? open(unusedKeychain: login)
            : open(tokens: login, pluginKeychains: [keychain, login]);
      await store.init();
      return store;
    }

    Future<Map<String, String>> read({required bool dataProtection}) async =>
        (await start(
          dataProtection: dataProtection,
        )).getMany(namespace, keys: keys);

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesAsync().setStringList('oidc.keys.secureTokens', [
        ...keys,
      ]);
      login = _FakeKeychain();
      for (final MapEntry(:key, :value) in session(1).entries) {
        login.store('$_plugin/oidc.secureTokens.$key', value);
      }
      await expectLater(
        read(dataProtection: true),
        throwsA(isA<OidcException>()),
      );
    });

    test('users who did not sign in or out in between get their session '
        'back', () async {
      expect(await read(dataProtection: false), session(1));
      expect(login.items.keys, [_tokens]);
    });

    test('users who signed in in between have to do it again, and do not get '
        'the old session, which can be of another user', () async {
      final first = await start(dataProtection: true);
      await first.setMany(namespace, values: session(2));
      expect(await read(dataProtection: true), session(2));

      for (var run = 0; run < 2; run++) {
        await expectLater(
          read(dataProtection: false),
          throwsA(isA<OidcException>()),
        );
      }
      final later = await start(dataProtection: false);
      await later.setMany(namespace, values: session(3));
      expect(await read(dataProtection: false), session(3));
    });

    test('users who signed out in between stay signed out', () async {
      final first = await start(dataProtection: true);
      await first.removeMany(namespace, keys: keys);
      expect(await read(dataProtection: true), isEmpty);
      expect(await read(dataProtection: false), isEmpty);
    });
  });

  test('every call runs in another isolate', () async {
    keychain
      ..store(_tokens, '{"a":"1"}')
      ..store('$_plugin/oidc.a', '1');
    final before = {...keychain.items};
    file = AppleTokenFile(
      keychain,
      pluginKeychains: [keychain],
      unusedKeychain: _FakeKeychain()
        ..store('$_plugin/x.${OidcConstants_Store.currentToken}', '1'),
      lockPath: null,
      service: _serviceForTests,
    );
    expect(await file.read(), {'a': '1'});
    expect(await file.readPluginValues('oidc.'), {'oidc.a': '1'});
    // The app doesn't see what the other isolate logs.
    final warning = Logger.root.onRecord.first;
    expect(await file.readPluginValues('x.'), isEmpty);
    expect((await warning).level, Level.WARNING);
    // These change the copy that the other isolate got.
    expect(await file.change({'a': '2'}), isFalse);
    await file.removePluginValues('oidc.');
    expect(keychain.items, before);
  });

  test(
    'every call waits for the lock file, if there is one',
    skip: Platform.isWindows ? 'It has no flock.' : null,
    () async {
      final folder = Directory.systemTemp.createTempSync('oidc_apple');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = '${folder.path}/lock';
      file = open(lockPath: () async => path);

      var isLocked = true;
      final calls = <Future<void>>[];
      await withFileLock(path, const Duration(seconds: 1), () async {
        calls.addAll([
          for (final call in [
            file.read,
            () => file.change({'a': '1'}),
            () => file.readPluginValues('oidc.'),
            () => file.removePluginValues('oidc.'),
          ])
            call().then((_) => expect(isLocked, isFalse)),
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        isLocked = false;
      });
      await Future.wait(calls);
    },
  );
}

/// The data protection keychain of macOS 26 for an app without an entitlement.
final class _Unsigned implements Keychain {
  static Never _refuse() =>
      throw const KeychainException(KeychainException.missingEntitlement);

  @override
  List<String> accounts(String service) => [];

  @override
  KeychainEntry? look(String service, String account) => null;

  @override
  KeychainItem? read(String service, String account) => null;

  @override
  bool add(String service, String account, KeychainItem item) => _refuse();

  @override
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  }) => _refuse();

  @override
  bool rename(
    String service,
    String account,
    String newAccount, {
    required Uint8List stamp,
  }) => _refuse();

  @override
  void delete(String service, String account) => _refuse();
}

/// Lists items that it can't find.
final class _NeverReads extends _Wrapper {
  _NeverReads(super.keychain);

  @override
  KeychainItem? read(String service, String account) => null;
}

/// Its first two reads find an item that is being replaced.
final class _DamagedForAMoment extends _Wrapper {
  _DamagedForAMoment(super.keychain);

  var _reads = 0;

  @override
  KeychainItem? read(String service, String account) => ++_reads > 2
      ? super.read(service, account)
      : throw const KeychainException(-25304);
}

/// Somebody else is always faster.
final class _NeverReplaces extends _Wrapper {
  _NeverReplaces(super.keychain);

  @override
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  }) => false;
}

/// Answers "duplicate" instead.
final class _NeverRenames extends _Wrapper {
  _NeverRenames(super.keychain);

  @override
  bool rename(
    String service,
    String account,
    String newAccount, {
    required Uint8List stamp,
  }) => false;
}

base class _Wrapper implements Keychain {
  _Wrapper(this._keychain);

  final Keychain _keychain;

  @override
  List<String> accounts(String service) => _keychain.accounts(service);

  @override
  KeychainEntry? look(String service, String account) =>
      _keychain.look(service, account);

  @override
  KeychainItem? read(String service, String account) =>
      _keychain.read(service, account);

  @override
  bool add(String service, String account, KeychainItem item) =>
      _keychain.add(service, account, item);

  @override
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  }) => _keychain.replace(service, account, item, stamp: stamp);

  @override
  bool rename(
    String service,
    String account,
    String newAccount, {
    required Uint8List stamp,
  }) => _keychain.rename(service, account, newAccount, stamp: stamp);

  @override
  void delete(String service, String account) =>
      _keychain.delete(service, account);
}
