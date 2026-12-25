import Foundation
import XCTest

@testable import OidcFlowCore

#if DEBUG
  // The debug-only knob hides the next flow's sheet from the presence poll, so
  // the integration test can reach the race that retire's extra look covers:
  // the flow timeout fires while the sheet is up but no poll has seen it.
  final class SheetDetectionHookTests: XCTestCase {
    private func sheetSeen(_ r: Rig, flow: String) -> [[String: Any?]] {
      r.events.events.filter {
        $0.type == "warning" && $0.flowId == flow && ($0.extra["code"] as? String) == "sheetSeen"
      }.map { $0.extra }
    }

    func testHiddenSheetIsSeenByTheExtraLookWhenTheFlowRetires() {
      let r = Rig()
      r.coordinator.hideNextFlowSheetFromPoll()
      r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 2)])
      r.probe.presented = [Sheet()]
      r.clock.advance(1900)
      XCTAssertEqual(sheetSeen(r, flow: "1").count, 0, "the poll does not see it")
      r.clock.advance(200)
      XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1)
      let seen = sheetSeen(r, flow: "1")
      XCTAssertEqual(seen.count, 1)
      XCTAssertEqual(seen.first?["via"] as? String, "retire")
      r.probe.presented = []
      r.clock.advance(300)
      XCTAssertNotNil(r.log.index("reply:A:timeout"))
      r.request("B")
      r.probe.presented = [Sheet()]
      r.clock.advance(100)
      XCTAssertEqual(r.events.warnings("staleSheetSeen"), 0)
      XCTAssertEqual(sheetSeen(r, flow: "2").count, 1, "B's sheet is B's")
      XCTAssertNil(sheetSeen(r, flow: "2").first?["via"] as? String)
    }

    // The integration test fires the flow timeout once it sees the sheet on
    // screen, instead of guessing a timeout long enough for the sheet to show.
    func testFiringTheFlowTimeoutNowTakesTheTimeoutPath() {
      let r = Rig()
      r.coordinator.hideNextFlowSheetFromPoll()
      r.request("A", opts: ["flowTimeoutSeconds": NSNumber(value: 120)])
      r.probe.presented = [Sheet()]
      r.clock.advance(500)
      r.coordinator.fireFlowTimeoutNow()
      let timeouts = r.events.events.filter { $0.type == "timeout" }
      XCTAssertEqual(timeouts.count, 1)
      XCTAssertEqual(timeouts.first?.extra["afterSeconds"] as? Int, 120)
      XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
      XCTAssertEqual(sheetSeen(r, flow: "1").first?["via"] as? String, "retire")
      r.probe.presented = []
      r.clock.advance(300)
      XCTAssertNotNil(r.log.index("reply:A:timeout"))
      r.clock.advance(200_000)
      XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 1, "timer cancelled")
    }

    func testFiringTheFlowTimeoutNowWithoutOneDoesNothing() {
      let r = Rig()
      r.request("A")
      r.coordinator.fireFlowTimeoutNow()
      XCTAssertEqual(r.events.events.filter { $0.type == "timeout" }.count, 0)
      XCTAssertEqual(r.factory.last("A")!.cancelCount, 0)
    }

    func testTheKnobHidesOneFlowOnly() {
      let r = Rig()
      r.coordinator.hideNextFlowSheetFromPoll()
      r.request("A")
      r.probe.presented = [Sheet()]
      r.clock.advance(100)
      XCTAssertEqual(sheetSeen(r, flow: "1").count, 0)
      r.factory.last("A")!.complete(Rig.redirect)
      r.probe.presented = []
      r.clock.advance(500)
      XCTAssertNotNil(r.log.index("reply:A:ok:app://cb?code=1"))
      r.request("B")
      r.probe.presented = [Sheet()]
      r.clock.advance(100)
      XCTAssertEqual(sheetSeen(r, flow: "2").count, 1)
    }
  }
#endif
