import AuthenticationServices
import Foundation

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import AppKit
  import FlutterMacOS
#endif

/// First-party iOS + macOS ("darwin") implementation of the oidc browser
/// primitive.
///
/// Opens the authorization / end-session URL (already fully built by Dart
/// `oidc_core`, including PKCE/state/nonce) in an `ASWebAuthenticationSession`
/// and returns the captured redirect URI string back to Dart, which parses it.
/// No OIDC logic lives here — this replaces the `flutter_appauth` dependency.
///
/// A single platform-guarded source serves both Apple platforms (the Flutter
/// `sharedDarwinSource` layout). The only genuine platform differences are the
/// module imports, the registrar messenger accessor, the iOS 17.4 / macOS 14.4
/// availability gates, and the UIKit-vs-AppKit presentation anchor.
///
/// The Dart<->native transport is the Pigeon-generated `OidcAppleHostApi` plus
/// a Pigeon event channel for observability events.
public class OidcPlugin: NSObject, FlutterPlugin, OidcAppleHostApi {
  private let eventStreamHandler = OidcEventStreamHandler()
  // The coordinator owns every flow (active, settling, queued) for this Flutter
  // engine (#503). Each engine registers its own plugin instance, so there is
  // one coordinator per engine, not per process. Every OidcUserManager in the
  // engine shares it, and nothing is keyed by manager.
  private lazy var nativeEvents = OidcNativeEvents(handler: eventStreamHandler)
  private lazy var coordinator = OidcFlowCoordinator(
    factory: OidcSessionFactory(),
    probe: OidcPlatformProbe(),
    scheduler: OidcMainScheduler(),
    events: nativeEvents)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = OidcPlugin()
    #if os(iOS)
      let messenger = registrar.messenger()
    #elseif os(macOS)
      let messenger = registrar.messenger
    #endif
    // Pigeon host API (replaces the hand-rolled FlutterMethodChannel).
    OidcAppleHostApiSetup.setUp(binaryMessenger: messenger, api: instance)
    // Observability event channel.
    StreamNativeEventsStreamHandler.register(
      with: messenger, streamHandler: instance.eventStreamHandler)
    // Flutter only calls detachFromEngine(for:) on instances the plugin
    // published, and keeps the published instance alive for the engine's life.
    registrar.publish(instance)
    #if DEBUG
      // Test-only, never compiled into a release build: the integration tests
      // record every native event of the engine as one ordered trace (each
      // manager's events() stream carries only its own flows) and read how
      // many controllers are presented, to check the #518
      // cancel-before-the-sheet path on a real simulator. It can also hide
      // the next flow's sheet from the presence poll and fire the active
      // flow's timeout now.
      let hooks = FlutterMethodChannel(
        name: "dev.bdaya.oidc_darwin/test_hooks", binaryMessenger: messenger)
      hooks.setMethodCallHandler { [weak instance] call, result in
        guard let instance = instance else {
          result(FlutterMethodNotImplemented)
          return
        }
        onMain {
          switch call.method {
          case "startCoordinatorTrace":
            instance.nativeEvents.recorded = []
            result(nil)
          case "stopCoordinatorTrace":
            instance.nativeEvents.recorded = nil
            result(nil)
          case "takeCoordinatorTrace":
            // Every native event since the last take, as JSON strings.
            let taken = instance.nativeEvents.recorded ?? []
            if instance.nativeEvents.recorded != nil { instance.nativeEvents.recorded = [] }
            result(taken)
          case "hideNextFlowSheetFromPoll":
            // The next flow's presence poll sees no sheet, so its flow timeout
            // fires while the sheet is up but unseen (see the coordinator).
            instance.coordinator.hideNextFlowSheetFromPoll()
            result(nil)
          case "fireFlowTimeoutNow":
            instance.coordinator.fireFlowTimeoutNow()
            result(nil)
          case "presentedControllerCount":
            // Read-only: what the coordinator's presence probe sees now.
            result(OidcPlatformProbe().snapshot().refs.filter { $0.object != nil }.count)
          #if os(iOS)
            case "presentTestModal":
              // An app's own modal, open while a flow runs (the verification
              // checklist's "logout while an app modal is open").
              OidcTestModal.present(result)
            case "dismissTestModal":
              OidcTestModal.dismiss(result)
          #endif
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }
    #endif
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    coordinator.teardown()
  }

  // region OidcAppleHostApi — both flows are identical natively: open a URL,
  // capture the redirect. Pigeon guarantees `url` is non-null.
  public func authorizeApple(
    url: String, redirectUri: String?, callbackScheme: String?,
    preferEphemeral: Bool, options: [String: Any?],
    completion: @escaping (Result<String?, Error>) -> Void
  ) {
    startFlow(
      url: url, redirectUri: redirectUri, callbackScheme: callbackScheme,
      preferEphemeral: preferEphemeral, options: options, completion: completion)
  }

  public func endSessionApple(
    url: String, redirectUri: String?, callbackScheme: String?,
    preferEphemeral: Bool, options: [String: Any?],
    completion: @escaping (Result<String?, Error>) -> Void
  ) {
    startFlow(
      url: url, redirectUri: redirectUri, callbackScheme: callbackScheme,
      preferEphemeral: preferEphemeral, options: options, completion: completion)
  }

  public func cancelApple() throws {
    onMain { self.coordinator.cancelCurrent() }
  }

  public func bringAppToFrontApple() throws {
    #if os(macOS)
      // Not `activate()` (macOS 14+): it expects the active app, here the
      // browser, to yield first, and it leaves the app in the background in
      // cases where this call works (https://github.com/openjdk/jfx/pull/1685).
      onMain { NSApplication.shared.activate(ignoringOtherApps: true) }
    #endif
  }
  // endregion

  private func startFlow(
    url urlString: String, redirectUri: String?, callbackScheme: String?,
    preferEphemeral: Bool, options: [String: Any?],
    completion: @escaping (Result<String?, Error>) -> Void
  ) {
    guard let url = URL(string: urlString) else {
      completion(
        .failure(
          PigeonError(
            code: "BAD_ARGS", message: "Invalid `url` argument", details: nil)))
      return
    }
    // Drop nil values so the option reads match the previous `[String: Any]` shape.
    let req = FlowRequest(
      url: url, redirectUri: redirectUri, callbackScheme: callbackScheme,
      preferEphemeral: preferEphemeral, opts: options.compactMapValues { $0 },
      reply: { result in
        switch result {
        case .success(let value): completion(.success(value))
        case .failure(.cancelled): completion(.failure(OidcPlugin.cancelledError()))
        case .failure(.superseded):
          completion(
            .failure(
              PigeonError(
                code: "SUPERSEDED", message: "A newer native flow replaced this one",
                details: nil)))
        case .failure(.timedOut(let seconds)):
          completion(
            .failure(
              PigeonError(
                code: "TIMEOUT", message: "The flow timed out after \(seconds) seconds",
                details: nil)))
        case .failure(.startFailed(let message)):
          completion(
            .failure(PigeonError(code: "START_FAILED", message: message, details: nil)))
        case .failure(.platform(let error)): completion(.failure(OidcPlugin.mapError(error)))
        }
      })
    onMain { self.coordinator.request(req) }
  }

  private static func cancelledError() -> PigeonError {
    return PigeonError(
      code: "USER_CANCELLED",
      message: "The flow was cancelled by the user", details: nil)
  }

  private static func mapError(_ error: NSError) -> PigeonError {
    if error.domain == ASWebAuthenticationSessionError.errorDomain {
      switch error.code {
      case ASWebAuthenticationSessionError.canceledLogin.rawValue:
        return cancelledError()
      case ASWebAuthenticationSessionError.presentationContextNotProvided.rawValue,
        ASWebAuthenticationSessionError.presentationContextInvalid.rawValue:
        return PigeonError(
          code: "PRESENTATION_CONTEXT_INVALID",
          message: error.localizedDescription,
          // Preserve the original numeric code for diagnosability.
          details: ["code": error.code])
      default:
        break
      }
    }
    return PigeonError(
      code: "PLATFORM_ERROR", message: error.localizedDescription,
      details: ["domain": error.domain, "code": String(error.code)])
  }
}

#if DEBUG && os(iOS)
  /// Test-only, never compiled into a release build: one plain modal view
  /// controller over the key window's top view controller, standing in for a
  /// modal the app itself shows.
  private enum OidcTestModal {
    static var modal: UIViewController?

