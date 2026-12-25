import Foundation
import XCTest

@testable import OidcFlowCore

// #518 measurement, test-only: the debug hook turns on events that answer
// when a cancelled session's completion handler fires, whether a second
// cancel() dismisses a late sheet, and what is on screen while the next flow
// runs. None of it changes how flows are handled, and none of it is on unless
// setTestConfig asks for it.
final class LateSheetMeasurementTests: XCTestCase {
  private static let canceledLogin = NSError(
    domain: "com.apple.AuthenticationServices.WebAuthenticationSession", code: 1)

  private func warnings(_ r: Rig, _ code: String, flow: String? = nil)
    -> [[String: Any?]]
  {
    r.events.events.filter {
      $0.type == "warning" && ($0.extra["code"] as? String) == code
        && (flow == nil || $0.flowId == flow)
    }.map { $0.extra }
  }

  private func measuring(recancel: Bool, watchMs: Int = 30000) -> Rig {
    let r = Rig()
    r.coordinator.setTestConfig(
      measureLateSheet: true, recancelLateSheet: recancel, lateSheetWatchMs: watchMs)
    return r
  }

  /// A is cancelled before its sheet shows and the deferred cancel expires.
  private func cancelledBeforeSheet(_ r: Rig) {
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(2100)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 1)
    XCTAssertNotNil(r.log.index("reply:A:cancelled"))
  }

  func testMeasurementIsOffByDefault() {
    let r = Rig()
    cancelledBeforeSheet(r)
    r.factory.last("A")!.complete(.failure(Self.canceledLogin))
    r.probe.presented = [Sheet()]
    r.clock.advance(31000)
    for code in [
      "sessionCompleted", "lateSheetSeen", "recancelled", "lateSheetGone",
      "lateSheetStillPresent", "noLateSheet", "presentedChanged", "cancelDeferred",
    ] {
      XCTAssertEqual(r.events.warnings(code), 0, code)
    }
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
  }

  func testCompletionAfterTheFlowRetiredIsRecorded() {
    let r = measuring(recancel: false)
    cancelledBeforeSheet(r)
    r.factory.last("A")!.complete(.failure(Self.canceledLogin))
    let done = warnings(r, "sessionCompleted", flow: "1")
    XCTAssertEqual(done.count, 1)
    XCTAssertEqual(done.first?["flowState"] as? String, "retired")
    XCTAssertEqual(done.first?["nativeCode"] as? Int, 1)
    XCTAssertEqual(
      done.first?["nativeDomain"] as? String,
      "com.apple.AuthenticationServices.WebAuthenticationSession")
  }

  func testCompletionOfTheLiveFlowIsRecordedToo() {
    let r = measuring(recancel: false)
    r.request("A")
    r.factory.last("A")!.complete(Rig.redirect)
    let done = warnings(r, "sessionCompleted", flow: "1")
    XCTAssertEqual(done.count, 1)
    XCTAssertEqual(done.first?["flowState"] as? String, "active")
    XCTAssertEqual(done.first?["outcome"] as? String, "callback")
  }

  func testLateSheetIsCancelledAgainAndItsDismissalTimed() {
    let r = measuring(recancel: true)
    cancelledBeforeSheet(r)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(warnings(r, "lateSheetSeen", flow: "1").count, 1)
    XCTAssertEqual(warnings(r, "recancelled", flow: "1").count, 1)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 2, "the experiment cancels A again")
    r.clock.advance(400)
    r.probe.presented = []
    r.clock.advance(60)
    let gone = warnings(r, "lateSheetGone", flow: "1")
    XCTAssertEqual(gone.count, 1)
    let ms = gone.first?["sinceRecancelMs"] as? Int ?? -1
    XCTAssertTrue((400...460).contains(ms), "sinceRecancelMs \(ms)")
    r.clock.advance(31000)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 2, "cancelled again only once")
    XCTAssertEqual(warnings(r, "lateSheetStillPresent").count, 0)
  }

  func testLateSheetThatStaysIsReportedAfterTheWindow() {
    let r = measuring(recancel: true, watchMs: 1000)
    cancelledBeforeSheet(r)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    r.clock.advance(900)
    XCTAssertEqual(warnings(r, "lateSheetStillPresent").count, 0)
    r.clock.advance(200)
    let still = warnings(r, "lateSheetStillPresent", flow: "1")
    XCTAssertEqual(still.count, 1)
    XCTAssertGreaterThanOrEqual(still.first?["sinceRecancelMs"] as? Int ?? 0, 1000)
    r.clock.advance(5000)
    XCTAssertEqual(warnings(r, "lateSheetStillPresent").count, 1, "the watch ends")
  }

  func testNoLateSheetWithinTheWindowIsReported() {
    let r = measuring(recancel: true, watchMs: 1000)
    cancelledBeforeSheet(r)
    r.clock.advance(1100)
    XCTAssertEqual(warnings(r, "noLateSheet", flow: "1").count, 1)
    r.probe.presented = [Sheet()]
    r.clock.advance(500)
    XCTAssertEqual(warnings(r, "lateSheetSeen").count, 0, "the watch ended")
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
  }

  func testWithoutRecancelTheLateSheetIsOnlyWatched() {
    let r = measuring(recancel: false)
    cancelledBeforeSheet(r)
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(warnings(r, "lateSheetSeen", flow: "1").count, 1)
    XCTAssertEqual(warnings(r, "recancelled").count, 0)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1)
    r.probe.presented = []
    r.clock.advance(60)
    let gone = warnings(r, "lateSheetGone", flow: "1")
    XCTAssertEqual(gone.count, 1)
    XCTAssertNotNil(gone.first?["sinceSeenMs"] as? Int)
  }

  // What is on screen while the next flow runs, without guessing whose sheet
  // is whose: each presented controller gets an id in order of first sight.
  func testPresentedChangesNameTheSheetsAndTheActiveFlow() {
    let r = measuring(recancel: false)
    r.request("A")
    r.coordinator.cancelCurrent()
    r.clock.advance(10)
    r.request("B")
    r.clock.advance(2100)
    XCTAssertNotNil(r.factory.last("B"))
    let first = Sheet()
    r.probe.presented = [first]
    r.clock.advance(60)
    r.probe.presented = [first, Sheet()]
    r.clock.advance(60)
    let changes = warnings(r, "presentedChanged", flow: "1")
    XCTAssertEqual(changes.map { $0["sheets"] as? String }, ["s1", "s1,s2"])
    XCTAssertEqual(changes.last?["activeFlowId"] as? String, "2")
    XCTAssertEqual(warnings(r, "lateSheetSeen", flow: "1").first?["sheet"] as? String, "s1")
  }

  // Option (c) as it would ship: the cancel waits, uncapped, for the sheet.
  // The trace needs the moment the cancel was requested and deferred.
  func testDeferredCancelIsRecordedWhenRequested() {
    let r = Rig()
    r.coordinator.setTestConfig(deferredCancelMaxMs: 600_000, measureLateSheet: true)
    r.request("A")
    r.clock.advance(10)
    r.coordinator.cancelCurrent()
    XCTAssertEqual(warnings(r, "cancelDeferred", flow: "1").count, 1)
    r.coordinator.cancelCurrent()
    XCTAssertEqual(warnings(r, "cancelDeferred", flow: "1").count, 1, "once per flow")
    r.clock.advance(5000)
    XCTAssertEqual(r.events.warnings("deferredCancelExpired"), 0, "no cap")
    r.probe.presented = [Sheet()]
    r.clock.advance(60)
    XCTAssertEqual(r.factory.last("A")!.cancelCount, 1, "cancelled once the sheet is seen")
  }

  func testTeardownStopsTheWatch() {
    let r = measuring(recancel: true)
    cancelledBeforeSheet(r)
    r.coordinator.teardown()
    XCTAssertEqual(r.clock.pendingTimers, 0)
  }
}

