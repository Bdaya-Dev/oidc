// Whether a failed signature check says anything about the token. Not exported.

import 'dart:async';
import 'dart:convert';

import 'package:jose_plus/jose.dart';

import 'exception.dart';

/// Holds true for a verification error that may only mean that the keys at
/// hand were out of date, or that there were none. Read it with [oidcIsMarked].
final Expando<bool> oidcKeysNotCurrent = Expando<bool>();

/// Holds true for an error that says an ID token failed a check: its
/// signature with current keys, its encoding or a claim. An error that stopped
/// the check from happening is not one.
final Expando<bool> oidcTokenRejected = Expando<bool>();

/// Holds true for the error of a refresh answer that failed verification. The
/// provider could be reached, and the refresh token was not refused.
final Expando<bool> oidcAnswerRejected = Expando<bool>();

/// Holds true for those of [oidcKeysNotCurrent] where there was no key at all.
/// Read it with [oidcIsMarked].
final Expando<bool> oidcNoKeys = Expando<bool>();

/// Holds the ID token for a verification error that says that none of the keys
/// at hand has the id of the one that signed it. Read it with
/// [oidcUnknownSignerOf].
final Expando<String> _unknownSigner = Expando<String>();

/// Holds, for a verification error, the key set URLs that were refused, if any.
/// Read it with [oidcMarkOf].
final Expando<Set<Uri>> oidcRefusedKeyUrls = Expando<Set<Uri>>();

/// Whether [error] can carry a mark. An [Expando] refuses strings, numbers,
/// booleans and records.
bool _canMark(Object error) =>
    error is! String && error is! num && error is! bool && error is! Record;

/// The mark that [error] carries in [marks], if any.
T? oidcMarkOf<T extends Object>(Expando<T> marks, Object error) =>
    _canMark(error) ? marks[error] : null;

/// Whether [error] carries a mark in [marks].
bool oidcIsMarked(Expando<bool> marks, Object error) =>
    oidcMarkOf(marks, error) ?? false;

/// The ID token that [error] says was signed with a key other than those at
/// hand, or null when [error] says something else.
String? oidcUnknownSignerOf(Object error) =>
    _canMark(error) ? _unknownSigner[error] : null;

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

  /// Whether a key source failed. A refused URL doesn't count, see [refusals].
  bool failed = false;

  /// The key set URLs that were refused, with their errors. Their keys stay
  /// unknown, and loading them again would not help.
  final Map<Uri, Object> refusals = {};

  /// Whether the last lookup ended without a key that fits. It is stopped at the
  /// first key that does.
  bool noKeyFits = false;

  /// Whether a key set without any key was loaded.
  bool emptyKeySet = false;

  /// Whether there was any key, also one that doesn't fit the token, such as a
  /// key of another type. If only those are left, the key that signed the token
  /// is gone, and waiting for it would not help. Only a client secret doesn't
  /// count for a token signed with a key pair.
  bool anyKey = false;

  /// Whether the keys were loaded and none has the id of the one that signed
  /// the token.
  bool get _signerUnknown =>
      consulted && !failed && !storedCopyUsed && !offered && anyKey;

  /// The first of the [refusals], when only those can explain why no key fits.
  ///
  /// A load that fails ends the lookup, and its error is thrown. A stored copy or
  /// an empty key set may be replaced, so a later attempt may work without the
  /// refused URLs.
  Object? get _refusalToBlame =>
      noKeyFits && !storedCopyUsed && !(emptyKeySet && !offered && !anyKey)
      ? refusals.values.firstOrNull
      : null;

  /// The error to report for this attempt, which ended with [error].
  Object errorToReport(Object error) => _refusalToBlame ?? error;

  /// Whether a failed check of this attempt is a definite answer, given
  /// whether it was the forced refetch.
  ///
  /// A token that never needed a key is wrong by itself. Otherwise the keys
  /// must be current, and either one of them was tried against the token or a
  /// forced refetch showed that none matches. Without any key there was nothing
  /// to match, and the keys of a refused URL might have matched.
  bool isDefinite({required bool refetched}) =>
      !consulted ||
      (_refusalToBlame == null &&
          ((!failed && !storedCopyUsed && offered) ||
              (_signerUnknown && refetched)));

  /// The [errorToReport] for [error], which ended this attempt to check
  /// [idToken], with the marks that say what it means.
  Object mark(
    Object error,
    StackTrace stackTrace, {
    required String idToken,
    required bool refetched,
  }) {
    final marked = oidcMarkable(errorToReport(error), stackTrace);
    if (isDefinite(refetched: refetched)) {
      oidcTokenRejected[marked] = true;
    } else {
      oidcKeysNotCurrent[marked] = true;
      if (!failed && !storedCopyUsed && !offered && !anyKey) {
        oidcNoKeys[marked] = true;
      }
    }
    if (refusals.isNotEmpty) {
      oidcRefusedKeyUrls[marked] = refusals.keys.toSet();
    }
    if (_signerUnknown) {
      _unknownSigner[marked] = idToken;
    }
    return marked;
  }
}