    private static func top() -> UIViewController? {
      let window = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .first { $0.isKeyWindow }
      var top = window?.rootViewController
      while let next = top?.presentedViewController { top = next }
      return top
    }

    /// Replies nil once the modal is on screen, or an error when there is no
    /// key window or a test modal is already up.
    static func present(_ result: @escaping FlutterResult) {
      guard modal == nil else {
        result(FlutterError(code: "TEST_MODAL_UP", message: "a test modal is already up", details: nil))
        return
      }
      guard let top = top() else {
        result(FlutterError(code: "NO_KEY_WINDOW", message: "no key window to present from", details: nil))
        return
      }
      let vc = UIViewController()
      vc.view.backgroundColor = .systemBackground
      vc.view.accessibilityIdentifier = "oidc_test_modal"
      modal = vc
      top.present(vc, animated: true) { result(nil) }
    }

    /// Replies true after dismissing a modal that was still on screen, false
    /// when none was presented (nothing else dismissed it in between).
    static func dismiss(_ result: @escaping FlutterResult) {
      guard let vc = modal else {
        result(false)
        return
      }
      modal = nil
      guard vc.presentingViewController != nil else {
        result(false)
        return
      }
      vc.dismiss(animated: true) { result(true) }
    }
  }
#endif

private func onMain(_ work: @escaping () -> Void) {
  if Thread.isMainThread {
    work()
  } else {
    DispatchQueue.main.async(execute: work)
  }
}

/// Emits observability events to Dart on the main thread.
private final class OidcNativeEvents: EventSink {
  let handler: OidcEventStreamHandler
  #if DEBUG
    /// Test-only: every emitted event as JSON between the debug hook's
    /// startCoordinatorTrace and stopCoordinatorTrace; nil otherwise.
    var recorded: [String]?
  #endif
  init(handler: OidcEventStreamHandler) { self.handler = handler }

