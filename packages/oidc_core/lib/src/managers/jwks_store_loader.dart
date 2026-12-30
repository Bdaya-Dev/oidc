import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:oidc_core/oidc_core.dart';

/// Appends a unique query parameter to [uri] so a request through it defeats
/// any HTTP/CDN-level response caching sitting in front of the JWKS
/// endpoint.
///
/// Used when forcing a live JWKS refetch after an id_token signature
/// verification failure whose `kid` could not be resolved against the
/// just-loaded key set — a possible in-flight key rotation (OpenID Connect
/// Core 1.0 §10.1.1 Rotation of Asymmetric Signing Keys). A plain repeated GET
/// to the same URL could otherwise be served from an edge cache that hasn't
/// picked up the rotated key yet.
Uri cacheBustJwksUri(Uri uri) => uri.replace(
  queryParameters: {
    ...uri.queryParameters,
    '_oidc_jwks_refresh': clock.now().toUtc().microsecondsSinceEpoch.toString(),
  },
);

final _logger = Logger('Oidc.JwksStoreLoader');

/// A [JsonWebKeySetLoader] that persists each fetched key set in an
/// [OidcStore] and falls back to that copy when the live `jwks_uri` fetch
/// fails.
///
/// The fetch fails when the request throws (for example without a network),
/// when the response status is not 2xx, or when a 2xx body is not a JWK Set (a
/// JSON object with a `keys` array). None of these replaces the stored copy.
/// The copy is served only while it is no older than [staleCacheMaxAge], and
/// not when the time it was stored at is unreadable or in the future. Without a
/// usable copy, the read throws [OidcKeySetUnavailableException], which carries
/// that error. An `http` URL whose host is not loopback is refused with an
/// [OidcKeySetUrlRefusedException]: nothing is fetched and no stored copy is
/// served.
///
/// Every successful read replaces the stored copy and restarts its age, even
/// when the in-memory cache answered it. A failed store write is logged, and
/// the key set just read is returned.
class OidcJwksStoreLoader extends DefaultJsonWebKeySetLoader {
  /// Creates a loader that persists key sets in [store].
  ///
  /// [cacheExpiry], [httpClient] and [timeout] are passed to the underlying
  /// [DefaultJsonWebKeySetLoader].
  OidcJwksStoreLoader({
    required this.store,
    this.staleCacheMaxAge = const Duration(days: 1),
    this.forceFresh = false,
    super.cacheExpiry,
    super.httpClient,
    super.timeout,
    this.onStoredCopyUsed,
  });

  /// Called when a fetch failed and the stored copy is returned instead.
  @internal
  final void Function()? onStoredCopyUsed;

  /// The store to check first for the cached jws
  final OidcStore store;

  /// Maximum age a persisted JWKS fallback may reach before it is treated as
  /// stale and refused.
  ///
  /// The persisted copy under [OidcStoreNamespace.discoveryDocument] is
  /// consulted ONLY when the live `jwks_uri` fetch fails; if its stored
  /// fetched-at timestamp is older than this, the cached key set is NOT served
  /// and the read throws (fail-closed). This bounds how long a
  /// rotated/compromised signing key can be trusted offline (OpenID Connect
  /// Core 1.0 §10.1.1 Rotation of Asymmetric Signing Keys).
  ///
  /// [Duration.zero]/negative disables the offline fallback entirely (any
  /// cached value is refused); a very large value reproduces the pre-fix
  /// unbounded behavior.
  final Duration staleCacheMaxAge;

  /// When `true`, the live fetch is issued against a [cacheBustJwksUri]
  /// variant of the requested uri (bypassing any HTTP/CDN cache in front of
  /// `jwks_uri`), while the persisted offline-fallback copy is still
  /// read/written under the canonical (non-busted) uri key.
  ///
  /// Set this for the ONE retry attempt after a signature verification
  /// failure whose id_token `kid` was absent from the just-loaded JWKS (see
  /// `OidcUser.fromIdToken`) — never for routine reads.
  final bool forceFresh;

  /// Sidecar key suffix that holds the epoch-millis fetched-at timestamp next
  /// to a persisted JWKS value. The suffix cannot collide with a real
  /// `jwks_uri` / discovery-URL key.
  static const _fetchedAtSuffix = '::oidc_jwks_fetched_at';

