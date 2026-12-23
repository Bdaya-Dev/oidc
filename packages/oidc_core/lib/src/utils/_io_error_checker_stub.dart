/// Stub implementation for platforms where `dart:io` is not available (web).
///
/// These always return `false` because `SocketException` and
/// `HandshakeException` cannot exist on web.
/// Always false, because a `SocketException` cannot occur here.
bool isSocketException(Object error) => false;

/// Always false, because a `HandshakeException` cannot occur here.
bool isHandshakeException(Object error) => false;
