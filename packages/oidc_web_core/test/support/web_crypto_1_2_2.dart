import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({String name, JSUint8Array iv});
}

/// Encrypted tokens as the published oidc_web_core 1.2.2 writes and reads them.
///
/// Copied from that release, without the parts for a missing key. Don't change
/// it together with the package: it stands for the version users come from, and
/// for tabs that still run it.
///
/// The key must exist, so run `init()` of a store with the same prefix first.
abstract final class WebCrypto122 {
  static const _prefix = 'oidcenc.v1.';

  static Future<String> encrypt(
    String plaintext, {
    required String recordKey,
  }) async {
    final iv = Uint8List(12).toJS;
    web.window.crypto.getRandomValues(iv);
    final result = await web.window.crypto.subtle
        .encrypt(
          _AesGcmParams(name: 'AES-GCM', iv: iv),
          await _key(recordKey),
          Uint8List.fromList(utf8.encode(plaintext)).toJS,
        )
        .toDart;
    final cipher = (result! as JSArrayBuffer).toDart.asUint8List();
    return '$_prefix${base64Url.encode(iv.toDart)}.${base64Url.encode(cipher)}';
  }

  /// What `getMany` of 1.2.2 returns for the stored value [raw], or null when
  /// it counts as missing.
  static Future<String?> read(String raw, {required String recordKey}) async {
    if (!raw.startsWith(_prefix)) {
      return raw;
    }
    final parts = raw.substring(_prefix.length).split('.');
    if (parts.length != 2) {
      return null;
    }
    try {
      final result = await web.window.crypto.subtle
          .decrypt(
            _AesGcmParams(name: 'AES-GCM', iv: base64Url.decode(parts[0]).toJS),
            await _key(recordKey),
            base64Url.decode(parts[1]).toJS,
          )
          .toDart;
      return utf8.decode((result! as JSArrayBuffer).toDart.asUint8List());
    } catch (_) {
      return null;
    }
  }

  static Future<web.CryptoKey> _key(String recordKey) async {
    final db =
        await _result(web.window.indexedDB.open('oidc_web_core', 1))
            as web.IDBDatabase;
    try {
      final store = db
          .transaction('crypto_keys'.toJS, 'readonly')
          .objectStore('crypto_keys');
      return await _result(store.get(recordKey.toJS)) as web.CryptoKey;
    } finally {
      db.close();
    }
  }

  static Future<JSAny> _result(web.IDBRequest request) {
    final completer = Completer<JSAny>();
    request
      ..onsuccess = ((web.Event _) {
        completer.complete(request.result);
      }).toJS
      ..onerror = ((web.Event _) {
        completer.completeError(request.error!);
      }).toJS;
    return completer.future;
  }
}
