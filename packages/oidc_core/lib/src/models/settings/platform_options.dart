// coverage:ignore-file
// ignore_for_file: camel_case_types, sort_constructors_first

import 'package:json_annotation/json_annotation.dart';

part 'platform_options.g.dart';

/// Marker interface implemented by every per-platform native-options object.
///
/// The launch path stays type-erased; each platform package owns its fully
/// typed object so platform-specific types never leak across packages
/// (the `flutter_custom_tabs` `PlatformOptions` pattern).
///
/// {@category Configuration}
abstract interface class OidcPlatformOptionsMarker {}

/// Per-platform options for the interactive browser flows.
///
/// The manager passes the whole object, and each platform package reads the
/// field for its platform: `oidc_android` reads [android], `oidc_darwin` reads
/// [ios] or [macos], `oidc_web` and `oidc_web_core` read [web], and
/// `oidc_windows` and `oidc_linux` pick [windows] or [linux] and hand it to
/// `oidc_desktop`. The other fields are ignored.
///
/// {@category Configuration}
@JsonSerializable(explicitToJson: true)
class OidcPlatformSpecificOptions {
  /// Creates options, with every platform at its defaults.
  const OidcPlatformSpecificOptions({
    this.android = const OidcNativeOptionsAndroid(),
    this.ios = const OidcNativeOptionsApple(),
    this.macos = const OidcNativeOptionsApple(),
    this.web = const OidcPlatformSpecificOptions_Web(),
    this.windows = const OidcPlatformSpecificOptions_Native(),
    this.linux = const OidcPlatformSpecificOptions_Native(),
  });

  /// Android options for the first-party Chrome Custom Tabs flow.
  @JsonKey(name: 'android')
  final OidcNativeOptionsAndroid android;

  /// iOS options for the first-party `ASWebAuthenticationSession` flow.
  @JsonKey(name: 'ios')
  final OidcNativeOptionsApple ios;

  /// macOS options for the first-party `ASWebAuthenticationSession` flow.
  @JsonKey(name: 'macos')
  final OidcNativeOptionsApple macos;

  /// Web options for the redirect page, popup and iframe flows.
  @JsonKey(name: 'web')
  final OidcPlatformSpecificOptions_Web web;

  /// Linux options for the loopback listener flow.
  @JsonKey(name: 'linux')
  final OidcPlatformSpecificOptions_Native linux;

  /// Windows options for the loopback listener flow.
  @JsonKey(name: 'windows')
  final OidcPlatformSpecificOptions_Native windows;

  /// Converts these options to a JSON map.
  Map<String, dynamic> toJson() {
    return _$OidcPlatformSpecificOptionsToJson(this);
  }

  /// Creates options from a JSON map produced by [toJson].
  factory OidcPlatformSpecificOptions.fromJson(
    Map<String, dynamic> src,
  ) => _$OidcPlatformSpecificOptionsFromJson(src);
}

// =============================================================================
// Android — Chrome Custom Tabs
// =============================================================================

/// Color scheme for the Custom Tab (maps to `setColorScheme`).
///
/// {@category Configuration}
@JsonEnum()
enum OidcColorScheme {
  /// Follow the system setting.
  system,

  /// Always light.
  light,

  /// Always dark.
  dark,
}

/// Whether the Custom Tab shows a default share action
/// (maps to `setShareState`).
///
/// {@category Configuration}
@JsonEnum()
enum OidcCustomTabsShareState {
  /// Let the browser decide.
  browserDefault,

  /// Force the share action on.
  on,

  /// Force the share action off.
  off,
}

/// Where the close button sits (maps to `setCloseButtonPosition`).
///
/// {@category Configuration}
@JsonEnum()
enum OidcCustomTabsCloseButtonPosition {
  /// Browser default.
  defaultPosition,

  /// At the start of the toolbar.
  start,

  /// At the end of the toolbar.
  end,
}

/// Resize behavior of a partial (bottom-sheet) Custom Tab.
///
/// {@category Configuration}
@JsonEnum()
enum OidcPartialTabResizeBehavior {
  /// Browser default.
  defaultBehavior,

  /// User can drag to resize.
  adjustable,

