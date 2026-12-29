import 'dart:io';

/// A failed TLS handshake.
Never throwTlsError(Uri uri) =>
    throw const HandshakeException('bad certificate');
