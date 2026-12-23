import 'package:oidc_core/oidc_core.dart';

/// What a manager's interactive browser flow does when another manager's flow
/// already holds the browser.
///
/// Native platforms show one authentication browser at a time (a Custom Tab on
/// Android, an `ASWebAuthenticationSession` on iOS and macOS). The platform
/// plugins therefore run interactive flows one after another. A manager that
/// starts a new flow while its OWN previous flow is still open always replaces
/// it (the old call returns `null`), whatever the mode. The mode decides what
/// happens when the browser belongs to a DIFFERENT manager.
///
/// A `prompt=none` request never waits and never interrupts: it fails at once
/// with [OidcInteractionInProgressException] when the browser is busy.
///
/// Web and the desktop loopback flows do not use this setting.
///
/// {@category Configuration}
enum OidcInteractiveFlowMode {
  /// Wait in line (first in, first out) until the other flows have ended.
  /// Bounded by [OidcUserManagerSettings.interactiveFlowMaxWait] when set.
  /// The default.
  queue,

  /// Fail at once with [OidcInteractionInProgressException] when another
  /// manager's flow is running or waiting.
  reject,

  /// End the running flow of the other manager and take over the browser. The
  /// interrupted call fails with [OidcInteractionSupersededException]. This is
  /// close to the behavior before the queue existed, where the newest flow
  /// always won, except that the loser now gets a typed error instead of a
  /// `null` that looked like a user cancel.
  supersede,
}

/// Who started an interactive browser flow, and how it should share the
/// browser, as handed from the manager to the platform plugin.
///
/// The manager attaches it to the `preparationResult` map of every
/// authorization and end-session flow (see [attachTo]); a platform reads it
/// back with [of]. Calls that do not come from a manager (for example
/// `OidcFlutter.getPlatformAuthorizationResponse` used directly) carry none,
/// and the platform treats them as one anonymous owner.
///
/// {@category Configuration}
class OidcInteractiveFlowContext {
  ///
  const OidcInteractiveFlowContext({
    required this.ownerId,
    this.mode = OidcInteractiveFlowMode.queue,
    this.maxWait,
  });

  /// The `preparationResult` key the context is stored under.
  static const String preparationResultKey = 'oidc.interactiveFlowContext';

  /// The owner of the flow: [OidcUserManagerBase.interactionOwnerId].
  final String ownerId;

  /// See [OidcUserManagerSettings.interactiveFlowMode].
  final OidcInteractiveFlowMode mode;

  /// See [OidcUserManagerSettings.interactiveFlowMaxWait]. `null` waits for as
  /// long as it takes.
  final Duration? maxWait;

  /// Returns a copy of [preparationResult] that also carries this context.
  Map<String, dynamic> attachTo(Map<String, dynamic> preparationResult) => {
    ...preparationResult,
    preparationResultKey: this,
  };

  /// Reads the context a manager attached to [preparationResult], or `null`
  /// when there is none.
  static OidcInteractiveFlowContext? of(
    Map<String, dynamic> preparationResult,
  ) => switch (preparationResult[preparationResultKey]) {
    final OidcInteractiveFlowContext context => context,
    _ => null,
  };

  @override
  String toString() =>
      'OidcInteractiveFlowContext(ownerId: $ownerId, mode: ${mode.name}, '
      'maxWait: $maxWait)';
}
