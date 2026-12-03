import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMValidationTests: XCTestCase {
    func testMissingSupportsAndResultAreFailures() {
        var settings = FEMAnalysisSettings.standard
        settings.autoFixMinZ = false
        let checks = FEMValidation.checks(resultWarning: nil, mesh: nil, material: nil,
                                          settings: settings, summary: nil, pathologicalDisplacement: false)
        XCTAssertEqual(checks.first(where: { $0.id == "boundary" })?.state, .fail)
        XCTAssertEqual(checks.first(where: { $0.id == "result" })?.state, .fail)
        XCTAssertEqual(checks.first(where: { $0.id == "loadPath" })?.state, .fail)
    }
}
