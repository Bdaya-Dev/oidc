// coverage:ignore-file
import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/nonce.dart';

part 'state.g.dart';

final _staleStateLogger = Logger('OidcState');

/// Base class for any state
@JsonSerializable(
  createFactory: false,
  createToJson: true,
  converters: OidcInternalUtilities.commonConverters,
)
class OidcState {
  ///
  OidcState({
    required this.operationDiscriminator,
    String? id,
    DateTime? createdAt,
    this.data,
    this.managerId,
  }) : id = id ?? oidcGenerateNonce(),
       _createdAt = createdAt ?? clock.now();

  ///
  factory OidcState.fromStorageString(String storageString) {
    try {
      final src = jsonDecode(storageString) as Map<String, dynamic>;
      final state = switch (src[OidcConstants_Store.operationDiscriminator]) {
        OidcConstants_OperationDiscriminators.authorize =>
          OidcAuthorizeState.fromJson(src),
        OidcConstants_OperationDiscriminators.endSession =>
          OidcEndSessionState.fromJson(src),
        _ => throw const OidcException('unknown state type.'),
      };
      if (src[_exactCreatedAtKey] case final int microseconds) {
        state._createdAt = DateTime.fromMicrosecondsSinceEpoch(
          microseconds,
          isUtc: true,
        );
      }
      return state;
    } on FormatException catch (e, st) {
      // Its own text would quote the stored state, nonce or a URL.
      throw OidcException(
        'The stored state could not be decoded.',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  ///
  @JsonKey(name: 'id')
  final String id;

  /// The member that has [createdAt] in microseconds. `created_at` has whole
  /// seconds, rounded up, and older versions can't read anything else there.
  static const _exactCreatedAtKey = 'created_at_us';

  // Only [OidcState.fromStorageString] sets it, before anyone has the state.
  DateTime _createdAt;

  /// When the operation began.
  ///
  /// [toStorageString] keeps it exactly, [toJson] in whole seconds.
  @JsonKey(name: 'created_at')
  DateTime get createdAt => _createdAt;

  ///
  @JsonKey(
    name: OidcConstants_Store.operationDiscriminator,
    includeToJson: true,
    includeFromJson: true,
  )
  final String operationDiscriminator;

  /// The id of the manager that created this state, or null when it was created
  /// without one.
  @JsonKey(
    name: OidcConstants_Store.managerId,
    includeToJson: true,
    includeFromJson: true,
  )
  final String? managerId;

  /// custom "state", which can be used by a caller to have "data" round tripped
  ///
  /// it MUST be json encodable.
  @JsonKey(name: 'data')
  final dynamic data;

  ///
  Map<String, dynamic> toJson() => _$OidcStateToJson(this);

  ///
  String toStorageString() => jsonEncode({
    ...toJson(),
    _exactCreatedAtKey: createdAt.microsecondsSinceEpoch,
  });

  ///
  static Future<void> clearStaleState({
    required OidcStore store,
    required Duration age,
  }) async {
    Future<void> attempt(Future<void> Function() remove) async {
      try {
        await remove();
      } on Object catch (e, st) {
        _staleStateLogger.warning(
          'Failed to remove a stale state; it is retried by the next sweep.',
          // A store error can quote the key, so only its type is logged.
          e.runtimeType,
          st,
        );
      }
    }

    final cutoff = clock.now().toUtc().subtract(age);
    final keys = await store.getAllKeys(OidcStoreNamespace.state);
    final pending = <Future<void>>[];
    for (final key in keys) {
      final item = await store.get(OidcStoreNamespace.state, key: key);
      var remove = false;
      if (item != null) {
        try {
          final state = OidcState.fromStorageString(item);
          if (state.createdAt.isBefore(cutoff)) {
            remove = true;
          }
        } on Object {
          remove = true;
        }
      } else {
        remove = true;
      }

      if (remove) {
        // Dependents first, the state key (the one this sweep enumerates)
        // last: if a delete fails the chain stops there, the state key
        // survives, and the next sweep retries the whole chain.
        pending.add(
          attempt(() async {
            await store.remove(OidcStoreNamespace.stateResponse, key: key);
            // #324 item 20: also drop the secureTokens `code_verifier` keyed
            // by this stale state, so an abandoned flow doesn't leave the
            // secret behind.
            await store.setStateCodeVerifier(state: key, codeVerifier: null);
            await store.remove(OidcStoreNamespace.state, key: key);
          }),
        );
      }
    }
    await Future.wait(pending);
    await attempt(() async {
      // The redirect page may store an answer just after its state was removed.
      // Nothing uses it then. An answer is never stored before its state.
      final answers = await store.getAllKeys(OidcStoreNamespace.stateResponse);
      if (answers.isEmpty) {
        return;
      }
      final states = await store.getMany(
        OidcStoreNamespace.state,
        keys: answers,
      );
      final unused = answers.difference(states.keys.toSet());
      if (unused.isNotEmpty) {
        await store.removeMany(OidcStoreNamespace.stateResponse, keys: unused);
      }
    });
  }
}
