import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ComputeProgressBusTests: XCTestCase {
    func testDelayedHeartbeatCannotRegressProgressOrDetail() {
        let bus = ComputeProgressBus()
        bus.publish("snappyHexMesh · 72%", fraction: 0.72)
        bus.publish("blockMesh · 5%", fraction: 0.05)
        let snapshot = bus.snapshot()
        XCTAssertEqual(snapshot.fraction, 0.72, accuracy: 1e-12)
        XCTAssertEqual(snapshot.message, "snappyHexMesh · 72%")
    }

    func testInvalidProgressDoesNotPoisonCurrentValue() {
        let bus = ComputeProgressBus()
        bus.publish("Working", fraction: 0.4)
        bus.publish("Invalid", fraction: .nan)
        let snapshot = bus.snapshot()
        XCTAssertEqual(snapshot.fraction, 0.4, accuracy: 1e-12)
        XCTAssertEqual(snapshot.message, "Working")
    }
}
