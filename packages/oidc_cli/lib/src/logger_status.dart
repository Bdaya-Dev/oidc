import 'package:mason_logger/mason_logger.dart';

/// Status output that must stay off stdout.
extension OidcCliStatus on Logger {
  /// Writes a progress or diagnostic [message] to stderr, unstyled.
  ///
  /// Commands whose stdout is their result, such as `oidc token get`, use this
  /// for everything else, so `TOKEN=$(oidc token get)` captures only the
  /// token. Like [Logger.warn], it is silent below [Level.warning].
  void status(String message) => warn(message, tag: '', style: (m) => m);
}
