// How long a provider asks to wait. Not exported.

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

/// The longest wait [oidcRetryAfter] returns. A larger number is a mistake, and
/// some would not fit a [Duration].
const oidcMaxRetryAfter = Duration(days: 365);

/// The wait that [response] asks for with `Retry-After` (RFC 9110 §10.2.3), in
/// seconds or as a date, or null when it has none that can be read.
///
/// A date is compared with the `Date` of the response, because the clock of the
/// device may be wrong. A browser hides both headers, unless the provider lists
/// them in `Access-Control-Expose-Headers`.
Duration? oidcRetryAfter(http.Response response) {
  final value = response.headers['retry-after']?.trim();
  if (value == null) {
    return null;
  }
  final Duration wait;
  if (RegExp(r'^\d+$').hasMatch(value)) {
    final seconds = int.tryParse(value);
    wait = seconds == null || seconds > oidcMaxRetryAfter.inSeconds
        ? oidcMaxRetryAfter
        : Duration(seconds: seconds);
  } else if (_parseDate(value) case final date?) {
    wait = date.difference(
      _parseDate(response.headers['date']) ?? clock.now(),
    );
  } else {
    return null;
  }
  if (wait.isNegative) {
    return Duration.zero;
  }
  return wait > oidcMaxRetryAfter ? oidcMaxRetryAfter : wait;
}

DateTime? _parseDate(String? value) {
  if (value == null) {
    return null;
  }
  try {
    return parseHttpDate(value);
  } on FormatException {
    return null;
  }
}
