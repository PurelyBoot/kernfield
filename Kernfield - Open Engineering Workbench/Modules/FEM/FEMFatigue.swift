//
//  FEMFatigue.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum FEMMeanStressCorrection: String, CaseIterable, Identifiable, Codable, Sendable {
    case goodman
    case gerber
    case none

    var id: String { rawValue }
    var title: String {
        switch self {
        case .goodman: return L("Goodman")
        case .gerber: return L("Gerber")
        case .none: return L("None (fully reversed)")
        }
    }
}

/// One block of a load sequence: the static load case scaled to an amplitude
/// and a mean value, applied for `cycles` cycles.
struct FEMFatigueBlock: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// σ_a = amplitudeFactor · σ(load case).
    var amplitudeFactor: Double
    /// σ_m = meanFactor · σ(load case); negative for a compressive mean.
    var meanFactor: Double
    var cycles: Double
}

/// Damage of amplitudes below the endurance limit.
enum FEMMinerRule: String, CaseIterable, Identifiable, Codable, Sendable {
    /// None.
    case original
    /// The S-N line continues with its slope k.
    case elementary
    /// The line continues with 2k − 1 (Haibach), usual for variable amplitudes.
    case haibach

    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return L("Miner original (no damage below the limit)")
        case .elementary: return L("Miner elementary (slope k continues)")
        case .haibach: return L("Miner modified after Haibach (slope 2k − 1)")
        }
    }
}

struct FEMFatigueSettings: Codable, Equatable, Sendable {
    /// Fixed default (stable block ID), also the neutral value in solved-input signatures.
    static let standard = FEMFatigueSettings()

    var isEnabled = false
    var correction: FEMMeanStressCorrection = .goodman
    /// Fraction of Sut reached at 10³ cycles (Shigley Fig. 6-18, 0.77…0.9).
    var lowCycleFraction = 0.9
    /// Product of the Marin factors (surface, size, load, temperature, reliability).
    var marinFactor = 1.0
    /// Nil: Miner's original rule.
    var minerRule: FEMMinerRule? = nil
    /// Von Mises with the sign of the dominant principal stress; nil = unsigned.
    var usesSignedStress: Bool? = nil
    /// Counted CSV signal; replaces the blocks.
    var spectrum: FEMLoadSpectrum? = nil
    var activeBlocks: [FEMFatigueBlock] { spectrum?.blocks ?? blocks }
    var blocks: [FEMFatigueBlock] = [FEMFatigueBlock(name: L("Block 1"), amplitudeFactor: 1, meanFactor: 0, cycles: 1e6)]
}

/// Stress-life (S-N) curve after Shigley: S_f = a·N^b between 10³ cycles and the
/// fatigue strength S_e at N_e; above N_e the curve is flat when the material has
/// an endurance limit (steel), otherwise it continues.
struct FEMSNCurve: Equatable, Sendable {
    var ultimatePa: Double
    var fatigueStrengthPa: Double
    var fatigueCycles: Double
    var lowCycleFraction: Double
    var hasEnduranceLimit: Bool
    /// True when S_e was estimated from Sut instead of taken from the material.
    var isEstimated: Bool
    var minerRule = FEMMinerRule.original
    /// Points of a measured S–N curve, scaled by the Marin factor; empty for the two-point line.
    var measured: [MaterialReferenceCurve.Point] = []

    /// Intercept of S_f = a·N^b through (10³, f·Sut) and (N_e, S_e).
    /// The Shigley shortcut a = (f·Sut)²/S_e holds only for N_e = 10⁶; aluminium
    /// and other non-ferrous curves use N_e = 5·10⁸ and need the general form.
    var a: Double { lowCycleFraction * ultimatePa / pow(1e3, b) }
    var b: Double { -log10(lowCycleFraction * ultimatePa / fatigueStrengthPa) / log10(fatigueCycles / 1e3) }

    /// Fatigue strength at N cycles.
    func strength(atCycles n: Double) -> Double {
        if measured.count >= 2 {
            if n >= measured[measured.count - 1].x, hasEnduranceLimit { return fatigueStrengthPa }
            let (p, slope) = segment { $0.x >= n }
            return p.stressPa * pow(max(n, 1) / p.x, slope)
        }
        if hasEnduranceLimit && n >= fatigueCycles { return fatigueStrengthPa }
        return a * pow(max(n, 1e3), b)
    }

    /// Straight piece of the measured curve in log–log scale that ends at the first point past the wanted one; the end pieces continue.
    private func segment(_ isPast: (MaterialReferenceCurve.Point) -> Bool) -> (MaterialReferenceCurve.Point, Double) {
        let i = min(max(measured.firstIndex(where: isPast) ?? measured.count - 1, 1), measured.count - 1)
        let a = measured[i - 1], c = measured[i]
        return (c, min(log(c.stressPa / a.stressPa) / log(c.x / a.x), -1e-4))
    }

