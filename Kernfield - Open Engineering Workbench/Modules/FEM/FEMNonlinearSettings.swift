//
//  FEMNonlinearSettings.swift
//  Kernfield - Open Engineering Workbench
//
//  Options beyond linear isotropic elasticity and the CalculiX material cards
//  they produce: large deformation, plasticity, direction-dependent stiffness.
//

import Foundation
import simd

enum FEMAxis: String, CaseIterable, Identifiable, Codable, Sendable {
    case x = "X", y = "Y", z = "Z"
    var id: String { rawValue }
    var index: Int { self == .x ? 0 : self == .y ? 1 : 2 }
    var vector: SIMD3<Double> { SIMD3((0..<3).map { $0 == index ? 1.0 : 0 }) }
}

struct FEMNonlinearSettings: Codable, Equatable, Sendable {
    /// Equilibrium on the deformed shape (*STEP, NLGEOM).
    var largeDeformation = false
    /// Yielding with isotropic hardening (*PLASTIC).
    var plasticity = false
    /// Direction-dependent stiffness of printed parts and laminates.
    var directionalStiffness = false
    /// Direction 1 of the material: fibre or first in-plane direction.
    var primaryAxis: FEMAxis = .x
    /// Direction 3: build direction of a print, thickness of a laminate.
    var normalAxis: FEMAxis = .z
    var bucklingModeCount = 3

    /// *PLASTIC uses the finite-strain theory, so it always runs with NLGEOM.
    var isNonlinear: Bool { largeDeformation || plasticity }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        largeDeformation = try c.decodeIfPresent(Bool.self, forKey: .largeDeformation) ?? false
        plasticity = try c.decodeIfPresent(Bool.self, forKey: .plasticity) ?? false
        directionalStiffness = try c.decodeIfPresent(Bool.self, forKey: .directionalStiffness) ?? false
        primaryAxis = try c.decodeIfPresent(FEMAxis.self, forKey: .primaryAxis) ?? .x
        normalAxis = try c.decodeIfPresent(FEMAxis.self, forKey: .normalAxis) ?? .z
        bucklingModeCount = try c.decodeIfPresent(Int.self, forKey: .bucklingModeCount) ?? 3
    }

    /// What prevents this combination, nil when it can be solved.
    func problem(material: EngineeringMaterial?, kind: FEMAnalysisKind) -> String? {
        if plasticity, kind == .staticLinear {
            if (material?.yieldStrengthPa ?? 0) <= 0 { return L("Plasticity needs a yield strength in the material.") }
            if directionalStiffness { return L("Plasticity and direction-dependent stiffness cannot be combined; the hardening data is isotropic.") }
        }
        if directionalStiffness {
            if primaryAxis == normalAxis { return L("Direction 1 and direction 3 of the material must differ.") }
            if FEMMaterialCards.orthotropicConstants(material) == nil { return L("This material has no usable direction-dependent stiffness values. Choose an anisotropic material or switch the option off.") }
        }
        return nil
    }
}

enum FEMMaterialCards {
    struct Orthotropic: Equatable, Sendable {
        var e1, e2, e3, nu12, nu13, nu23, g12, g13, g23: Double

        /// Positive strain energy for every load (positive definite compliance).
        var isStable: Bool {
            guard [e1, e2, e3, g12, g13, g23].allSatisfy({ $0 > 0 && $0.isFinite }) else { return false }
            let nu21 = nu12 * e2 / e1, nu31 = nu13 * e3 / e1, nu32 = nu23 * e3 / e2
            return nu12 * nu21 < 1 && nu13 * nu31 < 1 && nu23 * nu32 < 1
                && 1 - nu12 * nu21 - nu23 * nu32 - nu13 * nu31 - 2 * nu21 * nu32 * nu13 > 1e-9
        }
    }

    /// Engineering constants from the directional moduli. The catalog holds one
    /// Poisson ratio: it is taken as the major one of each pair (stiffer
    /// direction first), which keeps the stiffness matrix positive definite for
    /// ν < 0.5. Missing shear moduli are estimated as √(EᵢEⱼ)/2(1+ν).
    static func orthotropicConstants(_ material: EngineeringMaterial?) -> Orthotropic? {
        guard let material, let moduli = material.youngsModulusDirectionalPa, moduli.hasAny else { return nil }
        let e1 = moduli.v1 ?? material.youngsModulusPa
        let e2 = moduli.v2 ?? e1, e3 = moduli.v3 ?? e2
        guard e1 > 0, e2 > 0, e3 > 0 else { return nil }
        if material.poissonsRatioDirectional?.hasAny == true || material.shearModulusDirectionalPa?.hasAny == true { return complete(material, e1: e1, e2: e2, e3: e3) }
        let nu = min(max(material.poissonsRatio, 0), 0.49)
        func ratio(_ a: Double, _ b: Double) -> Double { a >= b ? nu : nu * a / b }
        func shear(_ a: Double, _ b: Double) -> Double { (a * b).squareRoot() / (2 * (1 + nu)) }
        let g12 = material.shearModulusPa ?? shear(e1, e2)
        return Orthotropic(e1: e1, e2: e2, e3: e3, nu12: ratio(e1, e2), nu13: ratio(e1, e3), nu23: ratio(e2, e3),
                           g12: g12, g13: min(g12, shear(e1, e3)), g23: min(g12, shear(e2, e3)))
    }

