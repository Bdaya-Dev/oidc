// ignore_for_file: cascade_invocations, avoid_redundant_argument_values

import 'dart:async';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:oidc_web_core/oidc_web_core.dart';

/// The flutter web implementation of [OidcPlatform], which depends on [OidcWebCore].
class OidcWeb extends OidcPlatform {
  /// Registers this class as the default instance of [OidcPlatform]
  static void registerWith([Object? registrar]) {
    OidcPlatform.instance = OidcWeb();
  }

  static const _coreInstance = OidcWebCore();

  /// Runs [getAuthorizationRedirect] and parses the redirect without a key
  /// store, so a JARM response is refused here.
  ///
  /// `OidcUserManager` does not call this method: it calls
  /// [getAuthorizationRedirect] and verifies JARM itself. A subclass that
  /// overrides this method to customise sign-in must override
  /// [getAuthorizationRedirect] instead; an override of this method is no
  /// longer called during sign-in.
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    return _coreInstance.getAuthorizationResponse(
      metadata,
      request,
      options.web,
      preparationResult,
    );
  }

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    return _coreInstance.getAuthorizationRedirect(
      metadata,
      request,
      options.web,
      preparationResult,
    );
  }

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) {
    return _coreInstance.listenToFrontChannelLogoutRequests(
      listenOn,
      options.web,
    );
  }

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    return _coreInstance.monitorSessionStatus(
      checkSessionIframe: checkSessionIframe,
      request: request,
    );
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    return _coreInstance.getEndSessionResponse(
      metadata,
      request,
      options.web,
      preparationResult,
    );
  }

  @override
  Future<void> cancelInteraction(String ownerId) =>
      _coreInstance.cancelInteraction(ownerId);

  @override
  Future<void> cancelAllInteractions() => _coreInstance.cancelAllInteractions();

  @override
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      // Released together with it.
      // ignore: experimental_member_use
      _coreInstance.runExclusively(name, action, takeOverAfter: takeOverAfter);

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    return _coreInstance.prepareForRedirectFlow(options.web);
  }
}
