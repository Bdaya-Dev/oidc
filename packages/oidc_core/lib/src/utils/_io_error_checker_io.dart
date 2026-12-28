import 'dart:io';

/// Whether [error] is a [SocketException].
///
/// Native implementation using actual `dart:io` types.
bool isSocketException(Object error) => error is SocketException;

/// Whether [error] is a TLS failure: a [HandshakeException] or a
/// [TlsException].
bool isHandshakeException(Object error) =>
    error is HandshakeException || error is TlsException;
