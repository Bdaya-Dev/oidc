import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';

final _logger = Logger('Oidc.OidcAuthorizeRedirect');

/// Called once the manager has finished with a raw authorization redirect:
/// with `null` when it was parsed (and, for JARM, verified), or with the error
/// that made it unusable.
typedef OidcAuthorizeRedirectProcessed = void Function(Object? error);

/// What a platform hands back from an interactive authorization request.
///
/// - [OidcAuthorizeRedirect.uri] is the raw redirect the browser came back
///   with. The user manager parses it and, for a JARM (`response_mode=jwt`)
///   response, verifies the `response` JWT with the provider's keys. New
///   platform implementations return this.
/// - [OidcAuthorizeRedirect.parsed] is a response the platform has already
///   parsed. It is what platforms that only implement the older
///   `getAuthorizationResponse` produce; it cannot carry a JARM response,
///   because a platform has no key store to verify one with.
sealed class OidcAuthorizeRedirect {
  const OidcAuthorizeRedirect._();

  /// The raw redirect [responseUri], with any JARM `response` JWT intact.
  ///
  /// [responseMode] and [overrides] are passed to
  /// [OidcEndpoints.parseAuthorizeResponse] as they are: [responseMode] pins
  /// where the parameters are read from (null resolves it by key), and
  /// [overrides] carries what only the platform knows, such as the
  /// `redirect_uri` a loopback listener actually bound.
  ///
  /// [onProcessed] is called once after the parse, see
  /// [OidcAuthorizeRedirectProcessed].
  ///
  /// [expectedState] is the `state` the platform matched this redirect to its
  /// flow by, typically found with [lookupState]. When set, the parsed (for
  /// JARM, verified) response's `state` must equal it, or the redirect is
  /// refused.
  const factory OidcAuthorizeRedirect.uri(
    Uri responseUri, {
    String? responseMode,
    Map<String, dynamic> overrides,
    OidcAuthorizeRedirectProcessed? onProcessed,
    String? expectedState,
  }) = OidcAuthorizeRedirectUri;

  /// A [response] the platform has already parsed.
  const factory OidcAuthorizeRedirect.parsed(OidcAuthorizeResponse response) =
      OidcAuthorizeRedirectParsed;

  /// Turns this redirect into an [OidcAuthorizeResponse].
  ///
  /// For [OidcAuthorizeRedirect.uri] this runs
  /// [OidcEndpoints.parseAuthorizeResponse]. A JARM `response` JWT is verified
  /// against [keyStore] (with [allowedAlgorithms], [expectedAudience] and
  /// [client] for the JWKS fetch); without a [keyStore] a JARM response is
  /// refused, never trusted unverified. A redirect without JARM ignores the
  /// key arguments and parses exactly as it did on the platform.
  ///
  /// For [OidcAuthorizeRedirect.parsed] the response is returned as it is.
  ///
  /// [requestedResponseMode] is the `response_mode` the authorization request
  /// asked for. When it is a JARM mode (see [isJarmResponseMode]), the
  /// response must be a JARM response at the location that mode pins (see
  /// [OidcEndpoints.parseAuthorizeResponse]), otherwise
  /// [OidcJarmResponseMissingException] is thrown: plain parameters are
  /// unsigned, so accepting them would undo what JARM is for. An
  /// [OidcAuthorizeRedirect.parsed] response is refused the same way, since a
  /// platform without a key store cannot have verified one.
  ///
  /// [jarmExpiryTolerance] is the clock-skew leeway allowed on the JWT's
  /// `exp`.
  Future<OidcAuthorizeResponse> resolve({
    JsonWebKeyStore? keyStore,
    List<String>? allowedAlgorithms,
    String? expectedAudience,
    http.Client? client,
    String? requestedResponseMode,
    Duration jarmExpiryTolerance = Duration.zero,
  });

  /// The `state` to match a redirect to its flow by, from its resolved
  /// [parameters] (see [OidcEndpoints.resolveAuthorizeResponseParameters]).
  ///
  /// For a JARM response this is the `state` claim of the `response` JWT,
  /// read WITHOUT verifying the JWT; otherwise the plain `state` parameter.
  /// It is a lookup key and nothing more: pass it as
  /// [OidcAuthorizeRedirect.uri]'s `expectedState`, so the response is refused
  /// unless the verified `state` equals it.
  static String? lookupState(Map<String, dynamic> parameters) {
    final jwt = parameters[OidcConstants_AuthParameters.response];
    if (jwt is! String) {
      final plain = parameters[OidcConstants_AuthParameters.state];
      return plain is String ? plain : null;
    }
    final parts = jwt.split('.');
    if (parts.length != 3) {
      return null;
    }
    try {
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      final state = claims is Map
          ? claims[OidcConstants_AuthParameters.state]
          : null;
      return state is String ? state : null;
    } on Object {
      return null;
    }
  }

