import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class BoxChannelCaseTests: XCTestCase {
    func testTutorialCaseFileSelectionAndPathSafety() throws {
        XCTAssertTrue(OpenFOAMTutorialCases.isSafeRelativePath("incompressibleFluid/cavity"))
        XCTAssertFalse(OpenFOAMTutorialCases.isSafeRelativePath("../otherCase"))
        XCTAssertFalse(OpenFOAMTutorialCases.isSafeRelativePath("/absoluteCase"))
        let root = try makeRoot()
        let caseURL = root.appendingPathComponent("Tutorial_Cavity", isDirectory: true)
        let stlFolder = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
        try FileManager.default.createDirectory(at: stlFolder, withIntermediateDirectories: true)
        try "source".write(to: caseURL.appendingPathComponent(OpenFOAMTutorialCases.markerName), atomically: true, encoding: .utf8)
        try "triangles".write(to: stlFolder.appendingPathComponent("object.stl"), atomically: true, encoding: .utf8)
        let system = caseURL.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        try "application simpleFoam;".write(to: system.appendingPathComponent("controlDict"), atomically: true, encoding: .utf8)
        XCTAssertEqual(OpenFOAMTutorialCases.copiedCases(in: root.path).map(\.lastPathComponent), ["Tutorial_Cavity"])
        XCTAssertEqual(OpenFOAMTutorialCases.stlFiles(at: caseURL).map(\.lastPathComponent), ["object.stl"])
        XCTAssertEqual(OpenFOAMTutorialCases.editableFiles(at: caseURL), ["system/controlDict"])
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BoxChannel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func n(_ value: Double) -> String {
        String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // MARK: Geometry

    func testFaceGeometryIsConsistent() {
        for face in CFDBoxFace.allCases {
            XCTAssertEqual(face.opposite.opposite, face)
            XCTAssertEqual(face.opposite.axis, face.axis)
            XCTAssertEqual(face.outwardNormal.dot(face.opposite.outwardNormal), -1)
        }
        XCTAssertEqual(Set(CFDBoxFace.allCases.map(\.blockMeshFace)).count, 6)
        var s = CFDBoxChannelSettings()
        s.sizeMillimetres = CFDVector3(x: 100, y: 20, z: 10)
        XCTAssertEqual(s.faceArea(.xMin), 0.02 * 0.01, accuracy: 1e-15)
        XCTAssertEqual(s.faceArea(.zMax), 0.1 * 0.02, accuracy: 1e-15)
    }

    func testDefaultsAndPresetsAreValid() {
        XCTAssertNil(CFDBoxChannelSettings().validationMessage)
        for preset in CFDBoxChannelPreset.allCases {
            XCTAssertNil(CFDBoxChannelSettings(preset: preset).validationMessage, preset.rawValue)
        }
        XCTAssertEqual(CFDBoxChannelSettings(preset: .lidDrivenCavity).emptyAxes, [2])
        XCTAssertTrue(CFDBoxChannelSettings(preset: .lidDrivenCavity).needsPressureReference)
        let exercise = CFDBoxChannelSettings(preset: .couettePoiseuille)
        XCTAssertEqual(exercise.solver, .simpleFoam)
        XCTAssertEqual(exercise.sizeMillimetres, CFDVector3(x: 20, y: 1, z: 10))
        XCTAssertEqual(exercise.boundary(.yMax).velocity.x, 30)
        XCTAssertEqual(exercise.boundary(.xMin).pressurePascal - exercise.boundary(.xMax).pressurePascal, 80)
    }

    func testGeometryAndCellLimitsAreRejected() {
        var s = CFDBoxChannelSettings()
        s.sizeMillimetres.y = 0
        XCTAssertNotNil(s.validationMessage)
        s = CFDBoxChannelSettings()
        s.sizeMillimetres.z = .infinity
        XCTAssertNotNil(s.validationMessage)
        s = CFDBoxChannelSettings()
        s.cellsX = 0
        XCTAssertNotNil(s.validationMessage)
        s = CFDBoxChannelSettings()
        (s.cellsX, s.cellsY, s.cellsZ) = (2000, 2000, 2000)
        XCTAssertNotNil(s.validationMessage)
        s = CFDBoxChannelSettings()
        s.dynamicViscosity = 0
        XCTAssertNotNil(s.validationMessage)
    }

    // MARK: Boundary conditions

    func testOpeningMustFixExactlyOneOfVelocityOrPressure() {
        var s = CFDBoxChannelSettings()
        var inlet = s.boundary(.xMin)
        inlet.pressureCondition = .fixedValue
        s.setBoundary(inlet, for: [.xMin])
        XCTAssertTrue(s.validationErrors.contains { $0.contains("over-constrained") })

        inlet.velocityCondition = .zeroGradient
        inlet.pressureCondition = .zeroGradient
        s.setBoundary(inlet, for: [.xMin])
        XCTAssertFalse(s.validationErrors.isEmpty)
    }

    func testInletDirectionAndOutletRequirement() {
        var s = CFDBoxChannelSettings()
        s.setBoundary(.velocityInlet(CFDVector3(x: -1)), for: [.xMin])
        XCTAssertNotNil(s.validationMessage, "inlet velocity pointing out of the box")

        s = CFDBoxChannelSettings()
        s.setBoundary(CFDBoxFaceBoundary(kind: .fixedWall), for: [.xMax])
        XCTAssertNotNil(s.validationMessage, "inlet without outlet")
    }

    func testMovingWallMustBeTangentialAndMultiSelectionApplies() {
        var s = CFDBoxChannelSettings()
        s.setBoundary(.movingWall(CFDVector3(x: 2)), for: [.yMin, .yMax, .zMin, .zMax])
        XCTAssertNil(s.validationMessage)
        XCTAssertEqual(s.commonBoundary(for: [.yMin, .zMax])?.velocity.x, 2)
        XCTAssertNil(s.commonBoundary(for: [.yMin, .xMin]))

        s.setBoundary(.movingWall(CFDVector3(y: 1)), for: [.yMax])
        XCTAssertTrue(s.validationErrors.contains { $0.contains("tangential") })
    }

    func testEmptyFacesNeedPairsAndOneCell() {
        var s = CFDBoxChannelSettings()
        s.setBoundary(CFDBoxFaceBoundary(kind: .empty), for: [.zMin])
        XCTAssertNotNil(s.validationMessage, "only one empty face")
        s.setBoundary(CFDBoxFaceBoundary(kind: .empty), for: [.zMax])
        XCTAssertNotNil(s.validationMessage, "empty direction with 10 cells")
        s.cellsZ = 1
        XCTAssertNil(s.validationMessage)
        XCTAssertEqual(s.emptyAxes, [2])
    }

    func testClosedBoxWithUnbalancedVelocitiesIsRejected() {
        var s = CFDBoxChannelSettings()
        var outlet = CFDBoxFaceBoundary(kind: .outlet)
        outlet.velocityCondition = .fixedValue
        outlet.pressureCondition = .zeroGradient
        outlet.velocity = CFDVector3(x: 2)
        s.setBoundary(outlet, for: [.xMax])
        XCTAssertTrue(s.validationErrors.contains { $0.contains("mass") })
        outlet.velocity = CFDVector3(x: 1)
        s.setBoundary(outlet, for: [.xMax])
        XCTAssertNil(s.validationMessage)
        XCTAssertTrue(s.needsPressureReference)
    }

    func testKindChangeNormalizesConditionsAndWarnings() {
        var b = CFDBoxFaceBoundary(kind: .fixedWall)
        b.pressureCondition = .fixedValue
        b.normalizeConditions()
        XCTAssertEqual(b.pressureCondition, .zeroGradient, "walls cannot fix pressure")
        b.setKind(.outlet)
        XCTAssertEqual(b.pressureCondition, .fixedValue)
        XCTAssertEqual(b.velocityCondition, .zeroGradient)

        var s = CFDBoxChannelSettings(preset: .lidDrivenCavity)
        s.setBoundary(CFDBoxFaceBoundary(kind: .fixedWall), for: [.yMax])
        XCTAssertTrue(s.warnings.contains { $0.contains("at rest") })
    }

    // MARK: Export

    func testSteadyExerciseExportsEachConvectionSchemeAndSIMPLEControls() throws {
        for scheme in CFDBoxConvectionScheme.allCases {
            var settings = CFDBoxChannelSettings(preset: .couettePoiseuille)
            settings.convectionScheme = scheme
            settings.pressureResidual = 1e-4
            settings.velocityResidual = 1e-4
            settings.pressureRelaxation = 0.5
            settings.velocityRelaxation = 0.95
            settings.simpleConsistent = false
            let folder = try CFDBoxChannelCase.create(in: try makeRoot(), name: "Exercise", settings: settings)
            let schemes = try String(contentsOf: folder.appendingPathComponent("system/fvSchemes"), encoding: .utf8)
            let solution = try String(contentsOf: folder.appendingPathComponent("system/fvSolution"), encoding: .utf8)
            let control = try String(contentsOf: folder.appendingPathComponent("system/controlDict"), encoding: .utf8)
            XCTAssertTrue(schemes.contains("div(phi,U) \(scheme.foamValue);"))
            XCTAssertTrue(schemes.contains("default steadyState;"))
            XCTAssertTrue(schemes.contains("div((nuEff*dev2(T(grad(U))))) Gauss linear;"))
            XCTAssertTrue(solution.contains("consistent no;"))
            XCTAssertTrue(solution.contains("p 0.0001; U 0.0001;"))
            XCTAssertTrue(solution.contains("p 0.5;"))
            XCTAssertTrue(solution.contains("U 0.95;"))
            XCTAssertTrue(control.contains("application simpleFoam;"))
            XCTAssertTrue(control.contains("endTime 2000;"))
        }
    }

    func testUpdatingSteadySolverControlsKeepsMeshAndSolution() throws {
        let original = CFDBoxChannelSettings(preset: .couettePoiseuille)
        let folder = try CFDBoxChannelCase.create(in: try makeRoot(), name: "Exercise", settings: original)
        let result = folder.appendingPathComponent("100/U")
        try FileManager.default.createDirectory(at: result.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "saved result".write(to: result, atomically: true, encoding: .utf8)
        var changed = original
        changed.convectionScheme = .linearUpwind
        changed.velocityResidual = 1e-4
        try CFDBoxChannelCase.updateSolverSettings(at: folder, settings: changed)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "saved result")
        XCTAssertEqual(CFDBoxChannelCase.storedSettings(at: folder), changed)
        let schemes = try String(contentsOf: folder.appendingPathComponent("system/fvSchemes"), encoding: .utf8)
        XCTAssertTrue(schemes.contains("div(phi,U) Gauss linearUpwind grad(U);"))
        var geometryChanged = changed
        geometryChanged.sizeMillimetres.x += 1
        XCTAssertThrowsError(try CFDBoxChannelCase.updateSolverSettings(at: folder, settings: geometryChanged))
    }

    func testExportWritesBlockMeshAndFields() throws {
        var s = CFDBoxChannelSettings()
        s.sizeMillimetres = CFDVector3(x: 120, y: 30, z: 15)
        (s.cellsX, s.cellsY, s.cellsZ) = (60, 12, 6)
        s.setBoundary(.movingWall(CFDVector3(x: 0.5)), for: [.zMax])
        var gradientWall = CFDBoxFaceBoundary(kind: .fixedWall)
        gradientWall.pressureCondition = .fixedGradient
        gradientWall.pressureGradientPascalPerMetre = 12
        s.setBoundary(gradientWall, for: [.yMin])
        s.setBoundary(.pressureOpening(.outlet, pascal: 5), for: [.xMax])
        let folder = try CFDBoxChannelCase.create(in: try makeRoot(), name: "Box", settings: s)
        func contents(_ path: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        }
        let mesh = try contents("system/blockMeshDict")
        XCTAssertTrue(mesh.contains("(60 12 6)"))
        XCTAssertTrue(mesh.contains("(120 30 15)"))
        XCTAssertTrue(mesh.contains("convertToMeters 0.001;"))
        XCTAssertTrue(mesh.contains("xMin { type patch; faces ((0 4 7 3)); }"))
        XCTAssertTrue(mesh.contains("zMax { type wall; faces ((4 5 6 7)); }"))

        let u = try contents("0/U")
        XCTAssertTrue(u.contains("xMin { type fixedValue; value uniform (1 0 0); }"))
        XCTAssertTrue(u.contains("xMax { type zeroGradient; }"))
        XCTAssertTrue(u.contains("yMax { type noSlip; }"))
        XCTAssertTrue(u.contains("zMax { type fixedValue; value uniform (0.5 0 0); }"))

        let p = try contents("0/p")
        XCTAssertTrue(p.contains("dimensions [0 2 -2 0 0 0 0]"))
        XCTAssertTrue(p.contains("xMin { type zeroGradient; }"))
        XCTAssertTrue(p.contains("xMax { type fixedValue; value uniform \(n(5 / s.density)); }"))
        XCTAssertTrue(p.contains("yMin { type fixedGradient; gradient uniform \(n(12 / s.density)); }"))

        XCTAssertTrue(try contents("constant/physicalProperties").contains(n(s.kinematicViscosity)))
        let control = try contents("system/controlDict")
        XCTAssertTrue(control.contains("application icoFoam;"))
        XCTAssertTrue(control.contains("deltaT \(n(s.timeStep));"))
        XCTAssertFalse(try contents("system/fvSolution").contains("pRefCell"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".kernfield-blockmesh-only").path))
        XCTAssertEqual(CFDBoxChannelCase.storedSettings(at: folder), s)
        // Courant limit holds on the smallest cell.
        XCTAssertLessThanOrEqual(s.timeStep * s.characteristicSpeed / s.cellSize(axis: 2), 0.5 + 1e-12)
    }

    func testExportOfTwoDimensionalCavityAndGradientOpening() throws {
        var s = CFDBoxChannelSettings(preset: .lidDrivenCavity)
        let folder = try CFDBoxChannelCase.create(in: try makeRoot(), name: "Cavity", settings: s)
        let mesh = try String(contentsOf: folder.appendingPathComponent("system/blockMeshDict"), encoding: .utf8)
        XCTAssertTrue(mesh.contains("(40 40 1)"))
        XCTAssertTrue(mesh.contains("zMin { type empty;"))
        let u = try String(contentsOf: folder.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(u.contains("zMin { type empty; }"))
        XCTAssertTrue(u.contains("yMax { type fixedValue; value uniform (0.01 0 0); }"))
        let solution = try String(contentsOf: folder.appendingPathComponent("system/fvSolution"), encoding: .utf8)
        XCTAssertTrue(solution.contains("pRefCell 0; pRefValue 0;"))

        s = CFDBoxChannelSettings(preset: .pressureDrivenChannel)
        var outlet = CFDBoxFaceBoundary.pressureOpening(.outlet, pascal: 0)
        outlet.velocityCondition = .fixedGradient
        outlet.velocityGradient = CFDVector3(x: 3)
        s.setBoundary(outlet, for: [.xMax])
        XCTAssertNil(s.validationMessage)
        let second = try CFDBoxChannelCase.create(in: try makeRoot(), name: "Plates", settings: s)
        let u2 = try String(contentsOf: second.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(u2.contains("xMin { type pressureInletOutletVelocity; value uniform (0 0 0); }"))
        XCTAssertTrue(u2.contains("xMax { type fixedGradient; gradient uniform (3 0 0); }"))
    }

    func testInvalidSettingsAreNotExported() throws {
        let root = try makeRoot()
        var s = CFDBoxChannelSettings()
        s.setBoundary(.movingWall(CFDVector3(z: 1)), for: [.zMax])
        XCTAssertThrowsError(try CFDBoxChannelCase.create(in: root, name: "Bad", settings: s))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    // MARK: Persistence

    func testPersistenceRoundTripAndLegacyProjects() throws {
        var settings = CFDAnalysisSettings.standard
        settings.boxChannel = CFDBoxChannelSettings(preset: .lidDrivenCavity)
        settings.boxChannel.setBoundary(.movingWall(CFDVector3(x: 0.2)), for: [.yMax])
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: data)
        XCTAssertEqual(decoded.boxChannel, settings.boxChannel)
        XCTAssertEqual(decoded.channel, settings.channel, "existing 2D channel settings are kept")

        // Projects saved before the box channel existed load the default box.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "boxChannel")
        let legacy = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.boxChannel, CFDBoxChannelSettings())
        XCTAssertEqual(legacy.caseKind, settings.caseKind)
    }
}
