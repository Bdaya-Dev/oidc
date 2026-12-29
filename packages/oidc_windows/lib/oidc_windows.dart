import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

final _logger = Logger('Oidc.Windows');

/// Answered by `windows/oidc_windows_plugin.cpp`.
const _channel = MethodChannel('com.bdayadev.oidc/windows');

/// The Windows implementation of [OidcPlatform].
///
/// Sign-in goes through `getAuthorizationRedirect` (from `OidcDesktop`), which
/// returns the raw redirect so `OidcUserManager` can verify a JARM response.
/// A subclass that overrides `getAuthorizationResponse` to customise sign-in
/// must override `getAuthorizationRedirect` instead; an override of
/// `getAuthorizationResponse` is no longer called during sign-in.
class OidcWindows extends OidcPlatform with OidcDesktop {
  /// Registers this class as the default instance of [OidcPlatform]
  static void registerWith() {
    OidcPlatform.instance = OidcWindows();
  }

  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) {
    return options.windows;
  }

  @override
  Logger get logger => _logger;

  /// Asks Windows to show the app's window in front of the browser and to give
  /// it the focus.
  ///
  /// Windows usually refuses the focus while the user is working in another
  /// app. The window then tries to come to the front without it, and its
  /// taskbar button flashes.
  @override
  @protected
  Future<void> bringAppToFront() =>
      _channel.invokeMethod<bool>('bringAppToFront');

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    return const Stream.empty();
  }
}
