import Foundation
import XCTest

@testable import OidcFlowCore

// MARK: fakes

final class Token: Cancellable {
  var cancelled = false
  func cancel() { cancelled = true }
}

final class VClock: Scheduler {
  private(set) var ms = 0
  private var seq = 0
  private var timers: [(due: Int, seq: Int, token: Token, work: () -> Void)] = []
  func now() -> TimeInterval { TimeInterval(ms) / 1000 }
  func after(ms delay: Int, _ work: @escaping () -> Void) -> Cancellable {
    let t = Token()
    seq += 1
    timers.append((ms + delay, seq, t, work))
    return t
  }
  func advance(_ delta: Int) {
    let target = ms + delta
    while true {
      timers.removeAll { $0.token.cancelled }
      guard let next = timers.filter({ $0.due <= target }).min(by: { ($0.due, $0.seq) < ($1.due, $1.seq) })
      else { break }
      timers.removeAll { $0.seq == next.seq }
      ms = max(ms, next.due)
      next.work()
    }
    ms = target
  }
  var pendingTimers: Int { timers.filter { !$0.token.cancelled }.count }
}

final class Sheet {}

final class FakeProbe: PresentationProbe {
  var isActive = true
  var presented: [Sheet] = []
  func snapshot() -> PresentedSnapshot { PresentedSnapshot(presented.map { WeakRef($0) }) }
}

final class Log {
  var lines: [String] = []
  func add(_ s: String) { lines.append(s) }
  func index(_ s: String) -> Int? { lines.firstIndex(of: s) }
}

final class FakeHandle: SessionHandle {
  let name: String
  let log: Log
  var startResult = true
  var started = false
  var cancelCount = 0
  var completed = false
  var onComplete: ((Result<URL?, NSError>) -> Void)!
  var onStart: ((FakeHandle) -> Void)?
  // A realistic session (#518): a sheet shows up whenever the system gets to
  // it, even after a cancel() that landed before it was on screen (#504). Only
  // the FIRST cancel() on a session can dismiss its sheet; later ones are
  // no-ops (Apple: "Calling cancel() on an already canceled session has no
  // effect"). A sheet that appears after the first cancel therefore stays.
  weak var probe: FakeProbe?
  var sheet: Sheet?
  init(name: String, log: Log) {
    self.name = name
    self.log = log
  }
  func start() -> Bool {
    onStart?(self)
    started = startResult
    log.add("start:\(name)")
    return startResult
  }
  func cancel() {
    cancelCount += 1
    log.add("cancel:\(name)")
    if cancelCount == 1, let s = sheet {
      sheet = nil
      probe?.presented.removeAll { $0 === s }
    }
  }
  /// The system presents this session's sheet now.
  @discardableResult
  func present() -> Sheet {
    let s = Sheet()
    sheet = s
    probe?.presented.append(s)
    return s
  }
  func complete(_ r: Result<URL?, NSError>) {
    completed = true
    onComplete(r)
  }
}

final class FakeFactory: SessionFactory {
  var handles: [FakeHandle] = []
  var startResults: [Bool] = []
  var onStart: ((FakeHandle) -> Void)?
  weak var probe: FakeProbe?
  let log: Log
  init(log: Log) { self.log = log }
  func make(_ req: FlowRequest, onComplete: @escaping (Result<URL?, NSError>) -> Void)
    -> SessionHandle
  {
    let h = FakeHandle(name: req.url.host ?? "?", log: log)
    if !startResults.isEmpty { h.startResult = startResults.removeFirst() }
    h.onComplete = onComplete
    h.onStart = onStart
    h.probe = probe
    handles.append(h)
    return h
  }
  func last(_ name: String) -> FakeHandle? { handles.last { $0.name == name } }
}

final class FakeEvents: EventSink {
  var events: [(type: String, flowId: String, extra: [String: Any?])] = []
  func emit(_ type: String, flowId: String, _ extra: [String: Any?]) {
    events.append((type, flowId, extra))
  }
  func emitCompletion(flowId: String, _ result: Result<URL?, NSError>) {
    emit("completion", flowId: flowId, [:])
  }
  func warnings(_ code: String) -> Int {
    events.filter { $0.type == "warning" && ($0.extra["code"] as? String) == code }.count
  }
}

