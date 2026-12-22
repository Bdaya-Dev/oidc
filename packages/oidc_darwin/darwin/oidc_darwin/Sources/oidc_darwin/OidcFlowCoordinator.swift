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
// One coordinator exists per Flutter engine (each engine registers its own
// plugin instance, which owns it). Every OidcUserManager running in that engine
// shares it and nothing is keyed by manager.

enum CoordinatorError: Error {
  /// cancelApple() or teardown: Dart maps it to a null result.
  case cancelled
  /// A newer request replaced this one. The Dart coordinator never sends a
  /// second request while one is pending, so this is a safety net; it is kept
  /// apart from `cancelled` so it never reads as "the user closed the sheet".
  case superseded
  /// flowTimeoutSeconds expired (seconds).
  case timedOut(Int)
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
  /// Upper bound for a cancel that was deferred until the sheet appears. It
  /// only runs after a cancel was requested, so it never ends a live login.
  var deferredCancelMaxMs = 2000
  /// Backstop for an abandoned session (see `Abandoned`): how long the
  /// coordinator keeps the native slot for a sheet that never showed, counted
  /// from the session's start (not from the cancel or timeout). It only
  /// guards against a leak; the normal exits are the late sheet or the
  /// session's own completion. A sheet slower than this appears uncancelled.
  var abandonedBackstopMs = 60_000
  static let `default` = CoordinatorConfig()
}

final class OidcFlowCoordinator {
  private final class Active {
    let flowId: String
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
    var cancelRequestedAt: TimeInterval = 0
    // What the reply says once the cancel happens (the first reason wins).
    var cancelReason: CoordinatorError?
    var presenceTimer: Cancellable?
    init(
      flowId: String, req: FlowRequest, handle: SessionHandle,
      baseline: PresentedSnapshot, startedAt: TimeInterval
    ) {
      self.flowId = flowId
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
    let result: Result<String?, CoordinatorError>
    init(
      from a: Active, result: Result<String?, CoordinatorError>,
      settleStart: TimeInterval
    ) {
      flowId = a.flowId
      handle = a.handle
      baseline = a.baseline
      startedAt = a.startedAt
      sawSheet = a.sawSheet
      req = a.req
      self.result = result
      self.settleStart = settleStart
    }
  }

  // A flow that was ended (cancel cap, flow timeout) before its sheet was seen.
  // Dart already has its reply, but the native session is NOT cancelled yet and
  // keeps the slot, so the next flow stays queued. cancel() on a session whose
  // sheet is not up does not stop the sheet (#504), and a second cancel() on an
  // already cancelled session has no effect (Apple), so the one real cancel is
  // made when the late sheet is seen. With one session live, any new sheet is
  // its own (#518).
  private final class Abandoned {
    let a: Active
    let result: Result<String?, CoordinatorError>
    var poll: Cancellable?
    var backstop: Cancellable?
    init(_ a: Active, _ result: Result<String?, CoordinatorError>) {
      self.a = a
      self.result = result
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
  private var config: CoordinatorConfig

  private var counter = 0
  private var active: Active?
  private var settling: Settling?
  private var queued: Queued?
  private var flowTimer: (id: String, timer: Cancellable)?
  private var abandoned: Abandoned?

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
      old.req.reply(.failure(.superseded))
    }
    // Supersede the live session (single system sheet). Its sheet is dismissed
    // by cancel(), so it settles before replying.
    if let a = active { cancelActive(a, reason: .superseded) }
    if settling != nil || active != nil || abandoned != nil {
      queued = Queued(flowId: id, req: req)
      events.emit("warning", flowId: id, ["code": "waitingForDismissal"])
      return
    }
    begin(id, req)
  }

  /// cancelApple: only a queued or active flow. Never a settling one (its
  /// result, possibly a real redirect, is already decided).
  func cancelCurrent() {
    if let q = queued {
      queued = nil
      events.emit("cancelled", flowId: q.flowId, [:])
      q.req.reply(.failure(.cancelled))
    }
    if let a = active { cancelActive(a, reason: .cancelled) }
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
      s.req.reply(s.result)
    }
    if let ab = abandoned {
      abandoned = nil
      ab.poll?.cancel()
      ab.backstop?.cancel()
      ab.a.handle.cancel()
    }
  }

