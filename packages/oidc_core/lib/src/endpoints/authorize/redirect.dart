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
  const factory OidcAuthorizeRedirect.uri(
    Uri responseUri, {
    String? responseMode,
    Map<String, dynamic> overrides,
    OidcAuthorizeRedirectProcessed? onProcessed,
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
  /// asked for. When it is a JARM mode (see [isJarmResponseMode]), a redirect
  /// that carries no `response` JWT throws
  /// [OidcJarmResponseMissingException] instead of being parsed: its plain
  /// parameters are unsigned, so accepting them would undo what JARM is for.
  /// An [OidcAuthorizeRedirect.parsed] response is refused the same way, since
  /// a platform without a key store cannot have verified one.
  Future<OidcAuthorizeResponse> resolve({
    JsonWebKeyStore? keyStore,
    List<String>? allowedAlgorithms,
    String? expectedAudience,
    http.Client? client,
    String? requestedResponseMode,
  });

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
  }) : super._();

  /// The redirect the browser came back with.
  final Uri responseUri;

  /// Where the response parameters are read from; null resolves it by key.
  final String? responseMode;

  /// Parameters the platform adds to (or replaces in) the response.
  final Map<String, dynamic> overrides;

  /// Called once after the parse, see [OidcAuthorizeRedirectProcessed].
  final OidcAuthorizeRedirectProcessed? onProcessed;

  /// Whether the redirect carries a JARM `response` parameter, in its query
  /// or its fragment. Nothing in the JWT is read or trusted here.
  bool get carriesJarmResponse =>
      responseUri.queryParameters.containsKey(
        OidcConstants_AuthParameters.response,
      ) ||
      Uri(
        query: responseUri.fragment,
      ).queryParameters.containsKey(OidcConstants_AuthParameters.response);

  @override
  Future<OidcAuthorizeResponse> resolve({
    JsonWebKeyStore? keyStore,
    List<String>? allowedAlgorithms,
    String? expectedAudience,
    http.Client? client,
    String? requestedResponseMode,
  }) async {
    final OidcAuthorizeResponse response;
    try {
      if (OidcAuthorizeRedirect.isJarmResponseMode(requestedResponseMode) &&
          !carriesJarmResponse) {
        throw OidcJarmResponseMissingException(
          requestedResponseMode: requestedResponseMode!,
        );
      }
      response = await OidcEndpoints.parseAuthorizeResponse(
        responseUri: responseUri,
        responseMode: responseMode,
        overrides: overrides.isEmpty ? null : overrides,
        keyStore: keyStore,
        allowedAlgorithms: allowedAlgorithms,
        expectedAudience: expectedAudience,
        client: client,
      );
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