final class Rig {
  let log = Log()
  let clock = VClock()
  let probe = FakeProbe()
  let events = FakeEvents()
  let factory: FakeFactory
  var coordinator: OidcFlowCoordinator!
  var replies: [String: Int] = [:]
  init(config: CoordinatorConfig = .default) {
    factory = FakeFactory(log: log)
    factory.probe = probe
    coordinator = OidcFlowCoordinator(
      factory: factory, probe: probe, scheduler: clock, events: events, config: config)
  }
  func request(
    _ name: String, ephemeral: Bool = true, opts: [String: Any] = [:],
    onReply: (() -> Void)? = nil
  ) {
    let req = FlowRequest(
      url: URL(string: "https://\(name)/auth")!, redirectUri: nil, callbackScheme: "app",
      preferEphemeral: ephemeral, opts: opts,
      reply: { [unowned self] r in
        self.replies[name, default: 0] += 1
        switch r {
        case .success(let s): self.log.add("reply:\(name):ok:\(s ?? "nil")")
        case .failure(.cancelled): self.log.add("reply:\(name):cancelled")
        case .failure(.superseded): self.log.add("reply:\(name):superseded")
        case .failure(.timedOut): self.log.add("reply:\(name):timeout")
        case .failure(.startFailed): self.log.add("reply:\(name):startFailed")
        case .failure(.platform): self.log.add("reply:\(name):platform")
        }
        onReply?()
      })
    coordinator.request(req)
  }
  static let redirect = Result<URL?, NSError>.success(URL(string: "app://cb?code=1"))
}

// MARK: tests

final class OidcFlowCoordinatorTests: XCTestCase {
  func testS1FastPathStartsSynchronously() {
    let r = Rig()
    r.request("A")
    XCTAssertEqual(r.log.lines, ["start:A"])
    XCTAssertEqual(r.events.warnings("waitingForDismissal"), 0)
  }

  func testS2ReplyHeldUntilSheetGone() {
    let r = Rig()
    r.request("A")
    let sheet = Sheet()
    r.probe.presented = [sheet]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.clock.advance(500)
    XCTAssertNil(r.log.index("reply:A:ok:app://cb?code=1"))
    r.probe.presented = []
    r.clock.advance(100)
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertEqual(r.events.warnings("settled"), 1)
    r.clock.advance(5000)
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS3FlickerDoesNotOpenEarly() {
    let r = Rig()
    r.request("A")
    let sheet = Sheet()
    r.probe.presented = [sheet]
    r.clock.advance(10)
    r.factory.last("A")!.complete(Rig.redirect)
    for k in 0..<8 {
      _ = r.clock.after(ms: 8 + 32 * k - 10) { r.probe.presented = [sheet] }
      _ = r.clock.after(ms: 24 + 32 * k - 10) { r.probe.presented = [] }
    }
    r.clock.advance(250)
    XCTAssertEqual(r.replies["A"] ?? 0, 0)
    r.clock.advance(200)
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS4CapWhenProbeNeverClears() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(50)
    r.factory.last("A")!.complete(Rig.redirect)
    r.clock.advance(1900)
    XCTAssertEqual(r.replies["A"] ?? 0, 0)
    r.clock.advance(200)
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertEqual(r.events.warnings("settleCapReached"), 1)
  }

  func testS5NoSheetSeenWaitsMinimum() {
    let r = Rig()
    r.request("A")
    r.factory.last("A")!.complete(Rig.redirect)
    r.clock.advance(200)
    XCTAssertEqual(r.replies["A"] ?? 0, 0)
    r.clock.advance(100)
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS6ChainedRequestWaitsAndReplyComesFirst() {
    let r = Rig()
    r.request("A")
    let sheet = Sheet()
    r.probe.presented = [sheet]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.clock.advance(30)
    r.request("B")
    XCTAssertEqual(r.events.warnings("waitingForDismissal"), 1)
    XCTAssertEqual(r.factory.handles.count, 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "nobody is cancelled")
    r.clock.advance(300)
    XCTAssertEqual(r.factory.handles.count, 1, "sheet still up")
    r.probe.presented = []
    r.clock.advance(100)
    let a = r.log.index("reply:A:ok:app://cb?code=1")
    let b = r.log.index("start:B")
    XCTAssertNotNil(a)
    XCTAssertNotNil(b)
    XCTAssertLessThan(a!, b!)
  }

  func testS7SupersedeActiveSettlesThenStartsNew() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    let sheetA = r.probe.presented[0]
    r.request("B")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.factory.handles.count, 1)
    XCTAssertEqual(r.replies["A"] ?? 0, 0)
    _ = sheetA
    r.probe.presented = []
    r.clock.advance(100)
    XCTAssertLessThan(r.log.index("reply:A:superseded")!, r.log.index("start:B")!)
  }

