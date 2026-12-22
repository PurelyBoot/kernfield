//
//  ModuleSimpleModeChoices.swift
//  Kernfield - Open Engineering Workbench
//
//  Large choice-button presets for basic experience level in every shared
//  case-workflow module except FEM (see FEMCaseWorkflow) and CFD.
//  Presets write the regular settings so advanced values and saved cases stay intact.
//

import Foundation

// MARK: - Thermal

extension ThermalAnalysisMode {
    var simpleDetail: String {
        switch self {
        case .steadyLumped: return L("Quick network of bodies exchanging heat until temperatures settle.")
        case .transientLumped: return L("How temperatures in a body network change over time.")
        case .steadyField: return L("Temperature field inside the 3D part (CalculiX).")
        case .transientField: return L("How the 3D temperature field evolves over time.")
        case .conjugateCFD: return L("Heat exchange with a CFD flow region.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .steadyLumped: return "circle.grid.2x2"
        case .transientLumped: return "clock"
        case .steadyField: return "cube.transparent"
        case .transientField: return "cube.transparent.fill"
        case .conjugateCFD: return "wind"
        }
    }

    var isSimpleAvailable: Bool { self != .conjugateCFD }

    static var simpleChoices: [CaseChoiceOption<ThermalAnalysisMode>] {
        allCases.map { mode in
            CaseChoiceOption(
                value: mode,
                title: mode.title,
                detail: mode.simpleDetail,
                systemImage: mode.simpleSystemImage,
                isAvailable: mode.isSimpleAvailable,
                badge: mode == .steadyLumped ? L("Recommended") : (mode.isSimpleAvailable ? nil : L("In preparation"))
            )
        }
    }
}

enum ThermalAmbientChoice: String, CaseIterable, Identifiable {
    case room, warm, cold

    var id: String { rawValue }

    var celsius: Double {
        switch self {
        case .room: return 20
        case .warm: return 35
        case .cold: return 0
        }
    }

    var title: String {
        switch self {
        case .room: return L("Room temperature")
        case .warm: return L("Warm surroundings")
        case .cold: return L("Cold surroundings")
        }
    }

    var detail: String {
        switch self {
        case .room: return L("About 20 °C – typical indoor air.")
        case .warm: return L("About 35 °C – hot day or warm enclosure.")
        case .cold: return L("About 0 °C – outdoor winter air.")
        }
    }

    var systemImage: String {
        switch self {
        case .room: return "house"
        case .warm: return "sun.max"
        case .cold: return "snowflake"
        }
    }

    static func matching(celsius: Double) -> ThermalAmbientChoice? {
        allCases.first { abs($0.celsius - celsius) < 0.5 }
    }
}

// MARK: - Topology optimisation

extension TopologyGeometryStyle {
    var simpleDetail: String {
        switch self {
        case .bionic: return L("Grows struts and ribs along the load paths, like bone. Solved again in every step.")
        case .stressGuided: return L("Only peel lightly loaded skin. Soft organic look.")
        case .triangular: return L("Keep a triangular lattice with a minimum strut thickness.")
        case .circular: return L("Open circular holes that shrink where stress is high.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .bionic: return "leaf"
        case .stressGuided: return "scribble.variable"
        case .triangular: return "triangle"
        case .circular: return "circle.grid.cross"
        }
    }

    static var simpleChoices: [CaseChoiceOption<TopologyGeometryStyle>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .bionic ? L("Recommended") : nil)
        }
    }
}

/// How boldly material may be removed in basic mode. Writes SF + underused threshold.
enum TopologyRemovalChoice: String, CaseIterable, Identifiable {
    case cautious, balanced, bold

    var id: String { rawValue }

    var safetyFactor: Double {
        switch self {
        case .cautious: return 2.0
        case .balanced: return 1.5
        case .bold: return 1.2
        }
    }

    var underutilizedThreshold: Double {
        switch self {
        case .cautious: return 0.15
        case .balanced: return 0.25
        case .bold: return 0.40
        }
    }

    var title: String {
        switch self {
        case .cautious: return L("Cautious")
        case .balanced: return L("Balanced")
        case .bold: return L("Bold")
        }
    }

