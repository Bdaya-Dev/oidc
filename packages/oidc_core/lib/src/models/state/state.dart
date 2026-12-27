// coverage:ignore-file
import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:uuid/uuid.dart';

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
  }) : id = id ?? const Uuid().v4(),
       createdAt = createdAt ?? clock.now();

  ///
  factory OidcState.fromStorageString(String storageString) {
    try {
      final src = jsonDecode(storageString) as Map<String, dynamic>;
      switch (src[OidcConstants_Store.operationDiscriminator]) {
        case OidcConstants_OperationDiscriminators.authorize:
          return OidcAuthorizeState.fromJson(src);
        case OidcConstants_OperationDiscriminators.endSession:
          return OidcEndSessionState.fromJson(src);
        default:
          throw const OidcException('unknown state type.');
      }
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

  ///
  @JsonKey(name: 'created_at')
  final DateTime createdAt;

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
  String toStorageString() => jsonEncode(toJson());

  ///
  static Future<void> clearStaleState({
    required OidcStore store,
    required Duration age,
  }) async {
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
        pending.add(() async {
          try {
            await store.remove(OidcStoreNamespace.stateResponse, key: key);
            // #324 item 20: also drop the secureTokens `code_verifier` keyed
            // by this stale state, so an abandoned flow doesn't leave the
            // secret behind.
            await store.setStateCodeVerifier(state: key, codeVerifier: null);
            await store.remove(OidcStoreNamespace.state, key: key);
          } on Object catch (e, st) {
            _staleStateLogger.warning(
              'Failed to remove a stale state; it is retried by the next sweep.',
              // A store error can quote the key, so only its type is logged.
              e.runtimeType,
              st,
            );
          }
        }());
      }
    }
    await Future.wait(pending);
  }
}
