import 'package:oidc_core/oidc_core.dart';

/// The groups a store keeps its entries in, so keys of different kinds never
/// collide.
///
/// {@category Storage}
enum OidcStoreNamespace {
  /// Stores ephemeral information, such as the current state id.
  session('session'),

  /// Stores states.
  ///
  /// on web, this MUST be stored in localStorage for the `samePage` navigation mode to work,
  /// since the html page has no access to the `OidcStore` object.
  ///
  /// the key MUST be in the format:
  /// `oidc.state.{key}`
  state('state'),

  /// Stores state responses.
  ///
  /// on web, the key MUST be in the format:
  /// `oidc.response.state.{key}`
  stateResponse('response.state'),

  /// Stores requests (mainly frontchannel logout).
  request('request'),

  /// Stores discovery documents and jwks as json
  discoveryDocument('discoveryDocument'),

  /// Identity Tokens, Access tokens, or any other token that requires
  /// secure storage.
  secureTokens('secureTokens');

  const OidcStoreNamespace(this.value);

  /// The name of this namespace, which store implementations use as part of the
  /// storage key.
  final String value;
}

/// An abstract interface for fetching data.
///
/// you can use [oidc_default_store](https://pub.dev/packages/oidc_default_store) for a persistent store (for production apps).
///
/// or `OidcMemoryStore` for a memory-only store (for CI/CD or CLI apps).
///
/// {@category Storage}
abstract interface class OidcReadOnlyStore {
  /// Prepares the store for use.
  ///
  /// Call it before any other method.
  Future<void> init();

  /// Returns every key saved in [namespace].
  ///
  /// [managerId] selects whose keys are returned: that manager's, or, when it
  /// is null, the keys saved without a manager id.
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  });

  /// Returns the values saved in [namespace] for [keys].
  ///
  /// Keys with no saved value are left out of the result. [managerId] selects
  /// whose values are read: that manager's, or, when it is null, the values
  /// saved without a manager id.
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  });
}

/// An abstract interface for storing/fetching data.
///
/// you can use [oidc_default_store](https://pub.dev/packages/oidc_default_store) for a persistent store (for production apps).
///
/// or `OidcMemoryStore` for a memory-only store (for CI/CD or CLI apps).
///
/// The `managerId` of its methods is the `id` of an `OidcUserManager`. A store
/// can build the names of its entries from it, as `OidcDefaultStore` and
/// `OidcWebStore` do. If your app saves entries of its own under a manager id,
/// choose one without a dot that isn't `keys`, `response` or the
/// [value][OidcStoreNamespace.value] of an [OidcStoreNamespace]. Otherwise two
/// entries can get the same name.
///
/// {@category Storage}
abstract interface class OidcStore extends OidcReadOnlyStore {
  /// Saves each entry of [values] in [namespace], replacing any value already
  /// saved under the same key.
  ///
  /// [managerId] selects where the entries are saved: for that manager, or,
  /// when it is null, without a manager id.
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  });

  /// Removes [keys] from [namespace].
  ///
  /// [managerId] selects where the keys are removed from: that manager's, or,
  /// when it is null, the ones saved without a manager id.
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  });
}

/// Convenience reads for the data this package keeps in an [OidcReadOnlyStore].
///
/// {@category Storage}
extension OidcReadOnlyStoreExt on OidcReadOnlyStore {
  /// gets a single key from a namespace.
  Future<String?> get(
    OidcStoreNamespace namespace, {
    required String key,
    String? managerId,
  }) {
    return getMany(
      namespace,
      keys: {key},
      managerId: managerId,
    ).then((value) => value.values.firstOrNull);
  }

  // Gets the current state from the session namespace.
  // Future<String?> getCurrentState() => get(
  //       OidcStoreNamespace.session,
  //       key: OidcConstants_AuthParameters.state,
  //     );

  /// Gets the current nonce from the session namespace.
  Future<String?> getCurrentNonce({String? managerId}) => get(
    OidcStoreNamespace.secureTokens,
    key: OidcConstants_AuthParameters.nonce,
    managerId: managerId,
  );

  /// Gets the stateData (value) of a [state] (key).
  Future<String?> getStateData(String state) => get(
    OidcStoreNamespace.state,
    key: state,
  );

  /// Gets the PKCE `code_verifier` for an in-flight authorization [state] from
  /// the [OidcStoreNamespace.secureTokens] namespace.
  ///
  /// This is the only source of the `code_verifier`. Returns null when absent —
  /// an unknown state, a flow whose verifier was already consumed, or one
  /// started by a pre-2.0.0 version that embedded it in the (plaintext)
  /// [OidcStoreNamespace.state] payload instead. Callers MUST NOT substitute a
  /// value from the state payload (reading the secret back out of the namespace
  /// it was deliberately moved off of undoes what
  /// [OidcStoreExt.setStateCodeVerifier] protects) nor from the authorization
  /// response (redirect parameters are shaped by whoever sent the redirect).
  /// Null simply means no `code_verifier` goes on the token request.
  Future<String?> getStateCodeVerifier(String state) => get(
    OidcStoreNamespace.secureTokens,
    key: _stateCodeVerifierKey(state),
  );

  /// Gets the stateData (value) of a [state] (key).
  Future<String?> getStateResponseData(String state) => get(
    OidcStoreNamespace.stateResponse,
    key: state,
  );

