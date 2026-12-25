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

    /// Designs a print may have been made from: the one noted at its import, else every
    /// part of the project.
    private var femDesignCandidates: [FEMPartSurface.Candidate] {
        func path(_ relative: String) -> String {
            relative.hasPrefix("/") ? relative : (projectBundleURL?.appendingPathComponent(relative).path ?? relative)
        }
        let active = activeGeometryReference
        var result: [FEMPartSurface.Candidate] = []
        if let design = active?.designRelativePath, let scale = active?.designScale {
            result.append(.init(name: URL(fileURLWithPath: design).lastPathComponent, path: path(design), scale: scale))
        }
        result += project.geometryReferences.filter { $0.toolpathRelativePath == nil && $0.voxelRelativePath == nil && $0.id != active?.id }.suffix(12)
            .map { .init(name: $0.displayName, path: path($0.relativePath), scale: nil) }
        return result
    }

    /// What the colours lie on, for the line below the switch.
    var femSurfaceNote: String? {
        guard femShowsRealSurface, let display = femDisplay else { return nil }
        guard display.showsRealSurface else { return L("The geometry does not match this result, so the calculated voxels are shown.") }
        switch display.source {
        case .part: return nil
        case .design(let name): return L("Colours on the smooth design of the print: \(name).")
        case .smoothed: return L("No matching design found in the project. The voxel steps are smoothed for display, so the shape is approximate.")
        }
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
                let candidates = partPath == nil ? [] : femDesignCandidates
                let built = await Task.detached(priority: .userInitiated) { () -> (FEMResultDisplay, ResultsMeshData) in
                    let display: FEMResultDisplay
                    if let prepared {
                        display = prepared
                    } else {
                        let nodes = nodal.nodeField(quantity: quantity, yieldStrengthPa: yield, designSafetyFactor: designSafety, nodeYields: nodeYields)
                        let surface = FEMPartSurface.choose(part: partPath.flatMap { try? STLAnalyzer().parseSTL(at: $0) }, candidates: candidates,
                                                            positions: nodes.vertices, elements: nodal.elements)
                        display = FEMResultDisplay(nodes: nodes, elements: nodal.elements, part: surface?.mesh, source: surface?.source ?? .part,
                                                   highIsSafe: quantity == .safetyFactor)
                    }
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