    /// With own values per direction; a gap is estimated as in the simple case. nil if no material can be like that.
    private static func complete(_ m: EngineeringMaterial, e1: Double, e2: Double, e3: Double) -> Orthotropic? {
        let nu = min(max(m.poissonsRatio, 0), 0.49)
        func ratio(_ own: Double?, _ a: Double, _ b: Double) -> Double { own ?? (a >= b ? nu : nu * a / b) }
        func shear(_ own: Double?, _ a: Double, _ b: Double) -> Double { own ?? (a * b).squareRoot() / (2 * (1 + nu)) }
        let g = m.shearModulusDirectionalPa, n = m.poissonsRatioDirectional
        let c = Orthotropic(e1: e1, e2: e2, e3: e3, nu12: ratio(n?.v1, e1, e2), nu13: ratio(n?.v2, e1, e3), nu23: ratio(n?.v3, e2, e3),
                            g12: shear(g?.v1 ?? m.shearModulusPa, e1, e2), g13: shear(g?.v2, e1, e3), g23: shear(g?.v3, e2, e3))
        return c.isStable ? c : nil
    }

    /// (true stress, equivalent plastic strain) with strictly rising strain,
    /// starting at first yield. Prefers a measured curve, then the tangent
    /// modulus; without either the material hardens by E/1000 only.
    static func hardeningCurve(_ material: EngineeringMaterial) -> [(stress: Double, strain: Double)] {
        guard let yield = material.yieldStrengthPa, yield > 0 else { return [] }
        let e = material.youngsModulusPa
        if let reference = material.stressStrainReference, reference.isUsable(kind: .stressStrain) {
            var curve: [(stress: Double, strain: Double)] = [(yield, 0)]
            for point in reference.points {
                let stress = point.stressPa * (1 + point.x)
                let strain = log(1 + point.x) - stress / e
                if strain > curve[curve.count - 1].strain + 1e-5, stress >= curve[curve.count - 1].stress { curve.append((stress, strain)) }
            }
            if curve.count >= 2 { return curve }
        }
        let tangent = min(material.plasticTangentModulusPa ?? e / 1000, 0.9 * e)
        let slope = e * tangent / (e - tangent)
        var end = max(0.02, (material.elongationAtBreakPercent ?? 10) / 100)
        if let ultimate = material.ultimateTensileStrengthPa, ultimate > yield, slope > 0 {
            // No hardening beyond the true stress at Rm.
            end = min(end, max(1e-4, (ultimate * (1 + end) - yield) / slope))
        }
        return [(yield, 0), (yield + slope * end, end)]
    }

    /// Cards up to and including *SOLID SECTION. With a temperature, every
    /// property is listed over the temperature points of the material.
    static func lines(material: EngineeringMaterial, settings: FEMNonlinearSettings, plastic: Bool,
                      temperature: FEMTemperatureSettings? = nil, usesTable: Bool = true,
                      elementSet: String = "Eall", number: Int = 1) -> [String] {
        var lines: [String] = []
        var section = "*SOLID SECTION, ELSET=\(elementSet), MATERIAL=Mat\(number)"
        let constants = settings.directionalStiffness ? orthotropicConstants(material) : nil
        if constants != nil {
            let a = settings.primaryAxis.vector
            let b = simd_cross(settings.normalAxis.vector, a)
            lines.append("*ORIENTATION, NAME=Or\(number), SYSTEM=RECTANGULAR")
            lines.append(String(format: "%g, %g, %g, %g, %g, %g", a.x, a.y, a.z, b.x, b.y, b.z))
            section += ", ORIENTATION=Or\(number)"
        }
        let rows = temperature?.points(for: material, usesTable: usesTable) ?? []
        // One entry without temperature for a constant material.
        let states: [(point: FEMTemperaturePoint?, suffix: String)] = rows.isEmpty
            ? [(nil, "")] : rows.map { ($0, String(format: ", %.6g", $0.celsius)) }
        lines.append("*MATERIAL, NAME=Mat\(number)")
        if let c = constants {
            lines.append("*ELASTIC, TYPE=ENGINEERING CONSTANTS")
            for state in states {
                let f = (state.point?.youngsModulusPa ?? material.youngsModulusPa) / material.youngsModulusPa
                lines.append(String(format: "%.8g, %.8g, %.8g, %.8g, %.8g, %.8g, %.8g, %.8g", c.e1 * f, c.e2 * f, c.e3 * f, c.nu12, c.nu13, c.nu23, c.g12 * f, c.g13 * f))
                lines.append(String(format: "%.8g", c.g23 * f) + state.suffix)
            }
        } else {
            lines.append("*ELASTIC")
            for state in states {
                lines.append(String(format: "%.8g, %.8g", state.point?.youngsModulusPa ?? material.youngsModulusPa, material.poissonsRatio) + state.suffix)
            }
        }
        if plastic {
            lines.append("*PLASTIC")
            for state in states {
                let f = (state.point?.yieldStrengthPa).flatMap { y in material.yieldStrengthPa.map { y / $0 } } ?? 1
                for point in hardeningCurve(material) { lines.append(String(format: "%.8g, %.8g", point.stress * f, point.strain) + state.suffix) }
            }
        }
        if let temperature, rows.contains(where: { $0.thermalExpansionPerK != nil }) {
            lines.append(String(format: "*EXPANSION, ZERO=%.6g", temperature.referenceCelsius))
            for state in states { lines.append(String(format: "%.8g", state.point?.thermalExpansionPerK ?? 0) + state.suffix) }
        }
        lines.append("*DENSITY")
        lines.append(String(format: "%.8g", material.densityKgM3))
        lines.append(section)
        return lines
    }
}

