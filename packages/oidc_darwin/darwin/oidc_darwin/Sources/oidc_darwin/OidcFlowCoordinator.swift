import Foundation

// Pure-Foundation flow coordinator for oidc_darwin (#503). No UIKit, AppKit or
// Flutter imports, so it can be unit tested with `swift test` (see
// darwin/coordinator_tests). All state is confined to the main thread.
//
// Problem: on iOS, ASWebAuthenticationSession calls its completion handler
// BEFORE its SFAuthenticationViewController has finished dismissing. If the app
// starts the next flow in that window, UIKit refuses to present the new sheet
// and the Dart Future never completes. The coordinator therefore replies to a
// flow only after its sheet has left the presentation chain ("settling") and
// starts the next flow only once that happened ("queued").
//
// The coordinator is process-wide (the plugin singleton owns it), so any number
// of OidcUserManager instances share it. Nothing is keyed by manager.

enum CoordinatorError: Error {
  case cancelled
  case startFailed(String)
  case platform(NSError)
}

protocol SessionHandle: AnyObject {
  func start() -> Bool
  func cancel()
}

protocol SessionFactory {
  /// `onComplete` may be called on any thread; the adapter hops to main.
  func make(_ req: FlowRequest, onComplete: @escaping (Result<URL?, NSError>) -> Void)
    -> SessionHandle
}

final class WeakRef {
  weak var object: AnyObject?
  let className: String
  init(_ object: AnyObject) {
    self.object = object
    self.className = String(describing: type(of: object))
  }
}

struct PresentedSnapshot {
  var refs: [WeakRef] = []
  init(_ refs: [WeakRef] = []) { self.refs = refs }
  /// Refs in `self` that are alive and not part of `base`.
  func added(relativeTo base: PresentedSnapshot) -> [WeakRef] {
    refs.filter { r in
      guard let o = r.object else { return false }
      return !base.refs.contains { $0.object === o }
    }
  }
}

protocol PresentationProbe {
  /// false on macOS: every gate opens synchronously.
  var isActive: Bool { get }
  func snapshot() -> PresentedSnapshot
}

protocol Cancellable { func cancel() }

protocol Scheduler {
  func now() -> TimeInterval  // seconds, monotonic
  func after(ms: Int, _ work: @escaping () -> Void) -> Cancellable
}

protocol EventSink {
  func emit(_ type: String, flowId: String, _ extra: [String: Any?])
  /// Redacted `redirectReceived` / `cancelled` / `failed` events for a session result.
  func emitCompletion(flowId: String, _ result: Result<URL?, NSError>)
}

struct FlowRequest {
  let url: URL
  let redirectUri: String?
  let callbackScheme: String?
  let preferEphemeral: Bool
  let opts: [String: Any]
  let reply: (Result<String?, CoordinatorError>) -> Void
}

struct CoordinatorConfig {
  var settleTickMs = 16
  var cleanTicks = 3
  var minSettleNoSheetMs = 250
  var settleCapMs = 2000
  var presencePollMs = 50
  var presenceDeadlineMs = 2000
  var maxStartAttempts = 2
  static let `default` = CoordinatorConfig()
}

final class OidcFlowCoordinator {
  private final class Active {
    let flowId: String
    let attempt: Int
    let req: FlowRequest
    let handle: SessionHandle
    let baseline: PresentedSnapshot
    let startedAt: TimeInterval
    var sawSheet = false
    // A cancel was requested before the sheet appeared. cancel() on a session
    // whose sheet is not on screen yet does not stop the sheet from appearing
    // later, and it then stays up (measured on iOS 26.5), so the cancel is
    // deferred until the presence poll has seen the sheet.
    var cancelPending = false
    var presenceTimer: Cancellable?
    init(
      flowId: String, attempt: Int, req: FlowRequest, handle: SessionHandle,
      baseline: PresentedSnapshot, startedAt: TimeInterval
    ) {
      self.flowId = flowId
      self.attempt = attempt
      self.req = req
      self.handle = handle
      self.baseline = baseline
      self.startedAt = startedAt
    }
  }

  private final class Settling {
    let flowId: String
    let handle: SessionHandle  // retained until the gate opens (#213 class)
    let baseline: PresentedSnapshot
    let startedAt: TimeInterval
    let settleStart: TimeInterval
    var sawSheet: Bool
    var cleanCount = 0
    var tick: Cancellable?
    let req: FlowRequest
    let attempt: Int
    let result: Result<String?, CoordinatorError>
    let retry: Bool
    init(
      from a: Active, result: Result<String?, CoordinatorError>, retry: Bool,
      settleStart: TimeInterval
    ) {
      flowId = a.flowId
      handle = a.handle
      baseline = a.baseline
      startedAt = a.startedAt
      sawSheet = a.sawSheet
      req = a.req
      attempt = a.attempt
      self.result = result
      self.retry = retry
      self.settleStart = settleStart
    }
  }

  private struct Queued {
    let flowId: String
    let req: FlowRequest
  }

