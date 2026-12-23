import 'package:clock/clock.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';

part 'token.g.dart';

/// Represents a serializable token.
///
/// The only thing required for this token is its [creationTime], which
/// represents the reference date of the [expiresIn] duration.
///
/// {@category User manager}
/// {@category Protocol endpoints}
@JsonSerializable(
  createFactory: true,
  createToJson: true,
  explicitToJson: true,
  includeIfNull: false,
  createFieldMap: true,
)
class OidcToken {
  /// Creates a token. Only [creationTime] is required.
  OidcToken({
    required this.creationTime,
    this.scope,
    this.accessToken,
    this.tokenType,
    this.idToken,
    this.expiresIn,
    this.refreshToken,
    this.extra,
    this.sessionState,
  });

  /// Parses a token from the JSON written by [toJson].
  factory OidcToken.fromJson(Map<String, dynamic> src) =>
      _$OidcTokenFromJson(src);

  /// Creates a token from a token endpoint [response].
  ///
  /// [sessionState], when non-null, is stored as the token's `session_state`. [creationTime]
  /// defaults to the current UTC time and becomes the reference date of
  /// [expiresIn]. When [overrideExpiresIn] is given it replaces the response's
  /// `expires_in`. Members of the response this class does not model end up in
  /// [extra].
  factory OidcToken.fromResponse(
    OidcTokenResponse response, {
    required String? sessionState,
    DateTime? creationTime,
    Duration? overrideExpiresIn,
  }) {
    creationTime ??= clock.now().toUtc();
    return OidcToken.fromJson({
      // The retained-id_token marker is internal state written by
      // `OidcUser.replaceToken`, never something a response may set: a
      // response carrying it would otherwise switch off the expiry and
      // `at_hash` / `c_hash` checks for its own id_token. See
      // [idTokenRetainedFromPriorResponse].
      ...Map.of(response.src)..remove(OidcConstants_Store.allowExpiredIdToken),
      OidcConstants_AuthParameters.expiresIn: ?overrideExpiresIn?.inSeconds,
      OidcConstants_Store.expiresInReferenceDate: creationTime
          .toIso8601String(),
      OidcConstants_AuthParameters.sessionState: ?sessionState,
    });
  }

  /// The `scope` parameter (RFC 6749, section 5.1), stored as a list.
  ///
  /// Null when the server omitted it.
  @JsonKey(
    name: OidcConstants_AuthParameters.scope,
    fromJson: OidcInternalUtilities.splitSpaceDelimitedStringNullable,
    toJson: OidcInternalUtilities.joinSpaceDelimitedList,
  )
  List<String>? scope;

  /// OPTIONAL.
  ///
  /// The access token issued by the authorization server.
  @JsonKey(name: OidcConstants_AuthParameters.accessToken)
  String? accessToken;

  /// REQUIRED.
  ///
  /// The type of the access token issued.
  ///
  /// Value is case insensitive.
  @JsonKey(name: OidcConstants_AuthParameters.tokenType)
  String? tokenType;

  /// REQUIRED, in the OIDC spec.
  ///
  /// ID Token value associated with the authenticated session.
  @JsonKey(name: OidcConstants_AuthParameters.idToken)
  String? idToken;

  /// Whether this token has a non-empty [idToken].
  bool get isOidc => idToken?.isNotEmpty ?? false;

  /// Whether [idToken] was kept from an earlier response instead of being
  /// issued in the response that produced this token.
  ///
  /// This happens when a response for a signed-in user has no `id_token`,
  /// typically a refresh (OpenID Connect Core §12.2): `OidcUser.replaceToken`
  /// keeps the previous id_token and records the fact in [extra], and
  /// [toJson] persists it, so the fact survives an app restart.
  ///
  /// Validation reads it for two reasons:
  ///
  /// * The kept id_token may expire before the session does, so an expired
  ///   `exp` is not an error for it ([allowExpiredIdToken]).
  /// * Its `at_hash` / `c_hash` were computed for the tokens of the response
  ///   that issued it, so they are never required. For a refresh response and
  ///   the stored session (`OidcIdTokenSource.refresh` / `storedSession`) they
  ///   are not compared with this token's [accessToken] either; any other
  ///   response still compares a hash the kept id_token carries.
  ///
  /// [OidcToken.fromResponse] never sets it, even when a response contains the
  /// key.
  bool get idTokenRetainedFromPriorResponse =>
      extra?[OidcConstants_Store.allowExpiredIdToken] == true;