  /// Test-only knob (see the debug channel in OidcPlugin): 0 forces the
  /// abandoned path for any cancel that lands before the sheet is seen.
  func setDeferredCancelMaxMsForTesting(_ ms: Int?) {
    config.deferredCancelMaxMs = ms ?? CoordinatorConfig.default.deferredCancelMaxMs
  }

  /// Cancels the live session now, or once its sheet has appeared (iOS).
  private func cancelActive(_ a: Active, reason: CoordinatorError) {
    if a.cancelReason == nil { a.cancelReason = reason }
    // Only ephemeral sessions are probe-observable from the start. A standard
    // session first shows the system consent alert, which the probe cannot see,
    // so its cancel is never deferred.
    if probe.isActive && !a.sawSheet && a.req.preferEphemeral {
      if config.deferredCancelMaxMs <= 0 {
        events.emit(
          "warning", flowId: a.flowId, ["code": "deferredCancelExpired", "waitedMs": 0])
        abandon(a, result: .failure(a.cancelReason ?? .cancelled), event: "cancelled")
        return
      }
      if !a.cancelPending {
        a.cancelPending = true
        a.cancelRequestedAt = scheduler.now()
      }
      return
    }
    cancelNow(a)
  }

  /// Ends the flow for Dart now but keeps its session, uncancelled, in the
  /// native slot until the late sheet shows (then the one cancel() is made),
  /// the session completes, or the backstop runs out. The backstop is
  /// `abandonedBackstopMs` counted from the session's start: a session that
  /// already ran that long (a long flowTimeoutSeconds) is cancelled at once
  /// instead, like a flow whose sheet was seen.
  private func abandon(
    _ a: Active, result: Result<String?, CoordinatorError>, event: String?
  ) {
    active = nil
    a.presenceTimer?.cancel()
    cancelFlowTimer()
    if let event = event { events.emit(event, flowId: a.flowId, [:]) }
    // The backstop counts from the session's start, not from now: a flow that
    // already ran past it (a long flowTimeoutSeconds) is cancelled at once, as
    // before, so the next sign-in is not held up another minute.
    let ranMs = Int((scheduler.now() - a.startedAt) * 1000)
    let remainingMs = config.abandonedBackstopMs - ranMs
    if remainingMs <= 0 {
      a.handle.cancel()
      retire(a, result: result)
      return
    }
    let ab = Abandoned(a, result)
    abandoned = ab
    events.emit("warning", flowId: a.flowId, ["code": "abandonedAwaitingSheet"])
    ab.backstop = scheduler.after(ms: remainingMs) { [weak self, weak ab] in
      guard let self = self, let ab = ab, self.abandoned === ab else { return }
      self.events.emit(
        "warning", flowId: ab.a.flowId,
        ["code": "abandonedBackstop", "waitedMs": self.config.abandonedBackstopMs])
      self.releaseAbandoned(ab)
      ab.a.handle.cancel()
    }
    pollAbandoned(ab)
    a.req.reply(result)  // Dart's Future completes; the next flow stays queued
  }

  private func pollAbandoned(_ ab: Abandoned) {
    ab.poll = scheduler.after(ms: config.presencePollMs) { [weak self, weak ab] in
      guard let self = self, let ab = ab, self.abandoned === ab else { return }
      if let first = self.probe.snapshot().added(relativeTo: ab.a.baseline).first {
        ab.a.sawSheet = true
        self.events.emit(
          "warning", flowId: ab.a.flowId,
          ["code": "lateSheetCancelled", "class": first.className])
        // Release first: a completion delivered inside cancel() must not find
        // the session still abandoned.
        self.releaseAbandoned(ab)
        ab.a.handle.cancel()  // the first and only cancel of this session
        return
      }
      self.pollAbandoned(ab)
    }
  }

  /// Hands the slot back through the settle gate, which waits for the sheet to
  /// leave before the queued flow starts. Dart already has its reply.
  private func releaseAbandoned(_ ab: Abandoned) {
    guard abandoned === ab else { return }
    abandoned = nil
    ab.poll?.cancel()
    ab.backstop?.cancel()
    let s = Settling(from: ab.a, result: ab.result, settleStart: scheduler.now())
    settling = s
    if !probe.isActive {
      finishSettling()
    } else {
      scheduleTick(s, ms: 0)
    }
  }