  /// Fixed at the initial height.
  fixed,
}

/// Selects the redirect-capture model on Android.
///
/// {@category Configuration}
@JsonEnum()
enum OidcAuthTabMode {
  /// Use the Auth Tab API when available (Chrome 137+), else fall back to the
  /// plugin-owned `OidcRedirectActivity` + Custom Tabs path.
  auto,

  /// Always use the Auth Tab API (fails if unsupported).
  force,

  /// Always use the Custom Tabs + `OidcRedirectActivity` path.
  never,
}

/// Optional pre-warming of the Custom Tabs service.
///
/// NOTE: auth URLs are frequently single-use / nonce-bound, so prefetch benefit
/// can be marginal, and `mayLaunch` must receive the actual authorize URL to
/// help. Defaults to [none].
///
/// {@category Configuration}
@JsonEnum()
enum OidcCustomTabsWarmup {
  /// No pre-warming.
  none,

  /// Bind + warm up the Custom Tabs service (`CustomTabsClient.warmup`).
  warmup,

  /// Warm up and hint the upcoming URL (`CustomTabsSession.mayLaunchUrl`).
  mayLaunch,
}

/// `CustomTabColorSchemeParams` for one color scheme.
///
/// Colors are 32-bit ARGB ints (e.g. `0xFF2196F3`); the native side reads them
/// as 64-bit and applies opaque alpha where required.
///
/// {@category Configuration}
@JsonSerializable()
class OidcColorSchemeParams {
  /// Creates the colors for one scheme; null leaves a color to the browser.
  const OidcColorSchemeParams({
    this.toolbarColor,
    this.secondaryToolbarColor,
    this.navigationBarColor,
    this.navigationBarDividerColor,
  });

  /// ARGB toolbar color.
  final int? toolbarColor;

  /// ARGB secondary toolbar color.
  final int? secondaryToolbarColor;

  /// ARGB navigation-bar color.
  final int? navigationBarColor;

  /// ARGB navigation-bar divider color.
  final int? navigationBarDividerColor;

  /// Converts these parameters to a JSON map.
  Map<String, dynamic> toJson() => _$OidcColorSchemeParamsToJson(this);

  /// Creates parameters from a JSON map produced by [toJson].
  factory OidcColorSchemeParams.fromJson(Map<String, dynamic> src) =>
      _$OidcColorSchemeParamsFromJson(src);
}

/// Color configuration for the Custom Tab (maps to `setColorScheme` +
/// `setColorSchemeParams` / `setDefaultColorSchemeParams`).
///
/// {@category Configuration}
@JsonSerializable(explicitToJson: true)
class OidcCustomTabsColorSchemes {
  /// Creates a color configuration that follows the system scheme by default.
  const OidcCustomTabsColorSchemes({
    this.colorScheme = OidcColorScheme.system,
    this.lightParams,
    this.darkParams,
    this.defaultParams,
  });

  /// The active color scheme.
  final OidcColorScheme colorScheme;

  /// Params applied to the light scheme.
  final OidcColorSchemeParams? lightParams;

  /// Params applied to the dark scheme.
  final OidcColorSchemeParams? darkParams;

  /// Params applied as the default scheme.
  final OidcColorSchemeParams? defaultParams;

  /// Converts this configuration to a JSON map.
  Map<String, dynamic> toJson() => _$OidcCustomTabsColorSchemesToJson(this);

  /// Creates a configuration from a JSON map produced by [toJson].
  factory OidcCustomTabsColorSchemes.fromJson(Map<String, dynamic> src) =>
      _$OidcCustomTabsColorSchemesFromJson(src);
}

/// Partial (bottom-sheet) Custom Tab configuration.
///
/// {@category Configuration}
@JsonSerializable()
class OidcPartialCustomTabs {
  /// Creates a partial tab configuration; a null height or radius leaves the
  /// browser default.
  const OidcPartialCustomTabs({
    this.initialHeightPx,
    this.resizeBehavior = OidcPartialTabResizeBehavior.defaultBehavior,
    this.toolbarCornerRadiusDp,
    this.backgroundInteractionEnabled = true,
  });

  /// Initial sheet height in px (`setInitialActivityHeightPx`).
  final int? initialHeightPx;

