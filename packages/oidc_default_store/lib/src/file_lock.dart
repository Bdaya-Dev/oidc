import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'token_file.dart';

/// Runs [body] while no other call with the same [path] does, in any isolate or
/// process. Throws a [TokenFileException] if the others take longer than
/// [limit], and at once if the system can't lock the file.
///
/// Not for Windows. It uses `flock`, because the lock of `dart:io` belongs to
/// the process on the other systems: two isolates of an app would both get it.
/// The system frees the lock when the process ends. Only tests pass [tryLock].
Future<T> withFileLock<T>(
  String path,
  Duration limit,
  Future<T> Function() body, {
  int Function(int descriptor) tryLock = tryFileLock,
}) async {
  final file = _LockFile(path);
  try {
    final waited = Stopwatch()..start();
    while (true) {
      final error = tryLock(file._descriptor);
      if (error == 0) {
        break;
      }
      if (error == _interrupted) {
        continue;
      }
      if (error != _isBusy) {
        throw TokenFileException('Could not lock the tokens (errno $error).');
      }
      if (waited.elapsed >= limit) {
        throw const TokenFileException(
          'Another part of the app kept the tokens locked for too long.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return await body();
  } finally {
    file.close();
  }
}

/// Locks an open file without waiting. Returns 0, or the `errno` of `flock`.
int tryFileLock(int descriptor) {
  // `errno` is only good until the Dart VM makes a system call of its own. So
  // its address comes first, and both functions are leaf calls.
  final errno = _errno()..value = 0;
  if (_flock(descriptor, _exclusive | _withoutWaiting) == 0) {
    return 0;
  }
  final error = errno.value;
  // Lost after all. Another try tells more.
  return error == 0 ? _isBusy : error;
}

/// An open file. Closing it frees its lock.
final class _LockFile implements Finalizable {
  _LockFile(String path) : _descriptor = _openFile(path) {
    _closer.attach(this, Pointer.fromAddress(_descriptor), detach: this);
  }

  final int _descriptor;

  /// For an isolate that ends while it has the lock, for example because Android
  /// destroys the activity. The process can go on without it.
  static final _closer = NativeFinalizer(_libc.lookup('close'));

  void close() {
    _closer.detach(this);
    _close(_descriptor);
  }

  static int _openFile(String path) {
    try {
      File(path).createSync(recursive: true);
    } on FileSystemException catch (e) {
      throw TokenFileException(
        'Could not create the lock file (${e.osError ?? e.message}).',
      );
    }
    final descriptor = using(
      (arena) => _open(
        path.toNativeUtf8(allocator: arena),
        _readAndWrite | _closeOnExec,
        0,
      ),
    );
    return descriptor < 0
        ? throw const TokenFileException('Could not open the lock file.')
        : descriptor;
  }
}

final _libc = DynamicLibrary.process();
final bool _isApple = Platform.isMacOS || Platform.isIOS;

final int Function(Pointer<Utf8> path, int flags, int mode) _open = _libc
    .lookupFunction<
      Int Function(Pointer<Utf8>, Int, VarArgs<(Int,)>),
      int Function(Pointer<Utf8>, int, int)
    >('open');

final int Function(int descriptor, int operation) _flock = _libc
    .lookupFunction<Int Function(Int, Int), int Function(int, int)>(
      'flock',
      isLeaf: true,
    );

/// Where the system keeps the `errno` of this thread.
final Pointer<Int> Function() _errno = _libc
    .lookupFunction<Pointer<Int> Function(), Pointer<Int> Function()>(
      _isApple
          ? '__error'
          : Platform.isAndroid
          ? '__errno'
          : '__errno_location',
      isLeaf: true,
    );

final int Function(int descriptor) _close = _libc
    .lookupFunction<Int Function(Int), int Function(int)>('close');

/// `O_RDWR`, the same everywhere. An exclusive lock on a network drive (NFS)
/// needs a file that is open for writing.
const _readAndWrite = 2;

/// `O_CLOEXEC`: a program that the app starts must not get the lock. Linux and
/// Android have the same value on every architecture that Dart runs on.
final int _closeOnExec = _isApple ? 0x1000000 : 0x80000;

/// `LOCK_EX` and `LOCK_NB`, the same everywhere.
const _exclusive = 2;
const _withoutWaiting = 4;

/// `EWOULDBLOCK`, which is also `EAGAIN`.
final int _isBusy = _isApple ? 35 : 11;

/// `EINTR`, the same everywhere.
const _interrupted = 4;