  private func cancelNow(_ a: Active) {
    a.handle.cancel()
    events.emit("cancelled", flowId: a.flowId, [:])
    retire(a, result: .failure(a.cancelReason ?? .cancelled))
  }

  // MARK: start

  private func begin(_ id: String, _ req: FlowRequest) {
    let baseline = probe.snapshot()
    let handle = factory.make(req) { [weak self] r in
      // The adapter guarantees main-thread delivery.
      self?.completed(id, r)
    }
    let a = Active(
      flowId: id, req: req, handle: handle, baseline: baseline,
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
    events.emit(
      "opened", flowId: id,
      [
        "sessionType": req.preferEphemeral ? "ephemeral" : "standard",
        "captureMode": "asWebAuthenticationSession",
      ])
    // Armed exactly once per flow: there is no restart path, so the timer
    // survives until the flow retires (retire() cancels it).
    armFlowTimer(id, req.opts)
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

  // MARK: sheet presence (iOS only)
  //
  // Observation only. A live session is never cancelled or restarted because
  // its sheet is slow to appear (review of #504): the sheet can legitimately
  // take longer than any fixed deadline, and a cancel before it appears leaves
  // a late sheet on screen. flowTimeoutSeconds is the only bound on a live
  // flow. The one deadline here applies after a cancel was already requested.

  private func pollPresence(_ a: Active) {
    a.presenceTimer = scheduler.after(ms: config.presencePollMs) { [weak self, weak a] in
      guard let self = self, let a = a, self.active === a else { return }
      let added = self.probe.snapshot().added(relativeTo: a.baseline)
      if let first = added.first {
        a.sawSheet = true
        self.events.emit(
          "warning", flowId: a.flowId, ["code": "sheetSeen", "class": first.className])
        if a.cancelPending { self.cancelNow(a) }
        return
      }
      if a.cancelPending {
        let waitedMs = Int((self.scheduler.now() - a.cancelRequestedAt) * 1000)
        if waitedMs >= self.config.deferredCancelMaxMs {
          self.events.emit(
            "warning", flowId: a.flowId, ["code": "deferredCancelExpired", "waitedMs": waitedMs])
          self.abandon(a, result: .failure(a.cancelReason ?? .cancelled), event: "cancelled")
          return
        }
      }
      self.pollPresence(a)
    }
  }

  // MARK: completion and settle gate

  private func completed(_ id: String, _ r: Result<URL?, NSError>) {
    if let ab = abandoned, ab.a.flowId == id {
      // The abandoned session ended by itself. Its result (even a redirect) is
      // not wanted: Dart already has its reply.
      events.emit("warning", flowId: id, ["code": "abandonedCompleted"])
      releaseAbandoned(ab)
      return
    }
    guard let a = active, a.flowId == id else { return }
    events.emitCompletion(flowId: id, r)
    switch r {
    case .success(let url): retire(a, result: .success(url?.absoluteString))
    case .failure(let e): retire(a, result: .failure(.platform(e)))
    }
  }

  private func retire(_ a: Active, result: Result<String?, CoordinatorError>) {
    active = nil
    a.presenceTimer?.cancel()
    cancelFlowTimer()
    let s = Settling(from: a, result: result, settleStart: scheduler.now())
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
    s.req.reply(s.result)  // the previous Future completes FIRST
    pumpQueue()
  }

  private func pumpQueue() {
    guard settling == nil, active == nil, abandoned == nil, let q = queued else { return }
    queued = nil
    begin(q.flowId, q.req)
  }

  // MARK: timeout

  private func timeout(_ id: String, _ sec: Int) {
    guard let a = active, a.flowId == id else { return }
    flowTimer = nil
    events.emit("timeout", flowId: id, ["afterSeconds": sec])
    // Not deferred: this is the bound, so it must always end the flow. It
    // replies TIMEOUT, not USER_CANCELLED, so Dart can tell the two apart.
    if probe.isActive && !a.sawSheet && a.req.preferEphemeral {
      // The sheet may still come: keep the session for its one real cancel.
      abandon(a, result: .failure(.timedOut(sec)), event: nil)
      return
    }
    a.handle.cancel()
    retire(a, result: .failure(.timedOut(sec)))
  }
}
