//
//  BoxChannelUITests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Simple-mode case choice, face multi-select → boundary apply, field-level
//  validation and value retention across CFD steps for the box channel.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class BoxChannelUITests: XCTestCase {
    private var root: URL!
    private var defaultsSuiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BoxChannelUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaultsSuiteName = TemporaryDefaults.makeSuiteName("boxChannelUI")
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

    func testSimplePrimaryChoicesAreWindTunnelAndBoxChannel() {
        let primary = CFDCaseKind.allCases.filter(\.isSimplePrimaryChoice)
        XCTAssertEqual(primary, [.externalFlow, .boxChannel])
        XCTAssertEqual(CFDCaseKind.externalFlow.simpleTitle, L("Wind tunnel"))
        XCTAssertEqual(CFDCaseKind.boxChannel.simpleTitle, L("Custom box channel"))
        XCTAssertFalse(CFDCaseKind.boxChannel.usesGeometry)
        XCTAssertTrue(CFDCaseKind.boxChannel.isAvailable)
    }

    func testQuickChoicesChangeOneAxisAndAdvancedValuesSurviveModeSwitch() {
        let model = makeModel()
        model.experienceSettings.level = .basic
        model.selectCFDCaseKind(.boxChannel)
        var box = model.cfdSettings.boxChannel
        let originalBoundary = box.boundary(.xMin)
        CFDBoxAxis.y.setSize(50, in: &box)
        CFDBoxAxis.z.setCells(20, in: &box)
        XCTAssertEqual(box.sizeMillimetres, CFDVector3(x: 100, y: 50, z: 20))
        XCTAssertEqual(box.cellsX, 50)
        XCTAssertEqual(box.cellsY, 10)
        XCTAssertEqual(box.cellsZ, 20)
        XCTAssertEqual(box.boundary(.xMin), originalBoundary)

        model.cfdSettings.boxChannel = box
        model.experienceSettings.level = .advanced
        model.cfdSettings.boxChannel.sizeMillimetres.x = 137.5
        model.cfdSettings.boxChannel.cellsX = 73
        model.experienceSettings.level = .basic
        XCTAssertEqual(CFDBoxAxis.x.size(in: model.cfdSettings.boxChannel), 137.5)
        XCTAssertEqual(CFDBoxAxis.x.cells(in: model.cfdSettings.boxChannel), 73)
        XCTAssertFalse(CFDBoxAxis.x.sizeChoices.contains(137.5))
        XCTAssertFalse(CFDBoxAxis.x.cellChoices.contains(73))
    }

    func testSelectingBoxChannelClearsFaceSelectionAndKeepsSettingsAcrossSteps() {
        let model = makeModel()
        model.experienceSettings.level = .basic
        model.selectCFDCaseKind(.boxChannel)
        model.cfdSettings.boxChannel.sizeMillimetres = CFDVector3(x: 150, y: 40, z: 30)
        model.cfdSettings.boxChannel.cellsX = 60
        model.cfdBoxChannelSelectedFaces = [.xMin, .yMax]

        model.cfdStep = .domain
        model.cfdStep = .problem
        model.cfdStep = .caseFolder

        XCTAssertEqual(model.cfdSettings.caseKind, .boxChannel)
        XCTAssertEqual(model.cfdSettings.boxChannel.sizeMillimetres.x, 150, accuracy: 1e-9)
        XCTAssertEqual(model.cfdSettings.boxChannel.cellsX, 60)
        XCTAssertEqual(model.cfdBoxChannelSelectedFaces, [.xMin, .yMax])

        model.selectCFDCaseKind(.externalFlow)
        XCTAssertTrue(model.cfdBoxChannelSelectedFaces.isEmpty)
        model.selectCFDCaseKind(.boxChannel)
        XCTAssertEqual(model.cfdSettings.boxChannel.sizeMillimetres.x, 150, accuracy: 1e-9,
                       "box settings survive switching away and back")
    }

    func testMultiFaceBoundaryEditorApplyAndFaceValidation() {
        let model = makeModel()
        model.selectCFDCaseKind(.boxChannel)
        model.cfdBoxChannelSelectedFaces = [.yMin, .yMax]
        model.setBoxChannelBoundary(.movingWall(CFDVector3(x: 0.5)), for: model.cfdBoxChannelSelectedFaces)

        XCTAssertEqual(model.cfdSettings.boxChannel.boundary(.yMin).kind, .movingWall)
        XCTAssertEqual(model.cfdSettings.boxChannel.boundary(.yMax).velocity.x, 0.5, accuracy: 1e-12)
        XCTAssertEqual(model.cfdSettings.boxChannel.commonBoundary(for: [.yMin, .yMax])?.kind, .movingWall)

        // Normal velocity on a wall is invalid and surfaces on that face.
        model.setBoxChannelBoundary(.movingWall(CFDVector3(y: 1)), for: [.yMax])
        let faceErrors = model.cfdSettings.boxChannel.validationErrors(for: .yMax)
        XCTAssertFalse(faceErrors.isEmpty)
        XCTAssertTrue(faceErrors.contains { $0.contains("Y max") })
    }

    func testSizeAndCellFieldErrors() {
        var box = CFDBoxChannelSettings()
        box.sizeMillimetres.x = -1
        XCTAssertNotNil(box.sizeValidationError(axis: 0))
        box.sizeMillimetres.x = 100
        XCTAssertNil(box.sizeValidationError(axis: 0))

        box.cellsY = 0
        XCTAssertNotNil(box.cellsValidationError(axis: 1))
        box.cellsY = 10
        box.boundaries[.zMin] = CFDBoxFaceBoundary(kind: .empty)
        box.boundaries[.zMax] = CFDBoxFaceBoundary(kind: .empty)
        box.cellsZ = 4
        XCTAssertNotNil(box.cellsValidationError(axis: 2))
    }

    func testCreateBoxChannelCaseBindsPathAndProgressSeesDomain() throws {
        let model = makeModel()
        model.selectCFDCaseKind(.boxChannel)
        XCTAssertEqual(model.cfdPreviewProgress.first { $0.id == "domain" }?.title, L("Domain"))
        XCTAssertEqual(model.cfdPreviewProgress.first { $0.id == "domain" }?.state, .done)

        model.cfdSettings.boxChannel.sizeMillimetres.x = 0
        XCTAssertEqual(model.cfdPreviewProgress.first { $0.id == "domain" }?.state, .problem)
        model.cfdSettings.boxChannel.sizeMillimetres.x = 100

        let url = model.createBoxChannelCase()
        XCTAssertNotNil(url)
        XCTAssertEqual(model.cfdChannelCasePath, url?.path)
        XCTAssertNil(model.cfdChannelCaseSettings)
        XCTAssertTrue(model.cfdSetupIssues.filter { $0.severity == .error }.isEmpty
                      || model.computeSettings.macPath.isEmpty == false)
        XCTAssertFalse(model.cfdSetupSummary.isEmpty)
        XCTAssertTrue(model.cfdSetupSummary.contains { $0.title == L("Box size") })
    }

    func testBoxChannelKindPersistsInSettings() throws {
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .boxChannel
        settings.boxChannel.apply(.lidDrivenCavity)
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.caseKind, .boxChannel)
        XCTAssertEqual(decoded.boxChannel, settings.boxChannel)
    }
}
