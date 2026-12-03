//
//  FluidProperties.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum CFDFluidKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case air = "Air"
    case water = "Water"
    case custom = "Custom"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .air: return L("Air")
        case .water: return L("Water")
        case .custom: return L("Custom")
        }
    }

    var allowsTemperatureLookup: Bool {
        self != .custom
    }

    var temperatureRangeCelsius: ClosedRange<Double> {
        switch self {
        case .air: return -40 ... 80
        case .water: return 0 ... 100
        case .custom: return -273 ... 5_000
        }
    }

    var defaultTemperatureCelsius: Double {
        switch self {
        case .air: return 15
        case .water: return 20
        case .custom: return 15
        }
    }
}

enum FluidProperties {
    struct Values: Equatable, Sendable {
        var density: Double
        var dynamicViscosity: Double
    }

    /// Evaluate ρ and μ for a named fluid at temperature (°C). Returns nil for `.custom`.
    static func evaluate(fluid: CFDFluidKind, temperatureCelsius: Double) -> Values? {
        let clamped = min(max(temperatureCelsius, fluid.temperatureRangeCelsius.lowerBound),
                          fluid.temperatureRangeCelsius.upperBound)
        switch fluid {
        case .air:
            return air(atCelsius: clamped)
        case .water:
            return water(atCelsius: clamped)
        case .custom:
            return nil
        }
    }

    /// Dry air at 1 atm: ideal-gas density + Sutherland viscosity.
    static func air(atCelsius tC: Double) -> Values {
        let tK = tC + 273.15
        let p = 101_325.0
        let rSpecific = 287.058
        let density = p / (rSpecific * tK)

        // Sutherland law, reference μ0 at T0 = 273.15 K.
        let mu0 = 1.716e-5
        let t0 = 273.15
        let s = 110.4
        let viscosity = mu0 * pow(tK / t0, 1.5) * (t0 + s) / (tK + s)

        return Values(density: density, dynamicViscosity: viscosity)
    }

    /// Liquid water correlations suitable for external-flow engineering defaults.
    static func water(atCelsius tC: Double) -> Values {
        let t = tC
        // Density fit (°C), approx. Kell / common engineering polynomial.
        let density = 999.85308
            + 6.32693e-2 * t
            - 8.523829e-3 * t * t
            + 6.943248e-5 * t * t * t
            - 3.821216e-7 * t * t * t * t

        // Dynamic viscosity (Pa·s), Al-Shemmeri / Vogel-style form, T in K.
        let tK = t + 273.15
        let viscosity = 2.414e-5 * pow(10.0, 247.8 / (tK - 140.0))

        return Values(density: density, dynamicViscosity: viscosity)
    }

    /// Best-effort recovery for case metadata written before the fluid preset
    /// itself was recorded. Only returns a preset for a close two-property fit.
    static func inferPreset(
        density: Double,
        dynamicViscosity: Double,
        preferredTemperatureCelsius: Double
    ) -> (fluid: CFDFluidKind, temperatureCelsius: Double)? {
        guard density > 0, dynamicViscosity > 0 else { return nil }
        let candidates: [(CFDFluidKind, Double)] = [
            (.air, min(max(preferredTemperatureCelsius, -40), 80)),
            (.water, min(max(preferredTemperatureCelsius, 0), 100))
        ]
        let matches = candidates.compactMap { fluid, temperature -> (CFDFluidKind, Double, Double)? in
            guard let values = evaluate(fluid: fluid, temperatureCelsius: temperature) else { return nil }
            let densityError = abs(values.density - density) / values.density
            let viscosityError = abs(values.dynamicViscosity - dynamicViscosity) / values.dynamicViscosity
            let error = max(densityError, viscosityError)
            return error < 0.03 ? (fluid, temperature, error) : nil
        }
        guard let best = matches.min(by: { $0.2 < $1.2 }) else { return nil }
        return (best.0, best.1)
    }
}
