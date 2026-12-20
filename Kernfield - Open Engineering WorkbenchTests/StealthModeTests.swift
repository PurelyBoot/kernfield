//
//  StealthModeTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class StealthScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// 2026-12-19 is a Saturday, 2026-12-21 a Monday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testWeekendNightsDefaultCoversSaturdayAndSundayOneToEight() {
        let schedule = StealthSchedule.weekendNights
        XCTAssertFalse(schedule.isActive(at: date(19, 0, 59), calendar: calendar))
        XCTAssertTrue(schedule.isActive(at: date(19, 1), calendar: calendar))
        XCTAssertTrue(schedule.isActive(at: date(19, 7, 59), calendar: calendar))
        XCTAssertFalse(schedule.isActive(at: date(19, 8), calendar: calendar), "End is exclusive")
        XCTAssertTrue(schedule.isActive(at: date(20, 3), calendar: calendar), "Sunday")
        XCTAssertFalse(schedule.isActive(at: date(21, 3), calendar: calendar), "Monday is off")
        XCTAssertFalse(schedule.isActive(at: date(19, 12), calendar: calendar))
    }

    func testWindowAcrossMidnightBelongsToItsStartDay() {
        var schedule = StealthSchedule(days: Array(repeating: StealthDayWindow(isEnabled: false, startMinute: 0, endMinute: 0), count: 7))
        // Friday 22:00 → Saturday 06:00 (Friday index 5).
        schedule[weekdayIndex: 5] = StealthDayWindow(isEnabled: true, startMinute: 22 * 60, endMinute: 6 * 60)
        XCTAssertTrue(schedule.isActive(at: date(18, 23), calendar: calendar), "Friday night")
        XCTAssertTrue(schedule.isActive(at: date(19, 5, 30), calendar: calendar), "Saturday morning continues Friday's window")
        XCTAssertFalse(schedule.isActive(at: date(19, 6), calendar: calendar))
        XCTAssertFalse(schedule.isActive(at: date(19, 23), calendar: calendar), "Saturday has its own (disabled) window")
        XCTAssertFalse(schedule.isActive(at: date(18, 21, 59), calendar: calendar))
    }

    func testEqualStartAndEndCoversWholeDay() {
        var schedule = StealthSchedule(days: Array(repeating: StealthDayWindow(isEnabled: false, startMinute: 0, endMinute: 0), count: 7))
        schedule[weekdayIndex: 1] = StealthDayWindow(isEnabled: true, startMinute: 0, endMinute: 0)
        XCTAssertTrue(schedule.isActive(at: date(21, 0), calendar: calendar))
        XCTAssertTrue(schedule.isActive(at: date(21, 23, 59), calendar: calendar))
        XCTAssertFalse(schedule.isActive(at: date(22, 0), calendar: calendar))
    }

    func testScheduleSurvivesCodingAndPadsMissingDays() throws {
        let data = try JSONEncoder().encode(StealthSchedule.weekendNights)
        XCTAssertEqual(try JSONDecoder().decode(StealthSchedule.self, from: data), .weekendNights)
        let short = StealthSchedule(days: [StealthDayWindow(isEnabled: true, startMinute: 1500, endMinute: -60)])
        XCTAssertEqual(short[weekdayIndex: 0].startMinute, 60)
        XCTAssertEqual(short[weekdayIndex: 0].endMinute, 23 * 60)
        XCTAssertFalse(short[weekdayIndex: 6].isEnabled)
    }

    @MainActor
    func testModeOverridesSchedule() throws {
        let suite = "StealthModeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = StealthModeSettings(defaults: defaults)
        XCTAssertEqual(settings.mode, .off)
        XCTAssertFalse(settings.isActive(at: date(19, 3), calendar: calendar))
        settings.mode = .scheduled
        XCTAssertTrue(settings.isActive(at: date(19, 3), calendar: calendar))
        XCTAssertFalse(settings.isActive(at: date(21, 3), calendar: calendar))
        settings.mode = .always
        XCTAssertTrue(settings.isActive(at: date(21, 12), calendar: calendar))
        XCTAssertEqual(StealthModeSettings(defaults: defaults).mode, .always, "Persisted")
    }
}

