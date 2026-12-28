import 'package:json_annotation/json_annotation.dart';
import 'package:meta/meta.dart';

///
Map<dynamic, dynamic> readSrcMap(Map<dynamic, dynamic> src, String key) {
  return src;
}

/// The base class of the request models that carry extra parameters.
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

  /// Sets an extra parameter.
  void operator []=(String key, dynamic value) => extra[key] = value;

  /// The parameters to send, including [extra].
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
