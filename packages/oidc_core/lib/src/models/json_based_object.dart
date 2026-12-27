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
  /// Creates a request with the given [extra] parameters, or none when it is
  /// null.
  const JsonBasedRequest({
    Map<String, dynamic>? extra,
  }) : extra = extra ?? const {};

  /// Extra parameters to add to the request.
  @JsonKey(
    includeToJson: false,
    includeFromJson: false,
  )
  final Map<String, dynamic> extra;

  /// Sets the extra parameter [key] to [value].
  ///
  /// This writes to [extra], so it needs a modifiable map passed to the
  /// constructor. The default map can't be modified, and writing to it throws
  /// an [UnsupportedError].
  void operator []=(String key, dynamic value) => extra[key] = value;

  /// Returns the request parameters as a json map, starting with everything in
  /// [extra].
  @mustCallSuper
  @mustBeOverridden
  Map<String, dynamic> toMap() => {...extra};
}

/// A utility for holding an object that is generated from a json map.
abstract class JsonBasedResponse {
  ///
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

  @override
  String toString() => src.toString();

  /// gets a value from the [src] json
  dynamic operator [](String key) => src[key];
}