final class StealthRegulatorTests: XCTestCase {
    /// Mac mini-like fan: minimum and idle at 1000 rpm.
    private func sample(temperature: Double?, fan: Double? = 1000, target: Double? = nil, minimum: Double? = 1000,
                        thermal: ProcessInfo.ThermalState = .nominal) -> StealthSensorSample {
        StealthSensorSample(cpuTemperatureC: temperature, fanRPM: fan, fanTargetRPM: target ?? fan,
                            fanMinimumRPM: minimum, thermalState: thermal)
    }

    func testCoolAndQuietRaisesShareStepwiseUpToFull() {
        var regulator = StealthRegulator()
        XCTAssertEqual(regulator.share, 0.5, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: sample(temperature: 50)), .raise)
        XCTAssertEqual(regulator.share, 0.55, accuracy: 1e-9)
        for _ in 0..<20 { regulator.update(with: sample(temperature: 50)) }
        XCTAssertEqual(regulator.share, 1, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: sample(temperature: 50)), .hold)
    }

    func testFanAboveFloorBacksOffHardAndLearnsThreshold() {
        var regulator = StealthRegulator()
        // The SMC target rises first: 1150 rpm is above 1000 + 100 margin.
        XCTAssertEqual(regulator.update(with: sample(temperature: 68, fan: 1000, target: 1150)), .backOffFan)
        XCTAssertEqual(regulator.share, 0.3, accuracy: 1e-9)
        XCTAssertEqual(regulator.temperatureCeilingC, 66.5, accuracy: 1e-9, "Learned: just below where the fan started")
        // A small rise inside the margin does not count as the fan starting.
        XCTAssertNotEqual(regulator.update(with: sample(temperature: 60, fan: 1060)), .backOffFan)
    }

    func testSettlesAfterBackOffBeforeRaisingAgain() {
        var regulator = StealthRegulator()
        regulator.update(with: sample(temperature: 70, fan: 1300))
        let backedOff = regulator.share
        for _ in 0..<regulator.configuration.settleTicks {
            XCTAssertEqual(regulator.update(with: sample(temperature: 50)), .settle)
        }
        XCTAssertEqual(regulator.share, backedOff, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: sample(temperature: 50)), .raise)
    }

    func testTemperatureAtCeilingBacksOffAndHysteresisHolds() {
        var configuration = StealthRegulator.Configuration()
        configuration.temperatureCeilingC = 70
        var regulator = StealthRegulator(configuration: configuration)
        // The fan is noticeably above its floor but inside the margin, so the
        // ceiling is not probed upwards.
        XCTAssertEqual(regulator.update(with: sample(temperature: 71, fan: 1080)), .backOffTemperature)
        XCTAssertEqual(regulator.share, 0.4, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: sample(temperature: 68, fan: 1080)), .hold, "Inside the 3 °C band")
        XCTAssertEqual(regulator.share, 0.4, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: sample(temperature: 66, fan: 1080)), .raise)
    }

    func testCeilingCreepsUpWhileFanStaysAtFloor() {
        var configuration = StealthRegulator.Configuration()
        configuration.temperatureCeilingC = 70
        var regulator = StealthRegulator(configuration: configuration)
        for _ in 0..<10 { regulator.update(with: sample(temperature: 69)) }
        XCTAssertGreaterThan(regulator.temperatureCeilingC, 70)
        XCTAssertLessThanOrEqual(regulator.temperatureCeilingC, configuration.hardTemperatureLimitC)
    }

    func testShareNeverDropsBelowMinimumSoSolvesKeepRunning() {
        var regulator = StealthRegulator()
        for _ in 0..<50 { regulator.update(with: sample(temperature: 95, fan: 3000, thermal: .serious)) }
        XCTAssertEqual(regulator.share, regulator.configuration.minimumShare, accuracy: 1e-9)
        XCTAssertGreaterThan(regulator.share, 0)
        XCTAssertGreaterThanOrEqual(regulator.temperatureCeilingC, regulator.configuration.lowestLearnedCeilingC)
    }

    func testFanThatCanStopCountsAsStartedAsSoonAsItTurns() {
        var regulator = StealthRegulator()
        // MacBook: fan off at 0 rpm, SMC minimum 1200.
        XCTAssertEqual(regulator.update(with: sample(temperature: 50, fan: 0, target: 0, minimum: 1200)), .raise)
        XCTAssertEqual(regulator.fanQuietLimitRPM(minimum: 1200), 0)
        XCTAssertEqual(regulator.update(with: sample(temperature: 55, fan: 0, target: 1200, minimum: 1200)), .backOffFan)
    }

    func testWithoutSensorsUsesConservativeBlindShare() {
        var regulator = StealthRegulator()
        let blind = StealthSensorSample(thermalState: .nominal)
        XCTAssertEqual(regulator.update(with: blind), .blind)
        XCTAssertEqual(regulator.share, regulator.configuration.blindShare, accuracy: 1e-9)
        XCTAssertEqual(regulator.update(with: StealthSensorSample(thermalState: .fair)), .backOffTemperature)
        XCTAssertEqual(regulator.update(with: StealthSensorSample(thermalState: .serious)), .backOffThermal)
    }
}

