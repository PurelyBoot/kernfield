//
//  CFDAeroMapTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDAeroMapTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldAero-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private let setup = CFDAeroMapSetup(frontAxleMillimetres: 0, wheelbaseMillimetres: 1500, groundMillimetres: 0, flowDirection: .plusX, upDirection: .plusZ)

    private func makeCase(_ change: (inout CFDAnalysisSettings) -> Void = { _ in }) throws -> URL {
        let mesh = GenerativeTestBox.mesh(size: [200, 100, 50])
        let stl = folder.appendingPathComponent("wing.stl")
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: stl)
        var settings = CFDAnalysisSettings.standard
        change(&settings)
        return try CaseBuilder().createCase(caseName: "pose", macOpenFOAMPath: folder.path, stlPath: stl.path,
                                            settings: settings.asSimulationSettings(), boundingBox: mesh.boundingBox)
    }

    private func body(_ url: URL) throws -> [STLIntegrity.Triangle] {
        let stl = url.appendingPathComponent("constant/triSurface")
        return try STLIntegrity.readASCII(stl.appendingPathComponent(CaseBuilder.preferredSTLFileName(in: stl)))
    }

    private func bounds(_ t: [STLIntegrity.Triangle]) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        let p = t.flatMap { [$0.0, $0.1, $0.2] }
        return (p.dropFirst().reduce(p[0], simd_min), p.dropFirst().reduce(p[0], simd_max))
    }

    // MARK: Attitude

    func testAttitudeSurvivesANewTessellationOfTheBody() throws {
        let url = try makeCase()
        let folder = url.appendingPathComponent("constant/triSurface")
        let file = folder.appendingPathComponent(try CaseBuilder.preferredSTLFileName(in: folder))
        let original = try Data(contentsOf: file)
        let before = bounds(try body(url))
        try CFDBodyPose(pitchDegrees: 10, yawDegrees: 5, heaveMillimetres: 20, flowDirection: .plusX, upDirection: .plusZ).apply(caseURL: url)
        let posed = bounds(try body(url))
        XCTAssertEqual((posed.low.z + posed.high.z) / 2, (before.low.z + before.high.z) / 2 + 20, accuracy: 1e-3)
        XCTAssertGreaterThan(posed.high.z - posed.low.z, before.high.z - before.low.z + 20)
        // What the mesh step does with a STEP master: body back in its CAD attitude.
        try original.write(to: file)
        try CFDBodyPose.reapply(caseURL: url)
        let again = bounds(try body(url))
        XCTAssertLessThan(simd_distance(again.low, posed.low) + simd_distance(again.high, posed.high), 1e-6)
    }

    func testYawTurnsAboutUpAndPitchRaisesTheNose() {
        let nose = [(SIMD3<Double>(-100, 0, 0), SIMD3<Double>(-100, 0, 0), SIMD3<Double>(-100, 0, 0))]
        let up = CFDBodyPose(pitchDegrees: 90, flowDirection: .plusX, upDirection: .plusZ).apply(to: nose, centre: .zero)[0].0
        XCTAssertLessThan(simd_distance(up, SIMD3(0, 0, 100)), 1e-9)
        let side = CFDBodyPose(yawDegrees: 90, flowDirection: .plusX, upDirection: .plusZ).apply(to: nose, centre: .zero)[0].0
        XCTAssertLessThan(simd_distance(side, SIMD3(0, -100, 0)), 1e-9)
    }

    func testZonesKeepTheBodyFileAndRefuseAnAttitude() throws {
        let url = try makeCase { $0.porousZones = [CFDPorousZone()] }
        let folder = url.appendingPathComponent("constant/triSurface")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("porous1.stl").path))
        XCTAssertEqual(try CaseBuilder.preferredSTLFileName(in: folder), "wing_ascii.stl")
        XCTAssertThrowsError(try CFDBodyPose(pitchDegrees: 2, flowDirection: .plusX, upDirection: .plusZ).apply(caseURL: url))
    }

    // MARK: Balance

    /// A vertical force at `x` and drag at height `z`: moment about the origin
    /// about +Y is z·Fx − x·Fz.
    func testBalanceFollowsTheMomentEquilibrium() throws {
        let quarter = try XCTUnwrap(setup.frontBalance(cd: 0, cl: -2, momentLength: 0.375 * 2))
        XCTAssertEqual(quarter, 0.75, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(setup.frontBalance(cd: 0, cl: -2, momentLength: 0)), 1, accuracy: 1e-9)
        // Drag 1 at 0.3 m above the ground shifts 0.3/1.5 = 0.2 of force to the rear.
        let withDrag = try XCTUnwrap(setup.frontBalance(cd: 1, cl: -2, momentLength: 0.3 + 0.375 * 2))
        XCTAssertEqual(withDrag * 2, 1.5 - 0.2, accuracy: 1e-9)
    }

    func testBalanceDoesNotDependOnTheAxes() throws {
        // The same car driving the other way and along Y.
        let reverse = CFDAeroMapSetup(frontAxleMillimetres: 0, wheelbaseMillimetres: 1500, groundMillimetres: 0, flowDirection: .minusX, upDirection: .plusZ)
        XCTAssertEqual(try XCTUnwrap(reverse.frontBalance(cd: 0, cl: -2, momentLength: -0.375 * 2)), 0.75, accuracy: 1e-9)
        // Along +Y the span axis is +X; M_x = y·Fz.
        let along = CFDAeroMapSetup(frontAxleMillimetres: 0, wheelbaseMillimetres: 1500, groundMillimetres: 0, flowDirection: .plusY, upDirection: .plusZ)
        XCTAssertEqual(try XCTUnwrap(along.frontBalance(cd: 0, cl: -2, momentLength: -0.375 * 2)), 0.75, accuracy: 1e-9)
    }

    // MARK: Map

    private func study() -> CFDStudy {
        var study = CFDStudy.aeroMap(rideHeights: [-20, 0], pitches: [0, 1], yaws: [], setup: setup, name: "map")
        for i in study.jobs.indices {
            study.jobs[i].status = .done
            study.jobs[i].referenceArea = 1
            study.jobs[i].cd = 1.2
            study.jobs[i].cl = study.jobs[i].rideHeightMillimetres == 0 ? -3 : -4
            study.jobs[i].momentLength = 0.75 * -(study.jobs[i].cl ?? 0)
        }
        return study
    }

    func testStudyCombinesAttitudesAndKeepsThemInTheFile() throws {
        let study = study()
        XCTAssertEqual(study.jobs.count, 4)
        XCTAssertEqual(try JSONDecoder().decode(CFDStudy.self, from: JSONEncoder().encode(study)), study)
        let map = try XCTUnwrap(CFDAeroMap(study: study))
        XCTAssertEqual(map.rideHeightLine.map(\.clA), [4, 3])
        XCTAssertTrue(study.csv().contains("front_balance"))
        XCTAssertFalse(CFDStudy.parameter(.cellSize, values: [1], name: "").csv().contains("front_balance"))
    }

    func testDownforceLowersTheCarUntilTheSpringsHoldIt() throws {
        let map = try XCTUnwrap(CFDAeroMap(study: study()))
        let table = try XCTUnwrap(map.speedTable(heaveStiffness: 200, density: 1.2))
        for row in table.rows {
            let q = 0.5 * 1.2 * row.speed * row.speed
            XCTAssertEqual(200 * row.rideHeight, -q * row.clA, accuracy: 0.01 * max(1, q))
            XCTAssertEqual(row.clA, 3 - min(0, max(-20, row.rideHeight)) / 20, accuracy: 1e-6)
        }
        XCTAssertFalse(table.leavesMappedRange)
        XCTAssertTrue(try XCTUnwrap(map.speedTable(heaveStiffness: 20, density: 1.2)).leavesMappedRange)
    }

    func testLapSimulationUsesTheMap() throws {
        var settings = FormulaStudentSettings.standard
        let plain = settings
        let table = try XCTUnwrap(CFDAeroMap(study: study())?.speedTable(heaveStiffness: 100, density: 1.2))
        settings.apply(table)
        XCTAssertEqual(settings.clA(at: FormulaStudentAeroTable.referenceSpeed), settings.clA, accuracy: 1e-9)
        XCTAssertGreaterThan(settings.clA(at: 30), settings.clA(at: 5))
        XCTAssertEqual(settings.frontAeroBalance, 0.5, accuracy: 0.01)
        XCTAssertEqual(plain.clA(at: 30), plain.clA)
        // Sweeps scale the whole curve.
        var doubled = settings
        doubled.clA *= 2
        XCTAssertEqual(doubled.clA(at: 30), 2 * settings.clA(at: 30), accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(FormulaStudentSettings.self, from: JSONEncoder().encode(settings)).aeroTable, table)
    }

    // MARK: Force file

    func testReaderDeliversTheMoment() throws {
        let url = folder.appendingPathComponent("case/postProcessing/forceCoeffs1/0", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "# lRef : 2\n# Aref : 1\n# Time\tCm\tCd\tCl\n1\t0.1\t1\t-2\n2\t0.3\t1\t-2\n"
            .write(to: url.appendingPathComponent("forceCoeffs.dat"), atomically: true, encoding: .utf8)
        var settings = CFDAnalysisSettings.standard
        settings.referenceAreaMode = .custom
        settings.customReferenceAreaSquareMetres = 1
        let result = try ForceCoeffsReader().readLatest(from: folder.appendingPathComponent("case").path, settings: settings.asSimulationSettings(), boundingBox: nil).get()
        XCTAssertEqual(try XCTUnwrap(result.momentLength), 0.6, accuracy: 1e-9)
    }
}