    /// Cycles to failure at a fully reversed amplitude (∞ below the endurance limit).
    func cycles(atAmplitude stress: Double) -> Double {
        guard stress > 0 else { return .infinity }
        if hasEnduranceLimit && stress <= fatigueStrengthPa {
            switch minerRule {
            case .original: return .infinity
            case .elementary: break
            case .haibach:
                let slope = measured.count >= 2 ? segment { _ in false }.1 : b
                return fatigueCycles * pow(fatigueStrengthPa / stress, -2 / slope - 1)
            }
        }
        if measured.count >= 2 {
            let (p, slope) = segment { $0.stressPa <= stress }
            return p.x * pow(stress / p.stressPa, 1 / slope)
        }
        return pow(stress / a, 1 / b)
    }

    enum Failure: LocalizedError {
        case noUltimateStrength(String)
        case noFatigueData(String)
        var errorDescription: String? {
            switch self {
            case .noUltimateStrength(let name):
                return L("\(name) has no ultimate tensile strength Rm. Enter Rm in Materials to assess fatigue.")
            case .noFatigueData(let name):
                return L("\(name) has no fatigue strength and none can be estimated for this material class. Enter σ_W in Materials.")
            }
        }
    }

    /// Curve for a catalog or custom material, scaled by the Marin factor.
    init(material: EngineeringMaterial, lowCycleFraction: Double = 0.9, marinFactor: Double = 1) throws {
        guard let sut = material.ultimateTensileStrengthPa, sut > 0 else { throw Failure.noUltimateStrength(material.name) }
        let family = material.family.lowercased()
        let steel = family.contains("steel") || family.contains("stahl")
        var strength = material.fatigueStrengthPa
        var cycles = material.fatigueStrengthCycles ?? 1e6
        var estimated = false
        if strength == nil, material.category == .metals {
            estimated = true
            if steel {
                // Shigley eq. 6-8: S'e = 0.5 Sut up to 1400 MPa.
                strength = min(0.5 * sut, 700e6)
                cycles = 1e6
            } else {
                // Non-ferrous metals have no endurance limit; ≈ 0.4 Sut at 5·10⁸ cycles.
                strength = 0.4 * sut
                cycles = 5e8
            }
        }
        if let curve = material.stressLifeReference, curve.isUsable(kind: .stressLife), let last = curve.points.last,
           zip(curve.points, curve.points.dropFirst()).allSatisfy({ $0.stressPa >= $1.stressPa && $1.stressPa > 0 }) {
            // For steel a curve up to 10⁶ cycles or more ends at the endurance limit.
            let factor = max(marinFactor, 1e-3)
            self.init(ultimatePa: sut, fatigueStrengthPa: last.stressPa * factor, fatigueCycles: last.x, lowCycleFraction: lowCycleFraction,
                      hasEnduranceLimit: steel && last.x >= 1e6)
            measured = curve.points.map { .init(x: $0.x, stressPa: $0.stressPa * factor) }
            return
        }
        guard let strength, strength > 0 else { throw Failure.noFatigueData(material.name) }
        self.init(ultimatePa: sut, fatigueStrengthPa: strength * max(marinFactor, 1e-3), fatigueCycles: cycles,
                  lowCycleFraction: lowCycleFraction, hasEnduranceLimit: steel || cycles <= 1e7, isEstimated: estimated)
    }

    init(ultimatePa: Double, fatigueStrengthPa: Double, fatigueCycles: Double, lowCycleFraction: Double,
         hasEnduranceLimit: Bool, isEstimated: Bool = false) {
        self.ultimatePa = ultimatePa
        self.fatigueStrengthPa = fatigueStrengthPa
        self.fatigueCycles = fatigueCycles
        self.lowCycleFraction = lowCycleFraction
        self.hasEnduranceLimit = hasEnduranceLimit
        self.isEstimated = isEstimated
    }
}

enum FEMFatigue {
    /// Equivalent fully reversed amplitude. Compressive means are not credited (Shigley).
    static func equivalentAmplitude(amplitude: Double, mean: Double, ultimate: Double,
                                    correction: FEMMeanStressCorrection) -> Double {
        let amplitude = abs(amplitude)
        guard mean > 0, correction != .none else { return amplitude }
        let ratio = mean / ultimate
        guard ratio < 1 else { return .infinity }
        switch correction {
        case .goodman: return amplitude / (1 - ratio)
        case .gerber: return amplitude / (1 - ratio * ratio)
        case .none: return amplitude
        }
    }

    /// Goodman fatigue safety factor for infinite (or N_e) life: 1/n = σa/Se + σm/Sut.
    static func goodmanSafetyFactor(amplitude: Double, mean: Double, curve: FEMSNCurve) -> Double {
        let utilisation = abs(amplitude) / curve.fatigueStrengthPa + max(mean, 0) / curve.ultimatePa
        return utilisation > 0 ? 1 / utilisation : .infinity
    }

