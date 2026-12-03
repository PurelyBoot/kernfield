//
//  FEMElementEstimate.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import SwiftUI

/// Rough FEM DOF / element budget for the voxel (or tet) path, with a traffic light.
struct FEMElementEstimate: Equatable, Sendable {
    var elements: Int
    var level: MeshCellLoadLevel
    var budget: MeshCellBudget
    var hardware: HostHardwareProfile
    /// Requested element size (mm).
    var requestedCellMillimetres: Double
    /// Actual voxel cell after axis capping (mm).
    var effectiveCellMillimetres: Double

    var elementsText: String { elements.formatted(.number.grouping(.automatic)) }

    var isCapped: Bool { effectiveCellMillimetres > requestedCellMillimetres * 1.05 }

    /// Bounding-box fill estimate for organic print meshes (not a solid brick).
    static let organicFillFraction = 0.35

    static func estimate(
        boundingBox: STLBoundingBox,
        elementSizeMillimetres: Double,
        hardware: HostHardwareProfile = .current
    ) -> FEMElementEstimate? {
        guard elementSizeMillimetres > 0 else { return nil }
        let effective = STLMeshPrep.effectiveCellMillimetres(
            boundingBox: boundingBox,
            requestedMillimetres: elementSizeMillimetres
        )
        let dx = max(boundingBox.maxX - boundingBox.minX, effective)
        let dy = max(boundingBox.maxY - boundingBox.minY, effective)
        let dz = max(boundingBox.maxZ - boundingBox.minZ, effective)
        let nx = max(1, Int(ceil(dx / effective)))
        let ny = max(1, Int(ceil(dy / effective)))
        let nz = max(1, Int(ceil(dz / effective)))
        let brick = nx * ny * nz
        let cap = STLMeshPrep.maxCellsPerAxisDefault
            * STLMeshPrep.maxCellsPerAxisDefault
            * STLMeshPrep.maxCellsPerAxisDefault
        let elements = min(Int(Double(brick) * organicFillFraction), cap)
        let budget = MeshCellBudget.forFEMHardware(hardware)
        return FEMElementEstimate(
            elements: elements,
            level: budget.level(for: elements),
            budget: budget,
            hardware: hardware,
            requestedCellMillimetres: elementSizeMillimetres,
            effectiveCellMillimetres: effective
        )
    }
}

extension MeshCellBudget {
    /// FEM hex counts — generous thresholds so fine print meshes stay green/yellow longer.
    static func forFEMHardware(_ hardware: HostHardwareProfile = .current) -> MeshCellBudget {
        let ramFactor = min(max(hardware.ramGigabytes / 16.0, 0.5), 4.0)
        let cpuFactor = min(max(Double(hardware.processorCount) / 8.0, 0.5), 3.0)
        let scale = ramFactor * sqrt(cpuFactor)
        return MeshCellBudget(
            greenMax: Int((250_000.0 * scale).rounded()),
            yellowMax: Int((750_000.0 * scale).rounded()),
            orangeMax: Int((1_500_000.0 * scale).rounded())
        )
    }
}
