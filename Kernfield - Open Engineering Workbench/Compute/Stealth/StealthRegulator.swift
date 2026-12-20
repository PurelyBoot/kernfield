//
//  StealthRegulator.swift
//  Kernfield - Open Engineering Workbench
//
//  Decides how much CPU the solvers may use so the Mac's fan stays at its
//  quiet floor. Pure value type: the controller feeds it one sensor sample per
//  tick and applies the resulting share; the tests drive it the same way.
//

import Foundation

/// One reading of the Mac's thermal sensors. Every value is optional because
/// the underlying SMC keys are undocumented and differ between models.
struct StealthSensorSample: Equatable, Sendable {
    /// Mean CPU die temperature (SMC `Tp…`/`Te…` sensors), °C.
    var cpuTemperatureC: Double?
    /// Measured fan speed (`F0Ac`), rpm; averaged over all fans.
    var fanRPM: Double?
    /// Speed the SMC is steering the fan towards (`F0Tg`), rpm. It rises a
    /// moment before the measured speed, so it is the earliest warning.
    var fanTargetRPM: Double?
    /// The fan's minimum speed (`F0Mn`), rpm. Mac mini/Studio idle there;
    /// MacBook fans can stop completely below it.
    var fanMinimumRPM: Double?
    var thermalState: ProcessInfo.ThermalState = .nominal

    var hasTemperature: Bool { cpuTemperatureC != nil }
    var hasFan: Bool { fanRPM != nil || fanTargetRPM != nil }
}

struct StealthRegulator: Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        /// Smallest share of the compute environment's CPUs. Never zero, so a
        /// running solve always makes progress and cannot time out.
        var minimumShare = 0.05
        var startShare = 0.5
        var increaseStep = 0.05
        var decreaseStep = 0.10
        /// Applied when the fan has started: back off hard and fast.
        var fanBackoffFactor = 0.6
        /// Applied when macOS itself reports serious thermal pressure.
        var thermalBackoffFactor = 0.5
        /// Starting temperature ceiling; corrected live (see `update`).
        var temperatureCeilingC = 75.0
        /// The ceiling is never learned above this limit.
        var hardTemperatureLimitC = 90.0
        /// …and never below this one (a fan started for another reason, for
        /// example GPU work, must not throttle the solver to a standstill).
        var lowestLearnedCeilingC = 50.0
        var hysteresisC = 3.0
        /// The fan counts as started once it runs this much above its floor.
        var fanMarginRPM = 100.0
        /// How far the ceiling creeps up per calm tick, °C.
        var ceilingProbeStepC = 0.2
        /// Ticks without increase after a back-off, so the fan can settle.
        var settleTicks = 6
        /// Share used when the Mac exposes neither temperature nor fan speed.
        var blindShare = 0.25
    }

    enum Decision: String, Equatable, Sendable {
        case backOffFan
        case backOffThermal
        case backOffTemperature
        case raise
        case hold
        case settle
        case blind
    }

    let configuration: Configuration
    private(set) var share: Double
    /// Temperature at which the fan is expected to start on this Mac. Lowered
    /// to just below the temperature at which the fan actually started, raised
    /// slowly while the fan stays calm: the regulator learns the threshold.
    private(set) var temperatureCeilingC: Double
    /// Lowest fan speed seen; 0 means this Mac's fan can stop entirely.
    private(set) var lowestObservedFanRPM: Double?
    private(set) var lastDecision: Decision = .hold
    private var settleRemaining = 0

    init(configuration: Configuration = .init()) {
        self.configuration = configuration
        share = Self.clamp(configuration.startShare, configuration)
        temperatureCeilingC = min(configuration.temperatureCeilingC, configuration.hardTemperatureLimitC)
    }

    /// Fan speed above which the fan counts as "started".
    func fanQuietLimitRPM(minimum: Double?) -> Double? {
        guard let lowest = lowestObservedFanRPM ?? minimum else { return nil }
        // A fan that has been seen standing still is "on" as soon as it turns.
        if lowest <= 1 { return 0 }
        // The SMC's own minimum is the quiet floor; without it, the slowest
        // speed seen so far stands in.
        return (minimum ?? lowest) + configuration.fanMarginRPM
    }

    @discardableResult
    mutating func update(with sample: StealthSensorSample) -> Decision {
        let decision = decide(sample)
        lastDecision = decision
        return decision
    }

    private mutating func decide(_ sample: StealthSensorSample) -> Decision {
        let c = configuration
        let fan = sample.fanTargetRPM.map { target in max(target, sample.fanRPM ?? 0) } ?? sample.fanRPM
        if let measured = sample.fanRPM {
            lowestObservedFanRPM = min(lowestObservedFanRPM ?? measured, measured)
        }
        let quietLimit = fanQuietLimitRPM(minimum: sample.fanMinimumRPM)
        let fanStarted = fan.flatMap { speed in quietLimit.map { speed > $0 } } ?? false

        if sample.thermalState == .serious || sample.thermalState == .critical {
            share = Self.clamp(share * c.thermalBackoffFactor, c)
            settleRemaining = c.settleTicks
            return .backOffThermal
        }

        if fanStarted {
            share = Self.clamp(share * c.fanBackoffFactor, c)
            if let temperature = sample.cpuTemperatureC {
                temperatureCeilingC = max(c.lowestLearnedCeilingC, min(temperatureCeilingC, temperature - c.hysteresisC / 2))
            }
            settleRemaining = c.settleTicks
            return .backOffFan
        }

        guard sample.hasTemperature || sample.hasFan else {
            // No sensors: a fixed, conservative share; macOS's own thermal
            // state is the only feedback.
            if sample.thermalState == .fair {
                share = Self.clamp(share - c.decreaseStep, c)
                return .backOffTemperature
            }
            share = min(share, max(c.blindShare, c.minimumShare))
            return .blind
        }

        if sample.thermalState == .fair {
            share = Self.clamp(share - c.decreaseStep, c)
            settleRemaining = max(settleRemaining, c.settleTicks / 2)
            return .backOffTemperature
        }

        if let temperature = sample.cpuTemperatureC, temperature >= temperatureCeilingC {
            share = Self.clamp(share - c.decreaseStep, c)
            if fanIsWellBelowLimit(fan, quietLimit) {
                // Hot but the fan has not moved: the ceiling was too careful.
                temperatureCeilingC = min(c.hardTemperatureLimitC, temperatureCeilingC + c.ceilingProbeStepC)
            }
            return .backOffTemperature
        }

        if settleRemaining > 0 {
            settleRemaining -= 1
            return .settle
        }

        if let temperature = sample.cpuTemperatureC {
            if temperature < temperatureCeilingC - c.hysteresisC {
                return raise()
            }
            if fanIsWellBelowLimit(fan, quietLimit) {
                temperatureCeilingC = min(c.hardTemperatureLimitC, temperatureCeilingC + c.ceilingProbeStepC)
            }
            return .hold
        }

        // Fan known, temperature unknown: raise while the fan is clearly calm.
        return fanIsWellBelowLimit(fan, quietLimit) ? raise() : .hold
    }

    private mutating func raise() -> Decision {
        let previous = share
        share = Self.clamp(share + configuration.increaseStep, configuration)
        return share > previous ? .raise : .hold
    }

    private func fanIsWellBelowLimit(_ fan: Double?, _ limit: Double?) -> Bool {
        guard let fan, let limit else { return false }
        if limit == 0 { return fan <= 0 }
        return fan <= limit - configuration.fanMarginRPM / 2
    }

    private static func clamp(_ value: Double, _ c: Configuration) -> Double {
        min(1, max(c.minimumShare, value))
    }
}
