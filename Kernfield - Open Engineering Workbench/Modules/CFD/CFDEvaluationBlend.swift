//
//  CFDEvaluationBlend.swift
//  Kernfield - Open Engineering Workbench
//
//  "Blending" of evaluation methods: a weighted mean of several estimates of
//  the *same* quantity (e.g. Cd as last value, time-weighted window mean and
//  trailing mean). Only estimates with identical quantity, unit and reference
//  (reference area, force directions, source file) can be combined. The raw
//  estimates are kept unchanged next to the blended value.
//
//  Rules (fixed, tested in CFDEvaluationBlendTests):
//  - Weights are relative, must be finite and ≥ 0, and are normalised to sum 1.
//  - A method with weight 0 is shown but never enters the value or the spread
//    (even a non-finite raw value is then ignored).
//  - Missing data: a method without a usable estimate (empty history, empty
//    averaging window) is omitted, and the remaining weights are renormalised.
//    If no weighted estimate remains, blending fails instead of guessing.
//  - Each method may appear only once; the result is independent of input order
//    (fixed method order, deterministic summation).
//  - The blended value always lies between the smallest and largest weighted
//    estimate.
//
//  Term note: elsewhere in Kernfield "blend" only appears as the RK2 stage
//  average in RocketJetEulerSolver (time integration) and as a render blend
//  mode. Neither is an evaluation method, so this definition does not clash.
//

import Foundation

enum CFDEvaluationQuantity: String, CaseIterable, Identifiable, Codable, Sendable {
    case cd = "Cd"
    case cl = "Cl"

    var id: String { rawValue }
    var unit: String { "1" }
}

enum CFDEvaluationMethod: String, CaseIterable, Identifiable, Codable, CodingKeyRepresentable, Sendable {
    /// Last written coefficient sample.
    case latest
    /// Δt-weighted mean over the averaging window (second half of the run).
    case windowMean
    /// Arithmetic mean of the trailing 10 % of samples (at least 10).
    case trailingMean

    var id: String { rawValue }

    var title: String {
        switch self {
        case .latest: return L("Last value")
        case .windowMean: return L("Time-weighted mean (second half)")
        case .trailingMean: return L("Mean of the last 10 % of samples")
        }
    }
}

/// One evaluation of a quantity, never modified by blending.
struct CFDEvaluationEstimate: Identifiable, Equatable, Sendable {
    let method: CFDEvaluationMethod
    let quantity: CFDEvaluationQuantity
    let unit: String
    /// Everything the value is normalised by or projected on. Estimates are
    /// only combinable if this matches exactly.
    let reference: String
    let value: Double
    let sampleCount: Int

    var id: String { "\(quantity.rawValue).\(method.rawValue)" }
}

struct CFDEvaluationBlendSettings: Equatable, Codable, Sendable {
    var isEnabled = false
    /// Relative weights per method (normalised when blending).
    var weights: [CFDEvaluationMethod: Double] = [.latest: 0, .windowMean: 1, .trailingMean: 1]

    func weight(_ method: CFDEvaluationMethod) -> Double { weights[method] ?? 0 }
}

struct CFDEvaluationContribution: Identifiable, Equatable, Sendable {
    let estimate: CFDEvaluationEstimate
    /// Normalised weight (sum over all contributions = 1).
    let weight: Double
    /// 0 for unweighted methods, so a non-finite raw value never shows up here.
    var contribution: Double { weight > 0 ? weight * estimate.value : 0 }
    var id: String { estimate.id }
}

struct CFDEvaluationBlendResult: Equatable, Sendable {
    let quantity: CFDEvaluationQuantity
    let unit: String
    let reference: String
    let value: Double
    let contributions: [CFDEvaluationContribution]
    /// Largest minus smallest weighted estimate: a rough method uncertainty.
    let spread: Double
}

enum CFDEvaluationBlendError: LocalizedError, Equatable {
    case noEstimates
    case mixedQuantities
    case mixedUnits
    case mixedReferences
    case invalidWeight(String)
    case zeroWeights
    case nonFiniteValue(String)
    case duplicateMethod(String)

    var errorDescription: String? {
        switch self {
        case .noEstimates: return L("No evaluations available to blend.")
        case .mixedQuantities: return L("Only evaluations of the same quantity can be blended.")
        case .mixedUnits: return L("Only evaluations with the same unit can be blended.")
        case .mixedReferences: return L("Only evaluations with the same reference (area, directions, source) can be blended.")
        case .invalidWeight(let method): return L("Weight for \(method) must be a finite number ≥ 0.")
        case .zeroWeights: return L("At least one weight must be greater than zero.")
        case .nonFiniteValue(let method): return L("\(method) has no finite value.")
        case .duplicateMethod(let method): return L("\(method) appears more than once.")
        }
    }
}