final class StealthThrottlePlanTests: XCTestCase {
    func testDockerLimitScalesBaseAndStaysPositive() {
        XCTAssertEqual(StealthThrottlePlan.dockerCPULimit(share: 0.5, baseCPUs: 12), 6)
        XCTAssertEqual(StealthThrottlePlan.dockerCPULimit(share: 0.33, baseCPUs: 10), 3.3, accuracy: 1e-9)
        XCTAssertEqual(StealthThrottlePlan.dockerCPULimit(share: 0, baseCPUs: 12), 0.1)
        XCTAssertEqual(StealthThrottlePlan.dockerCPULimit(share: 2, baseCPUs: 12), 12)
        XCTAssertEqual(StealthThrottlePlan.cpuArgument(3.3), "3.30")
    }

    func testDockerRestoreReturnsToOriginalQuota() {
        XCTAssertEqual(
            StealthThrottlePlan.dockerRestoreArguments(container: "kernfield-compute", originalNanoCPUs: 8_000_000_000, engineCPUs: 12),
            [["update", "--cpus", "8.00", "kernfield-compute"]]
        )
        // An unlimited container: full engine first, then the quota removed.
        XCTAssertEqual(
            StealthThrottlePlan.dockerRestoreArguments(container: "kernfield-compute", originalNanoCPUs: 0, engineCPUs: 12),
            [["update", "--cpus", "12.00", "kernfield-compute"], ["update", "--cpu-quota", "-1", "kernfield-compute"]]
        )
    }

    func testDutyCycleSplitsPeriod() {
        let half = StealthThrottlePlan.dutyCycle(share: 0.5, period: 10)
        XCTAssertEqual(half.run, 5); XCTAssertEqual(half.pause, 5)
        let full = StealthThrottlePlan.dutyCycle(share: 1, period: 10)
        XCTAssertEqual(full.pause, 0)
        let tiny = StealthThrottlePlan.dutyCycle(share: 0.05, period: 10)
        XCTAssertEqual(tiny.run, 0.5, accuracy: 1e-9); XCTAssertEqual(tiny.pause, 9.5, accuracy: 1e-9)
    }

    func testMultipassSignalsOnlySolverProcessesNotMPILaunchers() {
        let pattern = try! NSRegularExpression(pattern: StealthThrottlePlan.solverProcessPattern)
        func matches(_ name: String) -> Bool {
            pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        for name in ["foamRun", "simpleFoam", "snappyHexMesh", "ccx", "ccx_2.21", "gmsh", "decomposePar"] {
            XCTAssertTrue(matches(name), name)
        }
        for name in ["mpirun", "orted", "prterun", "bash", "stdbuf", "sshd"] {
            XCTAssertFalse(matches(name), name)
        }
        XCTAssertTrue(StealthThrottlePlan.multipassSignalCommand("STOP").hasPrefix("pkill -STOP '^("))
    }

    func testPendingRestoreRoundTrips() throws {
        let record = StealthPendingRestore(kind: .docker, target: "colima-kernfield", container: "kernfield-compute",
                                           originalNanoCPUs: 0, engineCPUs: 12)
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(StealthPendingRestore.self, from: data), record)
    }
}
