import 'package:flutter/services.dart';

/// [error] without the text that `flutter_secure_storage`, which an app can pass
/// as its storage, quotes on Linux if it can't parse what the keyring holds. Its
/// message ends with the place where it stopped (`last read: '...'`), which can
/// be a token.
Object errorWithoutText(Object error) {
  if (error is! PlatformException) {
    return error;
  }
  final message = error.message;
  final quote = message?.indexOf('last read:') ?? -1;
  return quote < 0
      ? error
      : PlatformException(
          code: error.code,
          message: '${message!.substring(0, quote)}(text left out)',
        );
}