  /// How the user may resize the sheet.
  final OidcPartialTabResizeBehavior resizeBehavior;

  /// Toolbar corner radius in dp (`setToolbarCornerRadiusDp`).
  final int? toolbarCornerRadiusDp;

  /// Whether the background app remains interactive
  /// (`setBackgroundInteractionEnabled`).
  final bool backgroundInteractionEnabled;

  /// Converts this configuration to a JSON map.
  Map<String, dynamic> toJson() => _$OidcPartialCustomTabsToJson(this);

  /// Creates a configuration from a JSON map produced by [toJson].
  factory OidcPartialCustomTabs.fromJson(Map<String, dynamic> src) =>
      _$OidcPartialCustomTabsFromJson(src);
}

/// Android options for the first-party Chrome Custom Tabs flow.
///
/// {@category Configuration}
@JsonSerializable(explicitToJson: true)
class OidcNativeOptionsAndroid implements OidcPlatformOptionsMarker {
  /// Creates Android options, with every field at its default.
  const OidcNativeOptionsAndroid({
    this.colorSchemes,
    this.shareState = OidcCustomTabsShareState.browserDefault,
    this.showTitle = true,
    this.urlBarHidingEnabled = false,
    this.ephemeralBrowsing = false,
    this.closeButtonPosition,
    this.preferredBrowserPackages = const [],
    this.useAuthTab = OidcAuthTabMode.auto,
    this.partialCustomTabs,
    this.warmup = OidcCustomTabsWarmup.none,
    this.rawIntentExtras = const {},
    this.allowInsecureConnections = false,
    this.flowTimeoutSeconds,
  });

  /// Toolbar / nav-bar colors.
  final OidcCustomTabsColorSchemes? colorSchemes;

  /// Whether the default share action is shown.
  final OidcCustomTabsShareState shareState;

  /// Whether the page title is shown in the toolbar.
  final bool showTitle;

  /// Whether the url bar hides on scroll.
  final bool urlBarHidingEnabled;

  /// Whether to request an ephemeral (incognito) browsing session.
  ///
  /// Cross-platform concept (mirrors iOS/macOS
  /// [OidcNativeOptionsApple.prefersEphemeralWebBrowserSession]). Silently
  /// ignored where the browser/`androidx.browser` version does not support it.
  final bool ephemeralBrowsing;

  /// Close-button placement.
  final OidcCustomTabsCloseButtonPosition? closeButtonPosition;

  /// Ordered list of preferred browser packages to resolve a Custom Tabs
  /// provider from (`CustomTabsClient.getPackageName`).
  ///
  /// **Reserved — not yet wired natively:** the launch does not yet pin a
  /// package via `setPackage`. Declared for forward compatibility; intended to
  /// pair with a browser allow/deny list in a future release.
  final List<String> preferredBrowserPackages;

  /// Redirect-capture model selector (Auth Tab vs Custom Tabs +
  /// `OidcRedirectActivity`).
  final OidcAuthTabMode useAuthTab;

  /// Partial (bottom-sheet) Custom Tab configuration.
  ///
  /// The browser may open a full-height tab instead. Either way, the call ends
  /// when the user closes the tab. An Auth Tab ignores this setting.
  final OidcPartialCustomTabs? partialCustomTabs;

  /// Optional Custom Tabs service pre-warming.
  ///
  /// **Reserved — not yet wired natively:** no service binding /
  /// `mayLaunchUrl` is performed yet. Declared for forward compatibility.
  final OidcCustomTabsWarmup warmup;

  /// Escape hatch: arbitrary **serializable** intent extras forwarded verbatim
  /// to the Custom Tabs `Intent` (primitives / `List` / `Map` only).
  ///
  /// Non-serializable config (`RemoteViews`, `Bitmap`, `PendingIntent`,
  /// animation resources) is NOT expressible here — use the native
  /// `OidcPlugin` builder-mutator hook instead.
  final Map<String, dynamic> rawIntentExtras;

  /// Whether to allow insecure (http / self-signed) connections in the flow.
  ///
  /// **No effect on the default Custom Tabs transport:** the browser — not the
  /// app — governs TLS, so this cannot be honored there. Retained for parity
  /// and potential non-Custom-Tabs transports.
  final bool allowInsecureConnections;

