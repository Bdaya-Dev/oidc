import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:oidc/src/facade.dart';
import 'package:oidc_core/oidc_core.dart';

/// The flutter implementation of OidcUserManagerBase
class OidcUserManager extends OidcUserManagerBase {
  ///
  OidcUserManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    super.id,
  });

  ///
  OidcUserManager.lazy({
    required super.discoveryDocumentUri,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    super.id,
  }) : super.lazy();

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
    return OidcFlutter.getPlatformAuthorizationResponse(
      metadata: metadata,
      request: request,
      options: options,
      preparationResult: preparationResult,
    );
  }

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    return OidcFlutter.getPlatformAuthorizationRedirect(
      metadata: metadata,
      request: request,
      options: options,
      preparationResult: preparationResult,
    );
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    return OidcFlutter.getPlatformEndSessionResponse(
      metadata: metadata,
      request: request,
      options: options,
      preparationResult: preparationResult,
    );
  }

  @override
  bool get isWeb => kIsWeb;

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) {
    return OidcFlutter.listenToFrontChannelLogoutRequests(
      listenTo: listenOn,
      options: options,
    );
  }

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    return OidcFlutter.monitorSessionStatus(
      checkSessionIframe: checkSessionIframe,
      request: request,
    );
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    return OidcFlutter.prepareForRedirectFlow(options);
  }

  /// The native browser events of this manager's own flows: the platform
  /// tags each event with the owner of the flow that produced it (see
  /// `OidcNativeBrowserEvent.ownerId`), and events of other managers' flows,
  /// or that could not be attributed, are left out.
  /// [OidcFlutter.nativeBrowserEvents] still has all of them.
  @override
  Stream<OidcEvent> listenToNativeBrowserEvents() =>
      OidcFlutter.nativeBrowserEvents().where(
        (e) => e.ownerId == interactionOwnerId,
      );

  @override
  Future<void> cancelPlatformInteraction(String ownerId) =>
      OidcFlutter.cancelInteraction(ownerId);
}
