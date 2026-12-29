import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// The content of a keychain item, and a stamp that changes with it.
typedef KeychainItem = ({Uint8List data, Uint8List stamp});

/// The generic passwords of one keychain, each with a service and an account
/// name.
///
/// A call blocks until the keychain answers, and the login keychain of macOS can
/// ask the user first. Every answer that a method doesn't mention is a
/// [KeychainException].
abstract interface class Keychain {
  /// The account names of [service]. Never asks the user, because the names
  /// aren't protected.
  List<String> accounts(String service);

  /// Whether there is an item with this name. Never asks the user either.
  bool contains(String service, String account);

  /// The item, or `null` if there is none.
  KeychainItem? read(String service, String account);

  /// Stores a new [item]. Returns `false` if there is one already.
  bool add(String service, String account, KeychainItem item);

  /// Puts [item] in the place of the one that has [stamp]. Returns `false` if
  /// there is none, or if the keychain can't tell; a [read] shows it.
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  });

  /// Deletes the item if there is one.
  void delete(String service, String account);
}

/// What the keychain answered instead of doing what it was asked.
final class KeychainException implements Exception {
  /// A failed call with this `OSStatus`.
  const KeychainException(this.status);

  /// `errSecMissingEntitlement`: the app isn't signed for this keychain.
  static const missingEntitlement = -34018;

  /// `errSecInvalidOwnerEdit`: the item belongs to another app.
  static const invalidOwner = -25244;

  /// The number that Apple's Security framework returned.
  final int status;

  @override
  String toString() => 'KeychainException: $status';
}

/// A [Keychain] of iOS or macOS, through the Security framework.
final class SystemKeychain implements Keychain {
  /// The data protection keychain, the only one on iOS, or else the login
  /// keychain of macOS.
  const SystemKeychain({required this.dataProtection});

  /// Which one it is.
  final bool dataProtection;

  /// `errSecItemNotFound`.
  static const _notFound = -25300;

  /// `errSecDuplicateItem`.
  static const _duplicate = -25299;

  /// Synchronizable items don't match, because the attribute isn't mentioned.
  Map<String, Object> _query(String service, [String? account]) => {
    'kSecClass': _constant('kSecClassGenericPassword'),
    'kSecAttrService': service,
    'kSecAttrAccount': ?account,
    // Without it, macOS searches both keychains.
    if (Platform.isMacOS) 'kSecUseDataProtectionKeychain': dataProtection,
  };

  static Map<String, Object> _content(KeychainItem item) => {
    'kSecValueData': item.data,
    'kSecAttrGeneric': item.stamp,
  };

  @override
  List<String> accounts(String service) =>
      _find(
        {
          ..._query(service),
          'kSecMatchLimit': _constant('kSecMatchLimitAll'),
          'kSecReturnAttributes': true,
        },
        (items) => [
          for (var i = 0; i < _arrayCount(items); i++)
            ?_stringIn(_arrayValue(items, i), 'kSecAttrAccount'),
        ],
      ) ??
      [];

  @override
  bool contains(String service, String account) =>
      _find({
        ..._query(service, account),
        'kSecReturnAttributes': true,
      }, (_) => true) ??
      false;

  @override
  KeychainItem? read(String service, String account) => _find(
    {
      ..._query(service, account),
      'kSecReturnAttributes': true,
      'kSecReturnData': true,
    },
    (item) => (
      data: _bytesIn(item, 'kSecValueData'),
      stamp: _bytesIn(item, 'kSecAttrGeneric'),
    ),
  );

  @override
  bool add(String service, String account, KeychainItem item) {
    final status = _withDictionaries([
      {
        ..._query(service, account),
        ..._content(item),
        // The login keychain has no levels.
        if (dataProtection)
          'kSecAttrAccessible': _constant(
            'kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly',
          ),
      },
    ], (dictionaries) => _add(dictionaries.single, nullptr));
    return _isDone(status, unless: {_duplicate});
  }

