// ignore_for_file: sort_constructors_first

/// Typed, observable events emitted by the first-party native browser layer
/// (`oidc_android` Custom Tabs / `oidc_darwin`
/// `ASWebAuthenticationSession`).
///
/// These are [OidcEvent]s, so consumers observe them through the **existing**
/// `OidcUserManager.events()` stream alongside token/offline/logout events —
/// there is no separate observability API. They give visibility into the
/// native flow (which browser/session was used, when the redirect arrived,
/// granular failures) without leaking platform internals or secrets.
library;

import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/src/native_channel_constants.dart';

/// Whether the native session was a standard or ephemeral (incognito) one.
enum OidcNativeSessionType {
  /// Shares cookies/cache with the user's browser session.
  standard,

  /// Ephemeral / incognito (no shared cookies/cache).
  ephemeral,

  /// Unknown / not reported.
  unknown,
}

/// How the redirect was captured.
enum OidcRedirectCaptureMode {
  /// Android Auth Tab (browser returns the redirect via an ActivityResult).
  authTab,

  /// Android Custom Tabs + the plugin-owned `OidcRedirectActivity`.
  customTabsRedirectActivity,

  /// iOS/macOS `ASWebAuthenticationSession` completion handler.
  asWebAuthenticationSession,

  /// Unknown / not reported.
  unknown,
}

/// Typed bucket for a native failure.
enum OidcNativeErrorKind {
  /// The user dismissed the browser.
  userCancelled,

  /// iOS/macOS: no presentation context was provided.
  presentationContextNotProvided,

  /// iOS/macOS: the presentation context was invalid/closed.
  presentationContextInvalid,

  /// The session failed to start (`canStart`/`start()` returned false).
  startFailed,

  /// Android Auth Tab: https App-Links verification failed.
  verificationFailed,

  /// Android Auth Tab: https App-Links verification timed out.
  verificationTimedOut,

  /// Android: no Custom Tabs / browser provider available.
  noBrowserAvailable,

  /// Anything else — consult [OidcNativeError.nativeDomain]/`nativeCode`/`raw`.
  platformError,
}

/// A structured native error preserving the original platform detail.
class OidcNativeError {
  ///
  const OidcNativeError({
    required this.kind,
    this.nativeDomain,
    this.nativeCode,
    this.message,
    this.raw = const {},
  });

  /// Typed classification.
  final OidcNativeErrorKind kind;

  /// e.g. `ASWebAuthenticationSessionErrorDomain` (iOS/macOS).
  final String? nativeDomain;

  /// Raw `NSError.code` / Android `AuthResult` result code.
  final int? nativeCode;

  /// Human-readable message.
  final String? message;

  /// Escape hatch for unmodeled detail.
  final Map<String, Object?> raw;

  /// Parses a native error map.
  factory OidcNativeError.fromMap(Map<Object?, Object?> map) {
    return OidcNativeError(
      kind: _errorKind(map['kind'] as String?),
      nativeDomain: map['nativeDomain'] as String?,
      nativeCode: (map['nativeCode'] as num?)?.toInt(),
      message: _redacted(map['message'] as String?),
      raw: (map['raw'] as Map?)?.cast<String, Object?>() ?? const {},
    );
  }

  @override
  String toString() => 'OidcNativeError(${kind.name}, domain: $nativeDomain, '
      'code: $nativeCode, message: ${_redacted(message)})';

  static String? _redacted(String? text) => text == null
      ? null
      // ignore: invalid_use_of_internal_member
      : OidcInternalUtilities.redactUrlsInText(text);
}

/// Base type for native browser-layer events. An [OidcEvent], so it flows
/// through `OidcUserManager.events()`. Sealed so a Dart `switch` is exhaustive.
sealed class OidcNativeBrowserEvent extends OidcEvent {
  ///
  const OidcNativeBrowserEvent({
    required super.at,
    this.flowId,
    this.ownerId,
    super.additionalInfo,
  });

  /// Correlates events belonging to one authorize/endSession invocation.
  final String? flowId;

  /// The owner of the flow this event belongs to: the
  /// `interactionOwnerId` of the manager that started it.
  ///
  /// `oidc_android` and `oidc_darwin` set it on the events of
  /// `nativeBrowserEvents()`, and each `OidcUserManager.events()` stream only
  /// receives events with its own owner. `null` for a flow started without a
  /// manager, or when the platform could not attribute the event.
  final String? ownerId;