/// Normal stress along each material direction against its own strength,
/// e.g. layer adhesion of a printed part along the build direction.
struct FEMDirectionalUtilisation: Identifiable, Equatable, Sendable {
    var id: Int { direction }
    /// 1…3 as in the material.
    var direction: Int
    var axis: FEMAxis
    var tensionPa: Double
    var tensileStrengthPa: Double?
    var compressionPa: Double
    var compressiveStrengthPa: Double?

    /// Largest stress ÷ strength; nil without strength data.
    var utilisation: Double? {
        let parts = [tensileStrengthPa.map { tensionPa / $0 }, compressiveStrengthPa.map { compressionPa / $0 }].compactMap { $0 }
        return parts.max()
    }

    static func evaluate(results: FEMNodalResults, material: EngineeringMaterial, settings: FEMNonlinearSettings) -> [FEMDirectionalUtilisation] {
        guard settings.directionalStiffness, settings.primaryAxis != settings.normalAxis,
              let tension = results.tensileStress, let compression = results.compressiveStress else { return [] }
        let second = FEMAxis.allCases.first { $0 != settings.primaryAxis && $0 != settings.normalAxis }!
        let t = material.tensileStrengthDirectionalPa, c = material.compressiveStrengthDirectionalPa
        let tensile = [t?.v1, t?.v2 ?? t?.v1, t?.v3], compressive = [c?.v1, c?.v2 ?? c?.v1, c?.v3]
        return [settings.primaryAxis, second, settings.normalAxis].enumerated().map { offset, axis in
            FEMDirectionalUtilisation(direction: offset + 1, axis: axis, tensionPa: tension[axis.index],
                                      tensileStrengthPa: tensile[offset], compressionPa: compression[axis.index],
                                      compressiveStrengthPa: compressive[offset])
        }
    }
}

extension FEMModalResults {
    /// Buckling factor table of job.dat: `mode  factor` per line.
    static func bucklingFactors(dat text: String) -> [Int: Double] {
        var result: [Int: Double] = [:]
        var inTable = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let compact = raw.filter { !$0.isWhitespace }
            if compact.contains("BUCKLINGFACTOROUTPUT") { inTable = true; continue }
            guard inTable else { continue }
            let tokens = raw.split(whereSeparator: \.isWhitespace)
            guard tokens.count == 2, let mode = Int(tokens[0]), let factor = Double(tokens[1]) else { continue }
            result[mode] = factor
        }
        return result
    }

    /// Mode shapes of a *BUCKLE step; `frequencyHz` holds the load factor.
    /// The FRD may start with the static solution, so the shapes are the last N.
    static func readBuckling(casePath: String) throws -> FEMModalResults {
        let folder = URL(fileURLWithPath: casePath)
        let frdURL = folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).frd")
        guard FileManager.default.fileExists(atPath: frdURL.path) else { throw CalculiXResultsReaderError.frdMissing(frdURL.path) }
        let dat = try String(contentsOf: folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).dat"), encoding: .utf8)
        return try buckling(frd: CalculiXFRDBlocks(text: String(contentsOf: frdURL, encoding: .utf8)), dat: dat)
    }

    static func buckling(frd: CalculiXFRDBlocks, dat: String) throws -> FEMModalResults {
        let factors = bucklingFactors(dat: dat).sorted { $0.key < $1.key }
        guard !factors.isEmpty else { throw Failure.noBucklingFactors }
        var frd = frd
        let shapes = frd.blocks(named: "DISP").suffix(factors.count)
        frd.blocks = Array(shapes)
        var result = try FEMModalResults(frd: frd, dat: nil, rigidBodyCutoffHz: nil)
        result.isBuckling = true
        for index in result.modes.indices {
            result.modes[index].number = factors[index].key
            result.modes[index].frequencyHz = factors[index].value
        }
        return result
    }
}
