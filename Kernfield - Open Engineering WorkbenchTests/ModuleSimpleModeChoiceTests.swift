import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Basic-mode choice buttons for shared case-workflow modules (not FEM/CFD).
final class ModuleSimpleModeChoiceTests: XCTestCase {
    func testThermalModesLockConjugateAndAmbientPresetsMatch() {
        let choices = ThermalAnalysisMode.simpleChoices
        XCTAssertEqual(choices.map(\.value), ThermalAnalysisMode.allCases)
        XCTAssertFalse(choices.contains { $0.value == .conjugateCFD && $0.isAvailable })
        XCTAssertEqual(ThermalAmbientChoice.matching(celsius: 20), .room)
        XCTAssertNil(ThermalAmbientChoice.matching(celsius: 22.5))
        XCTAssertEqual(ThermalAmbientChoice.warm.celsius, 35)
    }

    func testTopologyRemovalPresetsWriteRegularSettingsAndMatchBack() {
        var settings = TopologyOptimizationSettings.standard
        TopologyRemovalChoice.bold.apply(to: &settings)
        XCTAssertEqual(settings.safetyFactor, 1.2, accuracy: 0.001)
        XCTAssertEqual(settings.underutilizedThreshold, 0.40, accuracy: 0.001)
        XCTAssertEqual(TopologyRemovalChoice.matching(settings: settings), .bold)

        settings.safetyFactor = 1.7
        XCTAssertNil(TopologyRemovalChoice.matching(settings: settings))
        XCTAssertEqual(TopologyGeometryStyle.simpleChoices.count, TopologyGeometryStyle.allCases.count)
    }

    func testRocketAndGearPresetsKeepSavedValues() throws {
        var rocket = RocketEngineSettings.standard
        rocket.cycle = .fullFlowStaged
        rocket.propellant = .lo2Lh2
        rocket.solveTarget = .pcFromThrust
        rocket.nozzleContourKind = .conical
        rocket.mixtureRatio = 5.1
        let decodedRocket = try JSONDecoder().decode(RocketEngineSettings.self, from: JSONEncoder().encode(rocket))
        XCTAssertEqual(decodedRocket.cycle, .fullFlowStaged)
        XCTAssertEqual(decodedRocket.mixtureRatio, 5.1, accuracy: 0.001)
        XCTAssertEqual(RocketCycleType.simpleChoices.count, RocketCycleType.allCases.count)
        XCTAssertEqual(RocketPropellantPair.simpleChoices.count, RocketPropellantPair.allCases.count)

        var gears = GearSizingSettings.standard
        gears.kind = .cylindrical
        gears.normalModuleMM = GearModuleChoice.coarse.millimetres
        gears.pressureAngleDegrees = 25
        let decodedGears = try JSONDecoder().decode(GearSizingSettings.self, from: JSONEncoder().encode(gears))
        XCTAssertEqual(decodedGears.kind, .cylindrical)
        XCTAssertEqual(decodedGears.normalModuleMM, 2.5, accuracy: 0.001)
        XCTAssertEqual(decodedGears.pressureAngleDegrees, 25, accuracy: 0.001)
        XCTAssertEqual(GearModuleChoice.matching(moduleMM: 1.5), .medium)
        XCTAssertNil(GearModuleChoice.matching(moduleMM: 1.25))
    }

    func testFormulaStudentAndOptimizationChoicesAreComplete() {
        XCTAssertEqual(FormulaStudentEvent.simpleChoices.map(\.value), FormulaStudentEvent.allCases)
        XCTAssertEqual(FormulaStudentDrive.simpleChoices.map(\.value), FormulaStudentDrive.allCases)
        XCTAssertEqual(OptimizationMetric.simpleChoices.map(\.value), OptimizationMetric.allCases)
        XCTAssertTrue(OptimizationSamplingChoice.matching(useLatinHypercube: true).usesLatinHypercube)
        XCTAssertFalse(OptimizationSamplingChoice.matching(useLatinHypercube: false).usesLatinHypercube)
        XCTAssertFalse(OptimizationMetric.simpleChoices.contains { $0.title.isEmpty || $0.detail.isEmpty })
        XCTAssertEqual(ManufacturingProcess.simpleChoices.count, ManufacturingProcess.allCases.count)
    }

    func testThermalSettingsSurviveModeAndAmbientPreset() throws {
        var settings = ThermalAnalysisSettings.standard
        settings.mode = .steadyField
        settings.ambientCelsius = ThermalAmbientChoice.cold.celsius
        settings.durationSeconds = 900
        let decoded = try JSONDecoder().decode(ThermalAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.mode, .steadyField)
        XCTAssertEqual(decoded.ambientCelsius, 0, accuracy: 0.001)
        XCTAssertEqual(decoded.durationSeconds, 900, accuracy: 0.001)
    }
}
