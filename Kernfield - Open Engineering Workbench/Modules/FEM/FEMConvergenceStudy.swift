//
//  FEMConvergenceStudy.swift
//  Kernfield - Open Engineering Workbench
//
//  The same analysis on several meshes, with Richardson extrapolation.
//

import Foundation
import simd

struct FEMConvergenceStudy: Codable, Equatable, Sendable {
    struct Level: Codable, Equatable, Identifiable, Sendable {
        enum Status: String, Codable, Sendable { case queued, running, done, failed, cancelled }
        var id = UUID()
        var elementSizeMillimetres: Double
        var status: Status = .queued
        var message: String?
        var casePath: String?
        var nodeCount: Int?
        var maxDisplacementMillimetres: Double?
        var maxVonMisesMPa: Double?
        /// Von Mises stress at the probe point [MPa].
        var probeVonMisesMPa: Double?
    }

    enum Quantity: String, CaseIterable, Identifiable, Codable, Sendable {
        case displacement, maxVonMises, probeVonMises
        var id: String { rawValue }
        var title: String {
            switch self {
            case .displacement: return L("Largest displacement")
            case .maxVonMises: return L("Largest von Mises stress")
            case .probeVonMises: return L("von Mises stress at the probe point")
            }
        }
        var unit: String { self == .displacement ? "mm" : "MPa" }
        func value(_ level: Level) -> Double? {
            switch self {
            case .displacement: return level.maxDisplacementMillimetres
            case .maxVonMises: return level.maxVonMisesMPa
            case .probeVonMises: return level.probeVonMisesMPa
            }
        }
    }

    var levels: [Level]
    /// Fixed point [mm]; maxima at sharp corners never converge.
    var probe: [Double]?

    /// Coarse → fine, each level finer by the ratio; the current size is the middle one of three.
    static func suggested(elementSize: Double, count: Int = 3, ratio: Double = 1.5) -> FEMConvergenceStudy {
        let n = max(3, min(count, 6))
        return FEMConvergenceStudy(levels: (0..<n).map { Level(elementSizeMillimetres: elementSize * pow(ratio, Double(1 - $0))) })
    }

    var finished: [Level] {
        levels.filter { $0.status == .done && ($0.nodeCount ?? 0) > 0 }.sorted { ($0.nodeCount ?? 0) < ($1.nodeCount ?? 0) }
    }

    /// From the three finest meshes; the ratio follows the node counts because
    /// Gmsh and curvature refinement do not halve every edge.
    func richardson(_ quantity: Quantity) -> CFDRichardsonExtrapolation? {
        let last = finished.suffix(3)
        let values = last.compactMap(quantity.value)
        guard last.count == 3, values.count == 3 else { return nil }
        let n = last.map { Double($0.nodeCount!) }
        return CFDRichardsonExtrapolation(coarse: values[0], medium: values[1], fine: values[2],
                                          ratio21: cbrt(n[2] / n[1]), ratio32: cbrt(n[1] / n[0]))
    }

    /// Change between the two finest meshes [%].
    func lastChangePercent(_ quantity: Quantity) -> Double? {
        let values = finished.suffix(2).compactMap(quantity.value)
        guard values.count == 2, values[1] != 0 else { return nil }
        return abs(values[1] - values[0]) / abs(values[1]) * 100
    }

    var csv: String {
        func text(_ value: Double?) -> String { value.map { String(format: "%.6g", $0) } ?? "" }
        return "element_size_mm,nodes,max_displacement_mm,max_von_mises_MPa,probe_von_mises_MPa,status\n" + levels.map {
            [text($0.elementSizeMillimetres), $0.nodeCount.map(String.init) ?? "", text($0.maxDisplacementMillimetres), text($0.maxVonMisesMPa),
             text($0.probeVonMisesMPa), $0.status.rawValue].joined(separator: ",") + "\n"
        }.joined()
    }
}
