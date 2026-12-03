//
//  RocketJetConvergence.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Empirical size of the exhaust plume, used to frame the simulation domain
/// (and therefore the view and the video) around the whole jet.
///
/// - Fully expanded Mach number Mj from Pc / p∞ (isentropic).
/// - Fully expanded jet diameter Dj from the area ratio at Mj.
/// - Shock-cell length after Prandtl–Pack: Lcell ≈ 1.306 · √(Mj² − 1) · Dj.
/// - Supersonic (visible) length after the Witze/Lau-type correlation
///   Ls ≈ (4.2 + 1.1 · Mj²) · Dj, at least four shock cells.
/// Accuracy is roughly ±30 %; the margin in `domain` absorbs that.
struct RocketPlumeEstimate: Equatable, Sendable {
    var fullyExpandedMach: Double
    var jetDiameterMetres: Double
    var exitDiameterMetres: Double
    var shockCellLengthMetres: Double
    var supersonicLengthMetres: Double
    var maximumRadiusMetres: Double

    static let lengthMargin = 1.25
    static let radiusMargin = 1.35
    static let lengthRangeExitDiameters: ClosedRange<Double> = 8...60
    static let radiusRangeExitDiameters: ClosedRange<Double> = 2...10

    static func estimate(performance p: RocketPerformanceResult, gamma g: Double, ambientPressurePa: Double) -> RocketPlumeEstimate {
        let pa = max(1_000, ambientPressurePa)
        let pc = max(p.chamberPressurePa, pa * 1.01)
        let ratio = pow(pc / pa, (g - 1) / g)
        let mj = max(1.01, sqrt(max(0, 2 / (g - 1) * (ratio - 1))))
        let throatDiameter = 2 * sqrt(p.throatAreaM2 / .pi)
        let dj = throatDiameter * sqrt(RocketIdealPerformance.areaRatio(gamma: g, mach: mj))
        let de = 2 * sqrt(p.exitAreaM2 / .pi)
        let cell = 1.306 * sqrt(mj * mj - 1) * dj
        let supersonic = max((4.2 + 1.1 * mj * mj) * dj, 4 * cell)
        // Under-expanded jets bulge to ≈ Dj in the first cell; the mixing
        // layer then grows by roughly 0.06 per unit length on each side.
        let radius = max(de, dj) / 2 + 0.06 * supersonic
        return RocketPlumeEstimate(
            fullyExpandedMach: mj, jetDiameterMetres: dj, exitDiameterMetres: de,
            shockCellLengthMetres: cell, supersonicLengthMetres: supersonic,
            maximumRadiusMetres: radius
        )
    }

    /// Domain length and radius in exit diameters that contain the plume plus margin.
    var domainExitDiameters: (length: Double, radius: Double) {
        let de = max(exitDiameterMetres, 1e-9)
        let length = min(Self.lengthRangeExitDiameters.upperBound,
                         max(Self.lengthRangeExitDiameters.lowerBound, (Self.lengthMargin * supersonicLengthMetres / de).rounded(.up)))
        let radius = min(Self.radiusRangeExitDiameters.upperBound,
                         max(Self.radiusRangeExitDiameters.lowerBound, (Self.radiusMargin * maximumRadiusMetres / de).rounded(.up)))
        return (length, radius)
    }
}

/// Why the transient run stopped.
enum RocketJetStopReason: String, Sendable {
    case converged, maximumTime, fixedDuration

    var title: String {
        switch self {
        case .converged: return L("Converged")
        case .maximumTime: return L("Stopped at maximum time")
        case .fixedDuration: return L("Fixed duration")
        }
    }
}

/// Summary of the steadiness check on the axis.
struct RocketJetConvergenceReport: Sendable {
    var stopReason: RocketJetStopReason
    /// Last windowed relative change (fraction, 0.02 = 2 %), nil if never measured.
    var finalChange: Double?
    var tolerance: Double
    /// (time [s], windowed change) samples after the start-up ramp.
    var history: [(time: Double, change: Double)]
    /// Shock-cell (axis Mach maximum) positions in the last sample [m from the exit].
    var shockCellPositions: [Double]
    /// RMS fluctuation of the axis Mach number about its window mean (fraction).
    var fluctuation: Double?
    /// Length of one averaging window [s].
    var windowDuration: Double
    var estimate: RocketPlumeEstimate

    var isConverged: Bool { stopReason == .converged }
}