  func testSupersedeBeforeSheetAppearsDefersCancelUntilSeen() {
    let r = Rig()
    r.request("A")
    r.request("B")  // supersedes A before its sheet exists
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "cancel deferred")
    XCTAssertEqual(r.events.warnings("waitingForDismissal"), 1)
    r.clock.advance(100)
    r.probe.presented = [Sheet()]  // the sheet appears
    r.clock.advance(60)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertNil(r.factory.last("B"))
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNotNil(r.factory.last("B"))
  }

  func testDeferredCancelNeverHangsWhenSheetNeverShows() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    // A keeps the native slot, so B waits; the backstop releases it.
    r.clock.advance(400)
    XCTAssertNil(r.factory.last("B"))
    r.clock.advance(60_000)
    XCTAssertEqual(r.events.warnings("abandonedBackstop"), 1)
    XCTAssertNotNil(r.factory.last("B"))
  }

  // MARK: #518 abandoned session (cancel pending until the late sheet shows)

  func testFakeModelsTheTwoCancelRules() {
    let r = Rig()
    r.request("A")
    let a = r.factory.last("A")!
    a.cancel()  // before the sheet is up: does not stop it
    let late = a.present()
    XCTAssertTrue(r.probe.presented.contains { $0 === late }, "the late sheet shows")
    a.cancel()  // second cancel: no effect
    XCTAssertTrue(r.probe.presented.contains { $0 === late }, "and it stays")
    let r2 = Rig()
    r2.request("A")
    let a2 = r2.factory.last("A")!
    a2.present()
    a2.cancel()  // first cancel on a presented sheet dismisses it
    XCTAssertTrue(r2.probe.presented.isEmpty)
  }

  func testCapExpiresWithNoSheetKeepsSessionUncancelledAndNextFlowQueued() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    XCTAssertEqual(r.events.warnings("abandonedAwaitingSheet"), 1)
    XCTAssertNotNil(r.log.index("reply:A:superseded"), "Dart still gets its reply")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "no cancel yet")
    r.clock.advance(5000)
    XCTAssertNil(r.factory.last("B"), "A keeps the native slot")
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testLateSheetGetsExactlyOneCancelThenQueuedFlowStarts() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(7000)
    let a = r.factory.last("A")!
    a.present()  // the late sheet
    r.clock.advance(60)
    XCTAssertEqual(a.cancelCount, 1, "exactly one cancel")
    XCTAssertEqual(r.events.warnings("lateSheetCancelled"), 1)
    XCTAssertTrue(r.probe.presented.isEmpty, "the late sheet is gone")
    r.clock.advance(1000)
    XCTAssertEqual(a.cancelCount, 1)
    let b = r.factory.last("B")
    XCTAssertNotNil(b, "B starts once the sheet left")
    XCTAssertEqual(b!.cancelCount, 0, "B is untouched")
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testFlowTimeoutBeforeSheetAlsoWaitsForTheLateSheet() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.request("B")
    r.clock.advance(1100)
    XCTAssertEqual(r.replies["A"], 1)
    let a = r.factory.last("A")!
    XCTAssertEqual(a.cancelCount, 0)
    XCTAssertNil(r.factory.last("B"))
    a.present()
    r.clock.advance(60)
    XCTAssertEqual(a.cancelCount, 1)
    r.clock.advance(1000)
    XCTAssertNotNil(r.factory.last("B"))
  }

  func testAbandonedSessionsCompletionReleasesTheSlotWithoutACancel() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    let a = r.factory.last("A")!
    a.complete(Rig.redirect)  // its own completion; the redirect is ignored
    XCTAssertEqual(r.events.warnings("abandonedCompleted"), 1)
    r.clock.advance(500)
    XCTAssertEqual(a.cancelCount, 0)
    XCTAssertNotNil(r.factory.last("B"))
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertNil(r.log.index("reply:A:ok:app://cb?code=1"))
  }

  // A long flowTimeoutSeconds already ran past the backstop: the timeout cancels
  // at once, as before, and the next sign-in is not held up another minute.
  func testTimeoutPastTheBackstopCancelsAtOnceAndNextFlowStartsWithinASecond() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 90)])
    r.clock.advance(89_900)
    r.request("B")  // supersede: A's cancel is deferred (no sheet seen)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(200)  // A's flow timeout fires at 90 s
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1, "cancelled at once, not abandoned")
    XCTAssertEqual(r.events.warnings("abandonedAwaitingSheet"), 0)
    r.clock.advance(1000)
    XCTAssertNotNil(r.factory.last("B"), "the next flow starts within about 1 s")
  }

  func testBackstopCancelsAndReleasesWhenNoSheetEverShows() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    r.clock.advance(57_000)  // the 60 s backstop counts from the session's start
    XCTAssertNil(r.factory.last("B"))
    r.clock.advance(2000)
    XCTAssertEqual(r.events.warnings("abandonedBackstop"), 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertNotNil(r.factory.last("B"))
  }

  // A's late sheet and B's own sheet: B starts only after A's sheet is gone, so
  // a sheet seen while A is abandoned can only be A's, and B's later sheet
  // never triggers another cancel on A.
  func testAttributionWithAbandonedAAndQueuedB() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    let a = r.factory.last("A")!
    a.present()
    r.clock.advance(1500)
    let b = r.factory.last("B")!
    XCTAssertEqual(a.cancelCount, 1)
    b.present()
    r.clock.advance(500)
    XCTAssertEqual(b.cancelCount, 0, "B's own sheet is not cancelled")
    XCTAssertEqual(a.cancelCount, 1, "A is not cancelled again")
    XCTAssertEqual(r.probe.presented.count, 1)
  }

  func testCapZeroAbandonsAtOnce() {
    let r = Rig()
    r.coordinator.setDeferredCancelMaxMsForTesting(0)
    r.request("A")
    r.request("B")
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.factory.last("A")!.present()
    r.clock.advance(60)
    XCTAssertEqual(r.events.warnings("lateSheetCancelled"), 1)
  }

  func testCancelCurrentDoesNotTouchAnAbandonedSession() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    r.coordinator.cancelCurrent()  // cancels queued B only
    XCTAssertNotNil(r.log.index("reply:B:cancelled"))
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
  }

  func testTeardownCancelsAnAbandonedSessionOnce() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(2100)
    r.coordinator.teardown()
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.replies["B"], 1)
    XCTAssertEqual(r.clock.pendingTimers, 0)
  }

  // A flow whose sheet was seen is cancelled at once, never abandoned.
  func testSeenSheetIsNeverAbandoned() {
    let r = Rig()
    r.request("A")
    r.factory.last("A")!.present()
    r.clock.advance(100)
    r.request("B")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.events.warnings("abandonedAwaitingSheet"), 0)
  }

  func testS8ThirdRequestCancelsQueuedImmediately() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.request("B")
    r.request("C")
    XCTAssertEqual(r.replies["B"], 1)
    XCTAssertNotNil(r.log.index("reply:B:superseded"))
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNil(r.factory.last("B"), "B never started")
    XCTAssertNotNil(r.factory.last("C"))
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS9CancelCurrentSparesSettling() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.request("B")
    r.coordinator.cancelCurrent()
    XCTAssertNotNil(r.log.index("reply:B:cancelled"))
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.log.index("reply:A:ok:app://cb?code=1"))
  }

  func testS10FlowTimeout() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.probe.presented = [Sheet()]
    r.clock.advance(1100)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
  }

  func testS10bTimeoutOfAIgnoresB() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.request("B")
    r.probe.presented = []
    r.clock.advance(300)
    XCTAssertNotNil(r.factory.last("B"))
    r.probe.presented = [Sheet()]
    r.clock.advance(2000)
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 0)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 0)
  }

  func testS12StartReturnsFalse() {
    let r = Rig()
    r.factory.startResults = [false]
    r.request("A")
    XCTAssertNotNil(r.log.index("reply:A:startFailed"))
    r.request("B")
    XCTAssertEqual(r.factory.handles.count, 2)
  }

  // Review 504 B1: a session whose sheet is slow to appear (or invisible to the
  // probe, like the standard session's consent alert) is never cancelled,
  // restarted or failed. The user may take as long as they like.
  func testSlowSheetNeverCancelsOrFailsTheFlow() {
    for ephemeral in [true, false] {
      let r = Rig()
      r.request("A", ephemeral: ephemeral)
      r.clock.advance(30_000)
      XCTAssertEqual(r.factory.handles.count, 1, "never restarted")
      XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
      XCTAssertEqual(r.replies["A"] ?? 0, 0)
      r.probe.presented = [Sheet()]  // the sheet finally shows, the login completes
      r.clock.advance(100)
      r.factory.last("A")!.complete(Rig.redirect)
      r.probe.presented = []
      r.clock.advance(500)
      XCTAssertEqual(r.replies["A"], 1)
      XCTAssertNotNil(r.log.index("reply:A:ok:app://cb?code=1"))
      XCTAssertNil(r.log.index("reply:A:startFailed"))
    }
  }

  // Review 504 B2: flowTimeoutSeconds is armed once per flow and always fires,
  // including while the sheet has not been seen and after the old 2 s deadline.
  func testFlowTimeoutFiresOnceForEphemeralFlowWithoutSheet() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 3)])
    r.clock.advance(2900)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(200)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    XCTAssertEqual(r.factory.handles.count, 1)
    // The sheet was never seen: the session is kept for its one real cancel.
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
    XCTAssertEqual(r.replies["A"], 1)
    r.clock.advance(10_000)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
  }

  // The timeout is the bound: it ends the flow even when a deferred cancel is
  // still waiting for a sheet that has not shown.
  func testFlowTimeoutOverridesDeferredCancel() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.request("B")  // supersede: A's cancel is deferred until its sheet is seen
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(1100)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "abandoned, cancel pending")
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testB1NonEphemeralSupersedeCancelsAtOnce() {
    let r = Rig()
    r.request("A", ephemeral: false)  // consent alert is up, probe sees nothing
    r.request("B", ephemeral: false)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1, "cancel is not deferred")
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNotNil(r.factory.last("B"))
  }

  // Review 504 B2 (I1): the completion handler runs inside start(), then
  // start() returns false. Exactly one reply.
  func testB2SynchronousCompletionThenStartFalseRepliesOnce() {
    for ios in [true, false] {
      let r = Rig()
      r.probe.isActive = ios
      r.factory.startResults = [false]
      r.factory.onStart = { h in
        h.complete(.failure(NSError(domain: "WebAuthenticationSession", code: 3)))
      }
      r.request("A")
      r.clock.advance(5000)
      XCTAssertEqual(r.replies["A"], 1, "ios=\(ios) log=\(r.log.lines)")
      r.request("B")
      XCTAssertEqual(r.factory.handles.count, 2, "queue not blocked")
    }
  }

  // Pins the `guard active === a` in begin()'s start()==false path. On macOS the
  // completion inside start() settles synchronously, A's reply starts B, and B
  // is already the active flow when A's begin() resumes. Without the guard,
  // begin() would clear B's active flow and timer and emit a bogus "failed".
  func testStartFalseAfterSyncCompletionDoesNotClobberFlowStartedByReply() {
    let r = Rig()
    r.probe.isActive = false
    r.factory.startResults = [false]
    var first = true
    r.factory.onStart = { h in
      guard first else { return }
      first = false
      h.complete(.failure(NSError(domain: "WebAuthenticationSession", code: 3)))
    }
    r.request("A") {
      r.request("B", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    }
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertEqual(r.events.events.filter { $0.type == "failed" }.count, 0)
    XCTAssertEqual(r.factory.handles.count, 2)
    r.clock.advance(1100)  // B's flow timer must still be armed
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 0, "abandoned, cancel pending")
    XCTAssertEqual(r.replies["B"], 1)
  }

  func testB2CallOnceGuardOnReply() {
    let r = Rig()
    r.request("A")
    r.factory.last("A")!.complete(Rig.redirect)
    r.coordinator.teardown()
    r.clock.advance(5000)
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS14ReentrantRequestFromReply() {
    let r = Rig()
    r.request("A") { [unowned r] in r.request("B") }
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.factory.last("B"))
    XCTAssertEqual(r.replies["A"], 1)
  }

  func testS15MacOSIsSynchronous() {
    let r = Rig()
    r.probe.isActive = false
    r.request("A")
    r.factory.last("A")!.complete(Rig.redirect)
    XCTAssertEqual(r.replies["A"], 1, "reply inside completed()")
    XCTAssertEqual(r.clock.pendingTimers, 0)
    r.request("B")
    XCTAssertEqual(r.log.lines.last, "start:B")
    r.request("C")  // supersede: A cancelled sync, new starts at once
    XCTAssertEqual(r.log.lines.suffix(3), ["cancel:B", "reply:B:superseded", "start:C"])
  }

  func testTeardownRepliesEverything() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.request("B")
    r.coordinator.teardown()
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertEqual(r.replies["B"], 1)
  }

  // MARK: multi-manager (one coordinator per engine; managers are just callers)

  func testM1TwoManagersStartTogether() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(r.factory.handles.count, 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    r.probe.presented = []
    r.clock.advance(300)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNotNil(r.factory.last("B"))
    r.factory.last("B")!.complete(Rig.redirect)
    r.clock.advance(400)
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertEqual(r.replies["B"], 1)
  }

  func testM2ChainedAcrossManagersAndAwaitedFlow() {
    let r = Rig()
    r.request("A")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    r.factory.last("A")!.complete(Rig.redirect)
    r.request("B")  // other manager, mid-dismissal
    r.probe.presented = []
    r.clock.advance(100)
    XCTAssertEqual(r.replies["A"], 1)
    r.probe.presented = [Sheet()]
    r.clock.advance(50)
    r.factory.last("B")!.complete(Rig.redirect)
    r.probe.presented = []
    r.clock.advance(100)
    XCTAssertEqual(r.replies["B"], 1)
    // awaiting then starting again takes the fast path
    r.request("A2")
    XCTAssertEqual(r.log.lines.last, "start:A2")
  }

  func testM3RapidFire() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.request("C")
    XCTAssertEqual(r.replies["B"], 1)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    r.probe.presented = []
    r.clock.advance(300)
    XCTAssertEqual(r.replies["A"], 1)
    XCTAssertNil(r.factory.last("B"))
    XCTAssertNotNil(r.factory.last("C"))
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
  }

  // MARK: S16 property test

  func testS16RandomInterleavings() {
    for seed in 1...300 {
      var rng = LCG(seed: UInt64(seed))
      let r = Rig()
      var violations: [String] = []
      var names: [String] = []
      r.factory.onStart = { [unowned r] h in
        let capped = r.events.warnings("settleCapReached") > 0
        for o in r.factory.handles where o !== h && o.name != h.name {
          if (o.completed || o.cancelCount > 0) && r.replies[o.name, default: 0] == 0 && !capped {
            violations.append("start \(h.name) while \(o.name) unsettled (seed \(seed))")
          }
        }
      }
      var sheet: Sheet?
      for step in 0..<60 {
        switch rng.next() % 7 {
        case 0, 1:
          let n = "m\(names.count)"
          names.append(n)
          r.request(n, opts: rng.next() % 4 == 0 ? ["flowTimeoutSeconds": NSNumber(value: 1)] : [:])
        case 2:
          if let h = r.factory.handles.last(where: { !$0.completed }) {
            h.complete(rng.next() % 3 == 0 ? .failure(NSError(domain: "x", code: 1)) : Rig.redirect)
          }
        case 3: r.coordinator.cancelCurrent()
        case 4:
          sheet = sheet == nil ? Sheet() : nil
          r.probe.presented = sheet.map { [$0] } ?? []
        default: r.clock.advance(Int(rng.next() % 700))
        }
        _ = step
      }
      sheet = nil
      r.probe.presented = []
      r.coordinator.cancelCurrent()
      r.clock.advance(15_000)
      r.clock.advance(120_000)  // an abandoned session is released by its backstop
      for n in names {
        XCTAssertEqual(r.replies[n, default: 0], 1, "\(n) replies, seed \(seed)")
      }
      XCTAssertEqual(violations, [])
    }
  }
}

