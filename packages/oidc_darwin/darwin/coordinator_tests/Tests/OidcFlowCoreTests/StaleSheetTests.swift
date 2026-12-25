import Foundation
import XCTest

@testable import OidcFlowCore

// #518: a cancel that lands before an ephemeral flow's sheet waits for the
// sheet, but only up to its bound. A flow that retired before its sheet was
// seen (that bound ran out, or its flow timeout fired) can still show the
// sheet later, and a second cancel() on that session has no effect (Apple:
// "Calling cancel() on an already canceled session has no effect"). Such a
// sheet is stale: it belongs to a flow that already retired, never to the next
// flow.
final class StaleSheetTests: XCTestCase {
  /// A short deferred-cancel bound, so the stale path is reached in a few
  /// seconds of virtual time instead of 60.
  private func rig() -> Rig {
    var c = CoordinatorConfig.default
    c.deferredCancelFallbackMs = 2000
    return Rig(config: c)
  }

  private func sheetSeen(_ r: Rig, flow: String) -> Int {
    r.events.events.filter {
      $0.type == "warning" && $0.flowId == flow && ($0.extra["code"] as? String) == "sheetSeen"
    }.count
  }

  private func staleSeen(_ r: Rig, flow: String) -> Int {
    r.events.events.filter {
      $0.type == "warning" && $0.flowId == flow && ($0.extra["code"] as? String) == "staleSheetSeen"
    }.count
  }

  /// A is disposed before its sheet shows and the next manager signs in.
  private func cancelledBeforeSheetThenNext(_ r: Rig) {
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(10)
    r.request("B")
  }

  // The shipped path: the cancel waits for A's sheet, cancels it, and nothing
  // is left over for B.
  func testCancelThatWaitedForTheSheetLeavesNothingStale() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(100)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    XCTAssertNil(r.factory.last("B"), "B waits for A's sheet to leave")
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.factory.last("B"))
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1)
  }

  // The bound ran out, B started, and only then A's sheet showed.
  func testLateSheetAfterTheNextFlowStartedIsStaleNotTheNextFlows() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(2390)
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 1)
    XCTAssertNotNil(r.factory.last("B"), "B started before A's sheet showed")
    let late = Sheet()
    r.probe.presented = [late]
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1, "A's late sheet is reported as stale")
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0, "and never counted as B's")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1, "not cancelled again")
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 0, "B is left alone")
    r.clock.advance(1000)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1, "reported once")
    r.probe.presented = []
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetGone"), 1)
    let own = Sheet()
    r.probe.presented = [own]
    r.clock.advance(100)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1, "B's own sheet still counts")
  }

  func testNextFlowsOwnSheetCountsWhileTheStaleSheetIsStillUp() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(2390)
    let late = Sheet()
    r.probe.presented = [late]
    r.clock.advance(100)
    let own = Sheet()
    r.probe.presented = [late, own]
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1)
  }

  // A's late sheet shows while A settles. The settle gate waits on every
  // sheet on screen, up to its cap, and then B starts: B is not held behind a
  // stale sheet (on a simulator, B signed in with A's late sheet still up).
  func testStaleSheetDuringTheSettleHoldsTheNextFlowOnlyUntilTheCap() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(1995)  // t=2005: the bound ran out at 2000; A is settling
    XCTAssertEqual(r.events.warnings("deferredCancelTimedOut"), 1)
    XCTAssertNil(r.factory.last("B"))
    r.probe.presented = [Sheet()]
    r.clock.advance(1800)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertNil(r.factory.last("B"), "the settle gate waits on the sheet")
    r.clock.advance(400)
    XCTAssertEqual(r.events.warnings("settleCapReached"), 1)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    XCTAssertNotNil(r.factory.last("B"), "B starts at the cap")
    r.clock.advance(100)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0, "the stale sheet is not B's")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
  }

  // A stale sheet that showed while nothing was running is still A's, though
  // no poll was running to see it appear, and B is not held behind it.
  func testStaleSheetThatShowedWhileIdleIsNotTheNextFlows() {
    let r = rig()
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(2500)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    r.probe.presented = [Sheet()]  // shows while idle
    r.clock.advance(500)
    r.request("B")
    XCTAssertNotNil(r.factory.last("B"))
    XCTAssertEqual(r.events.warnings("waitingForDismissal"), 0)
    r.clock.advance(60)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0)
  }

  // A flow that timed out before its sheet was seen is stale-risk too.
  func testTimeoutBeforeTheSheetMakesALateSheetStale() {
    let r = rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.clock.advance(1500)
    XCTAssertNotNil(r.log.index("reply:A:timeout"))
    r.request("B")
    XCTAssertNotNil(r.factory.last("B"))
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0)
  }

  // A late sheet is expected only for a while. Once that window has passed,
  // the next new sheet is the next flow's, not the old flow's.
  func testStaleRiskIsForgottenWhenNoLateSheetShows() {
    let r = rig()
    r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 1)])
    r.clock.advance(1000 + CoordinatorConfig.default.staleSheetWindowMs + 100)
    r.request("B")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1)
  }

  // The accepted cost of matching by order (see the coordinator's
  // scanStale): when the old flow's sheet never shows, the next flow's own
  // sheet is taken for the stale one. That flow still runs, but a cancel of it
  // waits for its own bound.
  func testWhenTheOldSheetNeverShowsTheNextFlowsSheetIsTakenForIt() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(2390)  // A's bound ran out; B is running
    XCTAssertNotNil(r.factory.last("B"))
    r.probe.presented = [Sheet()]  // B's own sheet
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0)
    r.coordinator.cancelCurrent()
    r.clock.advance(1900)
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 0, "B's cancel waits")
    r.clock.advance(200)
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 1, "until B's own bound")
  }

  // A stale sheet that never leaves holds only the settle of the flow it
  // appeared during, up to the cap; later flows have it in their baseline.
  func testStaleSheetThatNeverLeavesDoesNotHoldLaterFlows() {
    let r = rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(2390)
    r.probe.presented = [Sheet()]  // A's late sheet, while B runs
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    r.factory.last("B")!.complete(Rig.redirect)
    r.clock.advance(2100)
    XCTAssertNotNil(r.log.index("reply:B:ok:app://cb?code=1"))
    XCTAssertEqual(r.events.warnings("settleCapReached"), 1)
    r.request("C")
    XCTAssertNotNil(r.factory.last("C"), "C starts at once")
    r.clock.advance(300)
    r.factory.last("C")!.complete(Rig.redirect)
    r.clock.advance(100)
    XCTAssertNotNil(r.log.index("reply:C:ok:app://cb?code=1"))
    XCTAssertEqual(r.events.warnings("settleCapReached"), 1, "C is not held")
  }

  // Nothing changes for a flow whose sheet was seen before it ended.
  func testFlowThatSawItsSheetLeavesNothingStale() {
    let r = rig()
    r.request("A")
    let a = Sheet()
    r.probe.presented = [a]
    r.clock.advance(100)
    r.coordinator.cancelCurrent()
    r.probe.presented = []
    r.clock.advance(300)
    r.request("B")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
  }

  // A standard session's cancel is never deferred (its consent alert is
  // invisible to the probe), so it is not tracked as stale either.
  func testStandardSessionIsNotTrackedAsStale() {
    let r = rig()
    r.request("A", ephemeral: false)
    r.coordinator.cancelCurrent()
    r.clock.advance(400)
    r.request("B", ephemeral: false)
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
  }
}
