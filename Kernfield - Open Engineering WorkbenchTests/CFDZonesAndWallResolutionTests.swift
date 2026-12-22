//
//  CFDZonesAndWallResolutionTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDZonesAndWallResolutionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldZones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func makeCase(_ change: (inout CFDAnalysisSettings) -> Void) throws -> URL {
        let mesh = GenerativeTestBox.mesh(size: [100, 100, 100])
        let stl = folder.appendingPathComponent("body.stl")
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: stl)
        var settings = CFDAnalysisSettings.standard
        change(&settings)
        return try CaseBuilder().createCase(caseName: "zones", macOpenFOAMPath: folder.path, stlPath: stl.path,
                                            settings: settings.asSimulationSettings(), boundingBox: mesh.boundingBox)
    }

    private func text(_ url: URL, _ path: String) throws -> String { try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }

    // MARK: y⁺

    func testYPlusUsesTheLastTimeAndJudgesTheModel() {
        let rows = CFDWallResolution.parse("# y+ ()\n# Time\tpatch\tmin\tmax\taverage\n100\tvehicle\t1\t900\t400\n200\tvehicle\t2\t180\t55\n200\tzmin\t3\t40\t12\n")
        XCTAssertEqual(rows.map(\.patch), ["vehicle", "zmin"])
        XCTAssertEqual(rows[0].average, 55)
        XCTAssertEqual(rows[0].regime, .wallFunction)
        XCTAssertTrue(rows[0].isSuitable(for: .kEpsilon))
        XCTAssertEqual(rows[1].regime, .buffer)
        XCTAssertFalse(rows[1].isSuitable(for: .kEpsilon))
        XCTAssertTrue(rows[1].isSuitable(for: .kOmegaSST))
    }

    func testCaseWritesYPlusOnlyForTurbulentRuns() throws {
        XCTAssertTrue(try text(makeCase { _ in }, "system/controlDict").contains("type            yPlus;"))
        XCTAssertFalse(try text(makeCase { $0.turbulenceModel = CFDTurbulenceModel.laminar.rawValue }, "system/controlDict").contains("yPlus"))
    }

    // MARK: Porous zones

    /// The two coefficients must reproduce the measured point: Δp = t·(μ·d·v + ½·ρ·f·v²).
    func testResistanceReproducesTheMeasuredPressureDrop() {
        var zone = CFDPorousZone()
        zone.pressureDropPa = 250
        zone.referenceVelocity = 7
        let rho = 1.2, mu = 1.8e-5
        let (d, f) = zone.resistance(density: rho, dynamicViscosity: mu)
        XCTAssertEqual(zone.thicknessMetres * (mu * d * 7 + 0.5 * rho * f * 49), 250, accuracy: 1e-9)
        XCTAssertEqual(zone.faceAreaSquareMetres, 0.04, accuracy: 1e-12)
    }

    func testHeatFollowsEffectivenessTimesCapacityFlow() {
        let zone = CFDPorousZone()
        let result = CFDPorousZoneResult.evaluate(zone, cellZone: "porous1", meanVelocity: [5, 0, 0], density: 1.2, airTemperatureCelsius: 20)
        XCTAssertEqual(result.volumeFlow, 0.2, accuracy: 1e-12)
        XCTAssertEqual(result.heatRejection, 0.6 * 1.2 * 0.2 * 1005 * 60, accuracy: 1e-6)
    }

    func testPorousZoneIsMeshedAndWritten() throws {
        let url = try makeCase { $0.porousZones = [CFDPorousZone()] }
        let snappy = try text(url, "system/snappyHexMeshDict")
        XCTAssertTrue(snappy.contains("file \"porous1.stl\";"))
        XCTAssertTrue(snappy.contains("cellZone porous1;"))
        XCTAssertTrue(try text(url, "system/fvSolution").contains("p 1e-6;"), "the core flow decides when the run ends")
        let models = try text(url, "constant/fvModels")
        XCTAssertTrue(models.contains("DarcyForchheimer"))
        let (_, f) = CFDPorousZone().resistance(density: CFDAnalysisSettings.standard.fluidDensity, dynamicViscosity: 1)
        XCTAssertTrue(models.contains("(\(CFDZoneWriter.number(f)) \(CFDZoneWriter.number(100 * f)) \(CFDZoneWriter.number(100 * f)))"), models)
        XCTAssertEqual(models.filter { $0 == "{" }.count, models.filter { $0 == "}" }.count)
        XCTAssertEqual(snappy.filter { $0 == "{" }.count, snappy.filter { $0 == "}" }.count)
        let output = url.appendingPathComponent("postProcessing/coreFlow_porous1/0", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "# Time\tvolAverage(U)\n10\t(1 0 0)\n20\t(4 0.1 0)\n".write(to: output.appendingPathComponent("volFieldValue.dat"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try XCTUnwrap(CFDPorousZoneResult.readAll(casePath: url.path).first).velocity, 4, accuracy: 1e-12)
    }

    func testInvalidPorousZoneIsRejected() {
        XCTAssertThrowsError(try makeCase { settings in
            var zone = CFDPorousZone()
            zone.maxX = zone.minX
            settings.porousZones = [zone]
        })
    }

    // MARK: Rotating zone

    func testBladedRotorGetsARotatingFrame() throws {
        var part = CFDRotatingPart()
        part.region = .cylinder
        part.radiusMillimetres = 200
        part.lengthMillimetres = 200
        part.rpm = 600
        part.rotatesSurroundingAir = true
        let url = try makeCase { $0.rotatingParts = [part] }
        XCTAssertTrue(try text(url, "0/U").contains("MRFnoSlip"))
        let properties = try text(url, "constant/MRFProperties")
        XCTAssertTrue(properties.contains("cellZone    mrf_rotor1;"))
        XCTAssertTrue(properties.contains("omega       62.83"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent("constant/triSurface/mrf_rotor1.stl").path))
        part.rotatesSurroundingAir = false
        let wallOnly = try makeCase { $0.rotatingParts = [part] }
        XCTAssertTrue(try text(wallOnly, "0/U").contains("rotatingWallVelocity"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wallOnly.appendingPathComponent("constant/MRFProperties").path))
    }

    func testZoneSurfacesAreClosedAndOutward() {
        func volume(_ t: [STLIntegrity.Triangle]) -> Double { t.reduce(0) { $0 + simd_dot($1.0, simd_cross($1.1, $1.2)) / 6 } }
        XCTAssertEqual(volume(CFDZoneWriter.boxTriangles(min: [1, 2, 3], max: [3, 5, 7])), 24, accuracy: 1e-9)
        for axis in [SIMD3<Double>(1, 0, 0), [0, -1, 0], [0, 0, 1]] {
            XCTAssertEqual(volume(CFDZoneWriter.cylinderTriangles(centre: [5, 6, 7], axis: axis, radius: 2, length: 3)) / (.pi * 12), 1, accuracy: 0.002)
        }
    }

    func testSettingsRoundTripAndOldProjectsLoad() throws {
        var settings = CFDAnalysisSettings.standard
        settings.porousZones = [CFDPorousZone()]
        XCTAssertEqual(try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings)).porousZones, settings.porousZones)
        XCTAssertEqual(try JSONDecoder().decode(CFDRotatingPart.self, from: Data("{}".utf8)).rotatesSurroundingAir, false)
    }
}
