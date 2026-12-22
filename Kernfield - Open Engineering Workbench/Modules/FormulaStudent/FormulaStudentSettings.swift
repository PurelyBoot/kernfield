import Foundation

enum FormulaStudentEvent: String, Codable, CaseIterable, Identifiable, Sendable {
    case acceleration
    case skidpad
    case autocross
    case endurance

    var id: String { rawValue }
    var title: String {
        switch self {
        case .acceleration: L("Acceleration · 75 m")
        case .skidpad: L("Skidpad · FSG")
        case .autocross: L("Autocross · 1 lap")
        case .endurance: L("Endurance · 22 laps")
        }
    }

    var shortTitle: String {
        switch self {
        case .acceleration: L("Accel")
        case .skidpad: L("Skidpad")
        case .autocross: L("AutoX")
        case .endurance: L("Endurance")
        }
    }
}

enum FormulaStudentBuiltInTrack: String, Codable, CaseIterable, Identifiable, Sendable {
    case sketchInspired
    case fsgDriveMap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sketchInspired: L("Sketch-inspired (4 lobes)")
        case .fsgDriveMap: L("FSG Drive map (Optimum Lap)")
        }
    }

    var detail: String {
        switch self {
        case .sketchInspired:
            L("Team sketch: four rounded lobes, ≥10 m slaloms, S/F on the return. Representative — not official.")
        case .fsgDriveMap:
            L("Centreline digitised from FSG Track.xcf (Optimum Lap layer), scaled to ~1 km. Representative — not survey-grade.")
        }
    }
}

enum FormulaStudentDrive: String, Codable, CaseIterable, Identifiable, Sendable {
    case rearWheelDrive
    case allWheelDrive

    var id: String { rawValue }
    var title: String { self == .rearWheelDrive ? L("2WD · rear") : L("4WD · all wheels") }
    var drivenMotors: Int { self == .rearWheelDrive ? 2 : 4 }
}

enum FormulaStudentControllerVariant: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Raw value kept for compatibility with saved projects.
    case ruleBasedLUT = "amzControls"
    case inHouseMPC

    var id: Self { self }
    var title: String {
        switch self {
        case .ruleBasedLUT: L("Rule-based · TV LUT")
        case .inHouseMPC: L("Yaw MPC")
        }
    }
}


struct FormulaStudentTorquePoint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var rpm: Double
    var torqueNm: Double

    init(rpm: Double, torqueNm: Double) {
        self.rpm = rpm
        self.torqueNm = torqueNm
    }
}

/// A named motor map. The selected curve is copied into `torqueCurve` so older
/// project files and the solver retain one unambiguous active input.
struct FormulaStudentTorqueCurve: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var points: [FormulaStudentTorquePoint]
}

struct FormulaStudentTrackSample: Codable, Equatable, Sendable {
    var distanceMetres: Double
    var curvaturePerMetre: Double
    /// Local, projected coordinates when supplied by GPX/CSV. Older projects
    /// decode these as nil and are reconstructed from curvature for display.
    var xMetres: Double?
    var yMetres: Double?
}

enum FormulaStudentOptimizedParameter: String, Codable, CaseIterable, Identifiable, Sendable {
    case massKg, cdA, clA, frontAeroBalance, gearRatio, wheelDiameterInches, allowedDriveSlipPercent

    var id: String { rawValue }
    var title: String {
        switch self {
        case .massKg: L("Vehicle mass")
        case .cdA: L("CdA")
        case .clA: L("ClA")
        case .frontAeroBalance: L("Front aero balance")
        case .gearRatio: L("Final drive ratio")
        case .wheelDiameterInches: L("Wheel diameter")
        case .allowedDriveSlipPercent: L("Allowed drive slip")
        }
    }
    var unit: String {
        switch self {
        case .massKg: "kg"
        case .cdA, .clA: "m²"
        case .frontAeroBalance, .allowedDriveSlipPercent: "%"
        case .gearRatio: ":1"
        case .wheelDiameterInches: "in"
        }
    }
}

