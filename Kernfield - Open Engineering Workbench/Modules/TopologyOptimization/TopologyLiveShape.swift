//
//  TopologyLiveShape.swift
//  Kernfield - Open Engineering Workbench
//
//  Rough surface of the running load-path optimisation for the 3D preview.
//

import Foundation
import os

/// One intermediate shape. Display only; the proposal is built from the final field.
struct TopologyLiveShape: Sendable {
    var number: Int
    var attempt: Int
    var iteration: Int
    var mesh: STLMesh
    /// Design space, so the picture keeps its scale while material disappears.
    var bounds: STLBoundingBox
}

/// Turns densities into surfaces on a background queue. The optimiser never
/// waits: while one surface is being built, newer iterations are skipped.
final class TopologyLiveShapeBuilder: Sendable {
    private struct State {
        var isBusy = false
        var number = 0
        var attempt = 0
        var iteration = 0
        var lastFinish = Date.distantPast
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "kernfield.topology.live", qos: .utility)
    private let minimumInterval: TimeInterval
    private let onShape: @Sendable (TopologyLiveShape) -> Void

    init(minimumInterval: TimeInterval = 0.7, onShape: @escaping @Sendable (TopologyLiveShape) -> Void) {
        self.minimumInterval = minimumInterval
        self.onShape = onShape
    }

    /// Called once per iteration.
    func submit(densities: [Double], domain: GenerativeDesignDomain, attempt: Int, volumeFraction: Double) {
        let interval = minimumInterval
        let next: (number: Int, iteration: Int)? = state.withLock { state in
            state.iteration = state.attempt == attempt ? state.iteration + 1 : 1
            state.attempt = attempt
            guard !state.isBusy, Date().timeIntervalSince(state.lastFinish) >= interval else { return nil }
            state.isBusy = true
            state.number += 1
            return (state.number, state.iteration)
        }
        guard let next else { return }
        queue.async { [self] in
            let shape = Self.shape(densities: densities, domain: domain, volumeFraction: volumeFraction)
            state.withLock { $0.isBusy = false; $0.lastFinish = Date() }
            guard let shape else { return }
            onShape(TopologyLiveShape(number: next.number, attempt: attempt, iteration: next.iteration, mesh: shape.mesh, bounds: shape.bounds))
        }
    }

    /// Early fields are grey everywhere and would show nothing at the usual cut
    /// of 0.5. The cut is lowered so far that the densest cells up to the
    /// volume target are visible.
    static func cut(_ densities: [Double], designable: [Bool], volumeFraction: Double) -> Double {
        let values = densities.indices.filter { designable[$0] }.map { densities[$0] }.sorted(by: >)
        guard !values.isEmpty else { return 0.5 }
        let last = min(values.count - 1, max(0, Int(volumeFraction * Double(values.count))))
        return min(0.5, max(0.02, values[last]))
    }

    static func shape(densities: [Double], domain: GenerativeDesignDomain, volumeFraction: Double) -> (mesh: STLMesh, bounds: STLBoundingBox)? {
        let inMesh = domain.inMesh
        let threshold = cut(densities, designable: domain.designable, volumeFraction: volumeFraction)
        let visible = inMesh.indices.map { inMesh[$0] && (domain.passiveSolid[$0] || densities[$0] >= threshold) }
        // The surface builder cuts at 0.5: scale the field so the cut lands there.
        let field = inMesh.indices.map { index -> Float in
            guard inMesh[index] else { return 0 }
            return Float(domain.passiveSolid[index] ? 1 : min(1, 0.5 * densities[index] / threshold))
        }
        let full = domain.voxelSolid(inMesh)
        guard let surface = try? TopologySmoothSurface.build(from: domain.voxelSolid(visible), original: full, smoothing: .off, field: field) else { return nil }
        let bounds = STLBoundingBox(
            minX: full.minX, maxX: full.minX + Double(full.nx) * full.dx,
            minY: full.minY, maxY: full.minY + Double(full.ny) * full.dy,
            minZ: full.minZ, maxZ: full.minZ + Double(full.nz) * full.dz
        )
        return (surface.mesh, bounds)
    }
}
