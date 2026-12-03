import Foundation

enum RocketSweepParameter: String, CaseIterable, Identifiable {
    case chamberPressure, throatDiameter, expansionRatio, ambientPressure, bellLength
    var id: Self { self }
    var title: String {
        switch self {
        case .chamberPressure: L("Chamber pressure")
        case .throatDiameter: L("Throat diameter")
        case .expansionRatio: L("Expansion ratio")
        case .ambientPressure: L("Ambient pressure")
        case .bellLength: L("Bell length fraction")
        }
    }
    var unit: String {
        switch self {
        case .chamberPressure: "bar"
        case .throatDiameter: "mm"
        case .expansionRatio, .bellLength: "–"
        case .ambientPressure: "Pa"
        }
    }
    func value(_ s: RocketEngineSettings) -> Double {
        switch self {
        case .chamberPressure: s.chamberPressureBar
        case .throatDiameter: s.throatDiameterMillimetres
        case .expansionRatio: s.expansionRatio
        case .ambientPressure: s.ambientPressurePa
        case .bellLength: s.bellLengthFraction
        }
    }
    func apply(_ value: Double, to s: inout RocketEngineSettings) {
        switch self {
        case .chamberPressure: s.chamberPressureBar = value
        case .throatDiameter: s.throatDiameterMillimetres = value
        case .expansionRatio: s.expansionRatio = value
        case .ambientPressure: s.ambientPressurePa = value
        case .bellLength: s.bellLengthFraction = value
        }
    }
    func isActive(_ s: RocketEngineSettings) -> Bool {
        switch self {
        case .chamberPressure: s.solveTarget != .pcFromThrust
        case .expansionRatio: s.solveTarget != .expansionFromAltitude
        case .bellLength: s.nozzleContourKind == .parabolicBell
        default: true
        }
    }
}

enum RocketSweepMetric: String, CaseIterable, Identifiable {
    case thrust, ispAmbient, massFlow, nozzleLength
    var id: Self { self }
    var title: String {
        switch self {
        case .thrust: L("Thrust [N]")
        case .ispAmbient: L("Isp @ ambient [s]")
        case .massFlow: L("Mass flow [kg/s]")
        case .nozzleLength: L("Nozzle length [mm]")
        }
    }
}

struct RocketSweepPoint: Equatable {
    var parameterValue: Double
    var settings: RocketEngineSettings
    var performance: RocketPerformanceResult
    var nozzleLengthMillimetres: Double

    func value(_ metric: RocketSweepMetric) -> Double {
        switch metric {
        case .thrust: performance.thrustNewtons
        case .ispAmbient: performance.ispSeaLevelSeconds
        case .massFlow: performance.massFlowKgS
        case .nozzleLength: nozzleLengthMillimetres
        }
    }
}

enum RocketParameterSweep {
    static func evaluate(settings: RocketEngineSettings, parameter: RocketSweepParameter, start: Double, end: Double, samples: Int) -> [RocketSweepPoint] {
        guard start.isFinite, end.isFinite, end > start, parameter.isActive(settings) else { return [] }
        let count = min(101, max(3, samples))
        return (0..<count).map { index in
            let value = start + (end - start) * Double(index) / Double(count - 1)
            var candidate = settings
            parameter.apply(value, to: &candidate)
            let p = RocketIdealPerformance.evaluate(settings: candidate)
            let contour = RocketNozzleContourBuilder.build(settings: candidate, performance: p, kind: candidate.nozzleContourKind)
            return .init(parameterValue: value, settings: candidate, performance: p, nozzleLengthMillimetres: contour.lengthMillimetres)
        }
    }

    static func csv(_ points: [RocketSweepPoint], parameter: RocketSweepParameter) -> String {
        var lines = ["swept_parameter,swept_value,pc_bar,throat_diameter_mm,expansion_ratio,ambient_pa,bell_length_fraction,thrust_n,mass_flow_kg_s,isp_ambient_s,isp_vac_s,exit_pressure_pa,exit_mach,exit_temperature_k,exit_velocity_m_s,nozzle_length_mm"]
        for point in points {
            let s = point.settings, p = point.performance
            lines.append(String(format: "%@,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",
                                parameter.rawValue, point.parameterValue, p.chamberPressurePa / 1e5,
                                s.throatDiameterMillimetres, p.expansionRatio, s.ambientPressurePa,
                                s.bellLengthFraction, p.thrustNewtons, p.massFlowKgS,
                                p.ispSeaLevelSeconds, p.ispVacuumSeconds, p.exitPressurePa,
                                p.exitMach, p.exitTemperatureKelvin, p.exitVelocityMPS,
                                point.nozzleLengthMillimetres))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
