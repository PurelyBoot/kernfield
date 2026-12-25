//
//  FEMAssemblySettings.swift
//  Kernfield - Open Engineering Workbench
//
//  Mechanical-engineering boundary conditions: contact between parts, press
//  fits, preloaded bolts, bearings, rotation and temperature.
//

import Foundation
import simd

// MARK: Contact

enum FEMContactKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case bonded, frictionless, frictional
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bonded: return L("Bonded")
        case .frictionless: return L("Frictionless contact")
        case .frictional: return L("Contact with friction")
        }
    }
}

/// Overrides the default for one pair of parts.
struct FEMContactPairSetting: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// Part numbers as listed after meshing (1-based, bodyA < bodyB).
    var bodyA: Int
    var bodyB: Int
    var kind: FEMContactKind
    var friction: Double = 0.15
    /// Press fit: effective interference on the diameter [mm]. The CAD parts
    /// share the nominal diameter.
    var interferenceMillimetres: Double = 0
}

struct FEMContactSettings: Codable, Equatable, Sendable {
    /// False: touching parts of a STEP assembly are merged into one solid.
    var isEnabled = false
    var defaultKind: FEMContactKind = .frictional
    var friction = 0.15
    /// Largest gap at which two surfaces count as a contact pair [mm].
    var searchToleranceMillimetres = 0.1
    var pairs: [FEMContactPairSetting] = []

    func setting(_ a: Int, _ b: Int) -> FEMContactPairSetting {
        let low = min(a, b), high = max(a, b)
        return pairs.first { $0.bodyA == low && $0.bodyB == high }
            ?? FEMContactPairSetting(bodyA: low, bodyB: high, kind: defaultKind, friction: friction)
    }
}

/// Name and material of one part of an assembly.
struct FEMBodySetting: Codable, Equatable, Identifiable, Sendable {
    var id: Int { body }
    var body: Int
    var name: String = ""
    /// Nil uses the material of the analysis.
    var materialID: UUID?
}

// MARK: Bolts

enum FEMBoltClass: String, CaseIterable, Identifiable, Codable, Sendable {
    case c8_8 = "8.8", c10_9 = "10.9", c12_9 = "12.9"
    var id: String { rawValue }
    /// Minimum 0.2 % proof stress [MPa], ISO 898-1 (8.8 for d ≤ 16 mm: 640).
    func proofStress(diameter: Double) -> Double {
        switch self {
        case .c8_8: return diameter > 16 ? 660 : 640
        case .c10_9: return 940
        case .c12_9: return 1100
        }
    }
}

/// ISO metric coarse thread with the head size of a hexagon or cap screw.
struct FEMThreadSize: Equatable, Identifiable, Sendable {
    var id: String { name }
    var name: String
    var diameter: Double
    var pitch: Double
    /// Outer diameter of the head bearing area [mm].
    var headDiameter: Double

    /// Pitch and core diameter, ISO 724 / ISO 68-1.
    var pitchDiameter: Double { diameter - 0.649519 * pitch }
    var coreDiameter: Double { diameter - 1.226869 * pitch }
    /// Stress area A_s = π/4·((d₂+d₃)/2)² [mm²].
    var stressArea: Double { .pi / 4 * pow((pitchDiameter + coreDiameter) / 2, 2) }
    var coreArea: Double { .pi / 4 * coreDiameter * coreDiameter }
    var nominalArea: Double { .pi / 4 * diameter * diameter }

    static let all: [FEMThreadSize] = [
        .init(name: "M4", diameter: 4, pitch: 0.7, headDiameter: 7),
        .init(name: "M5", diameter: 5, pitch: 0.8, headDiameter: 8.5),
        .init(name: "M6", diameter: 6, pitch: 1, headDiameter: 10),
        .init(name: "M8", diameter: 8, pitch: 1.25, headDiameter: 13),
        .init(name: "M10", diameter: 10, pitch: 1.5, headDiameter: 16),
        .init(name: "M12", diameter: 12, pitch: 1.75, headDiameter: 18),
        .init(name: "M14", diameter: 14, pitch: 2, headDiameter: 21),
        .init(name: "M16", diameter: 16, pitch: 2, headDiameter: 24),
        .init(name: "M20", diameter: 20, pitch: 2.5, headDiameter: 30),
        .init(name: "M24", diameter: 24, pitch: 3, headDiameter: 36),
        .init(name: "M30", diameter: 30, pitch: 3.5, headDiameter: 45),
    ]
    static func named(_ name: String) -> FEMThreadSize { all.first { $0.name == name } ?? all[3] }
}

