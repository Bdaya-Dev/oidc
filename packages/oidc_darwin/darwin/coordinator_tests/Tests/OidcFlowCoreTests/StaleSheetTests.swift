import Foundation
import XCTest

@testable import OidcFlowCore

// #518: an ephemeral flow cancelled before its sheet was seen (the deferred
// cancel expired, or its flow timeout fired) can still show its sheet later,
// and a second cancel() on that session has no effect (Apple: "Calling cancel()
// on an already canceled session has no effect"). Such a sheet is stale: it
// belongs to a flow that already retired, never to the next flow.
final class StaleSheetTests: XCTestCase {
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

  /// A is disposed before its sheet shows, the next manager signs in, and the
  /// deferred cancel expires: A settles at once and B starts.
  private func cancelledBeforeSheetThenNext(
    _ r: Rig, nextOpts: [String: Any] = [:]
  ) {
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(10)
    r.request("B", opts: nextOpts)
  }

  // The CI ordering from run 51734905656: deferredCancelExpired, cancelled,
  // settled, opened B, and only then A's sheet.
  func testLateSheetAfterTheNextFlowStartedIsStaleNotTheNextFlows() {
    let r = Rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(2390)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    XCTAssertNotNil(r.factory.last("B"), "B started before A's sheet showed")
    let late = Sheet()
    r.probe.presented = [late]
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1, "A's late sheet is reported as stale")
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0, "and never counted as B's")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 2, "A is cancelled again")
    XCTAssertEqual(r.factory.last("B")!.cancelCount, 0, "B is left alone")
    r.clock.advance(1000)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1, "reported once")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 2, "cancelled again once")
    r.probe.presented = []
    r.clock.advance(100)
    let own = Sheet()
    r.probe.presented = [own]
    r.clock.advance(100)
    XCTAssertEqual(sheetSeen(r, flow: "2"), 1, "B's own sheet still counts")
  }

  func testNextFlowsOwnSheetCountsWhileTheStaleSheetIsStillUp() {
    let r = Rig()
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

  // #518's forced trace: A's late sheet shows during A's own settle and
  // outlasts the settle cap. B must not start over it.
  func testStaleSheetHoldsTheNextFlowUntilItIsGone() {
    let r = Rig()
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(1995)  // t=2005: the cap expired at 2000 and A is settling
    XCTAssertNil(r.factory.last("B"))
    let late = Sheet()
    r.probe.presented = [late]
    r.clock.advance(5000)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 2)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"), "A's caller is not held")
    XCTAssertNil(r.factory.last("B"), "B does not start over A's sheet")
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.factory.last("B"), "B starts once the stale sheet is gone")
    XCTAssertEqual(sheetSeen(r, flow: "2"), 0)
  }

  // A stale sheet that showed while nothing was running still holds the next
  // flow, though no poll was running to see it appear.
  func testStaleSheetThatShowedWhileIdleHoldsTheNextFlow() {
    let r = Rig()
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(2500)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
    r.probe.presented = [Sheet()]  // shows while idle
    r.clock.advance(500)
    r.request("B")
    XCTAssertNil(r.factory.last("B"))
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    XCTAssertEqual(r.events.warnings("waitingForDismissal"), 1)
    r.probe.presented = []
    r.clock.advance(200)
    XCTAssertNotNil(r.factory.last("B"))
  }

  // The hold has the same bound as a live flow: the held flow's own
  // flowTimeoutSeconds. When the stale sheet never leaves, the held flow ends
  // with a timeout and says why.
  func testHeldFlowEndsWithItsOwnTimeoutWhenTheStaleSheetStays() {
    let r = Rig()
    cancelledBeforeSheetThenNext(r, nextOpts: ["flowTimeoutSeconds": NSNumber(value: 3)])
    r.clock.advance(1995)
    r.probe.presented = [Sheet()]
    // A settles until its settle cap (t=4000), then B is held: its timeout
    // runs from there.
    r.clock.advance(4500)
    XCTAssertNil(r.factory.last("B"))
    XCTAssertNil(r.log.index("reply:B:timeout"))
    r.clock.advance(1000)
    XCTAssertNotNil(r.log.index("reply:B:timeout"))
    XCTAssertEqual(r.events.warnings("staleSheetBlocked"), 1)
    XCTAssertNil(r.factory.last("B"), "B never started")
    XCTAssertEqual(r.replies["B"], 1)
  }

  // A flow that timed out before its sheet was seen is stale-risk too.
  func testTimeoutBeforeTheSheetMakesALateSheetStale() {
    let r = Rig()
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

  // Nothing changes for a flow whose sheet was seen before it ended.
  func testFlowThatSawItsSheetLeavesNothingStale() {
    let r = Rig()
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
    let r = Rig()
    r.request("A", ephemeral: false)
    r.coordinator.cancelCurrent()
    r.clock.advance(400)
    r.request("B", ephemeral: false)
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
  }

  // The debug hook's settings reach the CI ordering within one poll, which is
  // what the forced integration scenario relies on; nil restores them.
  func testTestConfigReachesTheOrderingAtOnceAndResets() {
    let r = Rig()
    r.coordinator.setTestConfig(deferredCancelMaxMs: 0, cleanTicks: 1, minSettleNoSheetMs: 0)
    cancelledBeforeSheetThenNext(r)
    r.clock.advance(60)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    XCTAssertNotNil(r.factory.last("B"), "B starts within one poll of the cancel")
    r.probe.presented = [Sheet()]
    r.clock.advance(100)
    XCTAssertEqual(staleSeen(r, flow: "1"), 1)
    r.coordinator.setTestConfig(deferredCancelMaxMs: nil, cleanTicks: nil, minSettleNoSheetMs: nil)
    r.probe.presented = []
    r.clock.advance(100)
    r.request("C")  // supersedes B before its sheet: deferred for the full 2 s again
    r.clock.advance(1900)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    r.clock.advance(200)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 2)
  }
}