    var detail: String {
        switch self {
        case .cautious: return L("Keeps more material (safety factor 2.0).")
        case .balanced: return L("Usual first proposal (safety factor 1.5).")
        case .bold: return L("Removes more lightly loaded material (safety factor 1.2).")
        }
    }

    var systemImage: String {
        switch self {
        case .cautious: return "shield"
        case .balanced: return "scalemass"
        case .bold: return "scissors"
        }
    }

    func apply(to settings: inout TopologyOptimizationSettings) {
        settings.safetyFactor = safetyFactor
        settings.underutilizedThreshold = underutilizedThreshold
    }

    static func matching(settings: TopologyOptimizationSettings) -> TopologyRemovalChoice? {
        allCases.first {
            abs($0.safetyFactor - settings.safetyFactor) < 0.05
                && abs($0.underutilizedThreshold - settings.underutilizedThreshold) < 0.02
        }
    }
}

// MARK: - Generative design

extension ManufacturingProcess {
    static var simpleChoices: [CaseChoiceOption<ManufacturingProcess>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.explanation, systemImage: $0.systemImage,
                             badge: $0 == .milling3Axis ? L("Recommended") : nil)
        }
    }
}

// MARK: - Rocket / propulsion

extension RocketCycleType {
    var simpleSystemImage: String {
        switch self {
        case .pressureFed: return "drop.triangle"
        case .gasGenerator: return "flame"
        case .stagedCombustion: return "flame.fill"
        case .fullFlowStaged: return "hurricane"
        case .expander: return "thermometer.snowflake"
        }
    }

    static var simpleChoices: [CaseChoiceOption<RocketCycleType>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.blurb, systemImage: $0.simpleSystemImage,
                             badge: $0 == .gasGenerator ? L("Recommended") : nil)
        }
    }
}

extension RocketPropellantPair {
    var simpleDetail: String {
        switch self {
        case .lo2Lch4: return L("Methane – common for modern reusable engines.")
        case .lo2Lh2: return L("Hydrogen – high Isp, cryogenic handling.")
        case .lo2Rp1: return L("Kerosene – dense, flight-proven.")
        case .n2o4Mmh: return L("Storable hypergolics – ignition on contact.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .lo2Lch4: return "flame"
        case .lo2Lh2: return "snowflake"
        case .lo2Rp1: return "drop.fill"
        case .n2o4Mmh: return "bolt.fill"
        }
    }

    static var simpleChoices: [CaseChoiceOption<RocketPropellantPair>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .lo2Lch4 ? L("Recommended") : nil)
        }
    }
}

extension RocketSolveTarget {
    var simpleDetail: String {
        switch self {
        case .thrustFromPc: return L("You know chamber pressure and expansion – get the thrust.")
        case .pcFromThrust: return L("You know the thrust you need – close on chamber pressure.")
        case .expansionFromAltitude: return L("Match the nozzle exit to ambient pressure.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .thrustFromPc: return "arrow.up.forward"
        case .pcFromThrust: return "gauge.with.dots.needle.67percent"
        case .expansionFromAltitude: return "mountain.2"
        }
    }

    static var simpleChoices: [CaseChoiceOption<RocketSolveTarget>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .thrustFromPc ? L("Recommended") : nil)
        }
    }
}

extension RocketNozzleContourKind {
    var simpleSystemImage: String {
        switch self {
        case .conical: return "triangle"
        case .parabolicBell: return "bell"
        }
    }

    static var simpleChoices: [CaseChoiceOption<RocketNozzleContourKind>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.blurb, systemImage: $0.simpleSystemImage,
                             badge: $0 == .parabolicBell ? L("Recommended") : nil)
        }
    }
}

// MARK: - Gears

extension GearTrainKind {
    var simpleDetail: String {
        switch self {
        case .cylindrical: return L("Two spur gears on fixed centres – simplest train.")
        case .planetary: return L("Sun, planets and ring – compact high ratio.")
        case .fsCompoundFixedCarrier: return L("Formula Student style 1.5-stage compound planetary.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .cylindrical: return "circle.circle"
        case .planetary: return "gearshape.2"
        case .fsCompoundFixedCarrier: return "car.side"
        }
    }

    static var simpleChoices: [CaseChoiceOption<GearTrainKind>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .planetary ? L("Recommended") : nil)
        }
    }
}

