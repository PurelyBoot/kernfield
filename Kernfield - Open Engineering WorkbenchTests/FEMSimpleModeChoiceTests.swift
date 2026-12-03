import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Basic-mode choice buttons: presets map onto the regular FEM settings and
/// never touch advanced values that are only edited in advanced mode.
final class FEMSimpleModeChoiceTests: XCTestCase {
    private let box = STLBoundingBox(minX: 0, maxX: 120, minY: 0, maxY: 60, minZ: 0, maxZ: 30)

    func testOnlyBasicLevelUsesSimpleChoices() {
        XCTAssertTrue(WorkbenchExperienceLevel.basic.usesSimpleChoices)
        XCTAssertFalse(WorkbenchExperienceLevel.advanced.usesSimpleChoices)
        XCTAssertFalse(WorkbenchExperienceLevel.expert.usesSimpleChoices)
    }

    func testMeshFinenessScalesWithPartAndGetsFiner() {
        let sizes = FEMMeshFineness.allCases.map { $0.elementSizeMillimetres(for: box) }
        XCTAssertEqual(sizes, [8, 4, 2])
        XCTAssertEqual(sizes, sizes.sorted(by: >))
    }

    func testMeshFinenessKeepsTwoElementsThroughThinnestSideAndMinimumCell() {
        let plate = STLBoundingBox(minX: 0, maxX: 200, minY: 0, maxY: 100, minZ: 0, maxZ: 4)
        XCTAssertEqual(FEMMeshFineness.coarse.elementSizeMillimetres(for: plate), 2)
        let tiny = STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0.1)
        XCTAssertEqual(FEMMeshFineness.fine.elementSizeMillimetres(for: tiny), STLMeshPrep.minCellMillimetres)
    }

    func testMeshFinenessFallsBackWithoutGeometryAndRecognisesCustomSizes() {
        XCTAssertEqual(FEMMeshFineness.medium.elementSizeMillimetres(for: nil), 2)
        XCTAssertEqual(FEMMeshFineness.matching(elementSizeMillimetres: 2, box: nil), .medium)
        XCTAssertEqual(FEMMeshFineness.matching(elementSizeMillimetres: 8, box: box), .coarse)
        XCTAssertNil(FEMMeshFineness.matching(elementSizeMillimetres: 3.3, box: box))
    }

    func testGravityChoiceKeepsCustomMagnitude() {
        XCTAssertEqual(FEMGravityChoice.matching(gravityMagnitude: 9.81), .withSelfWeight)
        XCTAssertEqual(FEMGravityChoice.matching(gravityMagnitude: 0), .withoutSelfWeight)
        XCTAssertEqual(FEMGravityChoice.withSelfWeight.apply(to: 29.43), 29.43)
        XCTAssertEqual(FEMGravityChoice.withSelfWeight.apply(to: 0), 9.81)
        XCTAssertEqual(FEMGravityChoice.withoutSelfWeight.apply(to: 29.43), 0)
    }

    func testSimpleMaterialsExistInCatalogAndMatchBack() {
        for choice in FEMSimpleMaterialChoice.allCases {
            XCTAssertNotNil(MaterialCatalog.material(catalogID: choice.catalogID), choice.rawValue)
            XCTAssertEqual(FEMSimpleMaterialChoice.matching(catalogID: choice.catalogID), choice)
        }
        XCTAssertNil(FEMSimpleMaterialChoice.matching(catalogID: "metal.aluminium.7075-t6"))
        XCTAssertNil(FEMSimpleMaterialChoice.matching(catalogID: nil))
    }

    func testAnalysisChoicesLockUnimplementedKinds() {
        let choices = FEMAnalysisKind.simpleChoices
        XCTAssertEqual(choices.map(\.value), FEMAnalysisKind.allCases)
        XCTAssertEqual(choices.filter(\.isAvailable).map(\.value), [.staticLinear, .modal])
        XCTAssertFalse(choices.contains { $0.title.isEmpty || $0.detail.isEmpty })
    }

    func testApplyingPresetsKeepsAdvancedSettingsThroughSaveAndLoad() throws {
        var settings = FEMAnalysisSettings.standard
        settings.solverThreads = 6
        settings.modalModeCount = 12
        settings.parameterStudies = [FEMParameterStudy(name: "S", parameter: .loadScale, start: 0.5, end: 1.5, sampleCount: 5)]
        settings.elementSizeMillimetres = FEMMeshFineness.fine.elementSizeMillimetres(for: box)
        settings.gravityMagnitude = FEMGravityChoice.withoutSelfWeight.apply(to: settings.gravityMagnitude)
        settings.analysisKind = .modal

        let decoded = try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.solverThreads, 6)
        XCTAssertEqual(decoded.modalModeCount, 12)
        XCTAssertEqual(decoded.parameterStudies, settings.parameterStudies)
        XCTAssertEqual(decoded.elementSizeMillimetres, 2)
        XCTAssertEqual(decoded.gravityMagnitude, 0)
        XCTAssertEqual(decoded.analysisKind, .modal)
    }
}
