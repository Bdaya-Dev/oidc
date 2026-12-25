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
  let log: Log
  init(log: Log) { self.log = log }
  func make(_ req: FlowRequest, onComplete: @escaping (Result<URL?, NSError>) -> Void)
    -> SessionHandle
  {
    let h = FakeHandle(name: req.url.host ?? "?", log: log)
    if !startResults.isEmpty { h.startResult = startResults.removeFirst() }
    h.onComplete = onComplete
    h.onStart = onStart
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

  // #518: a cancel that lands before the sheet waits for the sheet, then
  // cancels the presented session (Apple documents cancel() as dismissing a
  // presented session). It is reported as cancelDeferred.
  func testCancelWaitsForASheetThatShowsLate() {
    let r = Rig()
    r.request("A")
    r.coordinator.cancelCurrent()
    XCTAssertEqual(r.events.warnings("cancelDeferred"), 1)
    r.clock.advance(5000)  // well past the old 2 s cap
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "still waiting for the sheet")
    XCTAssertEqual(r.replies["A"] ?? 0, 0)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1, "cancelled once the sheet is up")
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 0)
  }

  func testCancelDeferredIsReportedOncePerFlow() {
    let r = Rig()
    r.request("A")
    r.coordinator.cancelCurrent()
    r.coordinator.cancelCurrent()
    r.request("B")
    XCTAssertEqual(r.events.warnings("cancelDeferred"), 1)
  }

  // The wait is bounded: without flowTimeoutSeconds, 60 s from the cancel
  // request. Then the session is cancelled anyway and the next flow starts.
  func testDeferredCancelNeverHangsWhenSheetNeverShows() {
    let r = Rig()
    r.request("A")
    r.request("B")
    r.clock.advance(59_900)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0, "still waiting for A's sheet")
    XCTAssertNil(r.log.index("reply:A:superseded"))
    XCTAssertNil(r.factory.last("B"))
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 0)
    r.clock.advance(200)
    let timedOut = r.events.events.filter {
      $0.type == "warning" && ($0.extra["code"] as? String) == "deferredCancelTimedOut"
    }
    XCTAssertEqual(timedOut.count, 1)
    XCTAssertEqual(timedOut.first?.flowId, "1")
    XCTAssertGreaterThanOrEqual(timedOut.first?.extra["waitedMs"] as? Int ?? 0, 60_000)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNotNil(r.factory.last("B"))
  }

  // The wait is at most 60 s even with a longer flowTimeoutSeconds: the
  // bound is whichever runs out first.
  func testLongFlowTimeoutDoesNotStretchTheWait() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 120)])
    r.coordinator.cancelCurrent()
    r.clock.advance(59_900)
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 0)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(200)
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 0)
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    r.clock.advance(70_000)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 0, "timer was cancelled")
    XCTAssertEqual(r.replies["A"], 1)
  }

  // A flow timeout that runs out sooner than 60 s ends the wait instead. The
  // caller asked to cancel, so the reply is the cancel reason, as on the 60 s
  // path, and there is no timeout event.
  func testShorterFlowTimeoutEndsTheWait() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 30)])
    r.clock.advance(10_000)
    r.coordinator.cancelCurrent()
    r.clock.advance(19_900)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(200)
    let timedOut = r.events.events.filter {
      $0.type == "warning" && ($0.extra["code"] as? String) == "deferredCancelTimedOut"
    }
    XCTAssertEqual(timedOut.count, 1)
    XCTAssertEqual(timedOut.first?.extra["waitedMs"] as? Int, 20_000)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 0)
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    XCTAssertNil(r.log.index("reply:A:timeout"))
  }

  // Engine detach while a cancel waits for the sheet: it ends at once.
  func testTeardownWhileACancelWaitsForTheSheet() {
    let r = Rig()
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(100)
    r.coordinator.teardown()
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    XCTAssertEqual(r.clock.pendingTimers, 0)
    r.clock.advance(70_000)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 0)
    XCTAssertEqual(r.replies["A"], 1)
  }

  // A flow timeout in the same poll interval as the sheet's first frame: the
  // retiring flow takes one more look, so its own sheet is not left to be
  // mistaken for the next flow's late one.
  func testTimeoutInTheIntervalTheSheetAppearsLeavesNothingStale() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.clock.advance(990)
    r.probe.presented = [Sheet()]
    r.clock.advance(10)  // the flow timer runs before the poll due at 1000
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
    XCTAssertEqual(
      r.events.events.filter {
        $0.flowId == "1" && ($0.extra["code"] as? String) == "sheetSeen"
      }.count, 1)
    r.probe.presented = []
    r.clock.advance(300)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
    r.request("B")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
    XCTAssertEqual(
      r.events.events.filter {
        $0.flowId == "2" && ($0.extra["code"] as? String) == "sheetSeen"
      }.count, 1)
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
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    r.clock.advance(500)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
    XCTAssertEqual(r.replies["A"], 1)
    r.clock.advance(10_000)
    XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
  }

  // The timeout is the bound: it ends the flow even when a deferred cancel is
  // still waiting for a sheet that has not shown. The flow replies with the
  // cancel reason, and the queued flow starts.
  func testFlowTimeoutOverridesDeferredCancel() {
    let r = Rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.request("B")  // supersede: A's cancel is deferred until its sheet is seen
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    r.clock.advance(1100)
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    r.clock.advance(400)
    XCTAssertNotNil(r.log.index("reply:A:superseded"))
    XCTAssertNotNil(r.factory.last("B"))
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
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 1)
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
      // Past the 60 s bound of a cancel still waiting for a sheet.
      r.clock.advance(75_000)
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