  /// Whether [responseMode] asks for a JARM response: `jwt`, `query.jwt`,
  /// `fragment.jwt` or `form_post.jwt`.
  static bool isJarmResponseMode(String? responseMode) =>
      responseMode != null && _jarmResponseModes.contains(responseMode);

  static const _jarmResponseModes = {
    'jwt',
    'query.jwt',
    'fragment.jwt',
    'form_post.jwt',
  };
}

/// See [OidcAuthorizeRedirect.uri].
final class OidcAuthorizeRedirectUri extends OidcAuthorizeRedirect {
  /// See [OidcAuthorizeRedirect.uri].
  const OidcAuthorizeRedirectUri(
    this.responseUri, {
    this.responseMode,
    this.overrides = const {},
    this.onProcessed,
    this.expectedState,
  }) : super._();

  /// The redirect the browser came back with.
  final Uri responseUri;

  /// Where the response parameters are read from; null resolves it by key.
  final String? responseMode;

  /// Parameters the platform adds to (or replaces in) the response.
  final Map<String, dynamic> overrides;

  /// Called once after the parse, see [OidcAuthorizeRedirectProcessed].
  final OidcAuthorizeRedirectProcessed? onProcessed;

  /// The `state` the platform matched this redirect to its flow by; the
  /// response's `state` must equal it. See [OidcAuthorizeRedirect.uri].
  final String? expectedState;

  @override
  Future<OidcAuthorizeResponse> resolve({
    JsonWebKeyStore? keyStore,
    List<String>? allowedAlgorithms,
    String? expectedAudience,
    http.Client? client,
    String? requestedResponseMode,
    Duration jarmExpiryTolerance = Duration.zero,
  }) async {
    final OidcAuthorizeResponse response;
    try {
      response = await OidcEndpoints.parseAuthorizeResponse(
        responseUri: responseUri,
        responseMode: responseMode,
        overrides: overrides.isEmpty ? null : overrides,
        keyStore: keyStore,
        allowedAlgorithms: allowedAlgorithms,
        expectedAudience: expectedAudience,
        client: client,
        requestedResponseMode: requestedResponseMode,
        jarmExpiryTolerance: jarmExpiryTolerance,
      );
      final expected = expectedState;
      if (expected != null && response.state != expected) {
        // The redirect was routed to this flow by a lookup key (for JARM, an
        // unverified claim); the verified response must agree with it.
        throw OidcException(
          'The authorization response `state` does not match the state its '
          'redirect was matched to ($expected); refusing it.',
        );
      }
    } on Object catch (e) {
      _notify(e);
      rethrow;
    }
    _notify(null);
    return response;
  }

  /// Reports the outcome; a failing callback is logged and never replaces it.
  void _notify(Object? error) {
    final callback = onProcessed;
    if (callback == null) {
      return;
    }
    try {
      callback(error);
    } on Object catch (e, st) {
      _logger.warning('onProcessed of an authorization redirect threw', e, st);
    }
  }
}

/// See [OidcAuthorizeRedirect.parsed].
final class OidcAuthorizeRedirectParsed extends OidcAuthorizeRedirect {
  /// See [OidcAuthorizeRedirect.parsed].
  const OidcAuthorizeRedirectParsed(this.response) : super._();

  /// The response the platform parsed.
  final OidcAuthorizeResponse response;

  @override
  Future<OidcAuthorizeResponse> resolve({
    JsonWebKeyStore? keyStore,
    List<String>? allowedAlgorithms,
    String? expectedAudience,
    http.Client? client,
    String? requestedResponseMode,
    Duration jarmExpiryTolerance = Duration.zero,
  }) async {
    if (OidcAuthorizeRedirect.isJarmResponseMode(requestedResponseMode)) {
      throw OidcJarmResponseMissingException(
        requestedResponseMode: requestedResponseMode!,
        message:
            'The authorization request asked for a JARM response but the '
            'platform returned an already parsed response, which it cannot '
            'have verified; override getAuthorizationRedirect to support '
            'JARM.',
      );
    }
    return response;
  }
}