/// A bolt without its own mesh: an axial spring between the mean displacement
/// of the head seat and that of the nut seat or thread, tightened to a preload.
struct FEMBolt: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var headRegion: FEMFaceRegion
    /// Nut seat or threaded bore.
    var threadRegion: FEMFaceRegion
    var threadName = "M8"
    var boltClass: FEMBoltClass = .c8_8
    var preloadNewtons: Double = 10_000
    /// Friction in the thread and under the head for the torque conversion.
    var friction = 0.12
    /// Only the ring under the head of a large picked face carries the load.
    var limitsToHead = true

    var thread: FEMThreadSize { .named(threadName) }

    /// Tightening torque for the preload [N·m], VDI 2230:
    /// M = F·(0.16·P + 0.58·d₂·µ + D_Km/2·µ).
    var tighteningTorque: Double { preloadNewtons * Self.torqueArm(thread, friction: friction) / 1000 }

    static func torqueArm(_ t: FEMThreadSize, friction: Double) -> Double {
        let head: Double = (t.headDiameter + 1.1 * t.diameter) / 4 * friction
        return 0.16 * t.pitch + 0.58 * t.pitchDiameter * friction + head
    }

    /// Assembly preload at 90 % of the proof stress including torsion [N], VDI 2230 eq. for F_MTab.
    static func assemblyPreload(_ t: FEMThreadSize, boltClass: FEMBoltClass, friction: Double) -> Double {
        let d0 = (t.pitchDiameter + t.coreDiameter) / 2
        let lead: Double = t.pitch / (.pi * t.pitchDiameter)
        let twist: Double = 1.5 * t.pitchDiameter / d0 * (lead + 1.155 * friction)
        return t.stressArea * 0.9 * boltClass.proofStress(diameter: t.diameter) / (1 + 3 * twist * twist).squareRoot()
    }

    /// Axial stiffness [N/m] for a clamping length [m]: head, shank in thread
    /// diameter, engaged thread and nut in series (VDI 2230, fully threaded screw).
    static func stiffness(_ t: FEMThreadSize, clampLengthMetres: Double, youngsModulus: Double = 205e9) -> Double {
        let d = t.diameter / 1000, core = t.coreArea * 1e-6, nominal = t.nominalArea * 1e-6
        let ends: Double = (0.4 * d + 0.4 * d) / nominal
        let threadPart: Double = (0.5 * d + max(clampLengthMetres, 0)) / core
        return youngsModulus / (ends + threadPart)
    }
}

// MARK: Bearings

/// Bearing seat supported by its mean displacement. The ring may deform and
/// turn; nothing is clamped node by node.
struct FEMBearing: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Codable, Sendable {
        case fixed, floating
        var id: String { rawValue }
        var title: String { self == .fixed ? L("Fixed bearing (radial + axial)") : L("Floating bearing (radial)") }
    }

    var id = UUID()
    var name: String
    var region: FEMFaceRegion
    var kind: Kind = .fixed
    /// 0 = rigid [N/µm].
    var radialStiffness = 0.0
    var axialStiffness = 0.0
    /// Roller bearings and bearing pairs also resist tilting.
    var resistsTilting = false
    /// Stops rotation about the axis, e.g. at the driven end.
    var locksRotation = false

    /// A bearing sits on a cylinder; a flat flange needs a fixed support.
    var hasFlatSeat: Bool {
        let isSingleFace = (region.cadFaceReferences?.count ?? 1) <= 1
        return isSingleFace && region.cadFaceReference?.isPlanar == true || (region.normalCoherence ?? 0) > 0.9999
    }

    static func seatProblem(name: String) -> String {
        L("Bearing “\(name)” sits on a flat face, but a bearing needs a cylindrical seat. To hold a flat face, use a fixed support.")
    }
}