/// Watches the Mach number along the axis over a sliding window of samples.
///
/// An inviscid jet never becomes perfectly still: the Mach disk oscillates and
/// shear-layer vortex rings reach the axis. Steadiness is therefore judged
/// statistically: the mean axis Mach profile of the newest `window` samples is
/// compared with the mean of the `window` samples before. Metric: relative L1
/// change of the mean profile in the shock-cell region, combined with the
/// largest shift of the first shock cells (matched to their nearest
/// counterpart) relative to the estimated cell length, weighted so that a
/// 10 % cell shift counts like a 2 % profile change. Steady when the metric is
/// below the tolerance.
struct RocketJetConvergenceMonitor {
    var tolerance: Double
    var window: Int = 4
    var cellLength: Double
    var cellSize: Double
    /// Axis cells inside the shock-cell region (where the metric is evaluated).
    var evaluatedCells: Int
    static let trackedShockCells = 4

    private(set) var profiles: [[Float]] = []
    private(set) var history: [(time: Double, change: Double)] = []
    private(set) var lastPeaks: [Double] = []
    private(set) var windowedChange: Double?
    /// RMS fluctuation about the newest window mean, relative to that mean.
    private(set) var fluctuation: Double?

    init(tolerance: Double, cellLength: Double, cellSize: Double, evaluatedCells: Int, window: Int = 4) {
        self.tolerance = tolerance
        self.cellLength = cellLength
        self.cellSize = cellSize
        self.evaluatedCells = max(8, evaluatedCells)
        self.window = max(1, window)
    }

    var isConverged: Bool {
        guard let windowedChange else { return false }
        return windowedChange < tolerance
    }

    /// Positions [m] of axis Mach maxima that stand out from the following valley.
    static func shockCellPositions(axisMach: [Float], cellSize: Double, limit: Int) -> [Double] {
        guard axisMach.count > 4, let high = axisMach.max(), let low = axisMach.min(), high > low else { return [] }
        let prominence = 0.1 * (high - low)
        var positions: [Double] = []
        var i = 2
        while i < axisMach.count - 2 && positions.count < limit {
            let m = axisMach[i]
            if m >= axisMach[i - 1], m > axisMach[i + 1], m >= axisMach[i - 2], m > axisMach[i + 2] {
                // Descend to the following valley; require a dip of `prominence`.
                var j = i + 1
                while j < axisMach.count - 1 && axisMach[j + 1] <= axisMach[j] { j += 1 }
                if m - axisMach[j] >= prominence {
                    positions.append((Double(i) + 0.5) * cellSize)
                }
                i = j
            } else {
                i += 1
            }
        }
        return positions
    }

    private func mean(_ slice: ArraySlice<[Float]>) -> [Float] {
        var sum = [Float](repeating: 0, count: evaluatedCells)
        for profile in slice {
            for k in 0..<min(evaluatedCells, profile.count) { sum[k] += profile[k] }
        }
        let n = Float(max(1, slice.count))
        return sum.map { $0 / n }
    }

    /// Adds a sample; returns the windowed change once two full windows exist.
    @discardableResult
    mutating func add(time: Double, axisMach full: [Float]) -> Double? {
        var profile = Array(full.prefix(evaluatedCells))
        if profile.count < evaluatedCells { profile += Array(repeating: profile.last ?? 0, count: evaluatedCells - profile.count) }
        profiles.append(profile)
        if profiles.count > 2 * window { profiles.removeFirst(profiles.count - 2 * window) }
        guard profiles.count == 2 * window else { return nil }
        let older = mean(profiles[0..<window])
        let newer = mean(profiles[window...])
        var difference = 0.0, magnitude = 0.0
        for k in 0..<evaluatedCells {
            difference += Double(abs(newer[k] - older[k]))
            magnitude += Double(abs(older[k]))
        }
        let profileChange = difference / max(magnitude, 1e-12)
        let oldPeaks = Self.shockCellPositions(axisMach: older, cellSize: cellSize, limit: Self.trackedShockCells)
        let newPeaks = Self.shockCellPositions(axisMach: newer, cellSize: cellSize, limit: Self.trackedShockCells)
        lastPeaks = newPeaks
        let shift: Double
        if oldPeaks.isEmpty && newPeaks.isEmpty {
            shift = 0
        } else if oldPeaks.isEmpty || newPeaks.isEmpty {
            shift = 1
        } else {
            shift = oldPeaks.map { old in newPeaks.map { abs($0 - old) }.min()! }.max()! / max(cellLength, cellSize)
        }
        var variance = 0.0
        for profile in profiles[window...] {
            for k in 0..<evaluatedCells { let d = Double(profile[k] - newer[k]); variance += d * d }
        }
        let meanMagnitude = magnitude / Double(evaluatedCells)
        fluctuation = (variance / Double(window * evaluatedCells)).squareRoot() / max(meanMagnitude, 1e-12)
        let change = max(profileChange, 0.2 * shift)
        windowedChange = change
        history.append((time, change))
        return change
    }
}
