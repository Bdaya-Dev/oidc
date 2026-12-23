/// Where the access token goes in a request to the UserInfo endpoint (OpenID
/// Connect Core 1.0, section 5.3.1).
enum OidcUserInfoAccessTokenLocations {
  /// Sends the token in the `Authorization` header, as `Bearer` or, when DPoP is
  /// in use, `DPoP`.
  authorizationHeader,

  /// Sends the token as the `access_token` form parameter. Requires the POST
  /// request method.
  formParameter,
}