  func emit(_ type: String, flowId: String, _ extra: [String: Any?]) {
    var event: [String: Any?] = [
      "type": type,
      "flowId": flowId,
      "timestampMs": Int(Date().timeIntervalSince1970 * 1000),
    ]
    for (k, v) in extra { event[k] = v }
    #if DEBUG
      if recorded != nil { record(event) }
    #endif
    guard let sink = handler.sink else { return }
    onMain { sink.success(event) }
  }

  #if DEBUG
    private func record(_ event: [String: Any?]) {
      func plain(_ v: Any?) -> Any {
        guard let v = v else { return NSNull() }
        if let m = v as? [String: Any?] { return m.mapValues { plain($0) } }
        return v
      }
      let object = event.mapValues { plain($0) }
      guard JSONSerialization.isValidJSONObject(object),
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
        let json = String(data: data, encoding: .utf8)
      else {
        recorded?.append("{\"type\":\"unrecordable\"}")
        return
      }
      recorded?.append(json)
    }
  #endif

  func emitCompletion(flowId: String, _ result: Result<URL?, NSError>) {
    switch result {
    case .success(let url): emitRedirect(flowId, url)
    case .failure(let error): emitError(flowId, error)
    }
  }

  private func emit(_ flowId: String, _ type: String, _ extra: [String: Any?] = [:]) {
    emit(type, flowId: flowId, extra)
  }