// MARK: Rotation

struct FEMRotationLoad: Codable, Equatable, Sendable {
    var revolutionsPerMinute: Double = 1000
    /// Axis from a coordinate system; otherwise the vector and point below.
    var coordinateSystemID: UUID?
    var axisX = 0.0, axisY = 0.0, axisZ = 1.0
    /// Point on the axis [mm].
    var originX = 0.0, originY = 0.0, originZ = 0.0

    var angularVelocity: Double { revolutionsPerMinute * 2 * .pi / 60 }

    func resolved(in systems: [FEMCoordinateSystem]) -> (axis: SIMD3<Double>, origin: SIMD3<Double>)? {
        if let coordinateSystemID {
            guard let system = systems.first(where: { $0.id == coordinateSystemID }) else { return nil }
            return (system.basis.z, system.origin)
        }
        let axis = SIMD3(axisX, axisY, axisZ)
        guard simd_length(axis) > 1e-12 else { return nil }
        return (simd_normalize(axis), SIMD3(originX, originY, originZ))
    }
}

// MARK: Temperature

struct FEMTemperaturePoint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var celsius: Double
    var youngsModulusPa: Double
    var yieldStrengthPa: Double?
    var thermalExpansionPerK: Double?
}

enum FEMTemperatureSource: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Room-temperature values of the material.
    case constant
    /// Reduction factors of EN 1993-1-2 (steel) and EN 1999-1-2 (aluminium).
    case eurocode
    /// Temperature table stored with the material.
    case material
    case table

    var id: String { rawValue }
    var title: String {
        switch self {
        case .constant: return L("Constant (room temperature values)")
        case .eurocode: return L("Eurocode reduction factors")
        case .material: return L("Table of the material")
        case .table: return L("Own table")
        }
    }
}

struct FEMTemperatureSettings: Codable, Equatable, Sendable {
    var isEnabled = false
    /// Stress-free temperature [°C].
    var referenceCelsius = 20.0
    var operatingCelsius = 100.0
    var source: FEMTemperatureSource = .eurocode
    var table: [FEMTemperaturePoint] = []

    /// Properties over temperature, ascending; empty when none are known.
    func points(for material: EngineeringMaterial, usesTable: Bool = true) -> [FEMTemperaturePoint] {
        if source == .table, usesTable, !table.isEmpty { return table.sorted { $0.celsius < $1.celsius } }
        // Parts keep their own table when the main material uses the one entered here.
        if source == .material || (source == .table && !usesTable), let own = Self.ownTable(material) { return own }
        if source == .eurocode || (source == .table && !usesTable), let curve = Self.eurocode(material) {
            return curve.map { row in
                FEMTemperaturePoint(celsius: row.t, youngsModulusPa: material.youngsModulusPa * row.e,
                                    yieldStrengthPa: material.yieldStrengthPa.map { $0 * row.y },
                                    thermalExpansionPerK: material.thermalExpansionPerK)
            }
        }
        return [FEMTemperaturePoint(celsius: referenceCelsius, youngsModulusPa: material.youngsModulusPa,
                                    yieldStrengthPa: material.yieldStrengthPa, thermalExpansionPerK: material.thermalExpansionPerK)]
    }

    /// Material values interpolated at a temperature; constant outside the table.
    func properties(of material: EngineeringMaterial, at celsius: Double, usesTable: Bool = true) -> FEMTemperaturePoint {
        let rows = points(for: material, usesTable: usesTable)
        guard let first = rows.first, let last = rows.last else {
            return FEMTemperaturePoint(celsius: celsius, youngsModulusPa: material.youngsModulusPa, yieldStrengthPa: material.yieldStrengthPa)
        }
        if celsius <= first.celsius { return first }
        if celsius >= last.celsius { return last }
        let upper = rows.firstIndex { $0.celsius >= celsius }!
        let a = rows[upper - 1], b = rows[upper]
        let f = (celsius - a.celsius) / max(b.celsius - a.celsius, 1e-9)
        func mix(_ x: Double?, _ y: Double?) -> Double? {
            guard let x, let y else { return x ?? y }
            return x + (y - x) * f
        }
        return FEMTemperaturePoint(celsius: celsius, youngsModulusPa: mix(a.youngsModulusPa, b.youngsModulusPa)!,
                                   yieldStrengthPa: mix(a.yieldStrengthPa, b.yieldStrengthPa),
                                   thermalExpansionPerK: mix(a.thermalExpansionPerK, b.thermalExpansionPerK))
    }