struct FormulaStudentSettings: Codable, Equatable, Sendable {
    var event: FormulaStudentEvent = .acceleration
    var drive: FormulaStudentDrive = .allWheelDrive
    var massKg = 300.0
    var cdA = 0.90
    var clA = 3.50
    var frontAeroBalance = 0.42
    /// Change of the three values above with speed, from a CFD aero map.
    var aeroTable: FormulaStudentAeroTable?
    var batteryCapacityKWh = 7.0
    var maxBatteryPowerKW = 80.0
    var maxRegenPowerKW = 100.0
    var enduranceBatteryPowerLimitKW = 40.0
    var enduranceMaxRegenPowerKW = 100.0
    var enduranceStartingSOCPercent = 50.0
    var enduranceBatteryTemperatureLimitC = 55.0
    var enduranceBatteryTemperatureDerateStartC = 45.0
    var startingBatteryTemperatureC = 25.0
    var autocrossMotorTemperatureLimitC = 150.0
    var autocrossMotorDerateStartC = 130.0
    var startingMotorTemperatureC = 25.0
    var motorThermalCapacityKJPerC = 8.0
    var batteryThermalCapacityKJPerC = 120.0
    var coolingPowerAtSpeedKW = 0.5

    func eventBatteryPowerLimit(for event: FormulaStudentEvent) -> Double {
        event == .endurance ? enduranceBatteryPowerLimitKW : maxBatteryPowerKW
    }

    func regenLimitAtSOC(_ socPercent: Double) -> Double {
        let soc = min(100, max(0, socPercent))
        // Generic SOC protection: no regen at a full pack, ramping linearly to
        // the full regen ceiling at 80 % SOC and below.
        let fraction = min(1, max(0, (100 - soc) / 20))
        return max(0, enduranceMaxRegenPowerKW) * fraction
    }

    func batteryThermalFactor(_ temperatureC: Double) -> Double {
        thermalFactor(temperatureC, derateStart: enduranceBatteryTemperatureDerateStartC, limit: enduranceBatteryTemperatureLimitC)
    }

    func motorThermalFactor(_ temperatureC: Double) -> Double {
        thermalFactor(temperatureC, derateStart: autocrossMotorDerateStartC, limit: autocrossMotorTemperatureLimitC)
    }

    func mechanicalBrakesAreEnabled(for event: FormulaStudentEvent) -> Bool {
        event == .autocross ? autocrossMechanicalBrakesEnabled : mechanicalBrakesEnabled
    }

    private func thermalFactor(_ temperatureC: Double, derateStart: Double, limit: Double) -> Double {
        guard limit > derateStart, temperatureC > derateStart else { return 1 }
        return min(1, max(0, (limit - temperatureC) / (limit - derateStart)))
    }
    var wheelbaseMetres = 1.55
    var trackWidthMetres = 1.20
    var wheelDiameterInches = 18.0
    /// Polar inertia of one complete rotating wheel/tire/brake assembly [kg m²].
    /// Wheel mass remains included in massKg; these terms add rotational energy.
    var frontWheelInertiaKgM2 = 0.0
    var rearWheelInertiaKgM2 = 0.0
    var frontTireWidthInches = 7.5
    var rearTireWidthInches = 7.5
    /// AMK-class wheel motors (≈ 20 k rpm) need ≈ 12–15:1 to reach ~30 m/s.
    var gearRatio = 13.0
    var motorMaxRPM = 18_000.0
    var drivetrainEfficiency = 0.92
    var tireFriction = 1.70
    var allowedDriveSlipPercent = 12.0
    var peakDriveSlipPercent = 12.0
    /// When true, apply the lightweight generic TC / TV helpers.
    /// When false, Accel/AutoX use open-loop 100% torque (wheelspin if over grip).
    var vcuControlsEnabled = true
    var controllerVariant: FormulaStudentControllerVariant = .ruleBasedLUT
    var frontWeightDistribution = 0.45
    var cgHeightMetres = 0.28
    var unsprungMassPerCornerKg = 5.0
    var brakeBalanceFront = 0.55
    var frontBrakePistonCount = 4
    var rearBrakePistonCount = 2
    var frontBrakeDiscDiameterMillimetres = 200.0
    var rearBrakeDiscDiameterMillimetres = 180.0
    var mechanicalBrakesEnabled = true
    /// AutoX defaults to regen-only braking; separate from Endurance's blended setup.
    var autocrossMechanicalBrakesEnabled = false
    var blendMechanicalWithRegen = true
    /// Estimated mechanical-brake deceleration ceiling before tire limitation [g].
    var mechanicalBrakeMaxDecelerationG = 0.45
    var suspensionEnabled = false
    var frontSpringRateNPerMM = 90.0
    var rearSpringRateNPerMM = 100.0
    var torqueCurve: [FormulaStudentTorquePoint] = [
        .init(rpm: 0, torqueNm: 24), .init(rpm: 2_000, torqueNm: 24),
        .init(rpm: 4_000, torqueNm: 24), .init(rpm: 6_000, torqueNm: 23),
        .init(rpm: 8_000, torqueNm: 20), .init(rpm: 10_000, torqueNm: 16),
        .init(rpm: 12_000, torqueNm: 13), .init(rpm: 15_000, torqueNm: 10),
        .init(rpm: 18_000, torqueNm: 0)
    ]
    var torqueCurves: [FormulaStudentTorqueCurve] = []
    var motorLoadCollectives: [FormulaStudentMotorLoadCollective] = []
    var selectedTorqueCurveID: UUID? = nil
    var customTrack: [FormulaStudentTrackSample] = []
    var useCustomTrack = false
    var builtInTrack: FormulaStudentBuiltInTrack = .sketchInspired
    var ratioSweepStart = 2.5
    var ratioSweepEnd = 10.0
    var ratioSweepSamples = 21
    var slipSweepStartPercent = 2.0
    var slipSweepEndPercent = 22.0
    var slipSweepSamples = 11
    var optimizationStart = 2.5
    var optimizationEnd = 10.0
    var optimizationSamples = 25
    var optimizationParameter: FormulaStudentOptimizedParameter = .gearRatio
    /// Prefer the hand-drawn layout annotations when not using GPS.
    var showTrackAnnotations = true

