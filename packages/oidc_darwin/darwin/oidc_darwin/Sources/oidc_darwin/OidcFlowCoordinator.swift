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
// A cancel that lands before an ephemeral flow's sheet is on screen (#518)
// waits for the sheet. cancel() on a session whose sheet has not appeared yet
// does not stop the sheet from appearing later, and the sheet then stays up. A
// second cancel() has no effect (Apple: "Calling cancel() on an already
// canceled session has no effect"); on iOS 26.5 simulators it dismissed none
// of 11 late sheets. On a presented session cancel() dismisses the sheet
// (Apple: "If the session has already presented a view with the
// authentication webpage, calling this method dismisses that view"). So the
// cancel waits until the presence poll sees the sheet, about 100 ms after the
// request on a simulator, and the settle gate then waits for it to leave
// before the next flow starts. The wait ends at deferredCancelMaxWaitMs (60 s)
// after the cancel request, or at the flow's flowTimeoutSeconds if that comes
// first.
//
// A flow that still retired before its sheet was seen (that bound ran out, or
// its flow timeout fired) is remembered as "stale-risk" for a while. The first
// sheet that appears after it retired is its late sheet ("stale"): reported as
// staleSheetSeen and never counted as another flow's sheet.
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
  /// Longest a cancel waits for the sheet (#518), counted from the cancel
  /// request; the flow's flowTimeoutSeconds ends it sooner if it comes first.
  /// It only runs after a cancel was requested, so it never ends a live login.
  /// The sheet normally shows within about 100 ms; this only matters when it
  /// never does.
  var deferredCancelMaxWaitMs = 60_000
  /// How long after a flow retired before its sheet was seen a late sheet is
  /// still attributed to it. After that the next new sheet is the next flow's.
  var staleSheetWindowMs = 60_000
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
    /// The sheet the presence poll attributed to this flow.
    var ownSheet: WeakRef?
    // A cancel was requested before the sheet appeared: it waits until the
    // presence poll has seen the sheet (#518, see the header).
    var cancelPending = false
    #if DEBUG
      var pollBlind = false
    #endif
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
    let ownSheet: WeakRef?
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
      ownSheet = a.ownSheet
      req = a.req
      self.result = result
      self.settleStart = settleStart
    }
  }

  /// A flow that retired (cancelled or timed out) before its ephemeral sheet
  /// was seen. Kept until its late sheet has come and gone, or until
  /// staleSheetWindowMs passed with no late sheet.
  private final class StaleRisk {
    let flowId: String
    let retiredAt: TimeInterval
    /// What was on screen when it retired: nothing in here is its late sheet.
    let before: PresentedSnapshot
    /// Its late sheet, once one appeared.
    var sheet: WeakRef?
    init(flowId: String, retiredAt: TimeInterval, before: PresentedSnapshot) {
      self.flowId = flowId
      self.retiredAt = retiredAt
      self.before = before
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
  private var staleRisks: [StaleRisk] = []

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

  #if DEBUG
    private var hideNextSheet = false

    /// Test-only, for the debug hook channel in OidcPlugin: the next flow's
    /// presence poll sees no sheet. Its flow timeout then fires while the
    /// sheet is up but unseen, which is the race lookOnceMore covers.
    func hideNextFlowSheetFromPoll() { hideNextSheet = true }

    /// Test-only: fires the active flow's flowTimeoutSeconds now, through the
    /// same path as its timer. Does nothing for a flow without a timeout.
    func fireFlowTimeoutNow() {
      guard let a = active, let t = flowTimer, t.id == a.flowId,
        let sec = (a.req.opts["flowTimeoutSeconds"] as? NSNumber)?.intValue
      else { return }
      t.timer.cancel()
      timeout(a.flowId, sec)
    }
  #endif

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
    staleRisks.removeAll()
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
        events.emit("warning", flowId: a.flowId, ["code": "cancelDeferred"])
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
    #if DEBUG
      a.pollBlind = hideNextSheet
      hideNextSheet = false
    #endif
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
  // flow. The one deadline here, deferredCancelMaxWaitMs, applies only after
  // a cancel was already requested.

  private func pollPresence(_ a: Active) {
    a.presenceTimer = scheduler.after(ms: config.presencePollMs) { [weak self, weak a] in
      guard let self = self, let a = a, self.active === a else { return }
      let snap = self.probe.snapshot()
      self.scanStale(snap)
      let new = snap.added(relativeTo: a.baseline).filter { !self.isStale($0) }
      #if DEBUG
        let added = a.pollBlind ? [] : new
      #else
        let added = new
      #endif
      if let first = added.first {
        a.sawSheet = true
        a.ownSheet = first
        self.events.emit(
          "warning", flowId: a.flowId, ["code": "sheetSeen", "class": first.className])
        if a.cancelPending { self.cancelNow(a) }
        return
      }
      // A flow timer that comes first ends the wait in timeout() instead.
      if a.cancelPending {
        let waitedMs = self.waitedMs(since: a.cancelRequestedAt)
        if waitedMs >= self.config.deferredCancelMaxWaitMs {
          self.deferredCancelTimedOut(a, waitedMs: waitedMs)
          self.cancelNow(a)
          return
        }
      }
      self.pollPresence(a)
    }
  }

  // MARK: completion and settle gate

  private func completed(_ id: String, _ r: Result<URL?, NSError>) {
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
    if probe.isActive && a.req.preferEphemeral && !a.sawSheet { lookOnceMore(a) }
    if probe.isActive && a.req.preferEphemeral && !a.sawSheet,
      case .failure(let e) = result
    {
      switch e {
      case .cancelled, .superseded, .timedOut:
        // Ended by cancel() before its sheet was seen: the sheet may still
        // come (#518).
        staleRisks.append(
          StaleRisk(flowId: a.flowId, retiredAt: scheduler.now(), before: probe.snapshot()))
      case .startFailed, .platform:
        break
      }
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
    let snap = probe.snapshot()
    scanStale(snap)
    // Every sheet on screen holds the gate, a stale one included (up to the
    // cap); only a sheet that is not stale counts as this flow's.
    let added = snap.added(relativeTo: s.baseline)
    if !added.isEmpty {
      if let first = added.first(where: { !isStale($0) }) {
        if !s.sawSheet {
          events.emit(
            "warning", flowId: s.flowId, ["code": "sheetSeen", "class": first.className])
        }
        s.sawSheet = true
      }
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

  /// The poll samples every presencePollMs, so a flow timeout can land after
  /// the sheet appeared but before a poll saw it. One more look before the
  /// flow retires keeps that sheet from being left for scanStale to give to
  /// the next flow. Older stale-risk flows still claim a new sheet first.
  private func lookOnceMore(_ a: Active) {
    let snap = probe.snapshot()
    scanStale(snap)
    guard let first = snap.added(relativeTo: a.baseline).first(where: { !isStale($0) })
    else { return }
    a.sawSheet = true
    a.ownSheet = first
    events.emit(
      "warning", flowId: a.flowId,
      ["code": "sheetSeen", "class": first.className, "via": "retire"])
  }

  // MARK: stale sheets (#518)

  private func isStale(_ ref: WeakRef) -> Bool {
    guard let o = ref.object else { return false }
    return staleRisks.contains { $0.sheet?.object === o }
  }

  /// Attributes the first sheet that appeared after a stale-risk flow retired
  /// to it, oldest flow first, and forgets a flow once its late sheet is gone
  /// or once staleSheetWindowMs passed without one.
  ///
  /// The attribution is by order: a stale-risk flow asked for its sheet before
  /// any later flow started, so the first new sheet is its. No public API ties
  /// a presented view controller to the session that presented it. The sheet
  /// a live or settling flow already counted as its own is never taken. The
  /// late sheet is not cancelled again: Apple documents that as having no
  /// effect, and on a simulator it never dismissed one.
  private func scanStale(_ snap: PresentedSnapshot) {
    guard !staleRisks.isEmpty else { return }
    let live = snap.refs.compactMap { $0.object }
    let now = scheduler.now()
    staleRisks.removeAll { risk in
      guard let sheet = risk.sheet else {
        return Int((now - risk.retiredAt) * 1000) >= config.staleSheetWindowMs
      }
      let gone = sheet.object.map { o in !live.contains { $0 === o } } ?? true
      if gone {
        events.emit("warning", flowId: risk.flowId, ["code": "staleSheetGone"])
      }
      return gone
    }
    let own = [active?.ownSheet?.object, settling?.ownSheet?.object].compactMap { $0 }
    for risk in staleRisks where risk.sheet == nil {
      let candidate = snap.added(relativeTo: risk.before).first { ref in
        guard let o = ref.object else { return false }
        return !isStale(ref) && !own.contains { $0 === o }
      }
      guard let sheet = candidate else { continue }
      risk.sheet = sheet
      events.emit(
        "warning", flowId: risk.flowId,
        [
          "code": "staleSheetSeen", "class": sheet.className,
          "activeFlowId": active?.flowId,
        ])
    }
  }

  // MARK: deferred cancel bound

  private func waitedMs(since t: TimeInterval) -> Int {
    Int((scheduler.now() - t) * 1000)
  }

  /// The bound on a cancel that waited for the sheet ran out with no sheet
  /// seen. The session is cancelled anyway and the next flow can start; a
  /// sheet that still shows is stale.
  private func deferredCancelTimedOut(_ a: Active, waitedMs: Int) {
    events.emit(
      "warning", flowId: a.flowId, ["code": "deferredCancelTimedOut", "waitedMs": waitedMs])
  }

  // MARK: timeout

  private func timeout(_ id: String, _ sec: Int) {
    guard let a = active, a.flowId == id else { return }
    flowTimer = nil
    if a.cancelPending {
      // The caller already asked to cancel; the timer only ends the wait for
      // the sheet. The reply is the cancel reason, as when the 60 s run out.
      deferredCancelTimedOut(a, waitedMs: waitedMs(since: a.cancelRequestedAt))
      cancelNow(a)
      return
    }
    events.emit("timeout", flowId: id, ["afterSeconds": sec])
    // Not deferred: this is the bound, so it must always end the flow. It
    // replies TIMEOUT, not USER_CANCELLED, so Dart can tell the two apart.
    a.handle.cancel()
    retire(a, result: .failure(.timedOut(sec)))
  }
}