    /// Material with the values at operating temperature, for safety factors.
    func effectiveMaterial(_ material: EngineeringMaterial, usesTable: Bool = true) -> EngineeringMaterial {
        guard isEnabled else { return material }
        let p = properties(of: material, at: operatingCelsius, usesTable: usesTable)
        var out = material
        out.youngsModulusPa = p.youngsModulusPa
        out.yieldStrengthPa = p.yieldStrengthPa
        out.thermalExpansionPerK = p.thermalExpansionPerK
        return out
    }

    func problem(material: EngineeringMaterial?) -> String? {
        guard isEnabled, let material else { return nil }
        let values = points(for: material)
        if values.contains(where: { !($0.youngsModulusPa > 0) || !$0.celsius.isFinite }) {
            return L("The temperature table needs a Young's modulus above 0 in every row.")
        }
        if Set(values.map(\.celsius)).count != values.count { return L("The temperature table lists a temperature twice.") }
        if operatingCelsius != referenceCelsius, values.contains(where: { $0.thermalExpansionPerK == nil }) {
            return L("The material has no thermal expansion coefficient. Enter one in Materials or in the temperature table.")
        }
        return nil
    }

    /// True when the operating temperature lies outside the known values.
    func isExtrapolated(_ material: EngineeringMaterial) -> Bool {
        let rows = points(for: material)
        guard isEnabled, rows.count > 1, let first = rows.first, let last = rows.last else { return false }
        return operatingCelsius < first.celsius || operatingCelsius > last.celsius
    }

    /// Rows of the material's table; gaps are filled from the neighbouring temperatures, columns without any value from room temperature.
    static func ownTable(_ material: EngineeringMaterial) -> [FEMTemperaturePoint]? {
        let rows = (material.temperatureTable ?? []).filter { $0.youngsModulusPa != nil || $0.yieldStrengthPa != nil || $0.expansionPerK != nil }
        guard !rows.isEmpty else { return nil }
        return rows.sorted { $0.celsius < $1.celsius }.map { row in
            FEMTemperaturePoint(celsius: row.celsius,
                                youngsModulusPa: material.tabulated(.youngsModulus, at: row.celsius) ?? material.youngsModulusPa,
                                yieldStrengthPa: material.tabulated(.yieldStrength, at: row.celsius) ?? material.yieldStrengthPa,
                                thermalExpansionPerK: material.tabulated(.expansion, at: row.celsius) ?? material.thermalExpansionPerK)
        }
    }

    /// Factors on E and on the yield / proof strength.
    static func eurocode(_ material: EngineeringMaterial) -> [(t: Double, e: Double, y: Double)]? {
        let family = material.family.lowercased()
        if family.contains("steel") || family.contains("stahl") {
            // EN 1993-1-2, table 3.1: k_E and the proportional limit k_p, which
            // is the value to compare elastic stresses with.
            return [(20, 1, 1), (100, 1, 1), (200, 0.9, 0.807), (300, 0.8, 0.613), (400, 0.7, 0.42), (500, 0.6, 0.36), (600, 0.31, 0.18)]
        }
        if family.contains("alumin") {
            // EN 1999-1-2: E from table 2, k_0.2 lower bound of the listed alloys (table 1b).
            return [(20, 1, 1), (100, 0.97, 0.9), (150, 0.93, 0.75), (200, 0.86, 0.5), (250, 0.78, 0.23), (300, 0.68, 0.11), (350, 0.54, 0.06)]
        }
        return nil
    }
}