    init() {}

    static let standard = FormulaStudentSettings()

    func value(for parameter: FormulaStudentOptimizedParameter) -> Double {
        switch parameter {
        case .massKg: massKg
        case .cdA: cdA
        case .clA: clA
        case .frontAeroBalance: frontAeroBalance * 100
        case .gearRatio: gearRatio
        case .wheelDiameterInches: wheelDiameterInches
        case .allowedDriveSlipPercent: allowedDriveSlipPercent
        }
    }

    func setting(_ parameter: FormulaStudentOptimizedParameter, to value: Double) -> Self {
        var copy = self
        switch parameter {
        case .massKg: copy.massKg = value
        case .cdA: copy.cdA = value
        case .clA: copy.clA = value
        case .frontAeroBalance: copy.frontAeroBalance = value / 100
        case .gearRatio: copy.gearRatio = value
        case .wheelDiameterInches: copy.wheelDiameterInches = value
        case .allowedDriveSlipPercent:
            copy.allowedDriveSlipPercent = value
            // The tire's peak is a separate calibration input. Sweeping the
            // controller target must not silently change the tire model.
        }
        return copy
    }

    mutating func ensureTorqueCurveLibrary() {
        guard torqueCurves.isEmpty else { return }
        let curve = FormulaStudentTorqueCurve(name: L("Active motor map"), points: torqueCurve)
        torqueCurves = [curve]
        selectedTorqueCurveID = curve.id
    }

    mutating func selectTorqueCurve(_ id: UUID) {
        ensureTorqueCurveLibrary()
        guard let curve = torqueCurves.first(where: { $0.id == id }) else { return }
        selectedTorqueCurveID = id
        torqueCurve = curve.points
    }

    mutating func updateSelectedTorqueCurve(points: [FormulaStudentTorquePoint]) {
        ensureTorqueCurveLibrary()
        let id = selectedTorqueCurveID ?? torqueCurves[0].id
        selectedTorqueCurveID = id
        torqueCurve = points
        if let index = torqueCurves.firstIndex(where: { $0.id == id }) {
            torqueCurves[index].points = points
        }
    }

