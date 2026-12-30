import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Encrypts [plain] so that only the current Windows user can decrypt it.
Uint8List dpapiProtect(Uint8List plain) => _call('CryptProtectData', plain);

/// Decrypts what [dpapiProtect] returned.
///
/// Throws a [DpapiException] if Windows refuses. The error code doesn't tell a
/// refusal that lasts (damaged data, another user) from one that doesn't (a
/// domain account that can't reach its domain controller).
Uint8List dpapiUnprotect(Uint8List encrypted) =>
    _call('CryptUnprotectData', encrypted);

/// Windows refused to encrypt or decrypt.
final class DpapiException implements Exception {
  /// A failed call of [function], with the code from `GetLastError()`.
  const DpapiException(this.function, this.errorCode);

  /// The name of the Windows function.
  final String function;

  /// The Windows error code.
  final int errorCode;

  @override
  String toString() =>
      '$function failed with 0x${errorCode.toRadixString(16).padLeft(8, '0')}';
}

/// `CRYPT_INTEGER_BLOB`.
final class _Blob extends Struct {
  @Uint32()
  external int length;

  external Pointer<Uint8> data;
}

/// `CRYPTPROTECT_UI_FORBIDDEN`: fail instead of showing a dialog.
const _noDialog = 0x1;

/// Both functions take an input, four optional pointers (a description, more
/// entropy, a reserved one and a prompt), flags and an output.
Uint8List _call(String function, Uint8List input) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final lastError = kernel.lookupFunction<Uint32 Function(), int Function()>(
    'GetLastError',
    isLeaf: true,
  );
  final localFree = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final crypt = DynamicLibrary.open('crypt32.dll')
      .lookupFunction<
        Int32 Function(
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_Blob>,
        ),
        int Function(
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_Blob>,
        )
      >(function);

  return using((arena) {
    final data = arena<Uint8>(input.length);
    final view = data.asTypedList(input.length)..setAll(0, input);
    final from = arena<_Blob>();
    from.ref
      ..length = input.length
      ..data = data;
    final to = arena<_Blob>();
    try {
      final done = crypt(
        from,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _noDialog,
        to,
      );
      if (done == 0) {
        throw DpapiException(function, lastError());
      }
      return Uint8List.fromList(to.ref.data.asTypedList(to.ref.length));
    } finally {
      // One of the two buffers holds tokens, and freed memory keeps its content.
      view.fillRange(0, view.length, 0);
      if (to.ref.data != nullptr) {
        to.ref.data.asTypedList(to.ref.length).fillRange(0, to.ref.length, 0);
        localFree(to.ref.data.cast());
      }
    }
  });
}