  private let factory: SessionFactory
  private let probe: PresentationProbe
  private let scheduler: Scheduler
  private let events: EventSink
  private let config: CoordinatorConfig

  private var counter = 0
  private var active: Active?
  private var settling: Settling?
  private var queued: Queued?
  private var flowTimer: (id: String, timer: Cancellable)?

  init(
    factory: SessionFactory, probe: PresentationProbe, scheduler: Scheduler,
    events: EventSink, config: CoordinatorConfig = .default
  ) {
    self.factory = factory
    self.probe = probe
    self.scheduler = scheduler
    self.events = events
    self.config = config
  }

  // MARK: public

  func request(_ rawReq: FlowRequest) {
    // I1 belt and braces: every reply is delivered at most once.
    var replied = false
    let rawReply = rawReq.reply
    let req = FlowRequest(
      url: rawReq.url, redirectUri: rawReq.redirectUri, callbackScheme: rawReq.callbackScheme,
      preferEphemeral: rawReq.preferEphemeral, opts: rawReq.opts,
      reply: { r in
        if replied { return }
        replied = true
        rawReply(r)
      })
    counter += 1
    let id = String(counter)
    events.emit("opening", flowId: id, [:])

    // Last wins: a queued flow never presented, so nothing needs to dismiss.
    if let old = queued {
      queued = nil
      events.emit("cancelled", flowId: old.flowId, [:])
      old.req.reply(.failure(.cancelled))
    }
    // Supersede the live session (single system sheet). Its sheet is dismissed
    // by cancel(), so it settles before replying.
    if let a = active { cancelActive(a) }
    if settling != nil || active != nil {
      queued = Queued(flowId: id, req: req)
      events.emit("warning", flowId: id, ["code": "waitingForDismissal"])
      return
    }
    begin(id, req, attempt: 1)
  }

  /// cancelApple: only a queued or active flow. Never a settling one (its
  /// result, possibly a real redirect, is already decided).
  func cancelCurrent() {
    if let q = queued {
      queued = nil
      events.emit("cancelled", flowId: q.flowId, [:])
      q.req.reply(.failure(.cancelled))
    }
    if let a = active { cancelActive(a) }
  }

  func teardown() {
    flowTimer?.timer.cancel()
    flowTimer = nil
    if let q = queued {
      queued = nil
      q.req.reply(.failure(.cancelled))
    }
    if let a = active {
      active = nil
      a.presenceTimer?.cancel()
      a.handle.cancel()
      a.req.reply(.failure(.cancelled))
    }
    if let s = settling {
      settling = nil
      s.tick?.cancel()
      s.req.reply(s.retry ? .failure(.cancelled) : s.result)
    }
  }

  /// Cancels the live session now, or once its sheet has appeared (iOS).
  private func cancelActive(_ a: Active) {
    // Only ephemeral sessions are probe-observable from the start. A standard
    // session first shows the system consent alert, which the probe cannot see,
    // so its cancel is never deferred.
    if probe.isActive && !a.sawSheet && a.req.preferEphemeral {
      a.cancelPending = true
      return
    }
    a.handle.cancel()
    events.emit("cancelled", flowId: a.flowId, [:])
    retire(a, result: .failure(.cancelled))
  }

  // MARK: start

  private func begin(_ id: String, _ req: FlowRequest, attempt: Int) {
    let baseline = probe.snapshot()
    let handle = factory.make(req) { [weak self] r in
      // The adapter guarantees main-thread delivery.
      self?.completed(id, attempt, r)
    }
    let a = Active(
      flowId: id, attempt: attempt, req: req, handle: handle, baseline: baseline,
      startedAt: scheduler.now())
    active = a
    if !handle.start() {
      // A completion delivered inside start() already retired this flow; its
      // settle gate owns the one reply (and the queue pump). Reply only if not.
      guard active === a else { return }
      active = nil
      cancelFlowTimer()
      let msg = "ASWebAuthenticationSession.start() returned false"
      events.emit("failed", flowId: id, ["error": ["kind": "startFailed", "message": msg]])
      req.reply(.failure(.startFailed(msg)))
      pumpQueue()
      return
    }
    if attempt == 1 {
      events.emit(
        "opened", flowId: id,
        [
          "sessionType": req.preferEphemeral ? "ephemeral" : "standard",
          "captureMode": "asWebAuthenticationSession",
        ])
      armFlowTimer(id, req.opts)
    }
    if probe.isActive { pollPresence(a) }
  }

  private func armFlowTimer(_ id: String, _ opts: [String: Any]) {
    guard let sec = (opts["flowTimeoutSeconds"] as? NSNumber)?.intValue, sec > 0 else { return }
    let t = scheduler.after(ms: sec * 1000) { [weak self] in self?.timeout(id, sec) }
    flowTimer = (id, t)
  }

  private func cancelFlowTimer() {
    flowTimer?.timer.cancel()
    flowTimer = nil
  }

  // MARK: presence watchdog (iOS only)

