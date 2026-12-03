import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FormulaStudentPointMassModelTests: XCTestCase {
    func testMotorLoadCollectiveImportKeepsFourMotorsSeparate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let header = "\"Time\",\"gearbox\",\"rpm\",\"torque\",\"percentage\",\"rpm_min\",\"rpm_max\",\"torque_min\",\"torque_max\",\"count\",\"total_valid_samples\"\n"
        let files = try ["fl", "fr", "rl", "rr"].map { motor -> URL in
            let url = directory.appendingPathComponent("\(motor).csv")
            let contents = header
                + "2026-09-28 22:01:22.097,\(motor),500,9,40,0,1000,8,10,40,100\n"
                + "2026-09-28 22:01:22.097,\(motor),500,11,60,0,1000,10,12,60,100\n"
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let collectives = try FormulaStudentMotorLoadCollectiveImporter.load(files: files)
        XCTAssertEqual(collectives.map(\.motor), ["fl", "fr", "rl", "rr"])
        XCTAssertTrue(collectives.allSatisfy { $0.totalValidSamples == 100 })
        XCTAssertEqual(collectives[0].observedPositiveTorqueQuantile(atRPM: 500), 11)
        var settings = FormulaStudentSettings()
        settings.motorLoadCollectives = collectives
        settings.torqueCurve = [.init(rpm: 0, torqueNm: 5), .init(rpm: 2_000, torqueNm: 5)]
        let result = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(result.notes.contains { $0.contains("FL:") && $0.contains("exceeds") })
    }

    func testWheelInertiaEquivalentMassAndAccelerationEffect() {
        var settings = FormulaStudentSettings()
        settings.massKg = 300
        settings.wheelDiameterInches = 18
        settings.frontWheelInertiaKgM2 = 0.25
        settings.rearWheelInertiaKgM2 = 0.35
        let radius = 18 * 0.0254 / 2
        let expected = 300 + 2 * (0.25 + 0.35) / (radius * radius)
        XCTAssertEqual(FormulaStudentPointMassModel.longitudinalEffectiveMass(settings), expected, accuracy: 1e-9)

        settings.event = .acceleration
        let withInertia = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.frontWheelInertiaKgM2 = 0
        settings.rearWheelInertiaKgM2 = 0
        let withoutInertia = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(withInertia.elapsedSeconds.isFinite)
        XCTAssertGreaterThan(withInertia.elapsedSeconds, withoutInertia.elapsedSeconds)
    }

    func testWheelInertiaDoesNotChangeSteadySkidpadLimit() {
        var settings = FormulaStudentSettings()
        settings.event = .skidpad
        let baseline = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.frontWheelInertiaKgM2 = 0.5
        settings.rearWheelInertiaKgM2 = 0.5
        let rotated = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertEqual(rotated.elapsedSeconds, baseline.elapsedSeconds, accuracy: 1e-9)
    }

    func testOldSettingsDecodeWheelInertiasAsZero() throws {
        let data = try JSONEncoder().encode(FormulaStudentSettings())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "frontWheelInertiaKgM2")
        object.removeValue(forKey: "rearWheelInertiaKgM2")
        let oldData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(FormulaStudentSettings.self, from: oldData)
        XCTAssertEqual(decoded.frontWheelInertiaKgM2, 0)
        XCTAssertEqual(decoded.rearWheelInertiaKgM2, 0)
    }

    func testAccelerationCanFinishAfterMotorTorqueDropsToZero() {
        var settings = FormulaStudentSettings()
        settings.gearRatio = 15
        settings.torqueCurve = [
            .init(rpm: 0, torqueNm: 24),
            .init(rpm: 5_000, torqueNm: 24),
            .init(rpm: 5_001, torqueNm: 0)
        ]

        let result = FormulaStudentPointMassModel.simulate(settings: settings)

        XCTAssertTrue(result.elapsedSeconds.isFinite)
        XCTAssertEqual(result.trace.last?.distanceMetres, 75)
        XCTAssertGreaterThan(result.peakSpeedMetresPerSecond, result.trace.last?.speedMetresPerSecond ?? 0)
        XCTAssertTrue(result.notes.contains { $0.contains("Coasting") })
    }

    func testHigherRatiosCanYieldDifferentFiniteAccelerationTimes() {
        var settings = FormulaStudentSettings()
        settings.massKg = 265
        settings.cdA = 2.06
        settings.clA = 7
        settings.wheelDiameterInches = 16
        settings.motorMaxRPM = 20_000
        settings.drivetrainEfficiency = 0.97
        settings.gearRatio = 12.5
        let first = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.gearRatio = 16
        let second = FormulaStudentPointMassModel.simulate(settings: settings)

        XCTAssertTrue(first.elapsedSeconds.isFinite)
        XCTAssertTrue(second.elapsedSeconds.isFinite)
        XCTAssertGreaterThan(second.elapsedSeconds, first.elapsedSeconds)
    }

    func testHandDrawnTrackHasPlanCoordinatesAndCones() {
        let layout = FormulaStudentTrackBuilder.layout(for: .sketchInspired)
        XCTAssertGreaterThan(layout.samples.count, 100)
        XCTAssertGreaterThan(layout.lengthMetres, 700)
        XCTAssertLessThan(layout.lengthMetres, 1_400)
        XCTAssertTrue(layout.samples.allSatisfy { $0.xMetres != nil && $0.yMetres != nil })
        XCTAssertGreaterThanOrEqual(layout.cones.count, 8)
        XCTAssertLessThanOrEqual(layout.cones.count, 15, "At most 5 cones × 3 slaloms")
        XCTAssertFalse(layout.straightRanges.isEmpty)
        XCTAssertFalse(
            FormulaStudentTrackBuilder.centrelineSelfIntersects(layout.samples),
            "Autocross centreline must not cross itself"
        )
        XCTAssertGreaterThanOrEqual(
            FormulaStudentTrackBuilder.minimumConeSpacing(layout.cones),
            9.5,
            "Slalom cones must stay ≥10 m apart (driveable)"
        )
        // Rounded lobe tops — almost nothing tighter than ~9 m after κ clamp.
        let tight = layout.samples.filter { abs($0.curvaturePerMetre) > 1 / 8.5 }.count
        XCTAssertLessThan(Double(tight) / Double(layout.samples.count), 0.12)
    }

    func testFSGDriveMapTrackLoadsAndSimulates() {
        let layout = FormulaStudentTrackBuilder.layout(for: .fsgDriveMap)
        XCTAssertGreaterThan(layout.samples.count, 100)
        XCTAssertGreaterThan(layout.lengthMetres, 700)
        XCTAssertLessThan(layout.lengthMetres, 1_500)
        XCTAssertTrue(layout.samples.allSatisfy { $0.xMetres != nil && $0.yMetres != nil })
        XCTAssertFalse(
            FormulaStudentTrackBuilder.centrelineSelfIntersects(layout.samples),
            "FSG Drive map centreline must not cross itself"
        )
        var settings = FormulaStudentSettings()
        settings.event = .autocross
        settings.builtInTrack = .fsgDriveMap
        settings.useCustomTrack = false
        let result = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(result.elapsedSeconds.isFinite)
        XCTAssertGreaterThan(result.peakSpeedMetresPerSecond, 5)
    }

    func testEnduranceProducesPerLapTimeHistory() {
        var settings = FormulaStudentSettings()
        settings.event = .endurance
        settings.useCustomTrack = false

        let result = FormulaStudentPointMassModel.simulate(settings: settings)

        XCTAssertEqual(result.lapTimesSeconds.count, 22)
        XCTAssertTrue(result.lapTimesSeconds.allSatisfy(\.isFinite))
        XCTAssertEqual(result.elapsedSeconds, result.lapTimesSeconds.reduce(0, +), accuracy: 1e-6)
        XCTAssertGreaterThan(result.lapTimesSeconds[0], 0)
    }

    func testEnduranceRegenImprovesBrakingComparedWithNoRegen() {
        var settings = FormulaStudentSettings()
        settings.event = .endurance
        settings.useCustomTrack = false
        settings.enduranceStartingSOCPercent = 70
        settings.mechanicalBrakeMaxDecelerationG = 0.45
        settings.enduranceMaxRegenPowerKW = 100
        let withRegen = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.enduranceMaxRegenPowerKW = 0
        let withoutRegen = FormulaStudentPointMassModel.simulate(settings: settings)

        XCTAssertTrue(withRegen.elapsedSeconds.isFinite)
        XCTAssertTrue(withoutRegen.elapsedSeconds.isFinite)
        XCTAssertLessThan(withRegen.lapTimesSeconds[0], withoutRegen.lapTimesSeconds[0])
    }

    func testEnduranceRegenRampsWithSOC() {
        var settings = FormulaStudentSettings()
        settings.enduranceMaxRegenPowerKW = 100
        XCTAssertEqual(settings.regenLimitAtSOC(100), 0, accuracy: 1e-9)
        XCTAssertEqual(settings.regenLimitAtSOC(95), 25, accuracy: 1e-9)
        XCTAssertEqual(settings.regenLimitAtSOC(90), 50, accuracy: 1e-9)
        XCTAssertEqual(settings.regenLimitAtSOC(80), 100, accuracy: 1e-9)
        XCTAssertEqual(settings.regenLimitAtSOC(70), 100, accuracy: 1e-9)
    }

    func testAutoXDefaultsToRegenOnlyWithoutChangingEnduranceBrakeSetup() {
        let settings = FormulaStudentSettings()
        XCTAssertFalse(settings.mechanicalBrakesAreEnabled(for: .autocross))
        XCTAssertTrue(settings.mechanicalBrakesAreEnabled(for: .endurance))
    }

    func testAutocrossLapTimeVariesWithGearRatio() {
        var settings = FormulaStudentSettings()
        settings.event = .autocross
        settings.useCustomTrack = false
        settings.massKg = 265
        settings.cdA = 1.4
        settings.clA = 4.5
        settings.wheelDiameterInches = 16
        settings.motorMaxRPM = 20_000
        settings.maxBatteryPowerKW = 80
        settings.drivetrainEfficiency = 0.95
        settings.tireFriction = 1.4
        settings.gearRatio = 10.0
        let lowI = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.gearRatio = 15.0
        let highI = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(lowI.elapsedSeconds.isFinite)
        XCTAssertTrue(highI.elapsedSeconds.isFinite)
        XCTAssertGreaterThan(abs(lowI.elapsedSeconds - highI.elapsedSeconds), 0.2)
        // Lower gear ratio → higher RPM-limited top speed on the straights.
        XCTAssertGreaterThan(lowI.peakSpeedMetresPerSecond, highI.peakSpeedMetresPerSecond + 0.5)
    }

    func testSkidpadPlanHasTwoCirclesAndBoxes() {
        let path = FormulaStudentPointMassModel.skidpadPlanPath()
        XCTAssertGreaterThan(path.count, 100)
        let xs = path.map(\.x)
        let ys = path.map(\.y)
        XCTAssertGreaterThan(xs.max() ?? 0, 8)
        XCTAssertLessThan(xs.min() ?? 0, -8)
        // Start south, stop north (sketch: Start box bottom, Stop box top).
        XCTAssertLessThan(ys.first ?? 0, -5)
        XCTAssertGreaterThan(ys.last ?? 0, 5)
        let boxes = FormulaStudentPointMassModel.skidpadBoxRectangles()
        XCTAssertLessThan(boxes.start.maxY, 0)
        XCTAssertGreaterThan(boxes.end.minY, 0)
        var settings = FormulaStudentSettings()
        settings.event = .skidpad
        let result = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(result.elapsedSeconds.isFinite)
        XCTAssertTrue(result.notes.contains { $0.lowercased().contains("right") && $0.lowercased().contains("left") })
    }

    func testAutocrossStandingStartRaisesLowGearTimes() {
        var settings = FormulaStudentSettings()
        settings.event = .autocross
        settings.useCustomTrack = false
        settings.massKg = 280
        settings.cdA = 1.5
        settings.clA = 3.0
        settings.wheelDiameterInches = 16
        settings.motorMaxRPM = 20_000
        settings.maxBatteryPowerKW = 80
        settings.drivetrainEfficiency = 0.95
        settings.tireFriction = 1.5
        settings.drive = .rearWheelDrive
        // RWD + moderate per-motor torque: low i is launch-limited, high i RPM-limited.
        settings.torqueCurve = [
            .init(rpm: 0, torqueNm: 21), .init(rpm: 5_000, torqueNm: 21),
            .init(rpm: 10_000, torqueNm: 16), .init(rpm: 15_000, torqueNm: 10),
            .init(rpm: 20_000, torqueNm: 0)
        ]
        var times: [Double: Double] = [:]
        for i in [9.0, 11.0, 13.0, 15.0] {
            settings.gearRatio = i
            times[i] = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
        }
        let low = times[9.0]!, mid = times[11.0]!, high = times[15.0]!
        XCTAssertGreaterThan(
            low, mid + 0.03,
            "Low i should be slower (torque-starved launch); got \(times)"
        )
        XCTAssertGreaterThan(
            high, mid + 0.03,
            "High i should be slower (RPM cap); got \(times)"
        )
    }

    func testAccelOpenLoopControlsOffHurtsHighGearMore() {
        var settings = FormulaStudentSettings()
        settings.event = .acceleration
        settings.massKg = 265
        settings.cdA = 1.4
        settings.clA = 4.5
        settings.wheelDiameterInches = 16
        settings.motorMaxRPM = 20_000
        settings.maxBatteryPowerKW = 80
        settings.drivetrainEfficiency = 0.95
        settings.tireFriction = 1.35
        settings.drive = .allWheelDrive
        settings.allowedDriveSlipPercent = 12
        settings.peakDriveSlipPercent = 12
        settings.torqueCurve = [
            .init(rpm: 0, torqueNm: 22), .init(rpm: 8_000, torqueNm: 22),
            .init(rpm: 14_000, torqueNm: 14), .init(rpm: 20_000, torqueNm: 0)
        ]
        settings.gearRatio = 15
        settings.vcuControlsEnabled = true
        let withVCU = FormulaStudentPointMassModel.simulate(settings: settings)
        settings.vcuControlsEnabled = false
        let openLoop = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertTrue(withVCU.elapsedSeconds.isFinite)
        XCTAssertTrue(openLoop.elapsedSeconds.isFinite)
        // Open-loop wheelspin at high i should not beat a clipped TC launch.
        XCTAssertGreaterThan(openLoop.elapsedSeconds, withVCU.elapsedSeconds - 0.01)
        XCTAssertTrue(openLoop.notes.contains { $0.contains("VCU controls: OFF") || $0.lowercased().contains("open-loop") })
    }

    func testAccelGearRatioSweepIsNotFlat() {
        var settings = FormulaStudentSettings()
        settings.event = .acceleration
        settings.massKg = 265
        settings.cdA = 1.4
        settings.clA = 4.5
        settings.wheelDiameterInches = 16
        settings.motorMaxRPM = 20_000
        settings.maxBatteryPowerKW = 80
        settings.drivetrainEfficiency = 0.95
        settings.tireFriction = 1.4
        settings.drive = .allWheelDrive
        settings.allowedDriveSlipPercent = 12
        settings.peakDriveSlipPercent = 12
        settings.torqueCurve = [
            .init(rpm: 0, torqueNm: 21), .init(rpm: 8_000, torqueNm: 21),
            .init(rpm: 14_000, torqueNm: 14), .init(rpm: 20_000, torqueNm: 0)
        ]
        var times: [Double] = []
        for i in [8.0, 11.0, 14.0, 17.0] {
            settings.gearRatio = i
            let result = FormulaStudentPointMassModel.simulate(settings: settings)
            XCTAssertTrue(result.elapsedSeconds.isFinite)
            times.append(result.elapsedSeconds)
            XCTAssertTrue(result.notes.contains { $0.contains("0–20 m") })
        }
        let spread = (times.max() ?? 0) - (times.min() ?? 0)
        XCTAssertGreaterThan(spread, 0.05, "Accel times should vary with gear (launch slip + RPM); got \(times)")
    }

    func testAccelSlipRatioSweepIsNotConstant() {
        var settings = FormulaStudentSettings()
        settings.event = .acceleration
        settings.ratioSweepStart = 2.5
        settings.ratioSweepEnd = 10
        settings.ratioSweepSamples = 7
        settings.slipSweepStartPercent = 2
        settings.slipSweepEndPercent = 20
        settings.slipSweepSamples = 5
        let points = FormulaStudentPointMassModel.optimizeSlipAndRatio(settings: settings)
        let times = points.map(\.elapsedSeconds).filter(\.isFinite)
        XCTAssertGreaterThan(times.count, 10)
        let spread = (times.max() ?? 0) - (times.min() ?? 0)
        XCTAssertGreaterThan(spread, 0.01, "Accel slip×ratio sweep should vary with gear/slip after AWD grip fix")
    }

    func testVCUTractionCurvePeaksNearTarget() {
        let atPeak = FormulaStudentVCUControls.tractionControlGripFactor(allowedSlipPercent: 12, peakSlipPercent: 12)
        let below = FormulaStudentVCUControls.tractionControlGripFactor(allowedSlipPercent: 4, peakSlipPercent: 12)
        let above = FormulaStudentVCUControls.tractionControlGripFactor(allowedSlipPercent: 20, peakSlipPercent: 12)
        XCTAssertEqual(atPeak, 1, accuracy: 1e-9)
        XCTAssertLessThan(below, atPeak)
        XCTAssertLessThan(above, atPeak)
    }

    func testAllowedDriveSlipOptimizationFindsFiniteMinimum() {
        var settings = FormulaStudentSettings()
        settings.event = .acceleration
        settings.vcuControlsEnabled = true
        settings.optimizationParameter = .allowedDriveSlipPercent
        settings.optimizationStart = 4
        settings.optimizationEnd = 20
        settings.optimizationSamples = 9
        let points = FormulaStudentPointMassModel.optimize(settings: settings)
        XCTAssertEqual(points.count, 9)
        let best = points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
            .min(by: { $0.elapsedSeconds < $1.elapsedSeconds })
        XCTAssertNotNil(best)
        XCTAssertGreaterThan(best?.parameterValue ?? 0, 0)
    }

    func testMultiEventOptimizationReturnsAllFourEvents() {
        var settings = FormulaStudentSettings()
        settings.optimizationParameter = .gearRatio
        settings.optimizationStart = 8
        settings.optimizationEnd = 14
        settings.optimizationSamples = 5
        let multi = FormulaStudentPointMassModel.optimizeAllEvents(settings: settings)
        XCTAssertEqual(multi.parameter, .gearRatio)
        XCTAssertEqual(multi.sweeps.count, FormulaStudentEvent.allCases.count)
        XCTAssertEqual(Set(multi.sweeps.map(\.event)), Set(FormulaStudentEvent.allCases))
        for sweep in multi.sweeps {
            XCTAssertEqual(sweep.points.count, 5)
            XCTAssertNotNil(sweep.best, "Expected a feasible optimum for \(sweep.event)")
        }
    }

    func testSettingAllowedSlipKeepsTirePeakIndependent() {
        var settings = FormulaStudentSettings()
        settings.allowedDriveSlipPercent = 8
        settings.peakDriveSlipPercent = 8
        let raised = settings.setting(.allowedDriveSlipPercent, to: 15)
        XCTAssertEqual(raised.allowedDriveSlipPercent, 15, accuracy: 1e-9)
        XCTAssertEqual(raised.peakDriveSlipPercent, 8, accuracy: 1e-9)
    }

    func testZeroSlipTargetCannotCreateLongitudinalGrip() {
        XCTAssertEqual(FormulaStudentVCUControls.tractionControlGripFactor(allowedSlipPercent: 0, peakSlipPercent: 12), 0)
        XCTAssertEqual(FormulaStudentVCUControls.risingBranchSlipPercent(forceNewtons: 0, peakGripNewtons: 1_000, peakSlipPercent: 12), 0)
        XCTAssertEqual(FormulaStudentVCUControls.risingBranchSlipPercent(forceNewtons: 1_000, peakGripNewtons: 1_000, peakSlipPercent: 12), 12)
    }

    func testEstimatedSlipIsBelowTargetWhenPowerLimitsAcceleration() {
        var settings = FormulaStudentSettings()
        settings.maxBatteryPowerKW = 4
        settings.allowedDriveSlipPercent = 20
        settings.peakDriveSlipPercent = 12
        let result = FormulaStudentPointMassModel.simulate(settings: settings)
        let moving = result.trace.filter { $0.speedMetresPerSecond > 3 && $0.accelerationMetresPerSecondSquared > 0 }
        XCTAssertFalse(moving.isEmpty)
        XCTAssertTrue(moving.contains { $0.estimatedDriveSlipPercent < settings.allowedDriveSlipPercent })
        XCTAssertTrue(moving.allSatisfy { $0.estimatedDriveSlipPercent >= 0 && $0.estimatedDriveSlipPercent <= settings.allowedDriveSlipPercent })
    }
}
