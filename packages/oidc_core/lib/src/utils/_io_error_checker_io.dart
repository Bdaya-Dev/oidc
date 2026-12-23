import 'dart:io';

/// Native implementation using actual `dart:io` types.
/// Whether [error] is a [SocketException].
bool isSocketException(Object error) => error is SocketException;

/// Whether [error] is a TLS failure: a [HandshakeException] or a
/// [TlsException].
bool isHandshakeException(Object error) =>
    error is HandshakeException || error is TlsException;
