//
//  FEMLiveModelTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Adaptive mesh and mesh study through the app model, as the buttons run
//  them. Needs the Multipass VM; see FEMLiveSolverTests.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class FEMLiveModelTests: XCTestCase {
    /// Plate 100 × 40 × 5 mm with a 10 mm hole under tension.
    func testPlateWithHole() async throws {
        guard let mount = ProcessInfo.processInfo.environment["KERNFIELD_LIVE_FEM"] else { throw XCTSkip("KERNFIELD_LIVE_FEM is not set") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kflive-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = ComputeSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "KernfieldLiveFEM")))
        settings.provider = .multipass
        settings.remotePath = ProcessInfo.processInfo.environment["KERNFIELD_LIVE_REMOTE"] ?? "/home/ubuntu/Kernfield-mac"
        settings.archivePath = root.appendingPathComponent("archive").path
        let model = WorkbenchModel(computeSettings: settings, workingRootOverride: URL(fileURLWithPath: mount))
        await model.computeBackend.refreshStatus()

        let geo = root.appendingPathComponent("plate.geo"), step = root.appendingPathComponent("plate.step")
        try """
        SetFactory("OpenCASCADE");
        Box(1)={-50,-20,0, 100,40,5}; Cylinder(2)={0,0,-1, 0,0,7, 5};
        BooleanDifference{Volume{1};Delete;}{Volume{2};Delete;}
        """.write(to: geo, atomically: true, encoding: .utf8)
        let gmsh = Process()
        gmsh.executableURL = try GmshSTEPConverter.gmshExecutable()
        gmsh.arguments = [geo.path, "-0", "-o", step.path, "-v", "0"]
        try gmsh.run()
        gmsh.waitUntilExit()

        try model.createProject(named: "Plate", in: root)
        let bundle = try XCTUnwrap(model.projectBundleURL)
        XCTAssertTrue(model.applyImportedGeometry(try GeometryImportService().importSTEP(from: step, intoProjectBundle: bundle), projectBundleURL: bundle))
        XCTAssertNotNil(model.femSTEPMaster)
        let source = await { model.selectConformingFEMMesh(); return await model.femTetGeometrySource() }()
        XCTAssertEqual(try XCTUnwrap(source).unitScale, 1, accuracy: 0.01)

        let mesh = try STLAnalyzer().parseSTL(at: model.importedGeometryPath)
        func pick(_ x: Double) throws -> FEMFaceRegion {
            let triangles = (0..<mesh.triangleCount).filter { t in
                let v = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
                return [v.0.0, v.1.0, v.2.0].allSatisfy { abs($0 - x) < 1e-3 }
            }
            return try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: triangles))
        }
        let steel = try XCTUnwrap(MaterialCatalog.material(catalogID: "metal.steel.s235"))
        model.femSettings.materialID = steel.id
        model.femSettings.elementSizeMillimetres = 8
        model.femSettings.tetMesh.elementsPerTurn = 8
        model.femSettings.gravityMagnitude = 0
        model.femSettings.autoFixMinZ = false
        model.femSettings.surfaceSupports = [FEMSurfaceSupport(name: "Clamp", region: try pick(-50), restraint: .fixed)]
        model.femSettings.surfaceLoads = [FEMSurfaceLoad(name: "Pull", region: try pick(50), direction: .plusX, magnitudeKind: .forceNewtons, magnitude: 10_000)]
        XCTAssertNil(model.femReadinessChecks.first { $0.state == .fail && $0.id != "case" })

        // Adaptive mesh.
        model.calculiXCaseName = "kflive_model"
        model.femSettings.tetMesh.adaptive = .init(targetErrorPercent: 2, maximumPasses: 2, maximumNodes: 60_000)
        model.startFEMAdaptiveMesh()
        await model.femStudyTask?.value
        print("[live] adaptive: \(model.femStudyMessage)")
        model.femAdaptivePasses.forEach { print("[live]   \($0)") }
        XCTAssertGreaterThanOrEqual(model.femAdaptivePasses.count, 2, model.femStudyMessage)
        let first = try XCTUnwrap(model.femAdaptivePasses.first), last = try XCTUnwrap(model.femAdaptivePasses.last)
        XCTAssertLessThan(last.errorPercent, first.errorPercent)
        // Net stress 66.7 MPa × 2.42 (Peterson, d/W = 0.25).
        XCTAssertEqual(last.maxVonMisesMPa, 66.67 * 2.42, accuracy: 66.67 * 2.42 * 0.07)
        for _ in 0..<50 where model.femErrorEstimate == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotNil(model.femErrorEstimate)

        // Path through the ligament beside the hole carries the whole load.
        let nodal = try XCTUnwrap(model.femNodalResults)
        let path = FEMStressPath.samples(nodal, points: [SIMD3(0, 5, 2.5), SIMD3(0, 20, 2.5)])
        let values = path.compactMap { $0.value(.xx) }
        XCTAssertEqual(values.count, path.count)
        print("[live] ligament mean \(values.reduce(0, +) / Double(values.count)) MPa (expected 66.7), edge \(values.first ?? 0)")
        XCTAssertEqual(values.reduce(0, +) / Double(values.count), 66.67, accuracy: 66.67 * 0.04)

        // Mesh study; settings of the finest level stay.
        model.femConvergenceStudy = .suggested(elementSize: 5)
        model.femConvergenceStudy?.probe = [0, 5, 2.5]
        model.startFEMConvergenceStudy()
        await model.femStudyTask?.value
        let study = try XCTUnwrap(model.femConvergenceStudy)
        print("[live] study\n" + study.csv)
        XCTAssertEqual(study.finished.count, 3, study.levels.compactMap(\.message).joined(separator: "\n"))
        XCTAssertLessThan(try XCTUnwrap(study.lastChangePercent(.displacement)), 1)
        XCTAssertEqual(try XCTUnwrap(study.finished.last?.probeVonMisesMPa), 66.67 * 2.42, accuracy: 66.67 * 2.42 * 0.07)
        XCTAssertFalse(model.isFEMStudyRunning)
        XCTAssertEqual(model.femReadinessChecks.first { $0.id == "case" }?.state, .pass)
    }
}