  /// Whether an expired [idToken] is accepted. True exactly when
  /// [idTokenRetainedFromPriorResponse] is.
  bool get allowExpiredIdToken => idTokenRetainedFromPriorResponse;

  /// RECOMMENDED.
  ///
  /// The lifetime in seconds of the access token.
  ///
  /// For example, the value 3600 denotes that the access token will expire in
  /// one hour from the time the response was generated.
  ///
  /// If omitted, the authorization server SHOULD provide the expiration time
  /// via other means or document the default value.
  @JsonKey(
    name: OidcConstants_AuthParameters.expiresIn,
    fromJson: OidcInternalUtilities.durationFromJson,
    toJson: OidcInternalUtilities.durationToJson,
  )
  Duration? expiresIn;

  /// OPTIONAL.
  ///
  /// The refresh token, which can be used to obtain new access tokens based on
  /// the grant passed in the corresponding token request.
  @JsonKey(name: OidcConstants_AuthParameters.refreshToken)
  String? refreshToken;

  /// Store when this token was originally created.
  @JsonKey(
    name: OidcConstants_Store.expiresInReferenceDate,
    fromJson: OidcInternalUtilities.dateTimeFromJsonRequired,
    toJson: OidcInternalUtilities.dateTimeToJson,
    disallowNullValue: true,
  )
  DateTime creationTime;

  /// The received session state.
  @JsonKey(name: OidcConstants_AuthParameters.sessionState)
  String? sessionState;

  /// Members of the token JSON that have no typed field here.
  ///
  /// Written back by [toJson] next to the typed fields, so unmodelled response
  /// members survive storage.
  @JsonKey(
    includeFromJson: true,
    includeToJson: false,
    readValue: _readExtra,
  )
  Map<String, dynamic>? extra;

  /// Returns how long remains until the access token expires, or null.
  ///
  /// The result is null when [expiresIn] is null. It is negative once the token
  /// has expired. [now] defaults to the current UTC time, and
  /// [overrideCreationTime] replaces [creationTime] as the reference date.
  Duration? calculateExpiresInFromNow({
    DateTime? now,
    DateTime? overrideCreationTime,
  }) {
    now ??= clock.now().toUtc();

    final expiresIn = this.expiresIn;
    if (expiresIn == null) {
      return null;
    }
    final expiresAt = calculateExpiresAt(
      overrideCreationTime: overrideCreationTime,
    );
    if (expiresAt == null) {
      return null;
    }
    return expiresAt.difference(now);
  }

  /// Returns true if access token expired or is about to expire.
  bool isAccessTokenExpired({
    DateTime? now,
    DateTime? overrideCreationTime,
  }) {
    return isAccessTokenAboutToExpire(
      now: now,
      overrideCreationTime: overrideCreationTime,
      tolerance: Duration.zero,
    );
  }

  /// Returns true if access token expired or is about to expire.
  bool isAccessTokenAboutToExpire({
    DateTime? now,
    DateTime? overrideCreationTime,
    Duration tolerance = const Duration(minutes: 1),
  }) {
    now ??= clock.now().toUtc();
    final expAt = calculateExpiresAt(
      overrideCreationTime: overrideCreationTime,
    );
    final refreshTime = expAt?.difference(now);
    if (refreshTime == null) {
      return true;
    }
    return refreshTime < tolerance;
  }

  /// Calculates the expiry date of the access token from [expiresIn] and
  /// [overrideCreationTime].
  DateTime? calculateExpiresAt({DateTime? overrideCreationTime}) {
    final expiresIn = this.expiresIn;
    if (expiresIn == null) {
      return null;
    }
    final refDate = overrideCreationTime ?? creationTime;

    return refDate.add(expiresIn);
  }

  /// Returns a serializable json representation of this token.
  ///
  /// mainly used to store it.
  Map<String, dynamic> toJson() => {
    ..._$OidcTokenToJson(this),
    ...?extra,
  };
}

Object? _readExtra(Map<dynamic, dynamic> p1, String p2) {
  final processedKeys = _$OidcTokenFieldMap.values.toSet();
  return Map.fromEntries(
    p1.entries.where((element) => !processedKeys.contains(element.key)),
  ).cast<String, dynamic>();
}