  @override
  bool replace(
    String service,
    String account,
    KeychainItem item, {
    required Uint8List stamp,
  }) {
    final status = _withDictionaries([
      {..._query(service, account), 'kSecAttrGeneric': stamp},
      _content(item),
    ], (dictionaries) => _update(dictionaries.first, dictionaries.last));
    // The login keychain also answers "duplicate" after it replaced an item
    // that had failed its integrity check.
    return _isDone(status, unless: {_notFound, _duplicate});
  }

  @override
  void delete(String service, String account) {
    final status = _withDictionaries([
      _query(service, account),
    ], (dictionaries) => _delete(dictionaries.single));
    _isDone(status, unless: {_notFound});
  }

  static T? _find<T>(
    Map<String, Object> query,
    T Function(_Object found) convert,
  ) => using((arena) {
    final result = arena<_Object>()..value = nullptr;
    final status = _withDictionaries([
      query,
    ], (dictionaries) => _copyMatching(dictionaries.single, result));
    if (!_isDone(status, unless: {_notFound})) {
      return null;
    }
    try {
      return convert(result.value);
    } finally {
      _release(result.value);
    }
  });

  static bool _isDone(int status, {required Set<int> unless}) =>
      status == 0 ||
      (unless.contains(status) ? false : throw KeychainException(status));
}

/// The bundle identifier of the app, or `null` for a program without one.
String? bundleIdentifier() {
  final bundle = _mainBundle();
  final identifier = bundle == nullptr ? nullptr : _bundleIdentifier(bundle);
  return identifier == nullptr ? null : _toString(identifier);
}

/// Any object of Core Foundation.
typedef _Object = Pointer<Void>;

/// Runs [call] with a dictionary for each of [contents]: the key is the name of
/// a constant, the value a [String], [Uint8List], [bool] or [_constant].
int _withDictionaries(
  List<Map<String, Object>> contents,
  int Function(List<_Object> dictionaries) call,
) {
  final created = <_Object>[];
  _Object keep(_Object object) {
    if (object == nullptr) {
      // `errSecAllocate`.
      throw const KeychainException(-108);
    }
    created.add(object);
    return object;
  }

  _Object create(List<int> bytes, _Object Function(Pointer<Uint8>) from) =>
      keep(
        using((arena) {
          final copy = arena<Uint8>(bytes.length);
          copy.asTypedList(bytes.length).setAll(0, bytes);
          return from(copy);
        }),
      );

  _Object toObject(Object value) {
    switch (value) {
      case String():
        final bytes = utf8.encode(value);
        return create(
          bytes,
          (copy) =>
              _createString(nullptr, copy, bytes.length, _utf8Encoding, false),
        );
      case Uint8List():
        return create(
          value,
          (copy) => _createData(nullptr, copy, value.length),
        );
      case bool():
        return _foundation
            .lookup<_Object>(value ? 'kCFBooleanTrue' : 'kCFBooleanFalse')
            .value;
      default:
        return value as _Object;
    }
  }

  _Object toDictionary(Map<String, Object> content) {
    final dictionary = keep(
      _createDictionary(nullptr, 0, _keyCallbacks, _valueCallbacks),
    );
    content.forEach(
      (key, value) => _setValue(dictionary, _constant(key), toObject(value)),
    );
    return dictionary;
  }

  try {
    return call([for (final content in contents) toDictionary(content)]);
  } finally {
    created.forEach(_release);
  }
}

/// The value of a constant of the Security framework.
_Object _constant(String name) => _security.lookup<_Object>(name).value;

Uint8List _bytesIn(_Object dictionary, String key) {
  final data = _getValue(dictionary, _constant(key));
  return data == nullptr ? Uint8List(0) : _toBytes(data);
}

String? _stringIn(_Object dictionary, String key) {
  final string = _getValue(dictionary, _constant(key));
  return string == nullptr ? null : _toString(string);
}

