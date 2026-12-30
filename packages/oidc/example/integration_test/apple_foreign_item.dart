// package:ffi comes with path_provider.
// ignore_for_file: depend_on_referenced_packages
import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef _Object = Pointer<Void>;

/// Stores an item among those of flutter_secure_storage whose name is the bytes
/// of [name], not a text. The plugin never does that, but another app of the
/// same team can. Returns a function that deletes it.
///
/// Only for iOS: the login keychain of macOS has no such names.
void Function() addItemWithoutTextName(String name) => using((arena) {
  final security = DynamicLibrary.open(
    '/System/Library/Frameworks/Security.framework/Security',
  );
  final foundation = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
  );
  final createString = foundation
      .lookupFunction<
        _Object Function(_Object, Pointer<Utf8>, Uint32),
        _Object Function(_Object, Pointer<Utf8>, int)
      >('CFStringCreateWithCString');
  final createData = foundation
      .lookupFunction<
        _Object Function(_Object, Pointer<Utf8>, Long),
        _Object Function(_Object, Pointer<Utf8>, int)
      >('CFDataCreate');
  final setValue = foundation
      .lookupFunction<
        Void Function(_Object, _Object, _Object),
        void Function(_Object, _Object, _Object)
      >('CFDictionarySetValue');
  _Object constant(String key) => security.lookup<_Object>(key).value;

  final item =
      foundation.lookupFunction<
        _Object Function(_Object, Long, _Object, _Object),
        _Object Function(_Object, int, _Object, _Object)
      >('CFDictionaryCreateMutable')(
        nullptr,
        0,
        foundation.lookup('kCFTypeDictionaryKeyCallBacks'),
        foundation.lookup('kCFTypeDictionaryValueCallBacks'),
      );
  // Nothing here is released: it is a few bytes in a test.
  final text = name.toNativeUtf8(allocator: arena);
  setValue(item, constant('kSecClass'), constant('kSecClassGenericPassword'));
  setValue(
    item,
    constant('kSecAttrService'),
    createString(
      nullptr,
      'flutter_secure_storage_service'.toNativeUtf8(allocator: arena),
      // kCFStringEncodingUTF8.
      0x08000100,
    ),
  );
  setValue(
    item,
    constant('kSecAttrAccount'),
    createData(nullptr, text, text.length),
  );

  final status = security
      .lookupFunction<
        Int32 Function(_Object, _Object),
        int Function(_Object, _Object)
      >('SecItemAdd')(item, nullptr);
  if (status != 0) {
    throw StateError('SecItemAdd: $status');
  }
  return () =>
      security.lookupFunction<Int32 Function(_Object), int Function(_Object)>(
        'SecItemDelete',
      )(item);
});
