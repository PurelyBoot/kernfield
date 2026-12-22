import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDBodyResolutionTests: XCTestCase {
    private let wing = STLBoundingBox(minX: 0, maxX: 200, minY: -300, maxY: 300, minZ: -8, maxZ: 16)
    private let car = STLBoundingBox(minX: 0, maxX: 3000, minY: -700, maxY: 700, minZ: 0, maxZ: 1200)
    private let cube = STLBoundingBox(minX: -50, maxX: 50, minY: -50, maxY: 50, minZ: -50, maxZ: 50)

    func testWingNeedsATenthOfItsChord() {
        XCTAssertTrue(CFDBodyResolution.isThin(wing, flowDirection: .plusX))
        XCTAssertEqual(CFDBodyResolution.recommendedCellSize(for: wing, flowDirection: .plusX) ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(CFDBodyResolution.finerSizeNeeded(cellSize: 40, box: wing, flowDirection: .plusX) ?? 0, 20, accuracy: 1e-9)
        XCTAssertNil(CFDBodyResolution.finerSizeNeeded(cellSize: 20, box: wing, flowDirection: .plusX))
    }

    func testBluffBodiesNeedAFifthAndLargeOnesKeepThePresets() {
        XCTAssertEqual(CFDBodyResolution.recommendedCellSize(for: cube, flowDirection: .plusX) ?? 0, 20, accuracy: 1e-9)
        XCTAssertNil(CFDBodyResolution.finerSizeNeeded(cellSize: 50, box: car, flowDirection: .plusX))
        let sizes = CFDBodyResolution.basicSizes(for: car, flowDirection: .plusX)
        XCTAssertEqual(sizes.quick, 100)
        XCTAssertEqual(sizes.detailed, 50)
        XCTAssertEqual(CFDBodyResolution.basicSizes(for: wing, flowDirection: .plusX).quick, 20, accuracy: 1e-9)
    }

    func testRoundBodyWarningCoversOnlyTheSubcriticalRangeOfRANS() {
        XCTAssertTrue(CFDBodyResolution.missesLaminarSeparation(turbulenceModel: "kOmegaSST", reynolds: 1.4e5))
        XCTAssertFalse(CFDBodyResolution.missesLaminarSeparation(turbulenceModel: "kOmegaSST", reynolds: 4e6))
        XCTAssertFalse(CFDBodyResolution.missesLaminarSeparation(turbulenceModel: "Laminar", reynolds: 1e5))
    }

    @MainActor
    func testImportReplacesOnlyAnUntouchedPreset() {
        let model = WorkbenchModel()
        model.geometryBoundingBox = wing
        model.cfdSettings.caseKind = .externalFlow
        model.cfdSettings.flowDirection = .plusX
        model.cfdSettings.cellSizeMillimetres = 50
        model.adoptCellSizeForImportedBody()
        XCTAssertEqual(model.cfdSettings.cellSizeMillimetres, 20, accuracy: 1e-9)
        model.cfdSettings.cellSizeMillimetres = 37
        model.adoptCellSizeForImportedBody()
        XCTAssertEqual(model.cfdSettings.cellSizeMillimetres, 37)
        XCTAssertTrue(model.cfdFinerCellSizeNeeded != nil)
    }

    func testOldFEMResultIsMarkedOnAppleSiliconOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = #"[{"durationSeconds":1,"succeeded":true,"finishedAt":815529140,"stage":"CalculiX solver"}]"#
        try old.write(to: folder.appendingPathComponent(ComputeTimingStore.fileName), atomically: true, encoding: .utf8)
        XCTAssertEqual(OutdatedResultCheck.femNotes(casePath: folder.path, isARM: true).count, 1)
        XCTAssertTrue(OutdatedResultCheck.femNotes(casePath: folder.path, isARM: false).isEmpty)
        ComputeTimingStore.record(casePath: folder.path, stage: "CalculiX solver", startedAt: Date(), succeeded: true)
        XCTAssertTrue(OutdatedResultCheck.femNotes(casePath: folder.path, isARM: true).isEmpty, "solved again with this version")
    }

    func testOldCFDCaseOfAThinBodyIsMarked() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var metadata = CaseMetadata.from(settings: CFDAnalysisSettings.standard.asSimulationSettings(), caseName: "wing", stlPath: nil)
        try metadata.save(to: folder)
        func notes(_ box: STLBoundingBox, automatic: Bool = true) -> [String] {
            OutdatedResultCheck.cfdNotes(casePath: folder.path, box: box, flowDirection: .plusX, automaticTunnel: automatic)
        }
        XCTAssertTrue(notes(wing).isEmpty)
        metadata.appVersion = nil
        try metadata.save(to: folder)
        XCTAssertEqual(notes(wing).count, 1)
        XCTAssertTrue(notes(car).isEmpty)
        XCTAssertTrue(notes(wing, automatic: false).isEmpty)
    }
}