  /// Emits a redacted `redirectReceived` event (no raw URI / secrets).
  private func emitRedirect(_ flowId: String, _ url: URL?) {
    guard let url = url else { return }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func has(_ name: String) -> Bool { items.contains { $0.name == name } }
    emit(flowId, "redirectReceived",
      [
        "scheme": url.scheme as Any?,
        "host": url.host as Any?,
        "hasCode": has("code"),
        "hasState": has("state"),
        "hasError": has("error"),
      ])
  }

  /// Emits a `cancelled` or structured `failed` event from a session error.
  private func emitError(_ flowId: String, _ error: NSError) {
    if error.domain == ASWebAuthenticationSessionError.errorDomain,
      error.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
    {
      emit(flowId, "cancelled")
      return
    }
    var kind = "platformError"
    if error.domain == ASWebAuthenticationSessionError.errorDomain {
      switch error.code {
      case ASWebAuthenticationSessionError.presentationContextNotProvided.rawValue:
        kind = "presentationContextNotProvided"
      case ASWebAuthenticationSessionError.presentationContextInvalid.rawValue:
        kind = "presentationContextInvalid"
      default:
        break
      }
    }
    emit(flowId, "failed",
      [
        "error": [
          "kind": kind,
          "nativeDomain": error.domain,
          "nativeCode": error.code,
          "message": error.localizedDescription,
        ] as [String: Any?]
      ])
  }

}

private final class OidcCancellable: Cancellable {
  private let item: DispatchWorkItem
  init(_ item: DispatchWorkItem) { self.item = item }
  func cancel() { item.cancel() }
}

private struct OidcMainScheduler: Scheduler {
  func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
  func after(ms: Int, _ work: @escaping () -> Void) -> Cancellable {
    let item = DispatchWorkItem(block: work)
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: item)
    return OidcCancellable(item)
  }
}

/// Wraps one ASWebAuthenticationSession. The presentation-context provider is
/// retained here: if it is deallocated while the session is in flight the app
/// crashes with EXC_BAD_ACCESS (#213).
private final class OidcSessionHandle: SessionHandle {
  let session: ASWebAuthenticationSession
  let provider: OidcPresentationContextProvider
  init(session: ASWebAuthenticationSession, provider: OidcPresentationContextProvider) {
    self.session = session
    self.provider = provider
  }
  func start() -> Bool { session.start() }
  func cancel() { session.cancel() }
}

private struct OidcSessionFactory: SessionFactory {
  func make(_ req: FlowRequest, onComplete: @escaping (Result<URL?, NSError>) -> Void)
    -> SessionHandle
  {
    let callbackMode = (req.opts["callbackMode"] as? String) ?? "auto"
    let additionalHeaders = req.opts["additionalHeaderFields"] as? [String: String]
    // The completion handler carries no documented thread guarantee and may
    // run off the main thread: hop before touching coordinator state.
    let handler: (URL?, Error?) -> Void = { callbackURL, error in
      onMain {
        if let error = error as NSError? {
          onComplete(.failure(error))
        } else {
          onComplete(.success(callbackURL))
        }
      }
    }
    let session: ASWebAuthenticationSession
    // `init(url:callbackURLScheme:)` is deprecated on iOS 17.4 / macOS 14.4; the
    // newer `init(url:callback:)` additionally supports https / Universal-Link
    // redirects via `Callback.https(host:path:)`. One combined availability
    // check covers both platforms.
    if #available(iOS 17.4, macOS 14.4, *), let scheme = req.callbackScheme {
      let callback: ASWebAuthenticationSession.Callback
      // Honor the explicit callbackMode; "auto" derives it from the scheme.
      let wantsHttps =
        callbackMode == "https"
        || (callbackMode == "auto"
          && scheme.caseInsensitiveCompare("https") == .orderedSame)
      if wantsHttps,
        let redirectUriString = req.redirectUri,
        let redirectUrl = URL(string: redirectUriString),
        let host = redirectUrl.host
      {
        // Universal-Link redirect. NOTE: this requires the consuming app to
        // declare an Associated Domains entitlement (`webcredentials:<host>`).
        callback = .https(host: host, path: redirectUrl.path)
      } else {
        callback = .customScheme(scheme)
      }
      session = ASWebAuthenticationSession(
        url: req.url, callback: callback, completionHandler: handler)
    } else {
      session = ASWebAuthenticationSession(
        url: req.url, callbackURLScheme: req.callbackScheme, completionHandler: handler)
    }
    // Extra headers on the initial request (iOS 17.4+ / macOS 14.4+); ignored before that.
    if #available(iOS 17.4, macOS 14.4, *), let additionalHeaders {
      session.additionalHeaderFields = additionalHeaders
    }
    let provider = OidcPresentationContextProvider()
    session.presentationContextProvider = provider
    session.prefersEphemeralWebBrowserSession = req.preferEphemeral
    return OidcSessionHandle(session: session, provider: provider)
  }
}

