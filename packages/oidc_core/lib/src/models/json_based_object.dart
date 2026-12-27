import 'package:json_annotation/json_annotation.dart';
import 'package:meta/meta.dart';

///
Map<dynamic, dynamic> readSrcMap(Map<dynamic, dynamic> src, String key) {
  return src;
}

/// The base class of the request models that carry extra parameters.
abstract class JsonBasedRequest {
  /// Creates a request with the given [extra] parameters.
  const JsonBasedRequest({
    Map<String, dynamic>? extra,
  }) : extra = extra ?? const {};

  /// Extra parameters to add to the request.
  @JsonKey(
    includeToJson: false,
    includeFromJson: false,
  )
  final Map<String, dynamic> extra;

  /// Sets an extra parameter.
  ///
  /// Throws an [UnsupportedError] if the request was created without [extra].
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

  @override
  String toString() => src.toString();

  /// gets a value from the [src] json
  dynamic operator [](String key) => src[key];
}