  /// Gets the saved front-channel logout request URI, or null when there is
  /// none.
  Future<String?> getCurrentFrontChannelLogoutRequest() => get(
    OidcStoreNamespace.request,
    key: OidcConstants_Store.frontChannelLogout,
  );

  /// Returns every saved state that has an authorization or end session
  /// response, keyed by state id.
  ///
  /// Each entry pairs the state data with the unprocessed response saved for
  /// it. Response entries whose state data no longer exists are left out.
  Future<Map<String, ({String stateData, String stateResponse})>>
  getStatesWithResponses() async {
    final responseKeys = await getAllKeys(OidcStoreNamespace.stateResponse);
    if (responseKeys.isEmpty) {
      return {};
    }
    final allResponses = await getMany(
      OidcStoreNamespace.stateResponse,
      keys: responseKeys,
    );
    if (allResponses.isEmpty) {
      return {};
    }
    final allData = await getMany(
      OidcStoreNamespace.state,
      keys: allResponses.keys.toSet(),
    );
    allResponses.removeWhere((key, value) => !allData.containsKey(key));
    return allResponses.map(
      (key, value) => MapEntry(
        key,
        (stateData: allData[key]!, stateResponse: value),
      ),
    );
  }
}

/// Convenience writes for the data this package keeps in an [OidcStore].
///
/// {@category Storage}
extension OidcStoreExt on OidcStore {
  /// Sets a single key to the store.
  Future<void> set(
    OidcStoreNamespace namespace, {
    required String key,
    required String value,
    String? managerId,
  }) {
    return setMany(
      namespace,
      values: {key: value},
      managerId: managerId,
    );
  }

  /// Removes a single key from the store.
  Future<void> remove(
    OidcStoreNamespace namespace, {
    required String key,
    String? managerId,
  }) {
    return removeMany(
      namespace,
      keys: {key},
      managerId: managerId,
    );
  }

  /// Sets the current nonce from the secureTokens namespace.
  ///
  /// Sending null will remove the key.
  Future<void> setCurrentNonce(String? nonce, {String? managerId}) =>
      nonce == null
      ? remove(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_AuthParameters.nonce,
          managerId: managerId,
        )
      : set(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_AuthParameters.nonce,
          value: nonce,
          managerId: managerId,
        );

  /// Sets the [stateData] (value) of a [state] (key).
  ///
  /// if [stateData] (value) is null, the [state] (key) will be removed.
  Future<void> setStateData({
    required String state,
    required String? stateData,
  }) => stateData == null
      ? remove(
          OidcStoreNamespace.state,
          key: state,
        )
      : set(
          OidcStoreNamespace.state,
          key: state,
          value: stateData,
        );

  /// Persists the PKCE `code_verifier` for an in-flight authorization [state]
  /// in the [OidcStoreNamespace.secureTokens] namespace, keyed by the state id.
  ///
  /// The `code_verifier` is secret-grade: an attacker who captures it together
  /// with the authorization `code` can complete the token exchange (RFC 7636
  /// §1). Persisting it in `secureTokens` (encrypted at rest on web via
  /// `OidcWebStore`, secure-storage-backed on mobile/desktop via
  /// `OidcDefaultStore`) instead of the plaintext [OidcStoreNamespace.state]
  /// payload closes that at-rest exposure on every platform — the same posture
  /// the nonce already gets via [setCurrentNonce].
  ///
  /// if [codeVerifier] (value) is null, the entry is removed; call this after a
  /// flow completes (or when clearing a stale state) so the secret does not
  /// outlive the short-lived flow.
  Future<void> setStateCodeVerifier({
    required String state,
    required String? codeVerifier,
  }) => codeVerifier == null
      ? remove(
          OidcStoreNamespace.secureTokens,
          key: _stateCodeVerifierKey(state),
        )
      : set(
          OidcStoreNamespace.secureTokens,
          key: _stateCodeVerifierKey(state),
          value: codeVerifier,
        );

  /// Sets the [stateData] (value) of a [state] (key).
  ///
  /// if [stateData] (value) is null, the [state] (key) will be removed.
  Future<void> setStateResponseData({
    required String state,
    required String? stateData,
  }) => stateData == null
      ? remove(
          OidcStoreNamespace.stateResponse,
          key: state,
        )
      : set(
          OidcStoreNamespace.stateResponse,
          key: state,
          value: stateData,
        );

  /// Removes the stored state-response (the unprocessed redirect [Uri]) for a
  /// [state] (key) from the [OidcStoreNamespace.stateResponse] namespace.
  Future<void> removeStateResponseData(String state) => setStateResponseData(
    state: state,
    stateData: null,
  );

  /// Saves the front-channel logout request URI, or removes it when [value]
  /// is null.
  Future<void> setCurrentFrontChannelLogoutRequest(String? value) =>
      value == null
      ? remove(
          OidcStoreNamespace.request,
          key: OidcConstants_Store.frontChannelLogout,
        )
      : set(
          OidcStoreNamespace.request,
          key: OidcConstants_Store.frontChannelLogout,
          value: value,
        );
}

/// The [OidcStoreNamespace.secureTokens] key under which the PKCE
/// `code_verifier` for an in-flight authorization [state] is persisted.
///
/// The state id (a UUID) namespaces the entry so concurrent authorization
/// flows never collide, and the `code_verifier.` prefix keeps it distinct from
/// the token/nonce entries that share the namespace.
String _stateCodeVerifierKey(String state) =>
    '${OidcConstants_AuthParameters.codeVerifier}.$state';