/// iOS: reports the view controllers currently presented in any window of any
/// connected scene. A dismissing SFAuthenticationViewController keeps its
/// `presentingViewController` until the dismissal completes, so "presented set
/// has nothing new compared to the baseline" means the sheet is really gone
/// (`isBeingDismissed` and transition coordinators cannot tell, #503).
/// macOS: inactive, so every gate opens synchronously.
private struct OidcPlatformProbe: PresentationProbe {
  #if os(iOS)
    var isActive: Bool { true }
    func snapshot() -> PresentedSnapshot {
      var refs: [WeakRef] = []
      // `presentedViewController` of a child forwards to its parent's presented
      // controller, so without a visited set the walk revisits the same subtree
      // exponentially (it stalled the main thread for minutes in testing).
      var visited = Set<ObjectIdentifier>()
      func walk(_ vc: UIViewController?, _ depth: Int) {
        guard let vc = vc, depth < 32, visited.insert(ObjectIdentifier(vc)).inserted else {
          return
        }
        if vc.presentingViewController != nil { refs.append(WeakRef(vc)) }
        for child in vc.children { walk(child, depth + 1) }
        walk(vc.presentedViewController, depth + 1)
      }
      for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
        for window in scene.windows { walk(window.rootViewController, 0) }
      }
      return PresentedSnapshot(refs)
    }
  #else
    var isActive: Bool { false }
    func snapshot() -> PresentedSnapshot { PresentedSnapshot() }
  #endif
}

/// Captures the Pigeon event sink for the observability stream.
private final class OidcEventStreamHandler: StreamNativeEventsStreamHandler {
  var sink: PigeonEventSink<[String: Any?]>?

  override func onListen(
    withArguments arguments: Any?, sink: PigeonEventSink<[String: Any?]>
  ) {
    self.sink = sink
  }

  override func onCancel(withArguments arguments: Any?) {
    sink = nil
  }
}

/// Supplies the window to present the `ASWebAuthenticationSession` over. On iOS
/// this is the active `UIWindowScene`'s key window; on macOS it is the AppKit
/// key/main window.
private final class OidcPresentationContextProvider: NSObject,
  ASWebAuthenticationPresentationContextProviding
{
  func presentationAnchor(for session: ASWebAuthenticationSession)
    -> ASPresentationAnchor
  {
    #if os(iOS)
      if #available(iOS 15.0, *) {
        let keyWindow =
          UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }?
          .keyWindow
        if let keyWindow = keyWindow {
          return keyWindow
        }
      }
      if let keyWindow = UIApplication.shared.windows.first(where: { $0.isKeyWindow }) {
        return keyWindow
      }
      // Fall back to any window of the first connected scene rather than a bare,
      // unattached anchor (which iOS rejects with presentationContextInvalid).
      let anyWindow =
        UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .first
      return anyWindow ?? ASPresentationAnchor()
    #elseif os(macOS)
      return NSApplication.shared.keyWindow
        ?? NSApplication.shared.mainWindow
        ?? NSApplication.shared.windows.first
        ?? ASPresentationAnchor()
    #endif
  }
}
