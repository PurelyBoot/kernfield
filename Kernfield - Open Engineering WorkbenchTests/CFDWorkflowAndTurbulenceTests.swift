//
//  CFDWorkflowAndTurbulenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDWorkflowAndTurbulenceTests: XCTestCase {
    // MARK: Project migration

    func testLegacyProjectWithoutCaseKindLoadsAsExternalFlow() throws {
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CFDAnalysisSettings.standard)) as! [String: Any]
        legacy.removeValue(forKey: "caseKind")
        legacy.removeValue(forKey: "channel")
        legacy["inletVelocity"] = 12.5
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.caseKind, .externalFlow)
        XCTAssertEqual(decoded.channel, CouetteChannelSettings())
        XCTAssertEqual(decoded.inletVelocity, 12.5)
    }

    func testUnavailableOrUnknownCaseKindFallsBackToExternalFlow() throws {
        for raw in ["internalFlow", "somethingFromTheFuture"] {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CFDAnalysisSettings.standard)) as! [String: Any]
            object["caseKind"] = raw
            let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(decoded.caseKind, .externalFlow, raw)
        }
        XCTAssertFalse(CFDCaseKind.internalFlow.isAvailable)
    }

    func testChannelSettingsPersistWithProject() throws {
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .channel
        settings.channel.apply(.custom)
        settings.channel.wallSpeed = -4
        settings.channel.pressureDropPascal = 12
        settings.channel.cellsX = 120
        settings.channel.cellsY = 24
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.caseKind, .channel)
        XCTAssertEqual(decoded.channel, settings.channel)
        XCTAssertEqual(decoded, settings)
    }

    func testChannelPartialJSONUsesDefaults() throws {
        let decoded = try JSONDecoder().decode(CouetteChannelSettings.self, from: Data(#"{"cellsY": 16}"#.utf8))
        XCTAssertEqual(decoded.cellsY, 16)
        XCTAssertEqual(decoded.cellsX, 200)
        XCTAssertEqual(decoded.preset, .couette)
    }

    func testPresetsSetBoundaryValues() {
        var c = CouetteChannelSettings()
        c.apply(.poiseuille)
        XCTAssertEqual(c.wallSpeed, 0)
        XCTAssertEqual(c.pressureDropPascal, 80)
        c.wallSpeed = 7
        c.apply(.custom)
        XCTAssertEqual(c.wallSpeed, 7, "Custom keeps the entered values")
    }

    func testBasicChannelChoicesProduceValidCases() {
        for preset in CouetteChannelPreset.allCases where preset != .custom {
            for (x, y) in [(100, 8), (200, 10)] {
                var channel = CouetteChannelSettings()
                channel.apply(preset)
                channel.cellsX = x
                channel.cellsY = y
                XCTAssertNil(channel.validationMessage, "\(preset.rawValue): \(x) × \(y)")
                XCTAssertTrue(channel.timeStep.isFinite && channel.timeStep > 0)
            }
        }
    }

    func testBasicExternalChoicesKeepSolverAndFluidConsistent() {
        for fluid in [CFDFluidKind.air, .water] {
            for solver in [CFDSolverType.simpleFoam, .pimpleFoam] {
                var settings = CFDAnalysisSettings.standard
                settings.selectFluid(fluid)
                settings.solver = solver
                settings.inletVelocity = 10
                settings.cellSizeMillimetres = 100
                XCTAssertTrue(settings.solver.supports(.kOmegaSST))
                XCTAssertGreaterThan(settings.fluidDensity, 0)
                XCTAssertGreaterThan(settings.dynamicViscosity, 0)
            }
        }
    }

    // MARK: Channel case + profile

    func testChannelCaseStoresSettingsAndWritesAtEndTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Channel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = CouetteChannelSettings()
        settings.cellsX = 40
        settings.cellsY = 8
        let folder = try CouetteChannelCase.create(in: root, name: "Couette", settings: settings)
        XCTAssertEqual(CouetteChannelCase.storedSettings(at: folder), settings)
        let control = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
        XCTAssertTrue(control.contains("writeControl runTime;"), control)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("system/blockMeshDict"), encoding: .utf8)
            .contains("(40 8 1)"))
        XCTAssertFalse(CouetteChannelCase.hasMesh(at: folder))
    }

    func testProfileReaderPicksColumnAndComparesWithAnalytical() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Profile-\(UUID().uuidString)")
        let timeFolder = root.appendingPathComponent("0.05")
        try FileManager.default.createDirectory(at: timeFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("0.01"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = CouetteChannelSettings()
        settings.cellsX = 4
        settings.cellsY = 5
        // Exact analytical Ux in every cell, column index encoded in Uy.
        var vectors: [String] = []
        for j in 0..<settings.cellsY {
            for i in 0..<settings.cellsX {
                let eta = (Double(j) + 0.5) / Double(settings.cellsY)
                vectors.append("(\(settings.velocity(yFraction: eta)) \(i) 0)")
            }
        }
        let u = """
        FoamFile { class volVectorField; object U; }
        dimensions [0 1 -1 0 0 0 0];
        internalField   nonuniform List<vector>
        \(vectors.count)
        (
        \(vectors.joined(separator: "\n"))
        )
        ;
        boundaryField { }
        """
        try u.write(to: timeFolder.appendingPathComponent("U"), atomically: true, encoding: .utf8)
        try "internalField uniform (1 0 0);".write(to: root.appendingPathComponent("0.01/U"), atomically: true, encoding: .utf8)
        let profile = try CouetteProfileReader.read(caseURL: root, settings: settings)
        XCTAssertEqual(profile.time, 0.05)
        XCTAssertEqual(profile.points.count, 5)
        XCTAssertEqual(profile.maximumRelativeError, 0, accuracy: 1e-9)
        XCTAssertEqual(profile.points.first?.yFraction ?? 0, 0.1, accuracy: 1e-12)

        XCTAssertThrowsError(try CouetteProfileReader.parseInternalVectors(u, expected: 21))
        XCTAssertEqual(try CouetteProfileReader.parseInternalVectors("internalField   uniform (2.5 0 0);", expected: 3), [2.5, 2.5, 2.5])
    }

    // MARK: Turbulence models

    private func makeCase(turbulence: String, solver: CFDSolverType = .simpleFoam) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Turb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stl = root.appendingPathComponent("body.stl")
        try """
        solid body
          facet normal 0 0 1
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
        endsolid body
        """.write(to: stl, atomically: true, encoding: .utf8)
        var analysis = CFDAnalysisSettings.standard
        analysis.turbulenceModel = turbulence
        analysis.solver = solver
        analysis.sideBoundaries["ymin"] = CFDSideBoundary(kind: .fixedWall)
        analysis.sideBoundaries["zmax"] = CFDSideBoundary(kind: .open)
        let folder = try CaseBuilder().createCase(
            caseName: "turb", macOpenFOAMPath: root.path, stlPath: stl.path,
            settings: analysis.asSimulationSettings(),
            domain: ComputationalDomain(minX: -20, maxX: 40, minY: -20, maxY: 20, minZ: -20, maxZ: 20))
        return (root, folder)
    }

    private func read(_ folder: URL, _ path: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    func testKEpsilonWritesEpsilonFieldSchemesAndSolver() throws {
        let (root, folder) = try makeCase(turbulence: "kEpsilon")
        defer { try? FileManager.default.removeItem(at: root) }
        let epsilon = try read(folder, "0/epsilon")
        XCTAssertTrue(epsilon.contains("dimensions      [0 2 -3 0 0 0 0];"), epsilon)
        XCTAssertTrue(epsilon.contains("vehicle { type epsilonWallFunction;"), epsilon)
        XCTAssertTrue(epsilon.contains("ymin { type epsilonWallFunction;"), epsilon)
        XCTAssertTrue(epsilon.contains("zmax { type inletOutlet;"), epsilon)
        XCTAssertTrue(epsilon.contains("xmin { type fixedValue;"), epsilon)
        XCTAssertTrue(try read(folder, "0/k").contains("kqRWallFunction"))
        XCTAssertTrue(try read(folder, "system/fvSchemes").contains("div(phi,epsilon)"))
        XCTAssertTrue(try read(folder, "system/fvSolution").contains("(k|omega|epsilon|nuTilda)"))
        XCTAssertTrue(try read(folder, "constant/turbulenceProperties").contains("RASModel        kEpsilon;"))
        XCTAssertTrue(try read(folder, "0/nut").contains("nutkWallFunction"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/omega").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/nuTilda").path))
    }

    func testSpalartAllmarasWritesNuTildaAndSpaldingWallFunction() throws {
        let (root, folder) = try makeCase(turbulence: "SpalartAllmaras")
        defer { try? FileManager.default.removeItem(at: root) }
        let nuTilda = try read(folder, "0/nuTilda")
        XCTAssertTrue(nuTilda.contains("dimensions      [0 2 -1 0 0 0 0];"), nuTilda)
        XCTAssertTrue(nuTilda.contains("vehicle { type fixedValue; value uniform 0; }"), nuTilda)
        XCTAssertTrue(nuTilda.contains("ymin { type fixedValue; value uniform 0; }"), nuTilda)
        XCTAssertTrue(nuTilda.contains("zmax { type inletOutlet;"), nuTilda)
        XCTAssertTrue(nuTilda.contains("xmin { type fixedValue;"), nuTilda)
        let nut = try read(folder, "0/nut")
        XCTAssertTrue(nut.contains("nutUSpaldingWallFunction"), nut)
        XCTAssertTrue(nut.contains("ymin { type nutUSpaldingWallFunction;"), nut)
        XCTAssertFalse(nut.contains("nutkWallFunction"), nut)
        XCTAssertTrue(try read(folder, "system/fvSchemes").contains("div(phi,nuTilda)"))
        XCTAssertTrue(try read(folder, "system/fvSolution").contains("(k|omega|epsilon|nuTilda)"))
        XCTAssertTrue(try read(folder, "constant/turbulenceProperties").contains("RASModel        SpalartAllmaras;"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/k").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/omega").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/epsilon").path))
    }

    func testUnknownTurbulenceModelIsRejected() {
        XCTAssertThrowsError(try makeCase(turbulence: "kOmega2006"))
    }

    func testIcoFoamRejectsRANS() {
        for model in CFDTurbulenceModel.allCases where model != .laminar {
            XCTAssertThrowsError(try makeCase(turbulence: model.rawValue, solver: .icoFoam), model.rawValue)
        }
    }

    func testSolverModelCompatibility() throws {
        for solver in CFDSolverType.allCases {
            for model in CFDTurbulenceModel.allCases {
                XCTAssertEqual(solver.supports(model), solver != .icoFoam || model == .laminar)
            }
        }
        let (root, folder) = try makeCase(turbulence: "Laminar")
        defer { try? FileManager.default.removeItem(at: root) }
        for field in ["k", "omega", "epsilon", "nuTilda", "nut"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0/\(field)").path), field)
        }
    }
}