  /// Maximum seconds the native browser flow may wait for a redirect before
  /// it is ended. The call then throws `OidcFlowTimeoutException` (native code
  /// `TIMEOUT`), so a timeout is not mistaken for the user closing the
  /// browser, which still returns `null`.
  ///
  /// `null` (default) means no timeout — the flow waits until the user
  /// dismisses the browser or a redirect arrives. Set a value for headless CI
  /// or unattended environments where no user interaction can complete the
  /// flow. AppAuth-Android had implicit timeout behavior; this makes it
  /// explicit.
  ///
  /// A Custom Tab that the user minimized into a floating window and then
  /// closed from there may not be detected: Chrome reports that only to users
  /// who allow usage reporting. Without a timeout such a flow waits until the
  /// next sign-in call from the same owner replaces it.
  final int? flowTimeoutSeconds;

  /// Converts these options to a JSON map.
  Map<String, dynamic> toJson() => _$OidcNativeOptionsAndroidToJson(this);

  /// Creates options from a JSON map produced by [toJson].
  factory OidcNativeOptionsAndroid.fromJson(Map<String, dynamic> src) =>
      _$OidcNativeOptionsAndroidFromJson(src);
}

// =============================================================================
// iOS / macOS — ASWebAuthenticationSession
// =============================================================================

/// Selects the `ASWebAuthenticationSession` callback type.
///
/// {@category Configuration}
@JsonEnum()
enum OidcAppleCallbackMode {
  /// Derive from the `redirect_uri` scheme (https -> Universal Link, otherwise
  /// custom scheme). Preserves the existing iOS behavior.
  auto,

  /// Force `Callback.customScheme(_:)`.
  customScheme,

  /// Force `Callback.https(host:path:)` (requires an Associated Domains
  /// entitlement; iOS 17.4 / macOS 14.4+).
  https,
}

/// Selects how the macOS authorization / end-session flow reaches the OpenID
/// Provider.
///
/// iOS ignores this setting — [asWebAuthenticationSession] is the only
/// mechanism iOS supports (there is no iOS equivalent of opening the default
/// system browser and binding a loopback listener).
///
/// {@category Configuration}
@JsonEnum()
enum OidcAppleNavigationMode {
  /// Default. Preserves the current behavior: the flow runs inside an in-app
  /// [`ASWebAuthenticationSession`](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession),
  /// and the native side captures the redirect via the session callback.
  asWebAuthenticationSession,

  /// **macOS only.** Runs the flow WITHOUT `ASWebAuthenticationSession`:
  /// opens the authorization URL in the user's default system browser
  /// (`url_launcher`) and captures the redirect on an
  /// [RFC 8252 §7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)
  /// loopback interface (`http://127.0.0.1:{port}`). A `redirect_uri` with
  /// port `0` binds an ephemeral port that is written back into the
  /// `redirect_uri` before launch, exactly like `oidc_desktop`.
  ///
  /// Ignored on iOS (falls back to [asWebAuthenticationSession]).
  loopbackSystemBrowser,
}

/// iOS / macOS options for the first-party `ASWebAuthenticationSession` flow.
///
/// {@category Configuration}
@JsonSerializable()
class OidcNativeOptionsApple implements OidcPlatformOptionsMarker {
  /// Creates iOS and macOS options, with every field at its default.
  const OidcNativeOptionsApple({
    this.prefersEphemeralWebBrowserSession = false,
    this.additionalHeaderFields,
    this.callbackMode = OidcAppleCallbackMode.auto,
    this.rawSessionOptions = const {},
    this.flowTimeoutSeconds,
    this.navigationMode = OidcAppleNavigationMode.asWebAuthenticationSession,
    this.successfulPageResponse,
    this.methodMismatchResponse,
    this.notFoundResponse,
    this.launchUrl,
  });

  /// Whether to use an ephemeral session (no shared cookies/cache).
  final bool prefersEphemeralWebBrowserSession;

  /// Extra HTTP headers added to the **initial** authorization request
  /// (`additionalHeaderFields`, iOS 17.4 / macOS 14.4+; ignored before that).
  final Map<String, String>? additionalHeaderFields;

