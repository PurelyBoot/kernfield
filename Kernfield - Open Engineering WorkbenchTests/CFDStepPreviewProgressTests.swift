//
//  CFDStepPreviewProgressTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Progress row of the pinned CFD preview: states before/after case
//  creation and before/after meshing, for external flow and the channel.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class CFDStepPreviewProgressTests: XCTestCase {
    private var root: URL!
    private var defaultsSuiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewProgress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaultsSuiteName = TemporaryDefaults.makeSuiteName("previewProgress")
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

    private func states(_ model: WorkbenchModel) -> [String: CFDPreviewProgressState] {
        Dictionary(uniqueKeysWithValues: model.cfdPreviewProgress.map { ($0.id, $0.state) })
    }

    func testExternalCaseAndMeshStates() throws {
        let model = makeModel()
        model.cfdSettings.caseKind = .externalFlow
        XCTAssertEqual(model.cfdPreviewProgress.map(\.id), ["domain", "setup", "case", "mesh", "results"])
        XCTAssertEqual(model.cfdPreviewProgress.map(\.step), [.domain, .problem, .caseFolder, .mesh, .export])
        XCTAssertEqual(states(model)["case"], .pending)
        XCTAssertEqual(states(model)["mesh"], .pending)
        XCTAssertFalse(model.cfdExternalHasMesh)

        // Case created, not meshed yet.
        let caseURL = root.appendingPathComponent("ext-case", isDirectory: true)
        try FileManager.default.createDirectory(at: caseURL, withIntermediateDirectories: true)
        model.openFOAMCasePath = caseURL.path
        XCTAssertEqual(states(model)["case"], .done)
        XCTAssertEqual(states(model)["mesh"], .pending)
        XCTAssertFalse(model.cfdExternalHasMesh)

        // Meshed: checkMesh wrote its log.
        try "Mesh OK.".write(to: caseURL.appendingPathComponent("log.checkMesh"), atomically: true, encoding: .utf8)
        XCTAssertTrue(model.cfdExternalHasMesh)
        XCTAssertEqual(states(model)["mesh"], .done)
        XCTAssertEqual(states(model)["results"], .pending)
    }

    func testChannelCaseAndMeshStates() throws {
        let model = makeModel()
        model.cfdSettings.caseKind = .channel
        XCTAssertEqual(states(model)["domain"], .done, "default channel is valid")
        XCTAssertEqual(states(model)["case"], .pending)

        model.cfdSettings.channel.cellsY = 1
        XCTAssertEqual(states(model)["domain"], .problem)
        model.cfdSettings.channel.cellsY = 10

        model.createChannelCase()
        XCTAssertFalse(model.cfdChannelCasePath.isEmpty)
        XCTAssertEqual(states(model)["case"], .done)
        XCTAssertEqual(states(model)["mesh"], .pending)

        let polyMesh = URL(fileURLWithPath: model.cfdChannelCasePath).appendingPathComponent("constant/polyMesh")
        try FileManager.default.createDirectory(at: polyMesh, withIntermediateDirectories: true)
        try "".write(to: polyMesh.appendingPathComponent("owner"), atomically: true, encoding: .utf8)
        XCTAssertEqual(states(model)["mesh"], .done)
    }
}
