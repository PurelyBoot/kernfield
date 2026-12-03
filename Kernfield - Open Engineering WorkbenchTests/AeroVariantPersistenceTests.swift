import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class AeroVariantPersistenceTests: XCTestCase {
    func testStudySurvivesProjectSwitch() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let model = WorkbenchModel()
        try model.createProject(named: "Aero A", in: parent)
        let firstURL = try XCTUnwrap(model.projectBundleURL)
        let edit = AeroMaterialEdit(name: "Fin", kind: .add,
            shape: .box(sizeMm: AeroVec3(x: 10, y: 5, z: 3)),
            centerMm: AeroVec3(x: 4, y: 2, z: 1))
        let study = AeroVariantStudy(name: "Wing study", baseGeometryFingerprint: "abc",
            baseBounds: AeroBox(min: AeroVec3(x: 0, y: 0, z: 0),
                                max: AeroVec3(x: 100, y: 50, z: 10)),
            baseVolumeMm3: 50_000, densityKgM3: 2_700,
            variants: [AeroDesignVariant(name: "With fin", edits: [edit])])
        model.aeroVariantStudy = study
        try model.saveProject()

        try model.createProject(named: "Aero B", in: parent)
        XCTAssertNil(model.aeroVariantStudy)
        try model.openProject(at: firstURL)
        XCTAssertEqual(model.aeroVariantStudy, study)
    }
}