  /// Which `ASWebAuthenticationSession.Callback` type to use.
  final OidcAppleCallbackMode callbackMode;

  /// Escape hatch: arbitrary **serializable** session options forwarded
  /// verbatim (read defensively / availability-guarded native-side).
  ///
  /// **Reserved — not yet read natively;** declared for forward compatibility.
  final Map<String, dynamic> rawSessionOptions;

  /// Maximum seconds the native `ASWebAuthenticationSession` flow may wait for a
  /// redirect before it is ended. The call then throws
  /// `OidcFlowTimeoutException` (native code `TIMEOUT`), so a timeout is not
  /// mistaken for the user closing the sheet, which still returns `null`.
  ///
  /// `null` (default) means no timeout — the flow waits until the user dismisses
  /// the browser or a redirect arrives. Set a finite value for headless CI /
  /// unattended environments (e.g. simulators, where no user can complete the
  /// flow and — on the iOS-26 / Xcode-26 simulator — the redirect may never
  /// auto-arrive), otherwise `loginAuthorizationCodeFlow()` hangs indefinitely.
  /// Mirrors [OidcNativeOptionsAndroid.flowTimeoutSeconds]; honored natively in
  /// `oidc_darwin`'s `OidcPlugin.scheduleFlowTimeout`. On macOS with
  /// [navigationMode] set to [OidcAppleNavigationMode.loopbackSystemBrowser],
  /// it instead bounds the wait on the loopback listener (Dart-side).
  final int? flowTimeoutSeconds;

  /// How the macOS flow reaches the OpenID Provider.
  ///
  /// Defaults to [OidcAppleNavigationMode.asWebAuthenticationSession] (current
  /// behavior). Set to [OidcAppleNavigationMode.loopbackSystemBrowser] to run
  /// the macOS flow in the default system browser with an RFC 8252 §7.3
  /// loopback redirect. Ignored on iOS.
  final OidcAppleNavigationMode navigationMode;

  /// The HTML body returned to the browser when the loopback listener matches
  /// the redirect (only used when [navigationMode] is
  /// [OidcAppleNavigationMode.loopbackSystemBrowser]).
  ///
  /// Mirrors [OidcPlatformSpecificOptions_Native.successfulPageResponse].
  final String? successfulPageResponse;

  /// The HTML body returned to the browser when a method other than `GET` is
  /// requested on the loopback listener (only used when [navigationMode] is
  /// [OidcAppleNavigationMode.loopbackSystemBrowser]).
  ///
  /// Mirrors [OidcPlatformSpecificOptions_Native.methodMismatchResponse].
  final String? methodMismatchResponse;

  /// The HTML body returned to the browser when a request hits a path other
  /// than the redirect path on the loopback listener (only used when
  /// [navigationMode] is [OidcAppleNavigationMode.loopbackSystemBrowser]).
  ///
  /// Mirrors [OidcPlatformSpecificOptions_Native.notFoundResponse].
  final String? notFoundResponse;

  /// Test seam: overrides the browser-launch mechanism for the
  /// [OidcAppleNavigationMode.loopbackSystemBrowser] flow. When null (default),
  /// `oidc_darwin` falls back to `package:url_launcher`.
  ///
  /// Returning `false` means the browser could not be opened: unless a
  /// redirect or a cancel already ended the flow, the sign-in
  /// fails at once with an `OidcBrowserLaunchException` instead of waiting for
  /// a redirect or `flowTimeoutSeconds`. A thrown error arrives as that
  /// exception too, with the original in `internalException`, after the
  /// loopback listener is closed and its port freed.
  ///
  /// Mirrors [OidcPlatformSpecificOptions_Native.launchUrl]; excluded from JSON
  /// since it is a Dart-only callback that never crosses the native boundary.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final Future<bool> Function(Uri url)? launchUrl;

  /// Converts these options to a JSON map.
  Map<String, dynamic> toJson() => _$OidcNativeOptionsAppleToJson(this);

  /// Creates options from a JSON map produced by [toJson].
  factory OidcNativeOptionsApple.fromJson(Map<String, dynamic> src) =>
      _$OidcNativeOptionsAppleFromJson(src);
}

