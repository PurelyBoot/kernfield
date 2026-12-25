//
//  CFDAnalysisSettingsTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDAnalysisSettingsTests: XCTestCase {
    func testExpertSideWallsAreWrittenConsistently() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSideWalls-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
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
        analysis.sideBoundaries["ymax"] = CFDSideBoundary(kind: .movingWall, velocityX: 2, velocityY: 99, velocityZ: 0)
        analysis.sideBoundaries["ymin"] = CFDSideBoundary(kind: .fixedWall)
        analysis.sideBoundaries["zmax"] = CFDSideBoundary(kind: .open)
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(analysis))
        XCTAssertEqual(decoded.sideBoundaries, analysis.sideBoundaries)
        let folder = try CaseBuilder().createCase(
            caseName: "sideWalls", macOpenFOAMPath: root.path,
            stlPath: stl.path, settings: decoded.asSimulationSettings(),
            domain: ComputationalDomain(minX: -20, maxX: 40, minY: -20, maxY: 20, minZ: -20, maxZ: 20)
        )
        let u = try String(contentsOf: folder.appendingPathComponent("0/U"), encoding: .utf8)
        let mesh = try String(contentsOf: folder.appendingPathComponent("system/blockMeshDict"), encoding: .utf8)
        let k = try String(contentsOf: folder.appendingPathComponent("0/k"), encoding: .utf8)
        let p = try String(contentsOf: folder.appendingPathComponent("0/p"), encoding: .utf8)
        let omega = try String(contentsOf: folder.appendingPathComponent("0/omega"), encoding: .utf8)
        let nut = try String(contentsOf: folder.appendingPathComponent("0/nut"), encoding: .utf8)
        XCTAssertTrue(u.contains("value           uniform (2 0 0);"), u)
        XCTAssertTrue(u.contains("type            noSlip;"), u)
        XCTAssertTrue(u.contains("inletValue      uniform (30 0 0);"), u)
        XCTAssertNotNil(mesh.range(of: #"ymax\s*\{\s*type wall;"#, options: .regularExpression), mesh)
        XCTAssertNotNil(p.range(of: #"zmax\s*\{\s*type\s+fixedValue;"#, options: .regularExpression), p)
        XCTAssertTrue(k.contains("type            kqRWallFunction;"), k)
        XCTAssertTrue(omega.contains("type            omegaWallFunction;"), omega)
        XCTAssertTrue(nut.contains("ymax { type nutkWallFunction;"), nut)
    }

    func testDomainExtendsDownstreamForPlusX() {
        let box = STLBoundingBox(minX: 0, maxX: 10, minY: 0, maxY: 5, minZ: 0, maxZ: 4)
        let domain = DomainCalculator.calculate(for: box, flowDirection: .plusX, groundMode: .freeFlow)
        XCTAssertEqual(domain.minX, -30, accuracy: 1e-9)
        XCTAssertEqual(domain.maxX, 90, accuracy: 1e-9)
    }

    /// Chord 200, span 600, 24 mm thick: the clearance follows half the chord,
    /// not the thickness; a car-like body keeps its own height.
    func testTunnelOfAFlatWingIsHigherThanItsChord() {
        let wing = STLBoundingBox(minX: 0, maxX: 200, minY: -300, maxY: 300, minZ: 0, maxZ: 24)
        let free = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .freeFlow)
        XCTAssertEqual(free.minZ, -300)
        XCTAssertEqual(free.maxZ, 324)
        XCTAssertEqual(free.maxY, 300 + 1800)
        let ground = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .fixedGround)
        XCTAssertEqual(ground.minZ, 0)
        XCTAssertEqual(ground.maxZ, 424)
        let car = STLBoundingBox(minX: 0, maxX: 3000, minY: -700, maxY: 700, minZ: 0, maxZ: 1200)
        XCTAssertEqual(DomainCalculator.calculate(for: car, flowDirection: .plusX, groundMode: .freeFlow).maxZ, 1200 + 3600)
    }

    func testDomainFactorsAffectTheCorrectFlowAndGroundSides() {
        let box = STLBoundingBox(minX: 0, maxX: 10, minY: 0, maxY: 5, minZ: 2, maxZ: 6)
        var sizing = CFDDomainSizing.standard
        sizing.upstreamFactor = 2
        sizing.downstreamFactor = 6
        sizing.sideFactor = 1
        sizing.groundTopFactor = 3
        let domain = DomainCalculator.calculate(for: box, flowDirection: .minusY,
                                                 groundMode: .fixedGround, sizing: sizing)
        XCTAssertEqual(domain.minY, -30)
        XCTAssertEqual(domain.maxY, 15)
        XCTAssertEqual(domain.minX, -10)
        XCTAssertEqual(domain.maxX, 20)
        XCTAssertEqual(domain.minZ, 2)
        XCTAssertEqual(domain.maxZ, 18)
    }

    func testHeightFactorIsIndependentOfWidthInFreeStream() throws {
        let box = STLBoundingBox(minX: -510, maxX: 510, minY: -60, maxY: 225, minZ: -80, maxZ: 80)
        var sizing = CFDDomainSizing.standard
        sizing.sideFactor = 1
        sizing.verticalFactor = 5
        let domain = DomainCalculator.calculate(for: box, flowDirection: .plusY, groundMode: .freeFlow, sizing: sizing)
        XCTAssertEqual(domain.minX, -1530)
        XCTAssertEqual(domain.maxX, 1530)
        XCTAssertEqual(domain.minZ, -880)
        XCTAssertEqual(domain.maxZ, 880)

        // Saves from before the split keep their old height (= side factor).
        let legacy = #"{"mode":"factors","upstreamFactor":3,"downstreamFactor":8,"sideFactor":1.5,"groundTopFactor":4}"#
        let decoded = try JSONDecoder().decode(CFDDomainSizing.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.verticalFactor, 1.5)
    }

    func testManualDomainLimitsValidateAndPersist() throws {
        let box = STLBoundingBox(minX: 0, maxX: 10, minY: 0, maxY: 5, minZ: 0, maxZ: 4)
        var settings = CFDAnalysisSettings.standard
        settings.domainSizing.mode = .manualBounds
        settings.domainSizing.manualBounds = ComputationalDomain(
            minX: -20, maxX: 60, minY: -10, maxY: 15, minZ: -8, maxZ: 12
        )
        XCTAssertNil(settings.domainSizing.validationMessage(for: box))
        let restored = try JSONDecoder().decode(CFDAnalysisSettings.self,
                                                 from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.domainSizing, settings.domainSizing)
        settings.domainSizing.manualBounds?.maxX = 8
        XCTAssertNotNil(settings.domainSizing.validationMessage(for: box))
    }

    func testAvailableSolverModes() {
        XCTAssertTrue(CFDSolverType.simpleFoam.isImplemented)
        XCTAssertTrue(CFDSolverType.pimpleFoam.isImplemented)
        XCTAssertTrue(CFDSolverType.icoFoam.isImplemented)
        XCTAssertFalse(CFDSolverType.simpleFoam.isTransient)
        XCTAssertTrue(CFDSolverType.pimpleFoam.isTransient)
        XCTAssertTrue(CFDSolverType.icoFoam.isTransient)
    }

    func testCaseTemplatesMatchSelectedSolver() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSolverTemplates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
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

        for solver in SolverType.allCases {
            var settings = CFDAnalysisSettings.standard.asSimulationSettings()
            settings.solver = solver
            settings.turbulenceModel = solver == .icoFoam ? "Laminar" : "kOmegaSST"
            settings.simulationEndTime = 100
            settings.writeInterval = 10
            let folder = try CaseBuilder().createCase(
                caseName: solver.rawValue, macOpenFOAMPath: root.path,
                stlPath: stl.path, settings: settings,
                domain: ComputationalDomain(minX: -2, maxX: 3, minY: -2, maxY: 3, minZ: -2, maxZ: 3)
            )
            let control = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
            let schemes = try String(contentsOf: folder.appendingPathComponent("system/fvSchemes"), encoding: .utf8)
            let solution = try String(contentsOf: folder.appendingPathComponent("system/fvSolution"), encoding: .utf8)
            XCTAssertTrue(control.contains("application     \(solver.rawValue);"))
            let wallMaskURL = folder.appendingPathComponent(OpenFOAMVortexPipeline.wallMaskDictPath)
            XCTAssertEqual(FileManager.default.fileExists(atPath: wallMaskURL.path),
                           control.contains(OpenFOAMVortexPipeline.frameFunctionName),
                           "the wall-mask zone is only built for cases that write vortex frames")
            XCTAssertTrue(schemes.contains(solver.isTransient ? "default         Euler;" : "default         steadyState;"))
            let algorithm = solver == .simpleFoam ? "SIMPLE" : solver == .pimpleFoam ? "PIMPLE" : "PISO"
            XCTAssertTrue(solution.contains("\n        \(algorithm)\n") || solution.contains("\n\(algorithm)\n"))
            let snappy = try String(contentsOf: folder.appendingPathComponent("system/snappyHexMeshDict"), encoding: .utf8)
            XCTAssertTrue(snappy.contains("minThickness 0.1;"), "near-zero layers become sliver cells")
            XCTAssertTrue(snappy.range(of: #"relaxed\s*\{\s*maxNonOrtho 75;"#, options: .regularExpression) != nil, "layer addition needs the relaxed controls after nRelaxedIter")
            XCTAssertEqual(schemes.contains("bounded Gauss"), !solver.isTransient, "bounded is for steady solves only")
            XCTAssertEqual(schemes.contains("limited corrected 0.5"), solver.isTransient)
            if solver.isTransient {
                XCTAssertTrue(solution.contains("pFinal"))
                XCTAssertTrue(solution.contains("\"(U|k|omega|epsilon|nuTilda)Final\""))
                XCTAssertLessThan(settings.timeStepSeconds, 1)
                let dt = OpenFOAMNumberFormatting.formatOpenFOAMNumber(settings.timeStepSeconds)
                XCTAssertTrue(control.contains("deltaT          \(dt);"))
                // Prism layers are much thinner than the cells Δt is sized for:
                // OpenFOAM shrinks Δt to Co ≤ 1 but never above the planned one.
                XCTAssertTrue(control.contains("adjustTimeStep  yes;"), control)
                XCTAssertTrue(control.contains("maxCo           1;"), control)
                XCTAssertTrue(control.contains("maxDeltaT       \(dt);"), control)
                XCTAssertTrue(control.contains("writeControl    adjustableRunTime;"), control)
                try ControlDictPatcher.updateTiming(casePath: folder.path, endTime: 200,
                                                    writeInterval: 20, timeStepSeconds: settings.timeStepSeconds)
                let updated = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
                XCTAssertTrue(updated.contains("endTime         \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(200 * settings.timeStepSeconds));"))
                XCTAssertTrue(updated.contains("writeInterval   \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(20 * settings.timeStepSeconds));"), updated)
            } else {
                XCTAssertFalse(control.contains("adjustTimeStep"))
                XCTAssertTrue(control.contains("writeControl    timeStep;"))
            }
        }
    }

    func testReferenceAreaForPlusXUsesWidthHeight() {
        let box = STLBoundingBox(minX: 0, maxX: 1000, minY: 0, maxY: 500, minZ: 0, maxZ: 200)
        let area = ReferenceAreaCalculator.estimatedArea(for: box, flowDirection: .plusX)
        XCTAssertEqual(area, 0.5 * 0.2, accuracy: 1e-9)
    }

    func testReynoldsNumber() {
        var settings = CFDAnalysisSettings.standard
        settings.inletVelocity = 30
        settings.characteristicLengthMetres = 0.06
        settings.fluidDensity = 1.225
        settings.dynamicViscosity = 1.81e-5
        XCTAssertEqual(settings.reynoldsNumber, 1.225 * 30 * 0.06 / 1.81e-5, accuracy: 1e-3)
    }

    func testAutomaticCharacteristicLengthUsesStreamwiseExtent() {
        let box = STLBoundingBox(minX: 0, maxX: 1000, minY: 0, maxY: 180, minZ: 0, maxZ: 80)
        XCTAssertEqual(
            CharacteristicLengthCalculator.streamwiseLength(for: box, flowDirection: .plusY),
            0.18,
            accuracy: 1e-12
        )
        XCTAssertEqual(
            CharacteristicLengthCalculator.streamwiseLength(for: box, flowDirection: .minusX),
            1.0,
            accuracy: 1e-12
        )
    }

    func testLegacySettingsDecodeKeepsCharacteristicLengthManual() throws {
        let data = "{\"characteristicLengthMetres\":0.42}".data(using: .utf8)!
        let settings = try JSONDecoder().decode(CFDAnalysisSettings.self, from: data)
        XCTAssertEqual(settings.characteristicLengthSource, .manual)
        XCTAssertEqual(settings.domainSizing, .standard)
    }

    func testLegacyMultibodyDemoEntriesAreRemovedDuringDecode() throws {
        let data = """
        {"bodyParts":[
          {"name":"Main body"},
          {"name":"Wheel FL"}
        ]}
        """.data(using: .utf8)!
        let settings = try JSONDecoder().decode(CFDAnalysisSettings.self, from: data)
        XCTAssertTrue(settings.bodyParts.isEmpty)
    }

    func testCaseMetadataRestoresStoredFluidPreset() {
        var saved = CFDAnalysisSettings.standard
        saved.selectFluid(.water)
        saved.setTemperatureCelsius(35)
        let metadata = CaseMetadata.from(
            settings: saved.asSimulationSettings(),
            caseName: "water-case",
            stlPath: nil
        )
        var restored = CFDAnalysisSettings.standard
        restored.applyCaseMetadata(metadata)
        XCTAssertEqual(restored.fluid, .water)
        XCTAssertEqual(restored.temperatureCelsius, 35, accuracy: 1e-12)
    }

    func testLegacyCaseMetadataInfersAirInsteadOfForcingCustom() {
        var restored = CFDAnalysisSettings.standard
        let metadata = CaseMetadata(
            caseName: "legacy", createdAt: Date(), stlPath: nil,
            inletVelocity: 30, flowDirection: "+X", solver: "simpleFoam",
            turbulenceModel: "kOmegaSST", cellSize: 20, characteristicLength: 0.2,
            fluidDensity: 1.225, dynamicViscosity: 1.81e-5,
            groundMode: GroundMode.freeFlow.rawValue, groundVelocity: 30,
            simulationEndTime: 100, writeInterval: 10,
            kurvenfahrtEnabled: false, kurvenRadius: 50, referenceAreaOverride: nil,
            fluidKind: nil, temperatureCelsius: nil
        )
        restored.applyCaseMetadata(metadata)
        XCTAssertEqual(restored.fluid, .air)
    }

    func testAirPropertiesAt15CMatchEngineeringDefaults() {
        let props = FluidProperties.air(atCelsius: 15)
        XCTAssertEqual(props.density, 1.225, accuracy: 0.01)
        XCTAssertEqual(props.dynamicViscosity, 1.81e-5, accuracy: 5e-7)
    }

    func testWaterPropertiesAt20C() {
        let props = FluidProperties.water(atCelsius: 20)
        XCTAssertEqual(props.density, 998.2, accuracy: 1.0)
        XCTAssertEqual(props.dynamicViscosity, 1.002e-3, accuracy: 5e-5)
    }

    func testSelectingWaterUpdatesStoredDensityAndViscosity() {
        var settings = CFDAnalysisSettings.standard
        settings.selectFluid(.water)
        XCTAssertEqual(settings.fluid, .water)
        XCTAssertEqual(settings.temperatureCelsius, 20, accuracy: 1e-9)
        XCTAssertGreaterThan(settings.fluidDensity, 900)
        XCTAssertGreaterThan(settings.dynamicViscosity, 5e-4)
    }

    func testCustomFluidDoesNotOverwriteManualProperties() {
        var settings = CFDAnalysisSettings.standard
        settings.selectFluid(.custom)
        settings.fluidDensity = 1.0
        settings.dynamicViscosity = 2.0e-5
        settings.setTemperatureCelsius(40)
        XCTAssertEqual(settings.fluidDensity, 1.0, accuracy: 1e-12)
        XCTAssertEqual(settings.dynamicViscosity, 2.0e-5, accuracy: 1e-12)
    }

    func testFromRestCaseRampsInletAndWritesVortexFrames() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldFromRest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Closed 100 mm cube so the case also meshes for a manual OpenFOAM check.
        let stl = root.appendingPathComponent("cube.stl")
        let v: [[Double]] = [[0,0,0],[100,0,0],[100,100,0],[0,100,0],[0,0,100],[100,0,100],[100,100,100],[0,100,100]]
        let faces = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
        var text = "solid cube\n"
        for f in faces {
            text += "  facet normal 0 0 0\n    outer loop\n"
            for k in f { text += "      vertex \(v[k][0]) \(v[k][1]) \(v[k][2])\n" }
            text += "    endloop\n  endfacet\n"
        }
        try (text + "endsolid cube\n").write(to: stl, atomically: true, encoding: .utf8)

        var analysis = CFDAnalysisSettings.standard
        analysis.solver = .pimpleFoam
        analysis.inletVelocity = 10
        analysis.cellSizeMillimetres = 50
        analysis.characteristicLengthMetres = 0.1
        analysis.endTimeOrIterations = 40
        analysis.writeInterval = 40
        analysis.flowStartMode = .fromRest
        analysis.animationFrameCount = 8
        let settings = analysis.asSimulationSettings()
        let folder = try CaseBuilder().createCase(
            caseName: "fromRest", macOpenFOAMPath: root.path,
            stlPath: stl.path, settings: settings,
            domain: ComputationalDomain(minX: -300, maxX: 900, minY: -300, maxY: 400, minZ: -300, maxZ: 400)
        )
        let control = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
        let velocity = try String(contentsOf: folder.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(control.contains(OpenFOAMVortexPipeline.frameFunctionName))
        XCTAssertTrue(control.contains("zone        kernfieldVortexZone;"))
        let wallMask = try String(contentsOf: folder.appendingPathComponent(OpenFOAMVortexPipeline.wallMaskDictPath), encoding: .utf8)
        XCTAssertTrue(wallMask.contains("patchDistanceToCell; patches (\"vehicle.*\"); distance 0.005;"), wallMask)
        let dt = settings.timeStepSeconds
        func time(_ steps: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(steps * dt) }
        // Frames follow physical time, since Δt adapts to the Courant limit.
        XCTAssertTrue(control.contains("executeInterval \(time(5));"), control)
        XCTAssertTrue(control.contains("executeControl  adjustableRunTime;"))
        XCTAssertTrue(velocity.contains("internalField   uniform (0 0 0);"))
        XCTAssertTrue(velocity.contains("uniformFixedValue"))
        XCTAssertTrue(velocity.contains("table ((0 (0 0 0))"))

        try ControlDictPatcher.updateVortexFrameInterval(casePath: folder.path, interval: 3, timeStepSeconds: dt)
        let patched = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
        XCTAssertFalse(patched.contains("executeInterval \(time(5));"))
        XCTAssertTrue(patched.contains("executeInterval \(time(3));"), patched)
        XCTAssertTrue(patched.contains("writeInterval   \(time(settings.writeInterval));"), "top-level writeInterval must stay")

        if let dump = ProcessInfo.processInfo.environment["KERNFIELD_DUMP_CASE"] {
            let target = URL(fileURLWithPath: dump)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: folder, to: target)
        }
    }

    func testNewSettingsSurviveSaveAndLegacyCasesCompare() throws {
        var settings = CFDAnalysisSettings.standard
        settings.solver = .pimpleFoam
        settings.referenceAreaMode = .planform
        settings.customReferenceAreaSquareMetres = 0.42
        settings.flowStartMode = .fromRest
        settings.animationFrameCount = 24
        let restored = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored, settings)

        // A case saved before these keys existed decodes with defaults; the diff names the field.
        var legacy = settings
        legacy.flowStartMode = .settled
        XCTAssertEqual(CFDAnalysisSettings.changedFields(from: legacy, to: settings), ["flowStartMode"])
    }
}
