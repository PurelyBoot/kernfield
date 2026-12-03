import Foundation

struct RocketPerformanceResult: Equatable, Sendable {
    var chamberPressurePa: Double
    var throatAreaM2: Double
    var exitAreaM2: Double
    var expansionRatio: Double
    var massFlowKgS: Double
    var thrustNewtons: Double
    var ispVacuumSeconds: Double
    var ispSeaLevelSeconds: Double
    var exitPressurePa: Double
    var exitTemperatureKelvin: Double
    var exitVelocityMPS: Double
    var exitMach: Double
    var notes: String
}

/// Frozen-γ, frozen-c* and isentropic 1D nozzle estimate; no cycle or chemistry balance.
enum RocketIdealPerformance {
    private static let g0 = 9.80665

    static func evaluate(settings: RocketEngineSettings) -> RocketPerformanceResult {
        let gamma = settings.propellant.gamma
        let cStar = settings.propellant.characteristicVelocity
        let at = max(1e-8, settings.throatAreaM2)
        let pa = max(0, settings.ambientPressurePa)
        var pc = max(1_000, settings.chamberPressurePa)
        var eps = min(400, max(1.05, settings.expansionRatio))

        if settings.solveTarget == .expansionFromAltitude {
            eps = min(400, expansionRatio(gamma: gamma, pressureRatio: pa / pc))
        }
        let mach = supersonicMach(gamma: gamma, expansionRatio: eps)
        let peOverPc = pressureRatio(gamma: gamma, mach: mach)
        let cfVac = thrustCoefficient(gamma: gamma, expansionRatio: eps, pressureRatio: peOverPc, ambientRatio: 0)
        if settings.solveTarget == .pcFromThrust {
            // F = Cf_vac Pc At - pa Ae. Invert the same equation used below.
            pc = max(1_000, (max(0, settings.targetThrustNewtons) + pa * at * eps) / max(cfVac * at, 1e-9))
        }

        let ae = at * eps
        let pe = pc * peOverPc
        let cfAmbient = cfVac - pa * eps / pc
        let massFlow = pc * at / cStar
        let thrust = cfAmbient * pc * at
        let t0 = max(300, settings.chamberTemperatureKelvin)
        let te = t0 / (1 + (gamma - 1) * mach * mach / 2)
        // c* fixes R*T0 for a given γ. The entered T0 sets the absolute
        // temperature scale; the implied R is an effective gas property.
        let gammaStar = sqrt(gamma) * pow(2 / (gamma + 1), (gamma + 1) / (2 * (gamma - 1)))
        let gasConstant = pow(cStar * gammaStar, 2) / t0
        let ve = mach * sqrt(gamma * gasConstant * te)

        var notes = L("Ideal 1D frozen γ=\(String(format: "%.2f", gamma)), c*=\(Int(cStar)) m/s; O/F and cycle do not change these placeholder properties.")
        if settings.solveTarget == .pcFromThrust { notes += L(" Pc solves the entered thrust with the same ideal nozzle equation.") }
        if pe < pa * 0.4 { notes += L(" Strong overexpansion: separation/shocks may invalidate the attached-flow ideal result.") }
        if settings.solveTarget == .expansionFromAltitude && eps >= 399.9 { notes += L(" Expansion was capped at ε=400.") }
        notes += L(" Chamber T0 scales the illustrative temperature field; it does not replace equilibrium chemistry or CFD.")
        return .init(
            chamberPressurePa: pc, throatAreaM2: at, exitAreaM2: ae,
            expansionRatio: eps, massFlowKgS: massFlow, thrustNewtons: thrust,
            ispVacuumSeconds: cfVac * cStar / g0,
            ispSeaLevelSeconds: cfAmbient * cStar / g0,
            exitPressurePa: pe, exitTemperatureKelvin: te,
            exitVelocityMPS: ve, exitMach: mach, notes: notes
        )
    }

    static func areaRatio(gamma: Double, mach: Double) -> Double {
        let g = gamma
        let m = max(1, mach)
        return pow((2 / (g + 1)) * (1 + (g - 1) * m * m / 2), (g + 1) / (2 * (g - 1))) / m
    }

    static func pressureRatio(gamma: Double, mach: Double) -> Double {
        pow(1 + (gamma - 1) * mach * mach / 2, -gamma / (gamma - 1))
    }

    static func supersonicMach(gamma: Double, expansionRatio: Double) -> Double {
        let eps = max(1, expansionRatio)
        var low = 1.0, high = 20.0
        for _ in 0..<80 {
            let mid = (low + high) / 2
            if areaRatio(gamma: gamma, mach: mid) < eps { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }

    static func expansionRatio(gamma: Double, pressureRatio peOverPc: Double) -> Double {
        let critical = pressureRatio(gamma: gamma, mach: 1)
        guard peOverPc < critical else { return 1.05 }
        let pr = max(1e-12, peOverPc)
        let mach = sqrt(2 / (gamma - 1) * (pow(pr, -(gamma - 1) / gamma) - 1))
        return max(1.05, areaRatio(gamma: gamma, mach: mach))
    }

    static func exitPressure(gamma: Double, pc: Double, expansionRatio eps: Double) -> Double {
        pc * pressureRatio(gamma: gamma, mach: supersonicMach(gamma: gamma, expansionRatio: eps))
    }

    private static func thrustCoefficient(gamma g: Double, expansionRatio eps: Double, pressureRatio pr: Double, ambientRatio paPc: Double) -> Double {
        let star = sqrt(g) * pow(2 / (g + 1), (g + 1) / (2 * (g - 1)))
        let momentum = star * sqrt(2 * g / (g - 1) * (1 - pow(pr, (g - 1) / g)))
        return momentum + (pr - paPc) * eps
    }
}
