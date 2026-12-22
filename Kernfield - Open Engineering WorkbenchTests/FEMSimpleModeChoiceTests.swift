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

    func testMeshFinenessFollowsThinnestSideAndGetsFiner() {
        let sizes = FEMMeshFineness.allCases.map { $0.elementSizeMillimetres(for: box) }
        // 30 mm thinnest side: 8, 16 and 40 elements across.
        XCTAssertEqual(sizes, [3.75, 1.9, 0.75])
        XCTAssertEqual(sizes, sizes.sorted(by: >))
    }

    /// A long slender shaft must not be meshed by its length: Ø20 × 149 mm
    /// used to get 2.5 mm even on "fine" (about 1 500 voxels).
    func testSlenderShaftGetsFineElementsAcrossItsDiameter() {
        let shaft = STLBoundingBox(minX: -10, maxX: 10, minY: -10, maxY: 10, minZ: -122.5, maxZ: 26.7)
        let sizes = FEMMeshFineness.allCases.map { $0.elementSizeMillimetres(for: shaft) }
        XCTAssertEqual(sizes[0], 2.5, accuracy: 1e-9)
        XCTAssertEqual(sizes[1], 1.25, accuracy: 1e-9)
        XCTAssertEqual(sizes[2], 0.5, accuracy: 1e-9)
        let fine = try! XCTUnwrap(FEMElementEstimate.estimate(boundingBox: shaft, elementSizeMillimetres: sizes[2]))
        XCTAssertFalse(fine.isCapped)
        XCTAssertGreaterThan(fine.elements, 100_000)
    }

    func testMeshFinenessBudgetBoundsFlatPlatesAndMinimumCell() {
        let plate = STLBoundingBox(minX: 0, maxX: 200, minY: 0, maxY: 100, minZ: 0, maxZ: 4)
        // 4 mm / 8 = 0.5 mm would give ~220 000 elements; the coarse budget wins.
        XCTAssertEqual(FEMMeshFineness.coarse.elementSizeMillimetres(for: plate), 0.89)
        let tiny = STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 0.1)
        XCTAssertEqual(FEMMeshFineness.fine.elementSizeMillimetres(for: tiny), STLMeshPrep.minCellMillimetres)
    }

    func testMeshFinenessFallsBackWithoutGeometryAndRecognisesCustomSizes() {
        XCTAssertEqual(FEMMeshFineness.medium.elementSizeMillimetres(for: nil), 2)
        XCTAssertEqual(FEMMeshFineness.matching(elementSizeMillimetres: 2, box: nil), .medium)
        XCTAssertEqual(FEMMeshFineness.matching(elementSizeMillimetres: 3.75, box: box), .coarse)
        XCTAssertNil(FEMMeshFineness.matching(elementSizeMillimetres: 3.3, box: box))
    }

    /// 0.25 mm on a 149 mm shaft needs ~600 cells along the axis; the old
    /// 360-per-axis cap silently made it 0.5 mm.
    func testFEMVoxelGridHonoursQuarterMillimetreOnSlenderShaft() {
        let shaft = STLBoundingBox(minX: -10, maxX: 10, minY: -10, maxY: 10, minZ: -122.5, maxZ: 26.7)
        let effective = STLMeshPrep.effectiveCellMillimetres(
            boundingBox: shaft, requestedMillimetres: 0.25,
            maxCellsPerAxis: STLMeshPrep.femMaxCellsPerAxis, maxGridCells: STLMeshPrep.femMaxGridCells)
        XCTAssertEqual(effective, 0.25, accuracy: 0.005)
        // A large part is still bounded by the total grid budget.
        let car = STLBoundingBox(minX: 0, maxX: 4000, minY: 0, maxY: 1800, minZ: 0, maxZ: 1400)
        let layout = STLMeshPrep.gridLayout(boundingBox: car, requestedMillimetres: 1,
                                            maxCellsPerAxis: STLMeshPrep.femMaxCellsPerAxis,
                                            maxGridCells: STLMeshPrep.femMaxGridCells)
        let total = Double(layout.counts.x) * Double(layout.counts.y) * Double(layout.counts.z)
        XCTAssertLessThanOrEqual(total, Double(STLMeshPrep.femMaxGridCells) * 1.02)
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
        XCTAssertEqual(choices.filter(\.isAvailable).map(\.value), [.staticLinear, .modal, .buckling])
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
        XCTAssertEqual(decoded.elementSizeMillimetres, 0.75, accuracy: 1e-9)
        XCTAssertEqual(decoded.gravityMagnitude, 0)
        XCTAssertEqual(decoded.analysisKind, .modal)
    }
}
