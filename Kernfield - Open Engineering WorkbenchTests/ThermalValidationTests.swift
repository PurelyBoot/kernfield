import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ThermalValidationTests: XCTestCase {
    func testFloatingNetworkFailsValidation() {
        let body = ThermalBody(ambientConductanceWK: 0)
        let settings = ThermalAnalysisSettings(mode: .steadyLumped, ambientCelsius: 20, bodies: [body], couplings: [], durationSeconds: 1, timeStepSeconds: 1)
        XCTAssertEqual(ThermalValidation.checks(settings).first(where: { $0.id == "anchoring" })?.state, .fail)
    }
}
