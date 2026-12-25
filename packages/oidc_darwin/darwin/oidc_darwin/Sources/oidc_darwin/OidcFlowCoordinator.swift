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
  // Test-only #518 measurement, off unless setTestConfig turns it on: record
  // every completion handler call and watch a flow cancelled before its sheet
  // showed for a late sheet; optionally cancel that session a second time.
  var measureLateSheet = false
  var recancelLateSheet = false
  var lateSheetWatchMs = 30000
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

  /// Test-only (#518 measurement): watches a flow that was cancelled before
  /// its sheet showed. It keeps the session handle so the experiment can
  /// cancel it a second time.
  private final class LateSheetWatch {
    let flowId: String
    let handle: SessionHandle
    let baseline: PresentedSnapshot
    let startedAt: TimeInterval
    var sheet: WeakRef?
    var sheetId = ""
    var seenAt: TimeInterval = 0
    var recancelledAt: TimeInterval?
    var lastSheets = ""
    var timer: Cancellable?
    init(flowId: String, handle: SessionHandle, baseline: PresentedSnapshot, at: TimeInterval) {
      self.flowId = flowId
      self.handle = handle
      self.baseline = baseline
      self.startedAt = at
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
  private let initialConfig: CoordinatorConfig

  private var counter = 0
  private var active: Active?
  private var settling: Settling?
  private var queued: Queued?
  private var flowTimer: (id: String, timer: Cancellable)?
  private var watches: [LateSheetWatch] = []
  private var sheetIds: [(ref: WeakRef, id: String)] = []
  private var sheetIdCounter = 0
  // Sessions whose watch ended, kept until the next setTestConfig or
  // teardown so a completion that comes after the late sheet is dismissed is
  // still recorded.
  private var keptSessions: [SessionHandle] = []

  init(
    factory: SessionFactory, probe: PresentationProbe, scheduler: Scheduler,
    events: EventSink, config: CoordinatorConfig = .default
  ) {
    self.factory = factory
    self.probe = probe
    self.scheduler = scheduler
    self.events = events
    self.config = config
    self.initialConfig = config
  }

  /// Test-only, for the debug hook channel in OidcPlugin. A nil field restores
  /// its initial value. With `deferredCancelMaxMs` 0, a cancel that lands
  /// before the sheet expires at the first poll; with `cleanTicks` 1 and
  /// `minSettleNoSheetMs` 0, a flow that saw no sheet settles at once. Together
  /// they let the integration test reach the #518 ordering on a real
  /// simulator: the next flow starts before the cancelled flow's late sheet.
  /// `measureLateSheet`, `recancelLateSheet` and `lateSheetWatchMs` turn on
  /// the #518 measurement events (see CoordinatorConfig).
  func setTestConfig(
    deferredCancelMaxMs: Int? = nil, cleanTicks: Int? = nil, minSettleNoSheetMs: Int? = nil,
    measureLateSheet: Bool? = nil, recancelLateSheet: Bool? = nil, lateSheetWatchMs: Int? = nil
  ) {
    config.deferredCancelMaxMs = deferredCancelMaxMs ?? initialConfig.deferredCancelMaxMs
    config.cleanTicks = cleanTicks ?? initialConfig.cleanTicks
    config.minSettleNoSheetMs = minSettleNoSheetMs ?? initialConfig.minSettleNoSheetMs
    config.measureLateSheet = measureLateSheet ?? initialConfig.measureLateSheet
    config.recancelLateSheet = recancelLateSheet ?? initialConfig.recancelLateSheet
    config.lateSheetWatchMs = lateSheetWatchMs ?? initialConfig.lateSheetWatchMs
    keptSessions = []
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
    if settling != nil || active != nil {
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
    for w in watches { w.timer?.cancel() }
    watches = []
    keptSessions = []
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
  }

  /// Cancels the live session now, or once its sheet has appeared (iOS).
  private func cancelActive(_ a: Active, reason: CoordinatorError) {
    if a.cancelReason == nil { a.cancelReason = reason }
    // Only ephemeral sessions are probe-observable from the start. A standard
    // session first shows the system consent alert, which the probe cannot see,
    // so its cancel is never deferred.
    if probe.isActive && !a.sawSheet && a.req.preferEphemeral {
      if !a.cancelPending {
        a.cancelPending = true
        a.cancelRequestedAt = scheduler.now()
        if config.measureLateSheet {
          events.emit("warning", flowId: a.flowId, ["code": "cancelDeferred"])
        }
      }
      return
    }
    cancelNow(a)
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
          self.cancelNow(a)
          return
        }
      }
      self.pollPresence(a)
    }
  }

  // MARK: completion and settle gate

  private func completed(_ id: String, _ r: Result<URL?, NSError>) {
    if config.measureLateSheet { recordCompletion(id, r) }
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
    if config.measureLateSheet, probe.isActive, a.req.preferEphemeral, !a.sawSheet,
      case .failure = result
    {
      watchForLateSheet(a)
    }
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
    guard settling == nil, active == nil, let q = queued else { return }
    queued = nil
    begin(q.flowId, q.req)
  }

  // MARK: #518 measurement (test-only, see CoordinatorConfig)

  private func recordCompletion(_ id: String, _ r: Result<URL?, NSError>) {
    let state =
      active?.flowId == id ? "active" : settling?.flowId == id ? "settling" : "retired"
    var extra: [String: Any?] = ["code": "sessionCompleted", "flowState": state]
    switch r {
    case .success(let url): extra["outcome"] = url == nil ? "noCallback" : "callback"
    case .failure(let e):
      extra["outcome"] = "error"
      extra["nativeDomain"] = e.domain
      extra["nativeCode"] = e.code
    }
    events.emit("warning", flowId: id, extra)
  }

  /// An id per presented controller, in order of first sight, so a trace can
  /// say which sheet is which without guessing whose it is.
  private func sheetId(_ ref: WeakRef) -> String {
    sheetIds.removeAll { $0.ref.object == nil }
    if let known = sheetIds.first(where: { $0.ref.object === ref.object }) { return known.id }
    sheetIdCounter += 1
    let id = "s\(sheetIdCounter)"
    sheetIds.append((ref, id))
    return id
  }

  private func watchForLateSheet(_ a: Active) {
    let w = LateSheetWatch(
      flowId: a.flowId, handle: a.handle, baseline: a.baseline, at: scheduler.now())
    watches.append(w)
    pollWatch(w)
  }

  private func endWatch(_ w: LateSheetWatch) {
    keptSessions.append(w.handle)
    w.timer?.cancel()
    watches.removeAll { $0 === w }
  }

  private func pollWatch(_ w: LateSheetWatch) {
    w.timer = scheduler.after(ms: config.presencePollMs) { [weak self, weak w] in
      guard let self = self, let w = w, self.watches.contains(where: { $0 === w }) else { return }
      self.watchTick(w)
    }
  }

  private func watchTick(_ w: LateSheetWatch) {
    let added = probe.snapshot().added(relativeTo: w.baseline)
    let sheets = added.map { sheetId($0) }.joined(separator: ",")
    if sheets != w.lastSheets {
      w.lastSheets = sheets
      events.emit(
        "warning", flowId: w.flowId,
        [
          "code": "presentedChanged", "sheets": sheets, "activeFlowId": active?.flowId,
          "activeSawSheet": active?.sawSheet, "settlingFlowId": settling?.flowId,
        ])
    }
    let now = scheduler.now()
    func ms(_ t: TimeInterval) -> Int { Int(((now - t) * 1000).rounded()) }
    if let tracked = w.sheet {
      let gone = tracked.object == nil || !added.contains { $0.object === tracked.object }
      var timing: [String: Any?] = ["sheet": w.sheetId, "sinceSeenMs": ms(w.seenAt)]
      if let at = w.recancelledAt { timing["sinceRecancelMs"] = ms(at) }
      if gone {
        timing["code"] = "lateSheetGone"
        events.emit("warning", flowId: w.flowId, timing)
        endWatch(w)
        return
      }
      if ms(w.recancelledAt ?? w.seenAt) >= config.lateSheetWatchMs {
        timing["code"] = "lateSheetStillPresent"
        events.emit("warning", flowId: w.flowId, timing)
        endWatch(w)
        return
      }
    } else if let first = added.first {
      w.sheet = first
      w.sheetId = sheetId(first)
      w.seenAt = now
      events.emit(
        "warning", flowId: w.flowId,
        [
          "code": "lateSheetSeen", "sheet": w.sheetId, "class": first.className,
          "sinceRetireMs": ms(w.startedAt), "activeFlowId": active?.flowId,
          "activeSawSheet": active?.sawSheet,
        ])
      if config.recancelLateSheet {
        w.handle.cancel()
        w.recancelledAt = now
        events.emit("warning", flowId: w.flowId, ["code": "recancelled", "sheet": w.sheetId])
      }
    } else if ms(w.startedAt) >= config.lateSheetWatchMs {
      events.emit(
        "warning", flowId: w.flowId, ["code": "noLateSheet", "afterMs": ms(w.startedAt)])
      endWatch(w)
      return
    }
    pollWatch(w)
  }

  // MARK: timeout

  private func timeout(_ id: String, _ sec: Int) {
    guard let a = active, a.flowId == id else { return }
    flowTimer = nil
    events.emit("timeout", flowId: id, ["afterSeconds": sec])
    // Not deferred: this is the bound, so it must always end the flow. It
    // replies TIMEOUT, not USER_CANCELLED, so Dart can tell the two apart.
    a.handle.cancel()
    retire(a, result: .failure(.timedOut(sec)))
  }
}
