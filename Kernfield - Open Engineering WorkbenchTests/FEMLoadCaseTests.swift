import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMLoadCaseTests: XCTestCase {
    func testLoadCaseRestoresCompleteBoundaryConditionSnapshot() {
        let region = FEMFaceRegion(triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
                                   centroidX: 0, centroidY: 0, centroidZ: 0, area: 100)
        let load = FEMSurfaceLoad(name: "Brake", region: region, magnitude: 250)
        var settings = FEMAnalysisSettings.standard
        settings.gravityMagnitude = 0
        settings.autoFixMinZ = false
        settings.surfaceLoads = [load]
        let stored = settings.currentLoadCase(named: "Braking")
        settings.gravityMagnitude = 9.81
        settings.surfaceLoads = []
        settings.apply(stored)
        XCTAssertEqual(settings.activeLoadCaseID, stored.id)
        XCTAssertEqual(settings.gravityMagnitude, 0)
        XCTAssertFalse(settings.autoFixMinZ)
        XCTAssertEqual(settings.surfaceLoads, [load])
    }

    func testLegacySettingsDecodeWithoutLoadCases() throws {
        let legacy = """
        {"backend":"CalculiX","elementSizeMillimetres":2,"elementOrder":"1st order","gravityMagnitude":9.81,"autoFixMinZ":true}
        """
        let settings = try JSONDecoder().decode(FEMAnalysisSettings.self, from: Data(legacy.utf8))
        XCTAssertTrue(settings.loadCases.isEmpty)
        XCTAssertNil(settings.activeLoadCaseID)
    }
}
