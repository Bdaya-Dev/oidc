import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:oidc/src/facade.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// The flutter implementation of [OidcUserManagerBase].
///
/// It opens the platform's browser for sign-in and sign-out. On the web,
/// [OidcPlatformSpecificOptions_Web.navigationMode] picks a new tab (the
/// default), a popup or a same-page redirect. Create one manager for the app,
/// call [init] once, then sign in. See [OidcUserManagerBase] for the full life
/// cycle.
///
/// ```dart
/// import 'package:oidc/oidc.dart';
/// // OidcDefaultStore comes from the oidc_default_store package.
/// import 'package:oidc_default_store/oidc_default_store.dart';
///
/// final manager = OidcUserManager.lazy(
///   discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
///     Uri.parse('https://idp.example.com'),
///   ),
///   clientCredentials: const OidcClientAuthentication.none(
///     clientId: 'my_client_id',
///   ),
///   store: OidcDefaultStore(
///     secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
///   ),
///   settings: OidcUserManagerSettings(
///     redirectUri: Uri.parse('com.my.app://oauth2redirect'),
///     postLogoutRedirectUri: Uri.parse('com.my.app://logout'),
///   ),
/// );
///
/// // Call init() once, before anything else.
/// await manager.init();
///
/// // Fires on sign-in, sign-out and every token refresh.
/// final subscription = manager.userChanges().listen((user) {
///   print('current user: ${user?.uid}');
/// });
///
/// // Opens the system browser. Returns null if the user closes it.
/// await manager.loginAuthorizationCodeFlow();
///
/// // Ends the session at the provider and forgets the user locally.
/// await manager.logout();
///
/// // When the manager is no longer needed:
/// await subscription.cancel();
/// await manager.dispose();
/// ```
///
/// {@category Get started}
class OidcUserManager extends OidcUserManagerBase {
  /// Creates a manager from an already loaded [discoveryDocument].
  ///
  /// Use [OidcUserManager.lazy] when you only have the discovery document's
  /// URI.
  OidcUserManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
    super.id,
  });

  /// Creates a manager that loads the discovery document from
  /// [discoveryDocumentUri] when [init] is called.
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

  @override
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      // Released together with it.
      // ignore: experimental_member_use
      OidcPlatform.instance.runExclusively(
        name,
        action,
        takeOverAfter: takeOverAfter,
      );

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
  Future<Map<String, Uri>> interruptedRedirects() =>
      OidcPlatform.instance.pendingRedirects();

  @override
  Future<Set<String>> forgetInterruptedSignIns(Set<String> states) =>
      OidcPlatform.instance.forgetSignIns(states);

  @override
  Stream<void> interruptedRedirectArrivals() =>
      OidcPlatform.instance.pendingRedirectArrivals();

  @override
  Future<void> cancelPlatformInteraction(String ownerId) =>
      OidcFlutter.cancelInteraction(ownerId);
}
