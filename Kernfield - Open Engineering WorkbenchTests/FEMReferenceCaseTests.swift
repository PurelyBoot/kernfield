//
//  FEMReferenceCaseTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  The FEM reference cases (docs/VALIDATION.md) through the app pipeline:
//  STL → face picks → voxel hex mesh → job.inp, solved by an independent hex
//  solver instead of CalculiX. Settings → Validation runs the same cases with
//  the real CalculiX.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMReferenceCaseTests: XCTestCase {
    /// The reference solver integrates plain C3D8; keep the deck on that element.
    static var fullIntegrationWriter: CalculiXInpWriter {
        var writer = CalculiXInpWriter()
        writer.usesIncompatibleModes = false
        return writer
    }

    private func solve(_ problem: FEMReferenceProblem) throws -> (value: Double, mesh: CalculiXMeshData) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try problem.prepare(in: folder)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "reference", macRoot: folder.path, stlPath: stl.path, settings: settings,
            material: FEMReferenceProblem.material, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path)
        )
        let job = try Self.fullIntegrationWriter.writeJob(casePath: caseURL.path, material: FEMReferenceProblem.material,
                                                   settings: settings, stlPath: stl.path)
        let mesh = try CalculiXInpWriter.parseMSH2(at: caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        let deck = try FEMReferenceDeck(inp: try String(contentsOf: job, encoding: .utf8))
        if case .frequency(let mode) = problem.measure {
            let elastic = try FEMReferenceHexSolver.eigenfrequencies(deck, count: mode + 2)
                .filter { $0 >= CalculiXInpWriter.rigidBodyCutoffHz }
            return (elastic[mode - 1], mesh)
        }
        return (try problem.evaluate(try FEMReferenceHexSolver.solve(deck)), mesh)
    }

    private func check(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first { $0.id == id })
        let value = try solve(problem).value
        let deviation = abs(value - problem.expected) / problem.expected
        // Signed deviation for the table in docs/VALIDATION.md.
        print(String(format: "[reference] %@: %.6g %@ (expected %.6g, %+.2f %%)", id, value, problem.unit, problem.expected, (value - problem.expected) / problem.expected * 100))
        XCTAssertLessThanOrEqual(deviation, problem.tolerance,
                                 "\(id): \(value) \(problem.unit), expected \(problem.expected) ±\(problem.tolerance * 100) %",
                                 file: file, line: line)
    }

    func testCantileverDeflectionMatchesTimoshenko() throws { try check("fem.cantilever.deflection") }
    func testCantileverFirstEigenfrequency() throws { try check("fem.modal.cantilever1") }
    func testCantileverSecondFlatwiseEigenfrequency() throws { try check("fem.modal.cantilever2") }
    func testFreeFreeBarFirstElasticEigenfrequency() throws { try check("fem.modal.freefree1") }
    /// Round bar, torque about the axis of a cylindrical system fitted to its
    /// lateral face, applied as distributed tangential traction.
    func testTorsionRateOfTwistMatchesSaintVenant() throws { try check("fem.torsion.twist") }
    func testTorsionShearStressMatchesMrOverIp() throws { try check("fem.torsion.stress") }

    /// A free bar gets a *FREQUENCY step with a lower bound above the rigid-body modes.
    func testModalDeckOfAFreeBarRequestsRigidBodyModesOnTop() throws {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first { $0.id == "fem.modal.freefree1" })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try problem.prepare(in: folder)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "reference", macRoot: folder.path, stlPath: stl.path, settings: settings,
            material: FEMReferenceProblem.material, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path)
        )
        let job = try Self.fullIntegrationWriter.writeJob(casePath: caseURL.path, material: FEMReferenceProblem.material,
                                                   settings: settings, stlPath: stl.path)
        let text = try String(contentsOf: job, encoding: .utf8)
        XCTAssertTrue(text.contains("*FREQUENCY\n9\n"), text.suffix(200).description)
        XCTAssertFalse(text.contains("*BOUNDARY"))
        XCTAssertFalse(text.contains("*CLOAD"))
    }

    /// Eigenmodes from a CalculiX job.dat table and job.frd displacement blocks.
    func testModalResultsReadFrequenciesAndShapes() throws {
        let dat = """
             E I G E N V A L U E   O U T P U T

         MODE NO    EIGENVALUE                       FREQUENCY
                                             REAL PART            IMAGINARY PART
                                   (RAD/TIME)      (CYCLES/TIME     (RAD/TIME)

              1   0.4000000E-04   0.6324555E-02   0.1006584E-02   0.0000000E+00
              2   0.1077754E+06   0.3282917E+03   0.5224953E+02   0.0000000E+00
        """
        let frd = """
            2C                             2                                     1
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E+00 0.00000E+00 0.00000E+00
         -3
          100CL  101 0.10066E-02         2                     2    1           1
         -4  DISP        4    1
         -5  D1          1    2    1    0
         -5  D2          1    2    2    0
         -5  D3          1    2    3    0
         -5  ALL         1    2    0    0    1ALL
         -1         1 1.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E+00 0.00000E+00 0.00000E+00
         -3
          100CL  102 0.52250E+02         2                     2    2           1
         -4  DISP        4    1
         -5  D1          1    2    1    0
         -5  D2          1    2    2    0
         -5  D3          1    2    3    0
         -5  ALL         1    2    0    0    1ALL
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 0.00000E+00 0.00000E+00 2.50000E-01
         -3
        """
        let modal = try FEMModalResults(frd: CalculiXFRDBlocks(text: frd), dat: dat,
                                        rigidBodyCutoffHz: CalculiXInpWriter.rigidBodyCutoffHz)
        XCTAssertEqual(modal.excludedRigidBodyModes, 1)
        XCTAssertEqual(modal.modes.count, 1)
        XCTAssertEqual(modal.modes[0].frequencyHz, 52.24953, accuracy: 1e-6)
        XCTAssertEqual(modal.modes[0].shape[1].z, 0.25, accuracy: 1e-12)
        XCTAssertEqual(modal.nodalResults(mode: 0).maxDisplacementMagnitude, 0.25, accuracy: 1e-12)
    }
    func testCantileverBendingStressMatchesBeamTheory() throws { try check("fem.cantilever.stress") }
    func testTensionRodElongationMatchesHooke() throws { try check("fem.rod.elongation") }
    func testTensionRodStressIsForceOverArea() throws { try check("fem.rod.stress") }
    func testCantileverSelfWeightDeflection() throws { try check("fem.cantilever.gravity") }

    /// Supports, loads and the CFD coupling are saved with the project.
    func testAnalysisSettingsRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var settings = try XCTUnwrap(FEMReferenceProblem.all.first).prepare(in: folder).settings
        settings.cfdPressureLoad = FEMCFDPressureLoad(casePath: "/tmp/case")
        let decoded = try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    /// A load on a face the mesh does not reach is reported, not silently dropped.
    func testUnreachableLoadFaceGivesAMessage() throws {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var (stl, settings) = try problem.prepare(in: folder)
        settings.surfaceLoads[0].region.triangleIndices = []
        settings.surfaceLoads[0].region.centroidX = 5000
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "reference", macRoot: folder.path, stlPath: stl.path, settings: settings,
            material: FEMReferenceProblem.material, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path)
        )
        XCTAssertThrowsError(try Self.fullIntegrationWriter.writeJob(casePath: caseURL.path, material: FEMReferenceProblem.material,
                                                              settings: settings, stlPath: stl.path)) { error in
            XCTAssertTrue(error.localizedDescription.contains("End load"), error.localizedDescription)
        }
        stl = stl.standardizedFileURL
    }

    /// The voxel mesh of the bar has the bar's true size, not one cell more.
    func testVoxelMeshKeepsTheBarDimensions() throws {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first)
        let mesh = try solve(problem).mesh
        let xs = mesh.nodes.map(\.x), ys = mesh.nodes.map(\.y), zs = mesh.nodes.map(\.z)
        XCTAssertEqual(try XCTUnwrap(xs.min()), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(xs.max()), 0.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ys.max()) - (try XCTUnwrap(ys.min())), 0.02, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(zs.max()) - (try XCTUnwrap(zs.min())), 0.02, accuracy: 1e-9)
        XCTAssertEqual(mesh.elements.count, 100 * 10 * 10)
    }

    /// The clamp holds only the end face, not a slice of the side walls.
    func testSupportOnlyHoldsTheEndFace() throws {
        let problem = try XCTUnwrap(FEMReferenceProblem.all.first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try problem.prepare(in: folder)
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: "reference", macRoot: folder.path, stlPath: stl.path, settings: settings,
            material: FEMReferenceProblem.material, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path)
        )
        let job = try Self.fullIntegrationWriter.writeJob(casePath: caseURL.path, material: FEMReferenceProblem.material,
                                                   settings: settings, stlPath: stl.path)
        let deck = try FEMReferenceDeck(inp: try String(contentsOf: job, encoding: .utf8))
        let fixedX = deck.fixedNodes.compactMap { deck.nodes[$0]?.x }
        XCTAssertEqual(deck.fixedNodes.count, 11 * 11)
        XCTAssertLessThan(try XCTUnwrap(fixedX.max()), 1e-9)
    }

    func testThinWallSurvivesCentreClassification() throws {
        // 40 × 40 × 0.6 mm plate with a 20 mm block on it, 2 mm cells: no cell
        // centre lies inside the plate, which must still be there.
        func box(_ l: Double, _ w: Double, _ h: Double) -> FEMReferenceProblem {
            FEMReferenceProblem(id: "box", title: "", reference: "", lengthMillimetres: l, widthMillimetres: w,
                                heightMillimetres: h, measure: .tipDeflection, expected: 1, tolerance: 1, unit: "")
        }
        let block = box(10, 10, 20).triangles().map { t in
            (t.0 + SIMD3(0, 0, 10.3), t.1 + SIMD3(0, 0, 10.3), t.2 + SIMD3(0, 0, 10.3))
        }
        var vertices: [Float] = []
        var indices: [UInt32] = []
        for t in box(40, 40, 0.6).triangles() + block {
            for p in [t.0, t.1, t.2] {
                indices.append(UInt32(vertices.count / 3))
                vertices.append(contentsOf: [Float(p.x), Float(p.y), Float(p.z)])
            }
        }
        let mesh = STLMesh(boundingBox: STLBoundingBox(minX: 0, maxX: 40, minY: -20, maxY: 20, minZ: -0.3, maxZ: 20.3),
                           vertices: vertices, indices: indices)
        let solid = try STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: 2)
        var plateColumns = 0
        for y in 0..<solid.ny {
            for x in 0..<solid.nx {
                let centreX = solid.minX + (Double(x) + 0.5) * solid.dx
                guard centreX > 12 else { continue }
                if (0..<solid.nz).contains(where: { solid.solid[solid.index(x, y, $0)] }) { plateColumns += 1 }
            }
        }
        // 14 × 20 columns of the plate lie beside the block.
        XCTAssertGreaterThanOrEqual(plateColumns, 14 * 20)
        // At most two plate layers plus the 5 × 5 × 10 block: nothing grew by a cell.
        XCTAssertLessThanOrEqual(solid.solidCellCount, 5 * 5 * 10 + 2 * 20 * 20)
    }
}