// The watch's session stays alive after its window ends, until the next
// setTestConfig or teardown, so a completion that only comes once the late
// sheet is dismissed (the integration test's cleanup) is still recorded.
final class LateSheetSessionLifetimeTests: XCTestCase {
  private final class WeakHandle: SessionHandle {
    func start() -> Bool { true }
    func cancel() {}
  }

  private final class WeakFactory: SessionFactory {
    weak var last: WeakHandle?
    func make(_ req: FlowRequest, onComplete: @escaping (Result<URL?, NSError>) -> Void)
      -> SessionHandle
    {
      let h = WeakHandle()
      last = h
      return h
    }
  }

  func testWatchedSessionOutlivesItsWindowUntilTheNextConfig() {
    let clock = VClock()
    let probe = FakeProbe()
    let factory = WeakFactory()
    let c = OidcFlowCoordinator(
      factory: factory, probe: probe, scheduler: clock, events: FakeEvents())
    c.setTestConfig(measureLateSheet: true, recancelLateSheet: true, lateSheetWatchMs: 1000)
    c.request(
      FlowRequest(
        url: URL(string: "https://A/auth")!, redirectUri: nil, callbackScheme: "app",
        preferEphemeral: true, opts: [:], reply: { _ in }))
    c.cancelCurrent()
    clock.advance(2100)
    probe.presented = [Sheet()]
    clock.advance(1200)  // the window ends with the sheet still up
    XCTAssertNotNil(factory.last, "kept after the watch ended")
    c.setTestConfig(measureLateSheet: true, recancelLateSheet: true, lateSheetWatchMs: 1000)
    XCTAssertNil(factory.last, "released by the next config")
  }
}
