//cspell: disable

import 'dart:async';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';

/// Pure dart implementation of OidcUserManagerBase that uses package:web and
/// is independant of flutter.
class OidcUserManagerWeb extends OidcUserManagerBase {
  ///
  OidcUserManagerWeb({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  }) : super();

  ///
  OidcUserManagerWeb.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  }) : super.lazy();

  static const _coreInstance = OidcWebCore();

  /// Not used by sign-in: the manager calls [getAuthorizationRedirect], which
  /// hands it the raw redirect so it can verify a JARM response. A subclass
  /// that overrides this method to customise sign-in must override
  /// [getAuthorizationRedirect] instead; an override of this method is no
  /// longer called.
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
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
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      _coreInstance.runExclusively(name, action, takeOverAfter: takeOverAfter);

  @override
  final bool isWeb = true;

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
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    return _coreInstance.prepareForRedirectFlow(options.web);
  }

  @override
  Future<void> cancelPlatformInteraction(String ownerId) =>
      _coreInstance.cancelInteraction(ownerId);
}
