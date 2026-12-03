import Foundation

enum RocketPlumeQuantity: String, CaseIterable, Identifiable, Sendable {
    case pressure, velocity, temperature
    var id: Self { self }
    var title: String {
        switch self {
        case .pressure: L("Pressure")
        case .velocity: L("Velocity")
        case .temperature: L("Temperature")
        }
    }
    var unit: String {
        switch self {
        case .pressure: "bar"
        case .velocity: "m/s"
        case .temperature: "K"
        }
    }
}

struct RocketPlumeSample2D: Equatable, Sendable {
    var x: Float
    var r: Float
    var pressurePa: Float
    var velocityMPS: Float
    var temperatureKelvin: Float
    var isShockBand: Bool

    func value(_ quantity: RocketPlumeQuantity) -> Float {
        switch quantity {
        case .pressure: pressurePa / 100_000
        case .velocity: velocityMPS
        case .temperature: temperatureKelvin
        }
    }
}

struct RocketPlumeSketch2D: Equatable, Sendable {
    var samples: [RocketPlumeSample2D]
    var columns: Int
    var rows: Int
    var maximumX: Float
    var maximumRadius: Float
    var notes: String
}

/// Analytic axisymmetric visualization anchored to the 1D nozzle exit state.
/// Downstream mixing and wave cells are illustrative, not a Euler/NS solution.
enum RocketNozzleFlow2D {
    static func sketch(performance: RocketPerformanceResult, settings: RocketEngineSettings) -> RocketPlumeSketch2D {
        let re = Float(sqrt(performance.exitAreaM2 / .pi))
        let de = 2 * re
        let pa = Float(max(1, settings.ambientPressurePa))
        let pe = Float(max(1, performance.exitPressurePa))
        let te = Float(performance.exitTemperatureKelvin)
        let ve = Float(performance.exitVelocityMPS)
        let length = 6 * de
        let maxRadius = 2.5 * re
        let columns = 128, rows = 48
        var samples: [RocketPlumeSample2D] = []
        samples.reserveCapacity(columns * rows)
        for i in 0..<columns {
            let x = length * Float(i) / Float(columns - 1)
            let xDe = x / max(de, 1e-6)
            let spread = pe > pa ? 0.13 as Float : 0.08 as Float
            let jetRadius = re * (1 + spread * xDe)
            let decay = exp(-xDe / 8)
            let wave = sin(2 * Float.pi * xDe / 1.7) * exp(-xDe / 4)
            for j in 0..<rows {
                let r = maxRadius * Float(j) / Float(rows - 1)
                let edge = 1 / (1 + exp((r - jetRadius) / max(0.12 * re, 1e-5)))
                let core = edge * decay
                let shockFactor = abs(pe - pa) * 0.10 * wave * edge
                let pressure = max(1, pa + (pe - pa) * core + shockFactor)
                let temperature = max(250, 300 + (te - 300) * core + max(0, shockFactor / max(pe, 1)) * 0.04 * te)
                let velocity = max(0, ve * core * (1 + 0.04 * wave))
                samples.append(.init(x: x, r: r, pressurePa: pressure, velocityMPS: velocity,
                                     temperatureKelvin: temperature, isShockBand: abs(wave) > 0.85 && edge > 0.5))
            }
        }
        let regime = pe > pa * 1.1 ? L("underexpanded") : (pe < pa * 0.9 ? L("overexpanded") : L("near-adapted"))
        return .init(samples: samples, columns: columns, rows: rows, maximumX: length,
                     maximumRadius: maxRadius,
                     notes: L("Illustrative axisymmetric \(regime) jet, anchored to calculated exit p/T/v. Downstream mixing and wave colors are a parametric visualization, not CFD or measured plume data."))
    }

    static func csv(_ plume: RocketPlumeSketch2D) -> String {
        var lines = ["x_m,r_m,pressure_pa,velocity_m_s,temperature_k,illustrative_wave_band"]
        lines.reserveCapacity(plume.samples.count + 1)
        for s in plume.samples {
            lines.append(String(format: "%.6f,%.6f,%.3f,%.3f,%.3f,%d", s.x, s.r, s.pressurePa,
                                s.velocityMPS, s.temperatureKelvin, s.isShockBand ? 1 : 0))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
