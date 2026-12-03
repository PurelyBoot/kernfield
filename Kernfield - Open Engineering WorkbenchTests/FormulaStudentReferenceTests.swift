//
//  FormulaStudentReferenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FormulaStudentReferenceTests: XCTestCase {
    /// Without aero and weight transfer the skidpad is a steady circle:
    /// v = √(μ g R), t = 2πR / v, R = (15.25 + 21.25) / 4 m (FSG rules D 4.1).
    func testSkidpadWithoutAeroIsTheSteadyCircle() {
        var settings = FormulaStudentSettings()
        settings.event = .skidpad
        settings.clA = 0
        settings.cdA = 0
        settings.cgHeightMetres = 0
        settings.tireFriction = 1.5
        let radius = (15.25 + 21.25) / 4
        let speed = (1.5 * 9.81 * radius).squareRoot()
        let result = FormulaStudentPointMassModel.simulate(settings: settings)
        XCTAssertEqual(result.peakSpeedMetresPerSecond, speed, accuracy: speed * 0.002)
        XCTAssertEqual(result.elapsedSeconds, 2 * .pi * radius / speed, accuracy: 0.01)
    }

    /// Default car against FSG results (2022–2024 EV top field: skidpad
    /// 4.7–5.3 s, acceleration 3.0–4.0 s). A plausibility band, not a fit: the
    /// quasi-steady point mass has no driver and no transients, so its skidpad
    /// is up to ~10 % faster than the best real runs.
    func testDefaultCarLandsInTheFSGResultBand() {
        var settings = FormulaStudentSettings()
        settings.event = .skidpad
        let skidpad = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
        XCTAssertTrue((4.2...5.4).contains(skidpad), "skidpad \(skidpad) s")

        settings.event = .acceleration
        let acceleration = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
        XCTAssertTrue((2.8...4.2).contains(acceleration), "acceleration \(acceleration) s")
    }

    /// More grip never makes a lap slower.
    func testMoreGripIsNeverSlower() {
        for event in [FormulaStudentEvent.skidpad, .acceleration, .autocross] {
            var settings = FormulaStudentSettings()
            settings.event = event
            settings.tireFriction = 1.4
            let low = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
            settings.tireFriction = 1.8
            let high = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
            XCTAssertLessThanOrEqual(high, low + 1e-9, "\(event)")
        }
    }

    /// Lateral load transfer uses a_y = F_y/m on the sprung mass. Treating F_y as
    /// an acceleration over-penalised every real corner (~m_sprung× too large).
    func testLateralLoadTransferDoesNotFloorGripInMildCorner() {
        var withTransfer = FormulaStudentSettings()
        withTransfer.event = .autocross
        withTransfer.cgHeightMetres = 0.28
        withTransfer.unsprungMassPerCornerKg = 8
        withTransfer.clA = 0
        withTransfer.cdA = 0.1
        var without = withTransfer
        without.cgHeightMetres = 0.01
        let slow = FormulaStudentPointMassModel.simulate(settings: withTransfer).elapsedSeconds
        let fast = FormulaStudentPointMassModel.simulate(settings: without).elapsedSeconds
        XCTAssertTrue(slow.isFinite && fast.isFinite)
        // Mild transfer may slow the lap a little, but must not hit the old ~35 % demerit floor.
        XCTAssertLessThan(slow / max(fast, 1e-9), 1.08, "transfer-limited lap \(slow) s vs \(fast) s")
    }

    /// Higher electrical regen ceiling must not slow a regen-only Autocross lap.
    func testMoreRegenIsNeverSlowerWhenMechanicalBrakesAreOff() {
        var settings = FormulaStudentSettings()
        settings.event = .autocross
        settings.autocrossMechanicalBrakesEnabled = false
        settings.mechanicalBrakesEnabled = false
        settings.blendMechanicalWithRegen = false
        settings.drivetrainEfficiency = 0.92
        settings.clA = 0
        settings.cdA = 0.05
        settings.cgHeightMetres = 0.2
        settings.maxRegenPowerKW = 40
        let low = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
        settings.maxRegenPowerKW = 120
        let high = FormulaStudentPointMassModel.simulate(settings: settings).elapsedSeconds
        XCTAssertTrue(low.isFinite && high.isFinite)
        XCTAssertLessThanOrEqual(high, low + 1e-9)
    }
}