  /// A copy of this event attributed to [ownerId].
  OidcNativeBrowserEvent withOwner(String? ownerId) => switch (this) {
        OidcBrowserOpeningEvent() => OidcBrowserOpeningEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
          ),
        final OidcBrowserOpenedEvent e => OidcBrowserOpenedEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
            resolvedBrowserPackage: e.resolvedBrowserPackage,
            sessionType: e.sessionType,
            captureMode: e.captureMode,
          ),
        final OidcBrowserRedirectReceivedEvent e =>
          OidcBrowserRedirectReceivedEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
            scheme: e.scheme,
            host: e.host,
            hasCode: e.hasCode,
            hasState: e.hasState,
            hasError: e.hasError,
          ),
        OidcBrowserFlowCancelledEvent() => OidcBrowserFlowCancelledEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
          ),
        final OidcBrowserFlowFailedEvent e => OidcBrowserFlowFailedEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
            error: e.error,
          ),
        final OidcBrowserNativeWarningEvent e => OidcBrowserNativeWarningEvent(
            at: at,
            flowId: flowId,
            ownerId: ownerId,
            code: e.code,
            details: Map.unmodifiable(e.details),
          ),
      };

  /// Parses a native event map into a typed event. Returns null for an
  /// unrecognized event type (forward-compatibility).
  static OidcNativeBrowserEvent? fromMap(Map<Object?, Object?> map) {
    final flowId = map['flowId'] as String?;
    final ts = (map['timestampMs'] as num?)?.toInt();
    final at =
        ts != null ? DateTime.fromMillisecondsSinceEpoch(ts) : DateTime.now();
    switch (map['type'] as String?) {
      case 'opening':
        return OidcBrowserOpeningEvent(at: at, flowId: flowId);
      case 'opened':
        return OidcBrowserOpenedEvent(
          at: at,
          flowId: flowId,
          resolvedBrowserPackage: map['resolvedBrowserPackage'] as String?,
          sessionType: _sessionType(map['sessionType'] as String?),
          captureMode: _captureMode(map['captureMode'] as String?),
        );
      case 'redirectReceived':
        return OidcBrowserRedirectReceivedEvent(
          at: at,
          flowId: flowId,
          scheme: map['scheme'] as String?,
          host: map['host'] as String?,
          hasCode: map['hasCode'] as bool? ?? false,
          hasState: map['hasState'] as bool? ?? false,
          hasError: map['hasError'] as bool? ?? false,
        );
      case 'cancelled':
        return OidcBrowserFlowCancelledEvent(at: at, flowId: flowId);
      case 'failed':
        return OidcBrowserFlowFailedEvent(
          at: at,
          flowId: flowId,
          error: OidcNativeError.fromMap(
            (map['error'] as Map?)?.cast<Object?, Object?>() ?? const {},
          ),
        );
      case 'timeout':
        // flowTimeoutSeconds expired. The call itself fails with an
        // OidcFlowTimeoutException; this is its observable counterpart.
        final afterSeconds = (map['afterSeconds'] as num?)?.toInt();
        return OidcBrowserFlowFailedEvent(
          at: at,
          flowId: flowId,
          error: OidcNativeError(
            kind: OidcNativeErrorKind.platformError,
            message: 'The flow timed out after $afterSeconds seconds.',
            raw: {
              'code': OidcNativeErrorCodes.timeout,
              'afterSeconds': afterSeconds,
            },
          ),
        );
      case 'warning':
        return OidcBrowserNativeWarningEvent(
          at: at,
          flowId: flowId,
          code: map['code'] as String? ?? 'UNKNOWN',
          details: _details(map),
        );
      case 'optionIgnoredOnAuthTab':
      case 'rawIntentExtraSkipped':
        // Android native events that report a Custom Tabs option the plugin
        // could not apply. They surface as warnings, not as new event
        // subtypes, so an exhaustive `switch` over OidcNativeBrowserEvent in
        // app code keeps compiling. The native type is the warning code and
        // its payload (`option`, or `key`/`valueType`) is in `details`.
        return OidcBrowserNativeWarningEvent(
          at: at,
          flowId: flowId,
          code: map['type']! as String,
          details: _details(map),
        );
      default:
        return null;
    }
  }
}

/// The native browser is about to be presented.
final class OidcBrowserOpeningEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserOpeningEvent({
    required super.at,
    super.flowId,
    super.ownerId,
  });
}

/// The native browser was presented.
final class OidcBrowserOpenedEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserOpenedEvent({
    required super.at,
    super.flowId,
    super.ownerId,
    this.resolvedBrowserPackage,
    this.sessionType = OidcNativeSessionType.unknown,
    this.captureMode = OidcRedirectCaptureMode.unknown,
  });

  /// Android: the resolved Custom Tabs provider package (null = none / default
  /// `ACTION_VIEW`). Not applicable on iOS/macOS.
  final String? resolvedBrowserPackage;

  /// Whether a standard or ephemeral session was used.
  final OidcNativeSessionType sessionType;

  /// How the redirect will be captured.
  final OidcRedirectCaptureMode captureMode;
}