struct LCG {
  var s: UInt64
  init(seed: UInt64) { s = seed &* 6364136223846793005 &+ 1442695040888963407 }
  mutating func next() -> UInt64 {
    s = s &* 6364136223846793005 &+ 1442695040888963407
    return s >> 33
  }

  // e2e-gap-audit B5: a timeout must reach Dart as TIMEOUT, never as the
  // USER_CANCELLED a closed sheet produces, and it emits no `cancelled` event.
  func testTimeoutRepliesTimedOutNotCancelled() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.probe.presented = [Sheet()]
    r.clock.advance(1100)
    r.probe.presented = []
    r.clock.advance(300)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
    XCTAssertNil(r.log.index("reply:A:cancelled"))
    XCTAssertEqual(r.events.events.filter { $0.type == "cancelled" }.count, 0)
    XCTAssertEqual(r.replies["A"], 1)
  }

  // A cancelApple() is still a cancel, even after a supersede was deferred.
  func testCancelCurrentRepliesCancelled() {
    let r = Rig()
    r.request("A", ephemeral: false)
    r.coordinator.cancelCurrent()
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
  }

  // e2e-gap-audit B5: a superseded flow is told so, not "cancelled".
  func testSupersedeRepliesSupersededNotCancelled() {
    let r = Rig()
    r.request("A", ephemeral: false)
    r.request("B", ephemeral: false)
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNil(r.log.index("reply:A:cancelled"))
  }
}
