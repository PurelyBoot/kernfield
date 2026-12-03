import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ComputeTimingStoreTests: XCTestCase {
    func testStagesPersistAndRerunReplacesOldDuration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        ComputeTimingStore.record(casePath: directory.path, stage: "blockMesh", startedAt: Date().addingTimeInterval(-3), succeeded: true)
        ComputeTimingStore.record(casePath: directory.path, stage: "solver", startedAt: Date().addingTimeInterval(-8), succeeded: true)
        XCTAssertEqual(ComputeTimingStore.load(casePath: directory.path).count, 2)

        ComputeTimingStore.record(casePath: directory.path, stage: "solver", startedAt: Date().addingTimeInterval(-1), succeeded: false)
        let rerun = ComputeTimingStore.load(casePath: directory.path)
        XCTAssertEqual(rerun.count, 2)
        XCTAssertEqual(rerun.last?.stage, "solver")
        XCTAssertEqual(rerun.last?.succeeded, false)
        XCTAssertLessThan(rerun.last?.durationSeconds ?? .infinity, 3)

        ComputeTimingStore.remove(casePath: directory.path, stages: ["solver"])
        XCTAssertEqual(ComputeTimingStore.load(casePath: directory.path).map(\.stage), ["blockMesh"])
    }
}
