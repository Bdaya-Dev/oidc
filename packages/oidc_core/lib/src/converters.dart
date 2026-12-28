import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/src/utils.dart';

///
class OidcNumericDateConverter extends JsonConverter<DateTime, int> {
  ///
  const OidcNumericDateConverter();

  @override
  DateTime fromJson(int json) {
    return DateTime.fromMillisecondsSinceEpoch(
      json * 1000,
      isUtc: true,
    );
  }

  @override
  int toJson(DateTime object) {
    return (object.millisecondsSinceEpoch / 1000).ceil();
  }
}

///
class OidcDurationSecondsConverter extends JsonConverter<Duration, int> {
  ///
  const OidcDurationSecondsConverter();

  @override
  Duration fromJson(int json) {
    return Duration(seconds: OidcInternalUtilities.capDurationSeconds(json));
  }

  @override
  int toJson(Duration object) {
    return object.inSeconds;
  }
}
