//
//  MeshCellEstimate.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import SwiftUI

struct HostHardwareProfile: Equatable, Sendable {
    var ramBytes: UInt64
    var processorCount: Int

    var ramGigabytes: Double { Double(ramBytes) / 1_073_741_824.0 }

    static var current: HostHardwareProfile {
        HostHardwareProfile(
            ramBytes: ProcessInfo.processInfo.physicalMemory,
            processorCount: ProcessInfo.processInfo.activeProcessorCount
        )
    }
}

/// Traffic-light thresholds scaled from OpenFOAMed baselines using host RAM/CPU.
struct MeshCellBudget: Equatable, Sendable {
    /// green < this
    var greenMax: Int
    /// yellow < this
    var yellowMax: Int
    /// orange < this; otherwise red
    var orangeMax: Int

    var summary: String {
        L("green < \(greenMax.formatted()) · yellow < \(yellowMax.formatted()) · orange < \(orangeMax.formatted())")
    }

    static func forHardware(_ hardware: HostHardwareProfile = .current) -> MeshCellBudget {
        // OpenFOAMed baselines assumed ~16 GB / 8 cores workstation.
        let ramFactor = min(max(hardware.ramGigabytes / 16.0, 0.5), 4.0)
        let cpuFactor = min(max(Double(hardware.processorCount) / 8.0, 0.5), 3.0)
        // Memory dominates mesh cost; CPU helps snappy/solver wall time.
        let scale = ramFactor * sqrt(cpuFactor)

        return MeshCellBudget(
            greenMax: Int((1_000_000.0 * scale).rounded()),
            yellowMax: Int((5_000_000.0 * scale).rounded()),
            orangeMax: Int((10_000_000.0 * scale).rounded())
        )
    }

    func level(for cellCount: Int) -> MeshCellLoadLevel {
        if cellCount < greenMax { return .green }
        if cellCount < yellowMax { return .yellow }
        if cellCount < orangeMax { return .orange }
        return .red
    }
}

enum MeshCellLoadLevel: String, Sendable {
    case green, yellow, orange, red

    var color: Color {
        switch self {
        case .green: return .green
        case .yellow: return .yellow
        case .orange: return .orange
        case .red: return .red
        }
    }

    var title: String {
        switch self {
        case .green: return L("Comfortable")
        case .yellow: return L("Elevated")
        case .orange: return L("Heavy")
        case .red: return L("Very heavy")
        }
    }
}

struct MeshCellEstimate: Equatable, Sendable {
    var cellsX: Int
    var cellsY: Int
    var cellsZ: Int
    var total: Int
    var finalMeshLow: Int
    var finalMeshHigh: Int
    var level: MeshCellLoadLevel
    var budget: MeshCellBudget
    var hardware: HostHardwareProfile
    /// Set for block-structured (H/C) backgrounds; `cellsX/Y/Z` are then the
    /// equivalent Cartesian counts and `total` is the real block sum.
    var blockCount: Int? = nil

    var totalText: String { total.formatted(.number.grouping(.automatic)) }
    var finalMeshRangeText: String {
        "\(finalMeshLow.formatted(.number.grouping(.automatic)))–\(finalMeshHigh.formatted(.number.grouping(.automatic)))"
    }

    var detailText: String {
        if let blockCount { return L("\(blockCount) blocks") }
        return "\(cellsX) × \(cellsY) × \(cellsZ)"
    }

    static func estimate(
        domain: ComputationalDomain,
        cellSizeMillimetres: Double,
        characteristicLengthMetres: Double = 1,
        hardware: HostHardwareProfile = .current,
        backgroundLayout: CFDBlockMeshLayout? = nil
    ) -> MeshCellEstimate? {
        guard cellSizeMillimetres > 0 else { return nil }
        let nx = max(1, Int(ceil(domain.length / cellSizeMillimetres)))
        let ny = max(1, Int(ceil(domain.width / cellSizeMillimetres)))
        let nz = max(1, Int(ceil(domain.height / cellSizeMillimetres)))
        let total = backgroundLayout?.cellCount ?? nx * ny * nz
        let bands = OpenFOAMSnappyRefinement.distanceBands(
            characteristicLengthMetres: characteristicLengthMetres,
            domain: domain,
            backgroundCellSizeMillimetres: cellSizeMillimetres
        )
        let baseCellMetres = cellSizeMillimetres / 1000
        let boxVolume = max(1e-12, domain.length * domain.width * domain.height)
        let bodyScale = max(characteristicLengthMetres, 1e-3)
        let refinementRadius = (bands.last?.distanceMetres ?? bodyScale) + bodyScale * 0.12
        let refinedVolumeFraction = min(0.45, max(0.015, (4.0 / 3.0 * .pi * pow(refinementRadius, 3)) / boxVolume))
        // Levels 1–3 contribute +7, +56, +448 cells per background cell in a
        // fully covered region. Surface levels 2–4 are concentrated near the
        // geometry, so use a coverage factor rather than multiplying the box.
        let distanceRefinementMultiplier = 1 + refinedVolumeFraction * (56 - 1)
        let surfaceAndFeatureAllowance = max(0.08, min(0.65, 0.18 * bodyScale / max(baseCellMetres, 1e-6)))
        let layerAllowance = 0.04
        let lowFactor = 1 + (distanceRefinementMultiplier - 1) * 0.55 + surfaceAndFeatureAllowance * 0.45 + layerAllowance
        let highFactor = 1 + (distanceRefinementMultiplier - 1) * 1.45 + surfaceAndFeatureAllowance * 1.25 + layerAllowance * 2
        let finalLow = max(total, Int(Double(total) * lowFactor))
        let finalHigh = max(finalLow, Int(Double(total) * highFactor))
        let budget = MeshCellBudget.forHardware(hardware)
        return MeshCellEstimate(
            cellsX: nx,
            cellsY: ny,
            cellsZ: nz,
            total: total,
            finalMeshLow: finalLow,
            finalMeshHigh: finalHigh,
            level: budget.level(for: finalHigh),
            budget: budget,
            hardware: hardware,
            blockCount: backgroundLayout?.blocks.count
        )
    }
}