/// Passes [inner] on and records in [attempt] what it was asked and answered.
class OidcRecordingKeyStore extends JsonWebKeyStore {
  /// Records the lookups of [inner] in [attempt].
  OidcRecordingKeyStore(this.inner, this.attempt);

  /// The store that holds the keys.
  final JsonWebKeyStore inner;

  /// Where the lookups are recorded.
  final OidcKeyAttempt attempt;

  /// The last lookup.
  (JoseHeader, String)? _lookup;

  /// Records whether [inner] has any key that counts for
  /// [OidcKeyAttempt.anyKey], when the last lookup found none and no key set
  /// had one. Call it where that lookup ran.
  Future<void> lookForAnyKey() async {
    final lookup = _lookup;
    if (lookup == null || attempt.offered || attempt.failed || attempt.anyKey) {
      return;
    }
    final (header, operation) = lookup;
    // Key pairs may be replaced by others of another type, so any of them counts
    // for a token signed with one. A client secret counts only for its own kind.
    final algorithms = JsonWebAlgorithm.find(operation: operation);
    final withSecret = algorithms.any(
      (a) => a.name == header.algorithm && a.type == 'oct',
    );
    try {
      for (final algorithm in algorithms) {
        if (withSecret
            ? algorithm.name != header.algorithm
            : algorithm.type == 'oct') {
          continue;
        }
        final anyKeyFor = JoseHeader.fromJson(
          {...header.toJson(), 'alg': algorithm.name}..remove('kid'),
        );
        if (await inner
            .findJsonWebKeys(anyKeyFor, operation)
            .any((key) => key != null)) {
          attempt.anyKey = true;
          return;
        }
      }
    } on Object {
      // Then nothing is known about the keys.
    }
  }

  @override
  Stream<JsonWebKey?> findJsonWebKeys(JoseHeader header, String operation) {
    attempt
      ..consulted = true
      ..noKeyFits = false;
    _lookup = (header, operation);
    return inner
        .findJsonWebKeys(header, operation)
        .handleError((Object error, StackTrace stackTrace) {
          attempt.failed = true;
          Error.throwWithStackTrace(error, stackTrace);
        })
        .map((key) {
          attempt.offered = true;
          return key;
        })
        .transform(
          StreamTransformer.fromHandlers(
            handleDone: (sink) {
              attempt.noKeyFits = true;
              sink.close();
            },
          ),
        );
  }
}

/// Loads key sets with [inner] and records in [attempt] what came of it.
///
/// A refused URL is recorded and then read as a key set without keys, so that it
/// doesn't hide what happens to the others. Report
/// [OidcKeyAttempt.errorToReport] when no key fits.
class OidcRecordingKeySetLoader extends JsonWebKeySetLoader {
  /// Records the key sets of [inner] in [attempt].
  OidcRecordingKeySetLoader(this.inner, this.attempt);

  /// The loader that fetches them, or null for the default one.
  final JsonWebKeySetLoader? inner;

  /// Where they are recorded.
  final OidcKeyAttempt attempt;

  /// Each key set is loaded once, also for [OidcRecordingKeyStore.lookForAnyKey].
  final Map<Uri, JsonWebKeySet> _loaded = {};

  @override
  Future<JsonWebKeySet> read(Uri uri) async {
    if (_loaded[uri] case final keySet?) {
      return keySet;
    }
    final JsonWebKeySet keySet;
    try {
      keySet = await JsonWebKeySetLoader.runZoned(
        () => JsonWebKeySetLoader.current.read(uri),
        loader: inner,
      );
    } on OidcKeySetUrlRefusedException catch (e) {
      attempt.refusals[uri] = e;
      return _loaded[uri] = JsonWebKeySet.fromKeys(const []);
    }
    if (keySet.keys.isNotEmpty) {
      attempt.anyKey = true;
    } else {
      attempt.emptyKeySet = true;
    }
    return _loaded[uri] = keySet;
  }

  @override
  Future<String> readAsString(Uri uri) async => jsonEncode(await read(uri));
}