  @override
  Future<String> readAsString(Uri uri) async {
    final key = uri.toString();
    final sidecarKey = '$key$_fetchedAtSuffix';
    // Refused before the fallback below, so that a stored copy of a key set
    // that may not be fetched is not served either.
    try {
      checkKeySetUri(uri);
    } on JoseException catch (e, st) {
      _logger.warning(
        'The key set URL ${OidcInternalUtilities.redactUriForLog(uri)} is '
        'refused, so its keys are not used.',
        OidcInternalUtilities.errorForLog(e),
      );
      Error.throwWithStackTrace(
        OidcKeySetUrlRefusedException(uri: uri, cause: e, causeStackTrace: st),
        st,
      );
    }
    final String result;
    try {
      result = await super.readAsString(
        forceFresh ? cacheBustJwksUri(uri) : uri,
      );
    } catch (e, st) {
      // The persisted copy is an OFFLINE fallback only. Refuse to serve it past
      // [staleCacheMaxAge] so a rotated/compromised key is not trusted forever
      // when the live fetch keeps failing (OIDC Core §10.1.1).
      final cached = await _usableStoredCopy(key, sidecarKey);
      if (cached == null) {
        _logger.warning(
          'Fetching the JWKS from ${OidcInternalUtilities.redactUriForLog(uri)} failed and no stored copy can be used.',
          OidcInternalUtilities.errorForLog(e),
          st,
        );
        Error.throwWithStackTrace(
          OidcKeySetUnavailableException(
            uri: uri,
            cause: e,
            causeStackTrace: st,
          ),
          st,
        );
      }
      // Report the failed fetch even though the cached copy is served.
      _logger.warning(
        'Fetching the JWKS from ${OidcInternalUtilities.redactUriForLog(uri)} failed; using the stored copy.',
        OidcInternalUtilities.errorForLog(e),
      );
      onStoredCopyUsed?.call();
      return cached;
    }

    // A failed write must not discard the keys that were just fetched: the
    // stored copy is older, and may predate a key rotation.
    try {
      // Persist the JWKS alongside a fetched-at timestamp in one write so the
      // value and its age are co-stored. Always keyed by the CANONICAL uri
      // (not the cache-busted one), so a forced refetch refreshes the same
      // offline-fallback entry a normal read would use.
      await store.setMany(
        OidcStoreNamespace.discoveryDocument,
        values: {
          key: result,
          sidecarKey: clock.now().toUtc().millisecondsSinceEpoch.toString(),
        },
      );
    } on Object catch (e, st) {
      _logger.warning(
        'Storing the JWKS from ${OidcInternalUtilities.redactUriForLog(uri)} '
        'failed; it is used anyway.',
        // A store error can quote the key, a URL, so only its type is logged.
        e.runtimeType,
        st,
      );
    }
    return result;
  }

  /// The stored key set under [key], or `null` when there is none, it is too
  /// old, it is something else, or the store can't be read.
  Future<String?> _usableStoredCopy(String key, String sidecarKey) async {
    final Map<String, String> values;
    try {
      values = await store.getMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {key, sidecarKey},
      );
    } on Object catch (e, st) {
      // A store error can quote the key, a URL, so only its type is logged.
      _logger.warning('Reading the stored JWKS failed.', e.runtimeType, st);
      return null;
    }
    final age = _ageOf(values[sidecarKey]);
    if (age == null ||
        staleCacheMaxAge <= Duration.zero ||
        age > staleCacheMaxAge) {
      // Unknown age, fallback disabled (zero/negative max-age) or stale beyond
      // the allowed window: do NOT serve the cached key set.
      return null;
    }
    final cached = values[key];
    return cached != null && _isKeySet(cached) ? cached : null;
  }

  /// How long ago [fetchedAt], a stored timestamp, was, or `null` when that is
  /// unknown: it is missing, not a number, no date, or in the future. Trusting a
  /// future one would serve the copy until the clock got there.
  static Duration? _ageOf(String? fetchedAt) {
    // What `DateTime.fromMillisecondsSinceEpoch` takes at most.
    const limit = 8640000000000000;
    final millis = fetchedAt == null ? null : int.tryParse(fetchedAt);
    if (millis == null || millis < -limit || millis > limit) {
      return null;
    }
    final age = clock.now().toUtc().difference(
      DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
    );
    return age.isNegative ? null : age;
  }

  /// Whether [document] is a JWK Set, by the rule that a fetched one has to
  /// meet as well. Older versions stored whatever the `jwks_uri` answered.
  static bool _isKeySet(String document) {
    try {
      final decoded = jsonDecode(document);
      return decoded is Map && decoded['keys'] is List;
    } on FormatException {
      return false;
    }
  }
}

/// A one-shot [JsonWebKeySetLoader] used to force a live, cache-busted JWKS
/// refetch when no [OidcStore] is available to persist an offline fallback
/// copy — the `cacheStore`-less `OidcUser.fromIdToken` path.
///
/// A fresh instance's own (per-instance) HTTP response cache starts empty, so
/// pairing it with [cacheBustJwksUri] guarantees the request bypasses BOTH
/// this loader's cache and any HTTP/CDN cache in front of the `jwks_uri` —
/// unlike the long-lived, process-wide default loader
/// ([JsonWebKeySetLoader.current]'s fallback when no loader is zoned in),
/// whose in-memory TTL cache (default 5 minutes, longer when the OP sends a
/// generous `Cache-Control`/`Expires`) can otherwise mask a just-rotated
/// signing key for its full cache lifetime.
class OidcForceFreshJwksLoader extends DefaultJsonWebKeySetLoader {
  /// Creates a loader that sends requests through [httpClient], or through a
  /// default client when it is omitted.
  OidcForceFreshJwksLoader({super.httpClient, super.timeout});

  @override
  Future<String> readAsString(Uri uri) =>
      super.readAsString(cacheBustJwksUri(uri));
}
