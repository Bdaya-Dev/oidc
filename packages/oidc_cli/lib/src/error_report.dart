import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:oidc_core/oidc_core.dart';

/// Reports a failed command and returns the exit code to end it with.
///
/// Writes one line to stderr, `<what>: <cause>`. The stack trace follows only
/// with `--verbose`.
int reportError(
  Logger logger,
  String what,
  Object error,
  StackTrace stackTrace, {
  required bool verbose,
}) {
  logger.err('$what: ${_oneLine(_describe(error))}');
  if (verbose) {
    logger.err('$stackTrace');
  }
  return _exitCodeFor(error).code;
}

// `OidcException.toString` also prints its `extra` map, which is more than a
// user needs, so only the message, the server's error code and the cause are
// kept. Every part is cleaned the way the library cleans its own log lines.
String _describe(Object error) {
  if (error is! OidcException) {
    return '${OidcInternalUtilities.errorForLog(error)}';
  }
  final code = error.errorResponse?.error;
  final cause = error.internalException;
  return [
    OidcInternalUtilities.redactUrlsInText(error.message),
    if (code != null)
      '(error: ${OidcInternalUtilities.redactUrlsInText(code)})',
    if (cause != null) 'Cause: ${_describe(cause)}',
  ].join(' ');
}

String _oneLine(String text) =>
    text.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();

ExitCode _exitCodeFor(Object error) => switch (error) {
  OidcInteractionRequiredException() => ExitCode.noPerm,
  OidcException(rawResponse: http.Response(statusCode: >= 500)) =>
    ExitCode.unavailable,
  // The server answered and refused the request.
  OidcException(rawResponse: http.Response(statusCode: 401 || 403)) =>
    ExitCode.noPerm,
  OidcException(errorResponse: _?) => ExitCode.noPerm,
  OidcException(internalException: final cause?) => _exitCodeFor(cause),
  SocketException() ||
  TlsException() ||
  HttpException() ||
  http.ClientException() ||
  TimeoutException() => ExitCode.unavailable,
  FileSystemException() => ExitCode.ioError,
  _ => ExitCode.software,
};
