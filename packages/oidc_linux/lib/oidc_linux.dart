import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

final _logger = Logger('Oidc.Linux');

/// Answered by `linux/oidc_linux_plugin.cc`.
const _channel = MethodChannel('com.bdayadev.oidc/linux');

/// The Linux implementation of [OidcPlatform].
///
/// Sign-in goes through `getAuthorizationRedirect` (from `OidcDesktop`), which
/// returns the raw redirect so `OidcUserManager` can verify a JARM response.
/// A subclass that overrides `getAuthorizationResponse` to customise sign-in
/// must override `getAuthorizationRedirect` instead; an override of
/// `getAuthorizationResponse` is no longer called during sign-in.
class OidcLinux extends OidcPlatform with OidcDesktop {
  /// Registers this class as the default instance of [OidcPlatform]
  static void registerWith() {
    OidcPlatform.instance = OidcLinux();
  }

  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) =>
      options.linux;

  @override
  Logger get logger => _logger;

  /// Asks the desktop to show the app's window in front of the browser.
  ///
  /// The desktop decides. Some, GNOME for example, only tell the user that the
  /// app is ready.
  @override
  @protected
  Future<void> bringAppToFront() =>
      _channel.invokeMethod<bool>('bringAppToFront');
}
