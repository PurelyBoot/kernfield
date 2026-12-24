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

    /// Uniform tetrahedra: a regular one fills 0.118·h³, meshes about 0.15·h³.
    /// Curvature and local refinement come on top.
    static func tetrahedra(volumeCubicMillimetres volume: Double?, boundingBox box: STLBoundingBox, elementSizeMillimetres h: Double,
                           hardware: HostHardwareProfile = .current) -> FEMElementEstimate? {
        guard h > 0 else { return nil }
        let solid = volume ?? box.length * box.width * box.height * organicFillFraction
        let count = min(solid / (0.15 * h * h * h), 1e9)
        let hexes = MeshCellBudget.forFEMHardware(hardware)
        // A ten-node tetrahedron costs about 1.5 nodes, a hexahedron about 1.
        let budget = MeshCellBudget(greenMax: hexes.greenMax / 2, yellowMax: hexes.yellowMax / 2, orangeMax: hexes.orangeMax / 2)
        return FEMElementEstimate(elements: Int(count), level: budget.level(for: Int(count)), budget: budget, hardware: hardware,
                                  requestedCellMillimetres: h, effectiveCellMillimetres: h)
    }

    /// One element per print line and one or two layers.
    static func printLines(_ fill: PrintedFill, layersPerCell: Int, hardware: HostHardwareProfile = .current) -> FEMElementEstimate {
        let count = fill.lineElementEstimate(layersPerCell: layersPerCell), budget = MeshCellBudget.forFEMHardware(hardware), width = fill.lineWidth ?? 0.45
        return FEMElementEstimate(elements: count, level: budget.level(for: count), budget: budget, hardware: hardware,
                                  requestedCellMillimetres: width, effectiveCellMillimetres: width)
    }

    static func estimate(
        boundingBox: STLBoundingBox,
        elementSizeMillimetres: Double,
        hardware: HostHardwareProfile = .current
    ) -> FEMElementEstimate? {
        guard elementSizeMillimetres > 0 else { return nil }
        let effective = STLMeshPrep.effectiveCellMillimetres(
            boundingBox: boundingBox,
            requestedMillimetres: elementSizeMillimetres,
            maxCellsPerAxis: STLMeshPrep.femMaxCellsPerAxis,
            maxGridCells: STLMeshPrep.femMaxGridCells
        )
        let dx = max(boundingBox.maxX - boundingBox.minX, effective)
        let dy = max(boundingBox.maxY - boundingBox.minY, effective)
        let dz = max(boundingBox.maxZ - boundingBox.minZ, effective)
        let nx = max(1, Int(ceil(dx / effective)))
        let ny = max(1, Int(ceil(dy / effective)))
        let nz = max(1, Int(ceil(dz / effective)))
        let brick = nx * ny * nz
        let elements = min(Int(Double(brick) * organicFillFraction), STLMeshPrep.femMaxGridCells)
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