enum GearModuleChoice: String, CaseIterable, Identifiable {
    case fine, medium, coarse

    var id: String { rawValue }

    var millimetres: Double {
        switch self {
        case .fine: return 1.0
        case .medium: return 1.5
        case .coarse: return 2.5
        }
    }

    var title: String {
        switch self {
        case .fine: return L("Fine teeth")
        case .medium: return L("Medium teeth")
        case .coarse: return L("Coarse teeth")
        }
    }

    var detail: String {
        switch self {
        case .fine: return L("Module 1.0 mm – compact, quieter, lower torque.")
        case .medium: return L("Module 1.5 mm – usual first pick.")
        case .coarse: return L("Module 2.5 mm – stronger teeth, larger package.")
        }
    }

    var systemImage: String {
        switch self {
        case .fine: return "circle.grid.3x3"
        case .medium: return "circle.grid.2x2"
        case .coarse: return "circle.hexagongrid"
        }
    }

    static func matching(moduleMM: Double) -> GearModuleChoice? {
        allCases.first { abs($0.millimetres - moduleMM) < 0.05 }
    }
}

// MARK: - Formula Student

extension FormulaStudentEvent {
    var simpleDetail: String {
        switch self {
        case .acceleration: return L("Straight 75 m sprint from standstill.")
        case .skidpad: return L("Figure-eight grip circle.")
        case .autocross: return L("One timed lap on a tight course.")
        case .endurance: return L("Long race with energy and temperature limits.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .acceleration: return "flag.checkered"
        case .skidpad: return "arrow.triangle.2.circlepath"
        case .autocross: return "map"
        case .endurance: return "timer"
        }
    }

    static var simpleChoices: [CaseChoiceOption<FormulaStudentEvent>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage)
        }
    }
}

extension FormulaStudentDrive {
    var simpleDetail: String {
        switch self {
        case .rearWheelDrive: return L("Two driven rear motors – typical FS layout.")
        case .allWheelDrive: return L("Four driven corners – more traction, more mass.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .rearWheelDrive: return "car.rear"
        case .allWheelDrive: return "car.side"
        }
    }

    static var simpleChoices: [CaseChoiceOption<FormulaStudentDrive>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .rearWheelDrive ? L("Recommended") : nil)
        }
    }
}

// MARK: - Optimization

extension OptimizationMetric {
    var simpleDetail: String {
        switch self {
        case .mass: return L("Make the part as light as possible.")
        case .volume: return L("Shrink the solid volume.")
        case .cd: return L("Lower the drag coefficient from CFD.")
        case .cl: return L("Raise or lower lift from CFD.")
        case .liftToDrag: return L("Best glide – lift over drag.")
        case .dragForce: return L("Lower absolute drag force.")
        case .maxStress: return L("Keep peak stress low (FEM).")
        case .maxDisplacement: return L("Keep the part from bending too far (FEM).")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .mass: return "scalemass"
        case .volume: return "cube"
        case .cd: return "wind"
        case .cl: return "arrow.up"
        case .liftToDrag: return "airplane"
        case .dragForce: return "arrow.left.and.right"
        case .maxStress: return "waveform.path.ecg"
        case .maxDisplacement: return "arrow.up.and.down"
        }
    }

    static var simpleChoices: [CaseChoiceOption<OptimizationMetric>] {
        allCases.map {
            CaseChoiceOption(value: $0, title: $0.title, detail: $0.simpleDetail, systemImage: $0.simpleSystemImage,
                             badge: $0 == .mass ? L("Recommended") : nil)
        }
    }
}

enum OptimizationSamplingChoice: String, CaseIterable, Identifiable {
    case grid, latin

    var id: String { rawValue }

    var usesLatinHypercube: Bool { self == .latin }

    var title: String {
        switch self {
        case .grid: return L("Full grid")
        case .latin: return L("Latin hypercube")
        }
    }

    var detail: String {
        switch self {
        case .grid: return L("Every combination of the levels – thorough but grows fast.")
        case .latin: return L("Fewer well-spread designs – good first look.")
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.3x3"
        case .latin: return "chart.dots.scatter"
        }
    }

    static func matching(useLatinHypercube: Bool) -> OptimizationSamplingChoice {
        useLatinHypercube ? .latin : .grid
    }
}