  private func pollPresence(_ a: Active) {
    a.presenceTimer = scheduler.after(ms: config.presencePollMs) { [weak self, weak a] in
      guard let self = self, let a = a, self.active === a else { return }
      let added = self.probe.snapshot().added(relativeTo: a.baseline)
      if let first = added.first {
        a.sawSheet = true
        self.events.emit(
          "warning", flowId: a.flowId, ["code": "sheetSeen", "class": first.className])
        if a.cancelPending { self.cancelActive(a) }
        return
      }
      let waitedMs = Int((self.scheduler.now() - a.startedAt) * 1000)
      // The no-sheet watchdog is armed for ephemeral sessions only: a standard
      // session shows a consent alert the probe cannot see (review of #504).
      if a.req.preferEphemeral && waitedMs >= self.config.presenceDeadlineMs {
        self.presentationMissing(a)
      } else {
        self.pollPresence(a)
      }
    }
  }

  private func presentationMissing(_ a: Active) {
    guard active === a, !a.sawSheet else { return }
    events.emit(
      "warning", flowId: a.flowId, ["code": "presentationNotObserved", "attempt": a.attempt])
    a.handle.cancel()
    if a.cancelPending {
      events.emit("cancelled", flowId: a.flowId, [:])
      retire(a, result: .failure(.cancelled))
    } else if a.attempt < config.maxStartAttempts {
      retire(a, result: .failure(.cancelled), retry: true)
    } else {
      let msg = "system sheet was not presented"
      events.emit("failed", flowId: a.flowId, ["error": ["kind": "startFailed", "message": msg]])
      retire(a, result: .failure(.startFailed(msg)))
    }
  }

  // MARK: completion and settle gate

  private func completed(_ id: String, _ attempt: Int, _ r: Result<URL?, NSError>) {
    guard let a = active, a.flowId == id, a.attempt == attempt else { return }
    events.emitCompletion(flowId: id, r)
    switch r {
    case .success(let url): retire(a, result: .success(url?.absoluteString))
    case .failure(let e): retire(a, result: .failure(.platform(e)))
    }
  }

  private func retire(
    _ a: Active, result: Result<String?, CoordinatorError>, retry: Bool = false
  ) {
    active = nil
    a.presenceTimer?.cancel()
    if !retry { cancelFlowTimer() }
    let s = Settling(from: a, result: result, retry: retry, settleStart: scheduler.now())
    settling = s
    if !probe.isActive {
      finishSettling()
    } else {
      scheduleTick(s, ms: 0)
    }
  }

  private func scheduleTick(_ s: Settling, ms: Int) {
    s.tick = scheduler.after(ms: ms) { [weak self, weak s] in
      guard let self = self, let s = s, self.settling === s else { return }
      self.tick(s)
    }
  }

  private func tick(_ s: Settling) {
    let added = probe.snapshot().added(relativeTo: s.baseline)
    if let first = added.first {
      if !s.sawSheet {
        events.emit(
          "warning", flowId: s.flowId, ["code": "sheetSeen", "class": first.className])
      }
      s.sawSheet = true
      s.cleanCount = 0
    } else {
      s.cleanCount += 1
    }
    let now = scheduler.now()
    let waitedMs = Int((now - s.settleStart) * 1000)
    let sinceStartMs = Int((now - s.startedAt) * 1000)
    let clean =
      s.cleanCount >= config.cleanTicks
      && (s.sawSheet || sinceStartMs >= config.minSettleNoSheetMs)
    let capped = !clean && waitedMs >= config.settleCapMs
    if capped {
      events.emit("warning", flowId: s.flowId, ["code": "settleCapReached", "waitedMs": waitedMs])
    }
    if clean || capped {
      finishSettling(capped: capped, waitedMs: waitedMs)
    } else {
      scheduleTick(s, ms: config.settleTickMs)
    }
  }

  private func finishSettling(capped: Bool = false, waitedMs: Int = 0) {
    guard let s = settling else { return }
    settling = nil
    s.tick?.cancel()
    if probe.isActive {
      events.emit(
        "warning", flowId: s.flowId,
        ["code": "settled", "waitedMs": waitedMs, "capped": capped])
    }
    if s.retry {
      if queued != nil {
        // A newer request supersedes the retry: it never presented.
        events.emit("cancelled", flowId: s.flowId, [:])
        cancelFlowTimer()
        s.req.reply(.failure(.cancelled))
      } else {
        begin(s.flowId, s.req, attempt: s.attempt + 1)
        return
      }
    } else {
      s.req.reply(s.result)  // the previous Future completes FIRST
    }
    pumpQueue()
  }

  private func pumpQueue() {
    guard settling == nil, active == nil, let q = queued else { return }
    queued = nil
    begin(q.flowId, q.req, attempt: 1)
  }

  // MARK: timeout

  private func timeout(_ id: String, _ sec: Int) {
    guard let a = active, a.flowId == id else { return }
    flowTimer = nil
    events.emit("timeout", flowId: id, ["afterSeconds": sec])
    cancelActive(a)
  }
}
