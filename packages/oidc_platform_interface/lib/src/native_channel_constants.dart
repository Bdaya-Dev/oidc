/// Shared constants for the first-party native browser transport
/// (`oidc_android` / `oidc_darwin`).
///
/// The Dart<->native message transport is the Pigeon-generated
/// `OidcAndroidHostApi` / `OidcAppleHostApi` (see `oidc_native.g.dart`); Pigeon
/// owns the channel names. The constants below remain the single source of
/// truth for the method labels and error codes the native plugins use, which
/// the native code (Kotlin `OidcPlugin.kt`, Swift `OidcPlugin.swift`) must keep
/// BYTE-FOR-BYTE identical to the values declared here.
library;

/// Logical method names for the native browser primitive.
///
/// These match the Pigeon `OidcAndroidHostApi` method names and are also used
/// as human-readable labels when wrapping native failures into an
/// `OidcException` (e.g. "Native authorize failed (...)").
abstract final class OidcNativeMethods {
  /// Open the authorization URL and capture the redirect.
  static const String authorize = 'authorize';

  /// Open the end-session URL and capture the redirect.
  static const String endSession = 'endSession';

  /// Cancel any in-flight native session.
  static const String cancel = 'cancel';
}

/// Error codes returned by the native plugins via Pigeon `PigeonError` /
/// `FlutterError` (surfaced Dart-side as a `PlatformException.code`).
///
/// Kept in sync with `OidcPlugin.kt` / `OidcPlugin.swift`.
abstract final class OidcNativeErrorCodes {
  /// The user dismissed the browser before completing the flow, or Dart
  /// cancelled it (`cancel()`). Treated as a benign `null` result (matching the
  /// cancellation contract of the other platforms).
  static const String userCancelled = 'USER_CANCELLED';

  /// iOS/macOS only: the presentation context was closed/invalid (the iOS +
  /// Azure "-3" end-session case), which for logout means the session simply
  /// ended.
  static const String presentationContextInvalid =
      'PRESENTATION_CONTEXT_INVALID';

  /// The flow's `flowTimeoutSeconds` expired before a redirect arrived.
  /// Surfaced as an `OidcFlowTimeoutException`, so a timeout is not mistaken
  /// for a user cancel.
  static const String timeout = 'TIMEOUT';

  /// A new native call replaced this one while it was still in flight
  /// (native "newest wins"). The Dart coordinator never sends a second call
  /// while one is in flight, so this only happens when something else drives
  /// the host API. Surfaced as an `OidcInteractionSupersededException`.
  static const String superseded = 'SUPERSEDED';
}