/// Options for the loopback listener flow used on Windows and Linux, which
/// `oidc_desktop` consumes.
///
/// The app opens the authorization URL in the system browser and receives the
/// redirect on a local HTTP listener.
///
/// {@category Configuration}
@JsonSerializable()
class OidcPlatformSpecificOptions_Native {
  /// Creates desktop options, with the built-in success page, empty error responses and no timeout.
  const OidcPlatformSpecificOptions_Native({
    this.successfulPageResponse,
    this.methodMismatchResponse,
    this.notFoundResponse,
    this.launchUrl,
    this.flowTimeoutSeconds,
  });

  /// What to return if a URI is matched
  final String? successfulPageResponse;

  /// What to return if a method other than `GET` is requested.
  final String? methodMismatchResponse;

  /// What to return if a different path is used.
  final String? notFoundResponse;

  /// Replaces the function that opens the authorization and end-session URLs
  /// in a browser, mainly for tests.
  ///
  /// When null, `oidc_desktop` opens the URL with `package:url_launcher`.
  /// Return `true` once the URL is opened. Returning `false` means the browser
  /// could not be opened: unless a redirect or a cancel already ended the
  /// flow, the sign-in or sign-out fails at once with an
  /// `OidcBrowserLaunchException` instead of waiting for a redirect or
  /// `flowTimeoutSeconds`. A thrown error arrives as that exception too, with
  /// the original in `internalException`, after the loopback listener is closed
  /// and its port freed. It is excluded from JSON, since a callback can't be
  /// serialized.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final Future<bool> Function(Uri url)? launchUrl;

  /// Maximum seconds the desktop loopback HTTP listener may wait for a redirect
  /// before the flow auto-cancels by closing the bound socket and surfacing a
  /// timeout error.
  ///
  /// `null` (default) means no timeout — the flow waits until a redirect
  /// arrives or the future is otherwise abandoned, preserving current behavior.
  /// Set a finite value for headless CI / unattended environments where no user
  /// can complete the flow, otherwise `loginAuthorizationCodeFlow()` and logout
  /// hang indefinitely and leak the bound loopback socket. Mirrors
  /// [OidcNativeOptionsAndroid.flowTimeoutSeconds].
  final int? flowTimeoutSeconds;

  /// Converts these options to a JSON map.
  Map<String, dynamic> toJson() {
    return _$OidcPlatformSpecificOptions_NativeToJson(this);
  }

  /// Creates options from a JSON map produced by [toJson].
  factory OidcPlatformSpecificOptions_Native.fromJson(
    Map<String, dynamic> src,
  ) => _$OidcPlatformSpecificOptions_NativeFromJson(src);
}

/// The possible navigation modes to use for web.
///
/// {@category Configuration}
@JsonEnum()
enum OidcPlatformSpecificOptions_Web_NavigationMode {
  /// NOT RECOMMENDED, since you have to reload your app and lose current ui state.
  ///
  /// 1. Navigate to the Uri on the same page
  /// 2. the redirect Uri should be /redirect.html
  /// 3. The page will read the stored state, knowing the navigation mode.
  /// 4. The page should store the query parameters or fragment (based on state)
  /// 5. the page should send you back to the original page uri (based on state)
  /// 6. in the init() function, check for unprocessed states.
  samePage,

  /// RECOMMENDED
  ///
  /// 1. Navigate to the Uri on a new page.
  /// 2. the redirect Uri should be /redirect.html
  /// 3. the page should call BroadcastChannel postMessage the original page with the query parameters
  /// 4. the page should close itself
  /// 5. the app receives the postMessage, and finishes the flow.
  newPage,

  /// NOT RECOMMENDED, since some browsers block popups.
  ///
  /// 1. Navigate to the Uri using a popup.
  /// 2. the redirect Uri should be /redirect.html
  /// 3. the page should call BroadcastChannel postMessage the original page with the query parameters
  /// 4. the page should close itself
  /// 5. the app receives the postMessage, and finishes the flow.
  popup,

  /// NOT RECOMMENDED for user interaction.
  hiddenIFrame,
}