    /// Merge new keys with defaults so projects saved before this module load cleanly.
    init(from decoder: Decoder) throws {
        let defaults = Self.standard
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = try c.decodeIfPresent(FormulaStudentEvent.self, forKey: .event) ?? defaults.event
        drive = try c.decodeIfPresent(FormulaStudentDrive.self, forKey: .drive) ?? defaults.drive
        massKg = try c.decodeIfPresent(Double.self, forKey: .massKg) ?? defaults.massKg
        cdA = try c.decodeIfPresent(Double.self, forKey: .cdA) ?? defaults.cdA
        clA = try c.decodeIfPresent(Double.self, forKey: .clA) ?? defaults.clA
        frontAeroBalance = try c.decodeIfPresent(Double.self, forKey: .frontAeroBalance) ?? defaults.frontAeroBalance
        aeroTable = try? c.decodeIfPresent(FormulaStudentAeroTable.self, forKey: .aeroTable)
        batteryCapacityKWh = try c.decodeIfPresent(Double.self, forKey: .batteryCapacityKWh) ?? defaults.batteryCapacityKWh
        maxBatteryPowerKW = try c.decodeIfPresent(Double.self, forKey: .maxBatteryPowerKW) ?? defaults.maxBatteryPowerKW
        maxRegenPowerKW = try c.decodeIfPresent(Double.self, forKey: .maxRegenPowerKW) ?? defaults.maxRegenPowerKW
        enduranceBatteryPowerLimitKW = try c.decodeIfPresent(Double.self, forKey: .enduranceBatteryPowerLimitKW) ?? defaults.enduranceBatteryPowerLimitKW
        enduranceMaxRegenPowerKW = try c.decodeIfPresent(Double.self, forKey: .enduranceMaxRegenPowerKW) ?? defaults.enduranceMaxRegenPowerKW
        enduranceStartingSOCPercent = try c.decodeIfPresent(Double.self, forKey: .enduranceStartingSOCPercent) ?? defaults.enduranceStartingSOCPercent
        enduranceBatteryTemperatureLimitC = try c.decodeIfPresent(Double.self, forKey: .enduranceBatteryTemperatureLimitC) ?? defaults.enduranceBatteryTemperatureLimitC
        enduranceBatteryTemperatureDerateStartC = try c.decodeIfPresent(Double.self, forKey: .enduranceBatteryTemperatureDerateStartC) ?? defaults.enduranceBatteryTemperatureDerateStartC
        startingBatteryTemperatureC = try c.decodeIfPresent(Double.self, forKey: .startingBatteryTemperatureC) ?? defaults.startingBatteryTemperatureC
        autocrossMotorTemperatureLimitC = try c.decodeIfPresent(Double.self, forKey: .autocrossMotorTemperatureLimitC) ?? defaults.autocrossMotorTemperatureLimitC
        autocrossMotorDerateStartC = try c.decodeIfPresent(Double.self, forKey: .autocrossMotorDerateStartC) ?? defaults.autocrossMotorDerateStartC
        startingMotorTemperatureC = try c.decodeIfPresent(Double.self, forKey: .startingMotorTemperatureC) ?? defaults.startingMotorTemperatureC
        motorThermalCapacityKJPerC = try c.decodeIfPresent(Double.self, forKey: .motorThermalCapacityKJPerC) ?? defaults.motorThermalCapacityKJPerC
        batteryThermalCapacityKJPerC = try c.decodeIfPresent(Double.self, forKey: .batteryThermalCapacityKJPerC) ?? defaults.batteryThermalCapacityKJPerC
        coolingPowerAtSpeedKW = try c.decodeIfPresent(Double.self, forKey: .coolingPowerAtSpeedKW) ?? defaults.coolingPowerAtSpeedKW
        wheelbaseMetres = try c.decodeIfPresent(Double.self, forKey: .wheelbaseMetres) ?? defaults.wheelbaseMetres
        trackWidthMetres = try c.decodeIfPresent(Double.self, forKey: .trackWidthMetres) ?? defaults.trackWidthMetres
        wheelDiameterInches = try c.decodeIfPresent(Double.self, forKey: .wheelDiameterInches) ?? defaults.wheelDiameterInches
        frontWheelInertiaKgM2 = try c.decodeIfPresent(Double.self, forKey: .frontWheelInertiaKgM2) ?? defaults.frontWheelInertiaKgM2
        rearWheelInertiaKgM2 = try c.decodeIfPresent(Double.self, forKey: .rearWheelInertiaKgM2) ?? defaults.rearWheelInertiaKgM2
        frontTireWidthInches = try c.decodeIfPresent(Double.self, forKey: .frontTireWidthInches) ?? defaults.frontTireWidthInches
        rearTireWidthInches = try c.decodeIfPresent(Double.self, forKey: .rearTireWidthInches) ?? defaults.rearTireWidthInches
        gearRatio = try c.decodeIfPresent(Double.self, forKey: .gearRatio) ?? defaults.gearRatio
        motorMaxRPM = try c.decodeIfPresent(Double.self, forKey: .motorMaxRPM) ?? defaults.motorMaxRPM
        drivetrainEfficiency = try c.decodeIfPresent(Double.self, forKey: .drivetrainEfficiency) ?? defaults.drivetrainEfficiency
        tireFriction = try c.decodeIfPresent(Double.self, forKey: .tireFriction) ?? defaults.tireFriction
        allowedDriveSlipPercent = try c.decodeIfPresent(Double.self, forKey: .allowedDriveSlipPercent) ?? defaults.allowedDriveSlipPercent
        peakDriveSlipPercent = try c.decodeIfPresent(Double.self, forKey: .peakDriveSlipPercent) ?? defaults.peakDriveSlipPercent
        vcuControlsEnabled = try c.decodeIfPresent(Bool.self, forKey: .vcuControlsEnabled) ?? defaults.vcuControlsEnabled
        controllerVariant = try c.decodeIfPresent(FormulaStudentControllerVariant.self, forKey: .controllerVariant) ?? defaults.controllerVariant
        frontWeightDistribution = try c.decodeIfPresent(Double.self, forKey: .frontWeightDistribution) ?? defaults.frontWeightDistribution
        cgHeightMetres = try c.decodeIfPresent(Double.self, forKey: .cgHeightMetres) ?? defaults.cgHeightMetres
        unsprungMassPerCornerKg = try c.decodeIfPresent(Double.self, forKey: .unsprungMassPerCornerKg) ?? defaults.unsprungMassPerCornerKg
        brakeBalanceFront = try c.decodeIfPresent(Double.self, forKey: .brakeBalanceFront) ?? defaults.brakeBalanceFront
        frontBrakePistonCount = try c.decodeIfPresent(Int.self, forKey: .frontBrakePistonCount) ?? defaults.frontBrakePistonCount
        rearBrakePistonCount = try c.decodeIfPresent(Int.self, forKey: .rearBrakePistonCount) ?? defaults.rearBrakePistonCount
        frontBrakeDiscDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .frontBrakeDiscDiameterMillimetres) ?? defaults.frontBrakeDiscDiameterMillimetres
        rearBrakeDiscDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .rearBrakeDiscDiameterMillimetres) ?? defaults.rearBrakeDiscDiameterMillimetres
        mechanicalBrakesEnabled = try c.decodeIfPresent(Bool.self, forKey: .mechanicalBrakesEnabled) ?? defaults.mechanicalBrakesEnabled
        autocrossMechanicalBrakesEnabled = try c.decodeIfPresent(Bool.self, forKey: .autocrossMechanicalBrakesEnabled) ?? defaults.autocrossMechanicalBrakesEnabled
        blendMechanicalWithRegen = try c.decodeIfPresent(Bool.self, forKey: .blendMechanicalWithRegen) ?? defaults.blendMechanicalWithRegen
        mechanicalBrakeMaxDecelerationG = try c.decodeIfPresent(Double.self, forKey: .mechanicalBrakeMaxDecelerationG) ?? defaults.mechanicalBrakeMaxDecelerationG
        suspensionEnabled = try c.decodeIfPresent(Bool.self, forKey: .suspensionEnabled) ?? defaults.suspensionEnabled
        frontSpringRateNPerMM = try c.decodeIfPresent(Double.self, forKey: .frontSpringRateNPerMM) ?? defaults.frontSpringRateNPerMM
        rearSpringRateNPerMM = try c.decodeIfPresent(Double.self, forKey: .rearSpringRateNPerMM) ?? defaults.rearSpringRateNPerMM
        torqueCurve = try c.decodeIfPresent([FormulaStudentTorquePoint].self, forKey: .torqueCurve) ?? defaults.torqueCurve
        torqueCurves = try c.decodeIfPresent([FormulaStudentTorqueCurve].self, forKey: .torqueCurves) ?? []
        motorLoadCollectives = try c.decodeIfPresent([FormulaStudentMotorLoadCollective].self, forKey: .motorLoadCollectives) ?? []
        if torqueCurves.isEmpty {
            let active = FormulaStudentTorqueCurve(name: L("Active motor map"), points: torqueCurve)
            torqueCurves = [active]
            selectedTorqueCurveID = active.id
        } else {
            selectedTorqueCurveID = try c.decodeIfPresent(UUID.self, forKey: .selectedTorqueCurveID) ?? torqueCurves.first?.id
            if let selectedTorqueCurveID,
               let selected = torqueCurves.first(where: { $0.id == selectedTorqueCurveID }) {
                torqueCurve = selected.points
            }
        }
        customTrack = try c.decodeIfPresent([FormulaStudentTrackSample].self, forKey: .customTrack) ?? []
        useCustomTrack = try c.decodeIfPresent(Bool.self, forKey: .useCustomTrack) ?? false
        builtInTrack = try c.decodeIfPresent(FormulaStudentBuiltInTrack.self, forKey: .builtInTrack) ?? defaults.builtInTrack
        optimizationParameter = try c.decodeIfPresent(FormulaStudentOptimizedParameter.self, forKey: .optimizationParameter) ?? defaults.optimizationParameter
        optimizationStart = try c.decodeIfPresent(Double.self, forKey: .optimizationStart) ?? defaults.optimizationStart
        optimizationEnd = try c.decodeIfPresent(Double.self, forKey: .optimizationEnd) ?? defaults.optimizationEnd
        optimizationSamples = try c.decodeIfPresent(Int.self, forKey: .optimizationSamples) ?? defaults.optimizationSamples
        slipSweepStartPercent = try c.decodeIfPresent(Double.self, forKey: .slipSweepStartPercent) ?? defaults.slipSweepStartPercent
        slipSweepEndPercent = try c.decodeIfPresent(Double.self, forKey: .slipSweepEndPercent) ?? defaults.slipSweepEndPercent
        slipSweepSamples = try c.decodeIfPresent(Int.self, forKey: .slipSweepSamples) ?? defaults.slipSweepSamples
        ratioSweepStart = try c.decodeIfPresent(Double.self, forKey: .ratioSweepStart) ?? defaults.ratioSweepStart
        ratioSweepEnd = try c.decodeIfPresent(Double.self, forKey: .ratioSweepEnd) ?? defaults.ratioSweepEnd
        ratioSweepSamples = try c.decodeIfPresent(Int.self, forKey: .ratioSweepSamples) ?? defaults.ratioSweepSamples
        showTrackAnnotations = try c.decodeIfPresent(Bool.self, forKey: .showTrackAnnotations) ?? defaults.showTrackAnnotations
    }

    private enum CodingKeys: String, CodingKey {
        case event, drive, massKg, cdA, clA, frontAeroBalance, aeroTable, batteryCapacityKWh
        case maxBatteryPowerKW, maxRegenPowerKW, enduranceBatteryPowerLimitKW, enduranceMaxRegenPowerKW, enduranceStartingSOCPercent
        case enduranceBatteryTemperatureLimitC, enduranceBatteryTemperatureDerateStartC
        case startingBatteryTemperatureC
        case autocrossMotorTemperatureLimitC, autocrossMotorDerateStartC, startingMotorTemperatureC
        case motorThermalCapacityKJPerC, batteryThermalCapacityKJPerC, coolingPowerAtSpeedKW
        case wheelbaseMetres, wheelDiameterInches, frontWheelInertiaKgM2, rearWheelInertiaKgM2
        case frontTireWidthInches, rearTireWidthInches
        case trackWidthMetres, gearRatio, motorMaxRPM, drivetrainEfficiency, tireFriction
        case allowedDriveSlipPercent, peakDriveSlipPercent, vcuControlsEnabled, controllerVariant
        case frontWeightDistribution, cgHeightMetres, unsprungMassPerCornerKg
        case brakeBalanceFront, mechanicalBrakesEnabled, autocrossMechanicalBrakesEnabled, blendMechanicalWithRegen, mechanicalBrakeMaxDecelerationG, suspensionEnabled
        case frontBrakePistonCount, rearBrakePistonCount
        case frontBrakeDiscDiameterMillimetres, rearBrakeDiscDiameterMillimetres
        case frontSpringRateNPerMM, rearSpringRateNPerMM, torqueCurve, torqueCurves, motorLoadCollectives, selectedTorqueCurveID, customTrack
        case useCustomTrack, builtInTrack, optimizationParameter, optimizationStart, optimizationEnd, optimizationSamples
        case slipSweepStartPercent, slipSweepEndPercent, slipSweepSamples
        case ratioSweepStart, ratioSweepEnd, ratioSweepSamples, showTrackAnnotations
    }
}
