import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:jose_plus/jose.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
part 'client_auth.g.dart';

final Codec<String, String> _utf8ThenBase64 = utf8.fuse(base64);

/// How a client authenticates to the authorization server's token,
/// revocation, introspection and similar endpoints.
///
/// Each named constructor is one method from RFC 6749, section 2.3, OpenID
/// Connect Core section 9, or RFC 8705. The `token_endpoint_auth_method` value
/// registered for the client decides which one to use. The request code puts
/// the credentials in an `Authorization` header or in the form body, depending
/// on the method.
///
/// {@category Configuration}
@JsonSerializable(
  createFactory: false,
  includeIfNull: false,
)
class OidcClientAuthentication {
  /// Identifies the client without authenticating it (`none`).
  ///
  /// Used by public clients, such as native and browser apps, that hold no
  /// secret (RFC 6749, section 2.1). Only `client_id` is sent.
  const OidcClientAuthentication.none({
    required this.clientId,
  }) : location = OidcConstants_ClientAuthenticationMethods.none,
       clientSecret = null,
       clientAssertion = null,
       clientAssertionType = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with the `client_secret_basic` method (RFC 6749, section
  /// 2.3.1; OpenID Connect Core, section 9).
  ///
  /// Sends the client id and secret in an HTTP Basic `Authorization` header,
  /// each form-urlencoded before encoding. The secret is then not repeated in
  /// the request body.
  const OidcClientAuthentication.clientSecretBasic({
    required this.clientId,
    required String this.clientSecret,
  }) : location = OidcConstants_ClientAuthenticationMethods.clientSecretBasic,
       clientAssertionType = null,
       clientAssertion = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with the `client_secret_post` method (RFC 6749, section
  /// 2.3.1; OpenID Connect Core, section 9).
  ///
  /// Sends `client_id` and `client_secret` as form parameters in the request
  /// body.
  const OidcClientAuthentication.clientSecretPost({
    required this.clientId,
    required String this.clientSecret,
  }) : location = OidcConstants_ClientAuthenticationMethods.clientSecretPost,
       clientAssertionType = null,
       clientAssertion = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with the `client_secret_jwt` method using an assertion you
  /// already built (OpenID Connect Core, section 9; RFC 7523).
  ///
  /// [clientAssertion] is a JWT signed with an HMAC algorithm such as HS256,
  /// using the client secret as the key. It is
  /// sent as `client_assertion` with the `client_assertion_type` for JWT
  /// bearer assertions. The library sends the assertion as given and does not
  /// refresh it, so a server that expires assertions or rejects a replayed
  /// `jti` fails later requests; prefer
  /// [OidcClientAuthentication.clientSecretJwtGenerated], which signs a new
  /// assertion for every request.
  const OidcClientAuthentication.clientSecretJwt({
    required this.clientId,
    required String this.clientAssertion,
  }) : location = OidcConstants_ClientAuthenticationMethods.clientSecretJwt,
       clientAssertionType = OidcConstants_ClientAssertionTypes.jwtBearer,
       clientSecret = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with the `private_key_jwt` method using an assertion you
  /// already built (OpenID Connect Core, section 9; RFC 7523).
  ///
  /// [clientAssertion] is a JWT signed with the client's private key. It is sent
  /// as `client_assertion` with the `client_assertion_type` for JWT bearer
  /// assertions. The library sends the assertion as given and does not
  /// refresh it, so a server that expires assertions or rejects a replayed
  /// `jti` fails later requests; prefer
  /// [OidcClientAuthentication.privateKeyJwtGenerated], which signs a new
  /// assertion for every request.
  const OidcClientAuthentication.privateKeyJwt({
    required this.clientId,
    required String this.clientAssertion,
  }) : location = OidcConstants_ClientAuthenticationMethods.privateKeyJwt,
       clientAssertionType = OidcConstants_ClientAssertionTypes.jwtBearer,
       clientSecret = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with mutual TLS using the PKI method (RFC 8705 §2.1).
  ///
  /// No secret or assertion is placed in the request; the client is
  /// authenticated by the certificate presented on the TLS connection, so the
  /// only body parameter emitted is `client_id` (RFC 8705 §2.1). The
  /// certificate lives in the transport: pass a cert-bearing `http.Client`
  /// (e.g. from [OidcMtls.createHttpClient]) as the manager's `httpClient`.
  /// Not supported on web, where the manager's `init()` throws an
  /// [UnsupportedError].
  const OidcClientAuthentication.tlsClientAuth({
    required this.clientId,
  }) : location = OidcConstants_ClientAuthenticationMethods.tlsClientAuth,
       clientSecret = null,
       clientAssertion = null,
       clientAssertionType = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with mutual TLS using a self-signed certificate
  /// (RFC 8705 §2.2).
  ///
  /// As with [OidcClientAuthentication.tlsClientAuth], no secret or assertion
  /// is sent; the client is authenticated by matching the presented
  /// certificate against a registered public key, so the only body parameter
  /// emitted is `client_id`. The certificate is presented by the cert-bearing
  /// `http.Client` (e.g. from [OidcMtls.createHttpClient]).
  const OidcClientAuthentication.selfSignedTlsClientAuth({
    required this.clientId,
  }) : location =
           OidcConstants_ClientAuthenticationMethods.selfSignedTlsClientAuth,
       clientSecret = null,
       clientAssertion = null,
       clientAssertionType = null,
       _signingKey = null,
       _signingAlgorithm = null,
       _assertionLifetime = null;

  /// Authenticates with a `private_key_jwt` (RFC 7523 / OIDC §9) client
  /// assertion that the library MINTS fresh per request, signed by [signingKey]
  /// with [algorithm] (e.g. `RS256`, `ES256`). The public key must be
  /// registered with the OP. [signingKey] is held in memory and never
  /// serialized.
  OidcClientAuthentication.privateKeyJwtGenerated({
    required this.clientId,
    required JsonWebKey signingKey,
    String algorithm = 'RS256',
    Duration assertionLifetime = const Duration(minutes: 1),
  }) : location = OidcConstants_ClientAuthenticationMethods.privateKeyJwt,
       clientAssertionType = OidcConstants_ClientAssertionTypes.jwtBearer,
       clientSecret = null,
       clientAssertion = null,
       _signingKey = signingKey,
       _signingAlgorithm = algorithm,
       _assertionLifetime = assertionLifetime;

  /// Authenticates with a `client_secret_jwt` (RFC 7523 / OIDC §9) client
  /// assertion that the library MINTS fresh per request, HMAC-signed with
  /// [clientSecret] using [algorithm] (an HMAC alg, e.g. `HS256`). The secret
  /// is never sent on the wire (only the assertion is).
  OidcClientAuthentication.clientSecretJwtGenerated({
    required this.clientId,
    required String clientSecret,
    String algorithm = 'HS256',
    Duration assertionLifetime = const Duration(minutes: 1),
  }) : location = OidcConstants_ClientAuthenticationMethods.clientSecretJwt,
       clientAssertionType = OidcConstants_ClientAssertionTypes.jwtBearer,
       clientSecret = null,
       clientAssertion = null,
       _signingKey = JsonWebKey.fromJson({
         'kty': 'oct',
         'k': base64Url.encode(utf8.encode(clientSecret)).replaceAll('=', ''),
         'alg': algorithm,
       }),
       _signingAlgorithm = algorithm,
       _assertionLifetime = assertionLifetime;

  /// Derives a ready-to-use client authentication from a Dynamic Client
  /// Registration response (RFC 7591 §3.2.1 / RFC 7592).
  ///
  /// The method is the response's `token_endpoint_auth_method` whenever the
  /// server states one. OIDC Core §3.1.3.1 and §12.1 both say a Client "MUST
  /// authenticate to the Token Endpoint using the authentication method
  /// registered for its `client_id`", so a local preference cannot override
  /// what the OP registered — [preferredMethod] applies only when the response
  /// states nothing, which is where RFC 7591 §2's default would otherwise
  /// decide unaided. When neither is stated the fallback depends on whether a
  /// secret was issued: RFC 7591
  /// §3.2.1 makes `client_secret` OPTIONAL, and §2 defines `none` as exactly
  /// the no-secret case ("the client is a public client as defined in OAuth
  /// 2.0, Section 2.1, and does not have a client secret"), so §2's
  /// `client_secret_basic` default is only reachable for a client that WAS
  /// issued one. The response's `client_secret` (when present) supplies the
  /// credential:
  ///
  /// - `none` → [OidcClientAuthentication.none].
  /// - `client_secret_basic` → [OidcClientAuthentication.clientSecretBasic].
  /// - `client_secret_post` → [OidcClientAuthentication.clientSecretPost].
  /// - `client_secret_jwt` → [OidcClientAuthentication.clientSecretJwtGenerated]
  ///   (assertions are minted per request from the issued secret).
  /// - `tls_client_auth` → [OidcClientAuthentication.tlsClientAuth] and
  ///   `self_signed_tls_client_auth` →
  ///   [OidcClientAuthentication.selfSignedTlsClientAuth] (RFC 8705 §2; the
  ///   certificate is supplied by the cert-bearing `http.Client`, e.g. one
  ///   from [OidcMtls.createHttpClient]).
  ///
  /// Throws an [OidcException] when the response carries no `client_id`, when a
  /// secret-based method is selected but no `client_secret` was issued, when
  /// the method is `private_key_jwt` (whose signing key is held by the client
  /// out of band and is never part of a registration response — construct
  /// [OidcClientAuthentication.privateKeyJwtGenerated] directly with that key),
  /// or when the method is otherwise unsupported/unknown.
  factory OidcClientAuthentication.fromRegistrationResponse(
    OidcClientRegistrationResponse response, {
    String? preferredMethod,
  }) {
    final clientId = response.clientId;
    if (clientId == null) {
      throw const OidcException(
        'Cannot derive client authentication: the registration response has '
        'no client_id.',
      );
    }
    final secret = response.clientSecret;
    // RFC 7591 §3.2.1 lists `client_secret` as OPTIONAL: an OP may legitimately
    // issue a client_id alone, which per §2 IS the definition of `none` ("the
    // client is a public client ... and does not have a client secret").
    // Applying §2's `client_secret_basic` default to that response would demand
    // a secret the server deliberately did not issue, so a perfectly valid
    // public-client registration could never be used.
    final method =
        // The REGISTERED method wins. OIDC Core §3.1.3.1 / §12.1: the client
        // "MUST authenticate to the Token Endpoint using the authentication
        // method registered for its client_id". Letting a caller preference
        // override it authenticates one way against a client_id registered
        // another way, which a conformant OP rejects.
        response.tokenEndpointAuthMethod ??
        preferredMethod ??
        (secret == null
            ? OidcConstants_ClientAuthenticationMethods.none
            : OidcConstants_ClientAuthenticationMethods.clientSecretBasic);

    String requireSecret() {
      if (secret == null) {
        throw OidcException(
          'The registration response selected token_endpoint_auth_method '
          '"$method" but did not issue a client_secret.',
        );
      }
      return secret;
    }

    switch (method) {
      case OidcConstants_ClientAuthenticationMethods.none:
        return OidcClientAuthentication.none(clientId: clientId);
      case OidcConstants_ClientAuthenticationMethods.clientSecretBasic:
        return OidcClientAuthentication.clientSecretBasic(
          clientId: clientId,
          clientSecret: requireSecret(),
        );
      case OidcConstants_ClientAuthenticationMethods.clientSecretPost:
        return OidcClientAuthentication.clientSecretPost(
          clientId: clientId,
          clientSecret: requireSecret(),
        );
      case OidcConstants_ClientAuthenticationMethods.clientSecretJwt:
        return OidcClientAuthentication.clientSecretJwtGenerated(
          clientId: clientId,
          clientSecret: requireSecret(),
        );
      // RFC 8705 §2: the proof is the certificate on the TLS connection (held
      // by the cert-bearing http.Client), so only the client_id is needed.
      case OidcConstants_ClientAuthenticationMethods.tlsClientAuth:
        return OidcClientAuthentication.tlsClientAuth(clientId: clientId);
      case OidcConstants_ClientAuthenticationMethods.selfSignedTlsClientAuth:
        return OidcClientAuthentication.selfSignedTlsClientAuth(
          clientId: clientId,
        );
      case OidcConstants_ClientAuthenticationMethods.privateKeyJwt:
        throw const OidcException(
          'token_endpoint_auth_method "private_key_jwt" cannot be derived from '
          'a registration response: the signing key is held by the client and '
          'is never returned by the server. Construct '
          'OidcClientAuthentication.privateKeyJwtGenerated directly with your '
          'private key.',
        );
      default:
        throw OidcException(
          'Unsupported token_endpoint_auth_method "$method".',
        );
    }
  }

  /// The `token_endpoint_auth_method` this object implements, such as
  /// `client_secret_basic` or `private_key_jwt`.
  ///
  /// It decides where the credentials go and is not itself sent.
  @JsonKey(includeToJson: false)
  final String location;

  /// The `client_id` of the client (RFC 6749, section 2.2), sent with every
  /// method.
  @JsonKey(name: OidcConstants_AuthParameters.clientId)
  final String clientId;

  /// The `client_secret` of the client, or null for methods that carry no
  /// secret.
  ///
  /// It is also null for `client_secret_jwt`, where the secret only signs the
  /// assertion and is never sent.
  @JsonKey(name: OidcConstants_AuthParameters.clientSecret)
  final String? clientSecret;

  /// The `client_assertion_type` URN for JWT bearer assertions (RFC 7523,
  /// section 2.2), or null for methods without an assertion.
  @JsonKey(name: OidcConstants_AuthParameters.clientAssertionType)
  final String? clientAssertionType;

  /// The signed JWT sent as `client_assertion` (OpenID Connect Core, section
  /// 9), or null for methods without an assertion.
  ///
  /// It is always null on objects from the `*Generated` constructors;
  /// [resolveForRequest] returns a new object that carries the minted
  /// assertion.
  @JsonKey(name: OidcConstants_AuthParameters.clientAssertion)
  final String? clientAssertion;

  // Runtime-only signing material for the `*JwtGenerated` auth methods; never
  // serialized (json_serializable ignores private fields).
  final JsonWebKey? _signingKey;
  final String? _signingAlgorithm;
  final Duration? _assertionLifetime;

  /// Returns the `Authorization` header value for this method, or null when the
  /// method does not use one.
  ///
  /// Only `client_secret_basic` returns a value: `Basic` followed by the
  /// base64 of `client_id:client_secret`, with both parts form-urlencoded first
  /// (RFC 6749, section 2.3.1).
  String? getAuthorizationHeader() {
    if (location !=
        OidcConstants_ClientAuthenticationMethods.clientSecretBasic) {
      return null;
    }
    final secret = clientSecret;
    if (secret == null) {
      return null;
    }
    // RFC 6749 §2.3.1: the client_id and client_secret are each individually
    // encoded with the "application/x-www-form-urlencoded" encoding algorithm
    // (per Appendix B) BEFORE being concatenated with a colon and base64'd.
    final concat =
        '${Uri.encodeQueryComponent(clientId)}:'
        '${Uri.encodeQueryComponent(secret)}';
    return 'Basic ${_utf8ThenBase64.encode(concat)}';
  }

  /// Returns the form parameters that carry this client's authentication.
  ///
  /// The map holds `client_id` plus whichever of `client_secret`,
  /// `client_assertion_type` and `client_assertion` the method uses. Request
  /// code leaves these out of the body when [getAuthorizationHeader] returned a
  /// value.
  Map<String, String> getBodyParameters() =>
      _$OidcClientAuthenticationToJson(this).cast<String, String>();

  /// Returns a request-ready credentials object.
  ///
  /// For the `*JwtGenerated` auth methods this mints a fresh, single-use
  /// `client_assertion` JWT (RFC 7523 §3 / OIDC §9): `iss` and `sub` are the
  /// client_id, `aud` is [audience] (the OP's token endpoint), plus `jti`,
  /// `iat` and a short `exp`, signed with the held key/secret. All other auth
  /// methods return `this` unchanged.
  OidcClientAuthentication resolveForRequest(Uri audience) {
    final key = _signingKey;
    final alg = _signingAlgorithm;
    if (key == null || alg == null) {
      return this;
    }
    final now = clock.now();
    final rng = Random.secure();
    final jti = base64Url
        .encode(List<int>.generate(16, (_) => rng.nextInt(256)))
        .replaceAll('=', '');
    final assertion =
        (JsonWebSignatureBuilder()
              ..jsonContent = {
                'iss': clientId,
                'sub': clientId,
                'aud': audience.toString(),
                'jti': jti,
                'iat': now.millisecondsSinceEpoch ~/ 1000,
                'exp':
                    now
                        .add(_assertionLifetime ?? const Duration(minutes: 1))
                        .millisecondsSinceEpoch ~/
                    1000,
              }
              ..setProtectedHeader('typ', 'JWT')
              ..addRecipient(key, algorithm: alg))
            .build()
            .toCompactSerialization();
    return location == OidcConstants_ClientAuthenticationMethods.privateKeyJwt
        ? OidcClientAuthentication.privateKeyJwt(
            clientId: clientId,
            clientAssertion: assertion,
          )
        : OidcClientAuthentication.clientSecretJwt(
            clientId: clientId,
            clientAssertion: assertion,
          );
  }
}