enum CFDEvaluationBlender {
    static func blend(
        _ estimates: [CFDEvaluationEstimate],
        weights: [CFDEvaluationMethod: Double]
    ) -> Result<CFDEvaluationBlendResult, CFDEvaluationBlendError> {
        guard !estimates.isEmpty else { return .failure(.noEstimates) }
        // Fixed method order makes the summation independent of input order.
        let order = Dictionary(uniqueKeysWithValues: CFDEvaluationMethod.allCases.enumerated().map { ($1, $0) })
        let sorted = estimates.sorted { order[$0.method]! < order[$1.method]! }
        let first = sorted[0]
        guard sorted.allSatisfy({ $0.quantity == first.quantity }) else { return .failure(.mixedQuantities) }
        guard sorted.allSatisfy({ $0.unit == first.unit }) else { return .failure(.mixedUnits) }
        guard sorted.allSatisfy({ $0.reference == first.reference }) else { return .failure(.mixedReferences) }
        var seen = Set<CFDEvaluationMethod>()
        for estimate in sorted {
            guard seen.insert(estimate.method).inserted else { return .failure(.duplicateMethod(estimate.method.title)) }
            let w = weights[estimate.method] ?? 0
            guard w.isFinite, w >= 0 else { return .failure(.invalidWeight(estimate.method.title)) }
            if w > 0, !estimate.value.isFinite { return .failure(.nonFiniteValue(estimate.method.title)) }
        }
        let raw = sorted.map { weights[$0.method] ?? 0 }
        let maxWeight = raw.max() ?? 0
        guard maxWeight > 0 else { return .failure(.zeroWeights) }
        // Only rescale when the plain sum would overflow, so ordinary weights
        // normalise exactly (1:3 → 0.25 / 0.75).
        let plainTotal = raw.reduce(0, +)
        let scaled = plainTotal.isFinite ? raw : raw.map { $0 / maxWeight }
        let total = scaled.reduce(0, +)
        let contributions = zip(sorted, scaled).map { CFDEvaluationContribution(estimate: $0, weight: $1 / total) }
        let used = contributions.filter { $0.weight > 0 }
        let values = used.map(\.estimate.value)
        let low = values.min()!, high = values.max()!
        // Weight-0 entries are skipped, so a non-finite unweighted raw value cannot leak in;
        // clamping removes rounding excursions outside the weighted range.
        let value = min(max(used.reduce(0) { $0 + $1.contribution }, low), high)
        return .success(CFDEvaluationBlendResult(
            quantity: first.quantity,
            unit: first.unit,
            reference: first.reference,
            value: value,
            contributions: contributions,
            spread: high - low
        ))
    }
}

extension ForceCoefficientsResult {
    /// Reference shared by all estimates read from this result.
    var evaluationReference: String {
        String(format: "Aref %.6g m² · drag %@ · lift %@ · %@",
               referenceArea, dragDirection ?? "–", liftDirection ?? "–", sourceFile)
    }

    /// The three evaluation methods applied to the unchanged coefficient history.
    func evaluationEstimates(for quantity: CFDEvaluationQuantity) -> [CFDEvaluationEstimate] {
        let key: KeyPath<ForceCoefficientSample, Double> = quantity == .cd ? \.cd : \.cl
        guard !history.isEmpty else {
            let value = quantity == .cd ? cd : cl
            return [CFDEvaluationEstimate(method: .latest, quantity: quantity, unit: quantity.unit,
                                          reference: evaluationReference, value: value, sampleCount: 1)]
        }
        let window = isTimeAveraged ? averagingWindow : Array(history.suffix(max(history.count / 2, 1)))
        let trailing = Array(history.suffix(max(10, history.count / 10)))
        func estimate(_ method: CFDEvaluationMethod, _ value: Double, _ count: Int) -> CFDEvaluationEstimate {
            CFDEvaluationEstimate(method: method, quantity: quantity, unit: quantity.unit,
                                  reference: evaluationReference, value: value, sampleCount: count)
        }
        var estimates = [estimate(.latest, history.last![keyPath: key], 1)]
        // Missing data: an empty averaging window (start time after the last
        // sample) yields no estimate rather than a fabricated 0.
        if !window.isEmpty {
            let mean = ForceCoeffsReader.timeWeightedMean(window)
            estimates.append(estimate(.windowMean, quantity == .cd ? mean.cd : mean.cl, window.count))
        }
        let trailingMean = trailing.map { $0[keyPath: key] }.reduce(0, +) / Double(trailing.count)
        estimates.append(estimate(.trailingMean, trailingMean, trailing.count))
        return estimates
    }
}