/// Web options: how the authorization page is opened and how the redirect
/// returns to the app.
///
/// {@category Configuration}
@JsonSerializable()
class OidcPlatformSpecificOptions_Web {
  /// Creates web options, using the recommended new-page navigation mode.
  const OidcPlatformSpecificOptions_Web({
    this.navigationMode =
        OidcPlatformSpecificOptions_Web_NavigationMode.newPage,
    this.popupWidth = 700,
    this.popupHeight = 750,
    this.broadcastChannel =
        OidcPlatformSpecificOptions_Web.defaultBroadcastChannel,
    this.hiddenIframeTimeout = const Duration(seconds: 10),
    this.flowTimeoutSeconds,
    this.closedWindowEndsFlow = false,
  });

  /// The default broadcast channel to use.
  static const defaultBroadcastChannel = 'oidc_flutter_web/redirect';

  /// The navigation mode to use for web.
  final OidcPlatformSpecificOptions_Web_NavigationMode navigationMode;

  /// The width of the popup window if [navigationMode] is set to [OidcPlatformSpecificOptions_Web_NavigationMode.popup].
  final double popupWidth;

  /// The height of the popup window if [navigationMode] is set to [OidcPlatformSpecificOptions_Web_NavigationMode.popup].
  final double popupHeight;

  /// The broadcast channel to use when receiving messages from the browser.
  ///
  /// defaults to [defaultBroadcastChannel].

  final String broadcastChannel;

  /// the amount of time to wait before considering the request failed when using [OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame].
  ///
  /// default is 10 seconds
  final Duration hiddenIframeTimeout;

  /// Maximum seconds an INTERACTIVE flow
  /// ([OidcPlatformSpecificOptions_Web_NavigationMode.popup] and
  /// [OidcPlatformSpecificOptions_Web_NavigationMode.newPage]) may wait for a
  /// redirect before failing with an `OidcException` carrying
  /// `extra['reason'] == 'flow_timeout'`.
  ///
  /// It is no `TimeoutException`, so an app that catches `OidcException` catches
  /// this too.
  ///
  /// `null` (default) means no timeout. The call then waits for the redirect
  /// until `OidcUserManagerBase.cancelInteraction` ends it. What a closed tab or
  /// popup changes is described at [closedWindowEndsFlow].
  ///
  /// [hiddenIframeTimeout] does NOT cover these modes. It bounds only the
  /// hidden-iframe silent-renew path.
  ///
  /// Mirrors [OidcNativeOptionsAndroid.flowTimeoutSeconds] and
  /// [OidcPlatformSpecificOptions_Native.flowTimeoutSeconds].
  final int? flowTimeoutSeconds;

  /// Whether the call fails as soon as the browser reports the tab or popup as
  /// closed, with an `OidcException` carrying
  /// `extra['reason'] == 'window_closed'`.
  ///
  /// It applies to [OidcPlatformSpecificOptions_Web_NavigationMode.popup] and
  /// [OidcPlatformSpecificOptions_Web_NavigationMode.newPage].
  ///
  /// By default it doesn't, because the browser reports the same for a tab that
  /// is still open when the app or a page in that tab was sent with a
  /// `Cross-Origin-Opener-Policy` header. The call then goes on waiting for the
  /// answer, and fails in the same way once the app has been visible and focused
  /// for 60 seconds without a break. If the user finishes the sign-in after
  /// that, the app signs them in the next time it starts.
  ///
  /// A tab or popup that is closed before it could go to the provider always
  /// ends the call at once.
  ///
  /// Set it to `true` only if neither your app nor any page of the sign-in is
  /// sent with that header. This includes the pages of other providers that
  /// yours sends the user to. Otherwise the call fails while the user is still
  /// signing in.
  final bool closedWindowEndsFlow;

  /// Converts these options to a JSON map.
  Map<String, dynamic> toJson() {
    return _$OidcPlatformSpecificOptions_WebToJson(this);
  }

  /// Creates options from a JSON map produced by [toJson].
  factory OidcPlatformSpecificOptions_Web.fromJson(
    Map<String, dynamic> src,
  ) => _$OidcPlatformSpecificOptions_WebFromJson(src);
}