/// A redirect was received and matched. Deliberately **redacted** — it carries
/// no raw URI (to avoid leaking `code`/`state`/tokens to logs) but exposes
/// enough to debug a redirect-match failure.
final class OidcBrowserRedirectReceivedEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserRedirectReceivedEvent({
    required super.at,
    super.flowId,
    super.ownerId,
    this.scheme,
    this.host,
    this.hasCode = false,
    this.hasState = false,
    this.hasError = false,
  });

  /// Redirect scheme (e.g. `com.example.app`).
  final String? scheme;

  /// Redirect host, if present.
  final String? host;

  /// Whether a `code` parameter was present.
  final bool hasCode;

  /// Whether a `state` parameter was present.
  final bool hasState;

  /// Whether an `error` parameter was present.
  final bool hasError;
}

/// The user dismissed the browser (typed + catchable).
final class OidcBrowserFlowCancelledEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserFlowCancelledEvent({
    required super.at,
    super.flowId,
    super.ownerId,
  });
}

/// The native flow failed with a structured error.
final class OidcBrowserFlowFailedEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserFlowFailedEvent({
    required this.error,
    required super.at,
    super.flowId,
    super.ownerId,
  });

  /// The structured native error.
  final OidcNativeError error;
}

/// A non-fatal native warning (e.g. an unsupported option was ignored).
final class OidcBrowserNativeWarningEvent extends OidcNativeBrowserEvent {
  ///
  const OidcBrowserNativeWarningEvent({
    required this.code,
    required super.at,
    super.flowId,
    super.ownerId,
    this.details = const {},
  });

  /// A stable warning code, e.g. `ADDITIONAL_HEADERS_UNSUPPORTED`,
  /// `EPHEMERAL_UNSUPPORTED`.
  ///
  /// `oidc_android` reports an option it ignored with these codes:
  /// - `optionIgnoredOnAuthTab`: the Auth Tab launch path has no equivalent
  ///   for a Custom Tabs option the app set; `details['option']` names it
  ///   (for example `showTitle`).
  /// - `rawIntentExtraSkipped`: a `rawIntentExtras` entry had a value type
  ///   that cannot be put on the intent; `details['key']` and
  ///   `details['valueType']` (the JVM simple class name, e.g. `byte[]`)
  ///   identify it.
  ///
  /// It reports a link that is not the answer to the running sign-in or logout
  /// with the code `redirectIgnored`. The browser is still open then, and the
  /// sign-in or logout goes on. `details['reason']` is one of:
  /// - `otherAddress`: the link doesn't go to the redirect URI.
  /// - `otherState`: its `state` belongs to another request.
  /// - `noState`: it has no `state` that can be read, or more than one. A
  ///   provider that leaves the `state` out of its answers causes this one.
  ///
  /// During a logout, the last two are reported only for the answer to a
  /// sign-in, because the manager checks the `state` of a logout's answer.
  ///
  /// The event holds no part of the link itself.
  final String code;

  /// The native payload of the warning beyond `type`, `flowId` and
  /// `timestampMs`, for example `{'option': 'showTitle'}`. Empty when the
  /// platform sent nothing more.
  ///
  /// Events parsed from native maps, and their [withOwner] copies, hold an
  /// unmodifiable map. Code that constructs the event directly should pass an
  /// unmodifiable map too.
  final Map<String, Object?> details;
}

Map<String, Object?> _details(Map<Object?, Object?> map) => Map.unmodifiable({
      for (final entry in map.entries)
        if (entry.key is String &&
            !_envelopeKeys.contains(entry.key) &&
            !(entry.key == 'code' && map['type'] == 'warning'))
          entry.key! as String: entry.value,
    });

const _envelopeKeys = {'type', 'flowId', 'timestampMs'};

OidcNativeSessionType _sessionType(String? v) => switch (v) {
      'standard' => OidcNativeSessionType.standard,
      'ephemeral' => OidcNativeSessionType.ephemeral,
      _ => OidcNativeSessionType.unknown,
    };

OidcRedirectCaptureMode _captureMode(String? v) => switch (v) {
      'authTab' => OidcRedirectCaptureMode.authTab,
      'customTabsRedirectActivity' =>
        OidcRedirectCaptureMode.customTabsRedirectActivity,
      'asWebAuthenticationSession' =>
        OidcRedirectCaptureMode.asWebAuthenticationSession,
      _ => OidcRedirectCaptureMode.unknown,
    };

OidcNativeErrorKind _errorKind(String? v) => switch (v) {
      'userCancelled' => OidcNativeErrorKind.userCancelled,
      'presentationContextNotProvided' =>
        OidcNativeErrorKind.presentationContextNotProvided,
      'presentationContextInvalid' =>
        OidcNativeErrorKind.presentationContextInvalid,
      'startFailed' => OidcNativeErrorKind.startFailed,
      'verificationFailed' => OidcNativeErrorKind.verificationFailed,
      'verificationTimedOut' => OidcNativeErrorKind.verificationTimedOut,
      'noBrowserAvailable' => OidcNativeErrorKind.noBrowserAvailable,
      _ => OidcNativeErrorKind.platformError,
    };
