// Whether a failed signature check says anything about the token. Not exported.

import 'package:jose_plus/jose.dart';

import 'exception.dart';

/// Holds true for a verification error that may only mean that the keys at
/// hand were out of date. Read it with [oidcIsMarked].
final Expando<bool> oidcKeysNotCurrent = Expando<bool>();

/// Whether [error] can carry a mark. An [Expando] refuses strings, numbers,
/// booleans and records.
bool _canMark(Object error) =>
    error is! String && error is! num && error is! bool && error is! Record;

/// Whether [error] carries a mark in [marks].
bool oidcIsMarked(Expando<bool> marks, Object error) =>
    _canMark(error) && (marks[error] ?? false);

/// [error], or an [OidcException] holding it when it cannot carry a mark, so
/// that it can be marked and thrown on.
Object oidcMarkable(Object error, StackTrace stackTrace) => _canMark(error)
    ? error
    : OidcException(
        'A value that is not an exception was thrown.',
        internalException: error,
        internalStackTrace: stackTrace,
      );

/// What one verification attempt saw of the keys.
class OidcKeyAttempt {
  /// Whether the key store was asked for a key at all.
  bool consulted = false;

  /// Whether it offered one.
  bool offered = false;

  /// Whether a stored key set stood in for a fetch that failed.
  bool storedCopyUsed = false;

  /// Whether a key source failed.
  bool failed = false;

  /// Whether a failed check of this attempt is a definite answer, given
  /// whether it was the forced refetch.
  ///
  /// A token that never needed a key is wrong by itself. Otherwise the keys
  /// must be current, and either one of them was tried against the token or a
  /// forced refetch showed that none matches.
  bool isDefinite({required bool refetched}) =>
      !consulted || (!failed && !storedCopyUsed && (offered || refetched));
}

/// Passes [inner] on and records in [attempt] what it was asked and answered.
class OidcRecordingKeyStore extends JsonWebKeyStore {
  /// Records the lookups of [inner] in [attempt].
  OidcRecordingKeyStore(this.inner, this.attempt);

  /// The store that holds the keys.
  final JsonWebKeyStore inner;

  /// Where the lookups are recorded.
  final OidcKeyAttempt attempt;

  @override
  Stream<JsonWebKey?> findJsonWebKeys(JoseHeader header, String operation) {
    attempt.consulted = true;
    return inner
        .findJsonWebKeys(header, operation)
        .handleError((Object error, StackTrace stackTrace) {
          attempt.failed = true;
          Error.throwWithStackTrace(error, stackTrace);
        })
        .map((key) {
          attempt.offered = true;
          return key;
        });
  }
}
