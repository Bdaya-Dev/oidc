import 'package:http/http.dart' as http;
import 'package:oidc/oidc.dart';

/// Resolves the issuer for [identifier] with the library's own WebFinger
/// lookup, sending every request through [client].
///
/// Pass a `ConformanceHttpClient`: its per-request bound is the only timeout
/// on this call, and when it fires the request is aborted and the lookup fails
/// with `ConformanceHttpTimeoutException`. An outer `Future.timeout` would
/// abandon the request without aborting it. The caller owns [client] and must
/// close it.
Future<Uri> resolveIssuerViaWebFinger(
  String identifier, {
  required http.Client client,
}) => OidcEndpoints.getIssuerViaWebFinger(identifier, client: client);
