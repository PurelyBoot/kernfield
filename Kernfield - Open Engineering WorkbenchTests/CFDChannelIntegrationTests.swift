//
//  CFDChannelIntegrationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Couette-Poiseuille channel: analytical reference values, validation,
//  generated OpenFOAM files and project persistence of the case binding.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class CFDChannelIntegrationTests: XCTestCase {
    private var root: URL!
    private var defaultsSuiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ChannelIT-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaultsSuiteName = TemporaryDefaults.makeSuiteName("channelIntegration")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        TemporaryDefaults.remove(suiteName: defaultsSuiteName)
    }

    private func makeModel() -> WorkbenchModel {
        let settings = ComputeSettings(defaults: UserDefaults(suiteName: defaultsSuiteName)!)
        settings.archivePath = root.appendingPathComponent("cases", isDirectory: true).path
        settings.macPath = settings.archivePath
        settings.remotePath = "/home/ubuntu/Kernfield-tests"
        try? FileManager.default.createDirectory(atPath: settings.macPath, withIntermediateDirectories: true)
        return WorkbenchModel(computeSettings: settings, workingRootOverride: root.appendingPathComponent("working"))
    }

    // MARK: Analytical reference (hand-computed, independent of the implementation)

    func testAnalyticalProfileMatchesHandValues() {
        var c = CouetteChannelSettings()          // L = 20 mm, h = 1 mm, μ = 18.27 µPa·s
        c.apply(.couette)                         // Uw = 30 m/s, Δp = 0
        XCTAssertEqual(c.velocity(yFraction: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(c.velocity(yFraction: 0.5), 15, accuracy: 1e-12)
        XCTAssertEqual(c.velocity(yFraction: 1), 30, accuracy: 1e-12)

        c.apply(.poiseuille)                      // Uw = 0, Δp = 80 Pa
        // u_max = Δp h² / (8 μ L) = 80 · 1e-6 / (8 · 18.27e-6 · 0.02)
        let poiseuilleMax = 80 * 1e-6 / (8 * 18.27e-6 * 0.02)
        XCTAssertEqual(poiseuilleMax, 27.367, accuracy: 1e-3)
        XCTAssertEqual(c.velocity(yFraction: 0.5), poiseuilleMax, accuracy: 1e-9)
        XCTAssertEqual(c.velocity(yFraction: 0.25), poiseuilleMax * 0.75, accuracy: 1e-9) // 4η(1-η) = 0.75
        XCTAssertEqual(c.velocity(yFraction: 1), 0, accuracy: 1e-12)

        c.apply(.opposing)                        // Uw = -30 m/s, Δp = 80 Pa: superposition
        XCTAssertEqual(c.velocity(yFraction: 0.5), -15 + poiseuilleMax, accuracy: 1e-9)
        XCTAssertEqual(c.velocity(yFraction: 1), -30, accuracy: 1e-12)

        c.apply(.custom)
        c.lowerWallSpeed = -4
        c.wallSpeed = 2
        c.pressureDropPascal = -40               // adverse pressure gradient
        XCTAssertEqual(c.velocity(yFraction: 0), -4, accuracy: 1e-12)
        XCTAssertEqual(c.velocity(yFraction: 0.5), -1 - poiseuilleMax / 2, accuracy: 1e-9)
        XCTAssertEqual(c.velocity(yFraction: 1), 2, accuracy: 1e-12)
    }

    func testProfileComparisonUsesStoredCaseSettingsNotEditedOnes() throws {
        var solved = CouetteChannelSettings()
        solved.cellsX = 4
        solved.cellsY = 4
        solved.apply(.combined)
        let time = root.appendingPathComponent("0.05")
        try FileManager.default.createDirectory(at: time, withIntermediateDirectories: true)
        // Simulated profile is the analytical one plus 1 m/s offset in every cell.
        var vectors: [String] = []
        for j in 0..<4 { for _ in 0..<4 {
            vectors.append("(\(solved.velocity(yFraction: (Double(j) + 0.5) / 4) + 1) 0 0)")
        } }
        try "internalField nonuniform List<vector> 16 (\n\(vectors.joined(separator: "\n"))\n);"
            .write(to: time.appendingPathComponent("U"), atomically: true, encoding: .utf8)
        let profile = try CouetteProfileReader.read(caseURL: root, settings: solved)
        let largest = profile.points.map { abs($0.analytical) }.max()!
        XCTAssertEqual(profile.maximumRelativeError, 1 / largest, accuracy: 1e-9)
        for point in profile.points {
            XCTAssertEqual(point.simulated - point.analytical, 1, accuracy: 1e-9)
        }
    }

    // MARK: Validation before case creation

    func testValidationRejectsInvalidChannels() {
        func message(_ edit: (inout CouetteChannelSettings) -> Void) -> String? {
            var c = CouetteChannelSettings(); edit(&c); return c.validationMessage
        }
        XCTAssertNil(message { _ in })
        XCTAssertNotNil(message { $0.lengthMillimetres = 0 })
        XCTAssertNotNil(message { $0.heightMillimetres = -1 })
        XCTAssertNotNil(message { $0.depthMillimetres = .nan })
        XCTAssertNotNil(message { $0.dynamicViscosity = 0 })
        XCTAssertNotNil(message { $0.endTime = 0 })
        XCTAssertNotNil(message { $0.temperatureCelsius = -300 })
        XCTAssertNotNil(message { $0.wallSpeed = .infinity })
        XCTAssertNotNil(message { $0.lowerWallSpeed = .infinity })
        XCTAssertNotNil(message { $0.cellsY = 1 })
        XCTAssertNotNil(message { $0.cellsX = 1 })
        XCTAssertNotNil(message { $0.cellsX = 2000; $0.cellsY = 1000 })
        XCTAssertNotNil(message { $0.pressureDropPascal = $0.inletPressurePascal }, "outlet pressure must stay > 0")
        XCTAssertNotNil(message { $0.dynamicViscosity = .leastNonzeroMagnitude })
        XCTAssertThrowsError(try CouetteChannelCase.create(in: root, name: "bad", settings: {
            var c = CouetteChannelSettings(); c.cellsY = 1; return c
        }()))
    }

    func testSetupIssuesBlockChannelCaseCreation() throws {
        let model = makeModel()
        model.cfdSettings.caseKind = .channel
        XCTAssertFalse(model.cfdSetupHasErrors, model.cfdSetupIssues.map(\.message).joined(separator: "; "))
        model.cfdSettings.channel.cellsY = 1
        XCTAssertTrue(model.cfdSetupHasErrors)
        model.createChannelCase()
        XCTAssertTrue(model.cfdChannelCasePath.isEmpty)
    }

    func testSetupIssuesBlockExternalCaseCreation() async {
        let model = makeModel()
        model.cfdSettings.caseKind = .externalFlow
        model.importedGeometryPath = ""
        XCTAssertTrue(model.cfdSetupHasErrors)
        await model.createOpenFOAMCase()
        XCTAssertTrue(model.openFOAMCasePath.isEmpty)
        XCTAssertFalse(model.statusMessage.isEmpty)
    }

    // MARK: Generated OpenFOAM files

    func testGeneratedFilesEncodeBoundariesAndOneEmptyCellInZ() throws {
        var s = CouetteChannelSettings()
        s.apply(.custom)
        s.lowerWallSpeed = -2.5
        s.wallSpeed = -7.5
        s.pressureDropPascal = 50
        s.cellsX = 60
        s.cellsY = 12
        let folder = try CouetteChannelCase.create(in: root, name: "Files", settings: s)
        func read(_ path: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        }
        let blockMesh = try read("system/blockMeshDict")
        XCTAssertTrue(blockMesh.contains("(60 12 1)"), blockMesh)
        XCTAssertTrue(blockMesh.contains("frontAndBack { type empty; faces ((0 3 2 1) (4 5 6 7)); }"))
        XCTAssertTrue(blockMesh.contains("lowerWall { type wall;"))
        XCTAssertTrue(blockMesh.contains("upperWall { type wall;"))

        let u = try read("0/U")
        XCTAssertTrue(u.contains("upperWall { type fixedValue; value uniform (-7.5 0 0); }"), u)
        XCTAssertTrue(u.contains("lowerWall { type fixedValue; value uniform (-2.5 0 0); }"))
        XCTAssertTrue(u.contains("frontAndBack { type empty; }"))

        // Kinematic pressure: p/ρ with ρ from the ideal gas law.
        let p = try read("0/p")
        let head = String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), 50 / s.density)
        XCTAssertTrue(p.contains("inlet { type fixedValue; value uniform \(head); }"), p)
        XCTAssertTrue(p.contains("outlet { type fixedValue; value uniform 0; }"))
        XCTAssertTrue(p.contains("frontAndBack { type empty; }"))
        XCTAssertEqual(s.density, 100_080 / (287.058 * 293.15), accuracy: 1e-9)

        let transport = try read("constant/transportProperties")
        XCTAssertTrue(transport.contains(String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), s.kinematicViscosity)))
        let control = try read("system/controlDict")
        XCTAssertTrue(control.contains("application icoFoam;"))
        XCTAssertTrue(control.contains("endTime 0.05;"))
        // Courant ≤ 0.5 on the smallest cell edge for the largest speed.
        let dy = s.heightMillimetres * 0.001 / Double(s.cellsY)
        XCTAssertLessThanOrEqual(s.timeStep * s.maximumSpeed / dy, 0.5 + 1e-12)
    }

    // MARK: Project persistence of the case binding

    func testChannelCaseAndProfileAreRestoredAfterReopeningProject() throws {
        let model = makeModel()
        try model.createProject(named: "Channel", in: root)
        model.cfdSettings.caseKind = .channel
        model.cfdSettings.channel.apply(.combined)
        model.cfdSettings.channel.apply(.custom)
        model.cfdSettings.channel.lowerWallSpeed = -3
        model.cfdSettings.channel.cellsX = 8
        model.cfdSettings.channel.cellsY = 4
        model.createChannelCase()
        let casePath = model.cfdChannelCasePath
        XCTAssertFalse(casePath.isEmpty, model.cfdChannelStatus)
        let solved = try XCTUnwrap(model.cfdChannelCaseSettings)

        // Simulated result: exact analytical profile at t = endTime.
        let time = URL(fileURLWithPath: casePath).appendingPathComponent("0.05")
        try FileManager.default.createDirectory(at: time, withIntermediateDirectories: true)
        var vectors: [String] = []
        for j in 0..<4 { for _ in 0..<8 {
            vectors.append("(\(solved.velocity(yFraction: (Double(j) + 0.5) / 4)) 0 0)")
        } }
        try "internalField nonuniform List<vector> 32 (\n\(vectors.joined(separator: "\n"))\n);"
            .write(to: time.appendingPathComponent("U"), atomically: true, encoding: .utf8)

        // Edits after case creation must not change the evaluation of the stored case.
        model.cfdSettings.channel.apply(.custom)
        model.cfdSettings.channel.lowerWallSpeed = 7
        model.cfdSettings.channel.wallSpeed = 99
        try model.saveProject()

        let reopened = makeModel()
        try reopened.openProject(at: XCTUnwrap(model.projectBundleURL))
        XCTAssertEqual(reopened.cfdSettings.caseKind, .channel)
        XCTAssertEqual(reopened.cfdSettings.channel.wallSpeed, 99)
        XCTAssertEqual(reopened.cfdSettings.channel.lowerWallSpeed, 7)
        XCTAssertEqual(reopened.cfdChannelCasePath, casePath)
        XCTAssertTrue(reopened.cfdChannelUnavailablePath.isEmpty)
        XCTAssertEqual(reopened.cfdChannelCaseSettings, solved)
        XCTAssertEqual(reopened.cfdChannelCaseSettings?.lowerWallSpeed, -3)
        let profile = try XCTUnwrap(reopened.cfdChannelProfile)
        XCTAssertEqual(profile.points.count, 4)
        XCTAssertEqual(profile.maximumRelativeError, 0, accuracy: 1e-9)
        XCTAssertTrue(reopened.openFOAMCasePath.isEmpty, "Channel case must not bind as external-flow case")
        // Mesh / Run / Results use the restored path without a manual reconnect.
        XCTAssertFalse(reopened.cfdChannelCasePath.isEmpty)
        XCTAssertEqual(reopened.project.analysisCasePath(moduleID: WorkbenchModel.channelAnalysisModuleID), casePath)
    }

    func testMissingChannelCaseIsReportedNotBound() throws {
        let model = makeModel()
        try model.createProject(named: "Gone", in: root)
        let missing = root.appendingPathComponent("missing").path
        model.project.recordAnalysisCase(moduleID: WorkbenchModel.channelAnalysisModuleID, name: "x",
                                         caseDirectoryPath: missing)
        try model.saveProject()
        let reopened = makeModel()
        try reopened.openProject(at: XCTUnwrap(model.projectBundleURL))
        XCTAssertTrue(reopened.cfdChannelCasePath.isEmpty)
        XCTAssertEqual(reopened.cfdChannelUnavailablePath, missing)
        XCTAssertTrue(reopened.cfdChannelStatus.contains("Reconnect"), reopened.cfdChannelStatus)
        reopened.cfdSettings.caseKind = .channel
        XCTAssertTrue(reopened.cfdSetupIssues.contains { $0.severity == .warning && $0.message.contains("Reconnect") })
    }

    func testChannelCaseIsRestoredFromMountByFolderName() throws {
        let model = makeModel()
        try model.createProject(named: "Remap", in: root)
        model.cfdSettings.caseKind = .channel
        model.cfdSettings.channel.cellsX = 4
        model.cfdSettings.channel.cellsY = 4
        model.createChannelCase()
        let casePath = model.cfdChannelCasePath
        XCTAssertFalse(casePath.isEmpty, model.cfdChannelStatus)
        let caseURL = URL(fileURLWithPath: casePath)
        let stale = root.appendingPathComponent("stale-recorded-path").appendingPathComponent(caseURL.lastPathComponent).path
        model.project.recordAnalysisCase(moduleID: WorkbenchModel.channelAnalysisModuleID,
                                         name: caseURL.lastPathComponent,
                                         caseDirectoryPath: stale)
        try model.saveProject()

        let reopened = makeModel()
        try reopened.openProject(at: XCTUnwrap(model.projectBundleURL))
        XCTAssertEqual(reopened.cfdChannelCasePath, casePath)
        XCTAssertTrue(reopened.cfdChannelUnavailablePath.isEmpty)
        XCTAssertEqual(reopened.project.analysisCasePath(moduleID: WorkbenchModel.channelAnalysisModuleID), casePath)
    }

    func testReconnectClearsUnavailableChannelPath() throws {
        let model = makeModel()
        try model.createProject(named: "Reconnect", in: root)
        model.cfdSettings.caseKind = .channel
        model.cfdSettings.channel.cellsX = 4
        model.cfdSettings.channel.cellsY = 4
        model.createChannelCase()
        let casePath = model.cfdChannelCasePath
        model.cfdChannelCasePath = ""
        model.cfdChannelCaseSettings = nil
        model.cfdChannelUnavailablePath = root.appendingPathComponent("gone").path
        model.reconnectLatestChannelCase()
        XCTAssertEqual(URL(fileURLWithPath: model.cfdChannelCasePath).resolvingSymlinksInPath(),
                       URL(fileURLWithPath: casePath).resolvingSymlinksInPath())
        XCTAssertTrue(model.cfdChannelUnavailablePath.isEmpty)
        XCTAssertNotNil(model.cfdChannelCaseSettings)
    }
}