Uint8List _toBytes(_Object data) {
  final length = _dataLength(data);
  return length == 0
      ? Uint8List(0)
      : Uint8List.fromList(_dataBytes(data).asTypedList(length));
}

/// `null` if [string] can't be encoded, which no name of ours is.
String? _toString(_Object string) {
  final data = _encodeString(nullptr, string, _utf8Encoding, 0);
  if (data == nullptr) {
    return null;
  }
  try {
    return utf8.decode(_toBytes(data));
  } finally {
    _release(data);
  }
}

/// `kCFStringEncodingUTF8`.
const _utf8Encoding = 0x08000100;

final _security = DynamicLibrary.open(
  '/System/Library/Frameworks/Security.framework/Security',
);

final _foundation = DynamicLibrary.open(
  '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
);

final _copyMatching = _security
    .lookupFunction<
      Int32 Function(_Object, Pointer<_Object>),
      int Function(_Object, Pointer<_Object>)
    >('SecItemCopyMatching');

final _add = _security
    .lookupFunction<
      Int32 Function(_Object, Pointer<_Object>),
      int Function(_Object, Pointer<_Object>)
    >('SecItemAdd');

final _update = _security
    .lookupFunction<
      Int32 Function(_Object, _Object),
      int Function(_Object, _Object)
    >('SecItemUpdate');

final _delete = _security
    .lookupFunction<Int32 Function(_Object), int Function(_Object)>(
      'SecItemDelete',
    );

final _release = _foundation
    .lookupFunction<Void Function(_Object), void Function(_Object)>(
      'CFRelease',
    );

final _createString = _foundation
    .lookupFunction<
      _Object Function(_Object, Pointer<Uint8>, Long, Uint32, Bool),
      _Object Function(_Object, Pointer<Uint8>, int, int, bool)
    >('CFStringCreateWithBytes');

final _encodeString = _foundation
    .lookupFunction<
      _Object Function(_Object, _Object, Uint32, Uint8),
      _Object Function(_Object, _Object, int, int)
    >('CFStringCreateExternalRepresentation');

final _createData = _foundation
    .lookupFunction<
      _Object Function(_Object, Pointer<Uint8>, Long),
      _Object Function(_Object, Pointer<Uint8>, int)
    >('CFDataCreate');

final _dataLength = _foundation
    .lookupFunction<Long Function(_Object), int Function(_Object)>(
      'CFDataGetLength',
    );

final _dataBytes = _foundation
    .lookupFunction<
      Pointer<Uint8> Function(_Object),
      Pointer<Uint8> Function(_Object)
    >('CFDataGetBytePtr');

final _createDictionary = _foundation
    .lookupFunction<
      _Object Function(_Object, Long, _Object, _Object),
      _Object Function(_Object, int, _Object, _Object)
    >('CFDictionaryCreateMutable');

final _keyCallbacks = _foundation.lookup<Void>('kCFTypeDictionaryKeyCallBacks');

final _valueCallbacks = _foundation.lookup<Void>(
  'kCFTypeDictionaryValueCallBacks',
);

final _setValue = _foundation
    .lookupFunction<
      Void Function(_Object, _Object, _Object),
      void Function(_Object, _Object, _Object)
    >('CFDictionarySetValue');

final _getValue = _foundation
    .lookupFunction<
      _Object Function(_Object, _Object),
      _Object Function(_Object, _Object)
    >('CFDictionaryGetValue');

final _arrayCount = _foundation
    .lookupFunction<Long Function(_Object), int Function(_Object)>(
      'CFArrayGetCount',
    );

final _arrayValue = _foundation
    .lookupFunction<
      _Object Function(_Object, Long),
      _Object Function(_Object, int)
    >('CFArrayGetValueAtIndex');

final _mainBundle = _foundation
    .lookupFunction<_Object Function(), _Object Function()>(
      'CFBundleGetMainBundle',
    );

final _bundleIdentifier = _foundation
    .lookupFunction<_Object Function(_Object), _Object Function(_Object)>(
      'CFBundleGetIdentifier',
    );
