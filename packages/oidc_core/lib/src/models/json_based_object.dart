import 'package:json_annotation/json_annotation.dart';
import 'package:meta/meta.dart';

///
Map<dynamic, dynamic> readSrcMap(Map<dynamic, dynamic> src, String key) {
  return src;
}

/// A base class for a request whose parameters are serialized to a json map.
///
/// Subclasses add their own fields to [toMap], next to the entries of [extra].
/// When a field and [extra] use the same key, the subclass decides which value
/// is sent: authorization, token, device authorization and end session requests
/// send the value from [extra]; introspection, revocation and client
/// registration requests send the field.
abstract class JsonBasedRequest {
  /// Creates a request with a copy of the given [extra] parameters, so
  /// parameters can be added to it and no two requests share a map.
  JsonBasedRequest({
    Map<String, dynamic>? extra,
  }) : extra = {...?extra};

  /// Extra parameters to add to the request.
  @JsonKey(
    includeToJson: false,
    includeFromJson: false,
  )
  final Map<String, dynamic> extra;

  /// Sets the extra parameter [key] to [value].
  void operator []=(String key, dynamic value) => extra[key] = value;

  /// Returns the request parameters as a json map, starting with everything in
  /// [extra].
  @mustCallSuper
  @mustBeOverridden
  Map<String, dynamic> toMap() => {...extra};
}

/// A utility for holding an object that is generated from a json map.
abstract class JsonBasedResponse {
  /// Creates a response that wraps [src].
  const JsonBasedResponse({
    required this.src,
  });

  /// The source json object.
  @JsonKey(
    name: '',
    includeFromJson: true,
    includeToJson: false,
    readValue: readSrcMap,
  )
  final Map<String, dynamic> src;

  /// The type and the names of the fields in [src]. Values are left out: they
  /// can be tokens, codes or personal data, under any name a provider chooses.
  /// Read them from [src].
  @override
  String toString() =>
      '$runtimeType(${src.isEmpty ? 'no fields' : 'fields: ${src.keys.join(', ')}'})';

  /// gets a value from the [src] json
  dynamic operator [](String key) => src[key];
}
