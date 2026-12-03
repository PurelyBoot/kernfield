import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CouetteChannelCaseTests: XCTestCase {
    func testTwoDimensionalCaseAndPhysicalFields() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CouetteCase-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var settings = CouetteChannelSettings()
        settings.pressureDropPascal = 80
        let folder = try CouetteChannelCase.create(in: root, name: "Couette", settings: settings)
        func contents(_ path: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        }

        XCTAssertTrue(try contents("system/blockMeshDict").contains("(200 10 1)"))
        XCTAssertTrue(try contents("system/blockMeshDict").contains("frontAndBack { type empty;"))
        XCTAssertTrue(try contents("0/U").contains("frontAndBack { type empty; }"))
        XCTAssertTrue(try contents("0/p").contains("frontAndBack { type empty; }"))
        XCTAssertTrue(try contents("0/U").contains("value uniform (30 0 0)"))
        XCTAssertTrue(try contents("0/U").contains("pressureInletOutletVelocity"))
        XCTAssertTrue(try contents("0/p").contains("dimensions [0 2 -2 0 0 0 0]"))
        XCTAssertTrue(try contents("0/p").contains(String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), 80 / settings.density)))
        XCTAssertTrue(try contents("constant/transportProperties").contains(
            String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), settings.kinematicViscosity)))
        XCTAssertEqual(settings.velocity(yFraction: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(settings.velocity(yFraction: 1), 30, accuracy: 1e-12)
        XCTAssertGreaterThan(settings.velocity(yFraction: 0.5), 15)
        XCTAssertLessThan(settings.timeStep * settings.maximumSpeed /
                          (settings.heightMillimetres * 0.001 / Double(settings.cellsY)), 0.501)
    }

    func testInvalidCellCountsAreRejected() {
        var settings = CouetteChannelSettings()
        settings.cellsY = 1
        XCTAssertNotNil(settings.validationMessage)
        settings.cellsY = 10
        settings.inletPressurePascal = 50
        settings.pressureDropPascal = 80
        XCTAssertNotNil(settings.validationMessage)
    }
}