    /// Palmgren–Miner damage of one sequence of blocks at a point with stress `stress`.
    static func damage(stress: Double, blocks: [FEMFatigueBlock], curve: FEMSNCurve,
                       correction: FEMMeanStressCorrection) -> Double {
        blocks.reduce(0) { sum, block in
            let sar = equivalentAmplitude(amplitude: block.amplitudeFactor * stress, mean: block.meanFactor * stress,
                                          ultimate: curve.ultimatePa, correction: correction)
            let life = sar.isFinite ? curve.cycles(atAmplitude: sar) : 0
            return sum + (life.isInfinite ? 0 : (life > 0 ? max(block.cycles, 0) / life : .infinity))
        }
    }

    /// Damage for many nodes. A long spectrum on a large mesh is evaluated on
    /// 2000 stress steps, rounded up to the next step (conservative by 0.05 %).
    static func damage(stresses: [Double], blocks: [FEMFatigueBlock], curve: FEMSNCurve, correction: FEMMeanStressCorrection) -> [Double] {
        let steps = 2000
        guard blocks.count * stresses.count > 200_000, stresses.count > 2 * steps else {
            return stresses.map { damage(stress: $0, blocks: blocks, curve: curve, correction: correction) }
        }
        func table(_ limit: Double) -> [Double] {
            limit == 0 ? [] : (0...steps).map {
                damage(stress: limit * Double($0) / Double(steps), blocks: blocks, curve: curve, correction: correction)
            }
        }
        let high = max(stresses.max() ?? 0, 0), low = min(stresses.min() ?? 0, 0)
        let positive = table(high), negative = table(low)
        return stresses.map { stress in
            if stress == 0 { return 0 }
            let limit = stress > 0 ? high : low
            let index = min(steps, Int((stress / limit * Double(steps)).rounded(.up)))
            return stress > 0 ? positive[index] : negative[index]
        }
    }

    struct Result: Equatable, Sendable {
        var curve: FEMSNCurve
        /// Miner damage per node for one pass of the sequence.
        var damage: [Double]
        var worstNodeIndex: Int?
        var worstDamage: Double
        /// Sequence repetitions until D = 1 (∞ when no block damages the part).
        var sequenceRepetitions: Double
        /// Smallest Goodman safety factor of the first block.
        var minimumSafetyFactor: Double
        var notes: [String]
    }

    static func assess(results: FEMNodalResults, material: EngineeringMaterial, settings: FEMFatigueSettings) throws -> Result {
        var curve = try FEMSNCurve(material: material, lowCycleFraction: settings.lowCycleFraction, marinFactor: settings.marinFactor)
        curve.minerRule = settings.minerRule ?? .original
        let isSigned = settings.usesSignedStress ?? false
        let stresses = results.nodes.map { (isSigned ? $0.stress?.signedVonMises : nil) ?? $0.vonMises ?? 0 }
        let blocks = settings.activeBlocks
        let damage = Self.damage(stresses: stresses, blocks: blocks, curve: curve, correction: settings.correction)
        let worst = damage.indices.max { damage[$0] < damage[$1] }
        let worstDamage = worst.map { damage[$0] } ?? 0
        var safety = Double.infinity
        // The first block, or the largest cycle of a counted spectrum.
        if let first = blocks.first {
            for peak in [stresses.max() ?? 0, stresses.min() ?? 0] where peak != 0 {
                safety = min(safety, goodmanSafetyFactor(amplitude: first.amplitudeFactor * peak, mean: first.meanFactor * peak, curve: curve))
            }
        }
        var notes = [isSigned
            ? L("Von Mises stress with the sign of the largest principal stress; no critical-plane assessment.")
            : L("Von Mises equivalent stress with the sign of the mean factor; no multiaxial or critical-plane assessment.")]
        if settings.spectrum != nil {
            notes.append(L("All stresses follow the one signal in proportion. Preload, press fits and contact do not scale that way."))
        }
        if !curve.measured.isEmpty, let reference = material.stressLifeReference {
            notes.append(L("S–N curve of the material: \(reference.state), \(reference.source)."))
            if reference.basis?.isLowerBound != true { notes.append(L("The S–N curve is not marked as a lower bound. With a mean curve about half of all parts fail earlier.")) }
        }
        if curve.isEstimated {
            notes.append(L("Fatigue strength estimated from Rm (Shigley): enter a measured σ_W in Materials for a real assessment."))
        }
        return Result(curve: curve, damage: damage, worstNodeIndex: worst, worstDamage: worstDamage,
                      sequenceRepetitions: worstDamage > 0 ? 1 / worstDamage : .infinity,
                      minimumSafetyFactor: safety, notes: notes)
    }
}
