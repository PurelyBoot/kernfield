import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class ProjectSessionTests: XCTestCase {
    func testModuleSettingsSurviveSaveOpenAndProjectSwitchResetsResults() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let model = WorkbenchModel()
        try model.createProject(named: "Session A", in: parent)
        let firstURL = try XCTUnwrap(model.projectBundleURL)
        model.cfdSettings.inletVelocity = 73
        model.femSettings.elementSizeMillimetres = 1.25
        model.topoSettings.maxIterations = 9
        model.thermalSettings.bodies[0].heatInputWatts = 123
        model.rocketSettings.expansionRatio = 17
        try model.saveProject()
        model.runThermalNetwork()
        XCTAssertNotNil(model.thermalResult)
        model.topoDensityField = [1, 0]
        try model.createProject(named: "Session B", in: parent)
        XCTAssertNil(model.thermalResult)
        XCTAssertNil(model.topoDensityField)
        XCTAssertEqual(model.cfdSettings, .standard)
        XCTAssertEqual(model.thermalSettings, .standard)
        XCTAssertEqual(model.rocketSettings, .standard)
        try model.openProject(at: firstURL)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 73)
        XCTAssertEqual(model.femSettings.elementSizeMillimetres, 1.25)
        XCTAssertEqual(model.topoSettings.maxIterations, 9)
        XCTAssertEqual(model.thermalSettings.bodies[0].heatInputWatts, 123)
        XCTAssertEqual(model.rocketSettings.expansionRatio, 17)
        XCTAssertNil(model.thermalResult)
    }

    func testCannotSwitchProjectWhileComputationIsActive() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let model = WorkbenchModel()
        let initialID = model.project.id
        model.isComputeBusy = true
        XCTAssertThrowsError(try model.createProject(named: "Busy", in: parent))
        XCTAssertEqual(model.project.id, initialID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
    }

    func testInvalidModuleVersionDoesNotReplaceCurrentProject() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = ProjectStore()
        var other = try store.createNew(named: "Future", at: parent)
        var configuration = try ProjectModuleConfiguration(ThermalAnalysisSettings.standard)
        configuration.version = 999
        other.project.moduleConfigurations["thermal.lumped"] = configuration
        try store.save(other.project, to: other.bundleURL)
        let model = WorkbenchModel()
        let originalID = model.project.id
        XCTAssertThrowsError(try model.openProject(at: other.bundleURL))
        XCTAssertEqual(model.project.id, originalID)
    }

    func testThermalFailureClearsPreviousResult() {
        let model = WorkbenchModel()
        model.runThermalNetwork()
        XCTAssertNotNil(model.thermalResult)
        model.thermalSettings.mode = .conjugateCFD
        model.runThermalNetwork()
        XCTAssertNil(model.thermalResult)
        XCTAssertTrue(model.thermalStatusText.contains("not implemented"))
    }
}
