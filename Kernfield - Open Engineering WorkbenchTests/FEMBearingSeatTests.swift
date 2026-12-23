import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// A bearing picked on a flat flange must be reported before meshing, not hidden behind "job.inp missing".
@MainActor
final class FEMBearingSeatTests: XCTestCase {
    private let steel = EngineeringMaterial(name: "Steel", category: .metals, family: "Steel", densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3)

    private func region(coherence: Double) -> FEMFaceRegion {
        var region = FEMFaceRegion(triangleIndices: [0], normalX: 0, normalY: 1, normalZ: 0,
                      centroidX: 0, centroidY: 0, centroidZ: 0, area: 1)
        region.normalCoherence = coherence
        return region
    }

    private func settings(coherence: Double) -> FEMAnalysisSettings {
        var settings = FEMAnalysisSettings.standard
        settings.meshMethod = .tetrahedral
        settings.bearings = [FEMBearing(name: "A", region: region(coherence: coherence))]
        return settings
    }

    func testFlatSeatFailsTheSupportsCheck() {
        func supports(_ coherence: Double) -> FEMValidationCheck? {
            FEMValidation.readiness(hasGeometry: true, material: steel, settings: settings(coherence: coherence), hasCase: true).first { $0.id == "supports" }
        }
        XCTAssertEqual(supports(1)?.state, .fail)
        XCTAssertEqual(supports(0.64)?.state, .pass, "half a cylinder is a valid seat")
        XCTAssertEqual(supports(0)?.state, .pass)
    }

    func testMeshingStopsWithTheReasonAndSupportFixesIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldSeat-\(UUID().uuidString)")
        let casePath = folder.appendingPathComponent("case")
        try FileManager.default.createDirectory(at: casePath, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: UserDefaults(suiteName: "KernfieldSeatTests")!), workingRootOverride: folder)
        model.femSettings = settings(coherence: 1)
        model.calculiXCasePath = casePath.path

        // Case and mesh.msh without job.inp are not a prepared case.
        try Data().write(to: casePath.appendingPathComponent("mesh.msh"))
        XCTAssertFalse(model.femCaseIsMeshed)
        XCTAssertFalse(model.femCaseWorkflowContext.footer(for: .mesh).canContinue)
        XCTAssertEqual(model.femReadinessChecks.first { $0.id == "case" }?.state, .fail)

        model.femMeshFailure = "reason"
        XCTAssertEqual(model.femCaseWorkflowContext.status(for: .mesh), .blocked)
        XCTAssertTrue(model.femReadinessChecks.first { $0.id == "case" }?.detail.contains("reason") == true)

        let id = model.femSettings.bearings[0].id
        model.replaceBearingWithFixedSupport(id)
        XCTAssertTrue(model.femSettings.bearings.isEmpty)
        XCTAssertEqual(model.femSettings.surfaceSupports.count, 1)
        XCTAssertNil(model.femSettings.assemblyProblem(material: steel))

        try Data().write(to: casePath.appendingPathComponent("job.inp"))
        model.femMeshFailure = nil
        XCTAssertTrue(model.femCaseIsMeshed)
        XCTAssertTrue(model.femCaseWorkflowContext.footer(for: .mesh).canContinue)
    }

    func testSeatIsCheckedBeforeMeshing() throws {
        let box = STLMesh(boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0), vertices: [0, 0, 0, 1, 0, 0, 0, 1, 0], indices: [0, 1, 2])
        XCTAssertThrowsError(try CalculiXSolverAdapter.checkBearingSeats(settings(coherence: 0).bearings, mesh: box))
        XCTAssertNoThrow(try CalculiXSolverAdapter.checkBearingSeats([], mesh: box))
    }

    func testGmshLogBecomesReadableProgress() {
        func step(_ line: String) -> Double { CalculiXMeshPipeline.gmshProgress(line)?.fraction ?? -1 }
        // Lines of a real Gmsh 4.8.4 log, in order.
        let steps = [
            step("Info    : [ 20%] Meshing curve 53 (Line)"), step("Info    : [ 40%] Meshing surface 43 (Plane, Frontal-Delaunay)"),
            step("Info    : It. 12500 - 12500 nodes created - worst tet radius 1.1483 (nodes removed 0 0)"),
            step("Info    : [ 60%] Meshing curve 252 order 2"), step("Info    : Writing 'mesh.msh'...")
        ]
        XCTAssertGreaterThan(steps[0], 0)
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertTrue(CalculiXMeshPipeline.gmshProgress("Info    : It. 12500 - 12500 nodes created - worst")?.text.contains(12_500.formatted()) == true)
        XCTAssertNil(CalculiXMeshPipeline.gmshProgress("gmsh started (pid 12)"))
    }
}
