//
//  WorkbenchModel+FEMResultDisplay.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Voxel results can be drawn on the surface of the real part.
    var femHasVoxelResult: Bool {
        guard let count = femNodalResults?.elements.first?.count else { return false }
        return count == 8 || count == 20
    }

    private var femNeedsDisplayMesh: Bool {
        femResultsMesh != nil && femNodalResults != nil && (femSection.isOn || (femShowsRealSurface && femHasVoxelResult))
    }

    /// Rebuilds what the FEM viewer draws. The work runs in the background; while the
    /// section slider moves, only the latest position is built.
    func refreshFEMDisplay(newResults: Bool) {
        if newResults {
            femDisplay = nil
            femDisplayGeneration &+= 1
        }
        guard femNeedsDisplayMesh else {
            femDisplayMesh = nil
            return
        }
        femDisplayIsOutdated = true
        guard !femDisplayIsBuilding else { return }
        femDisplayIsBuilding = true
        Task {
            while femDisplayIsOutdated, femNeedsDisplayMesh, let nodal = femNodalResults {
                femDisplayIsOutdated = false
                let generation = femDisplayGeneration
                let section = femSection
                let prepared = femDisplay
                let quantity = femColorQuantity
                let yield = femEffectiveMaterial?.yieldStrengthPa
                let designSafety = topoSettings.safetyFactor
                let nodeYields = quantity == .safetyFactor ? femNodeYields(nodal) : nil
                let partPath = femShowsRealSurface && femHasVoxelResult && !calculiXCasePath.isEmpty
                    ? URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("geometry.stl").path : nil
                let built = await Task.detached(priority: .userInitiated) { () -> (FEMResultDisplay, ResultsMeshData) in
                    let display = prepared ?? FEMResultDisplay(
                        nodes: nodal.nodeField(quantity: quantity, yieldStrengthPa: yield, designSafetyFactor: designSafety, nodeYields: nodeYields),
                        elements: nodal.elements, part: partPath.flatMap { try? STLAnalyzer().parseSTL(at: $0) })
                    return (display, display.mesh(section: section))
                }.value
                if generation == femDisplayGeneration, femNeedsDisplayMesh {
                    femDisplay = built.0
                    femDisplayMesh = built.1
                }
            }
            femDisplayIsBuilding = false
        }
    }
}
