//
//  OpenFOAMSnappyRefinement.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Distance-band levels for `snappyHexMesh` `refinementRegions` (metres → level).
struct SnappyDistanceBand: Equatable, Sendable {
    var distanceMetres: Double
    var level: Int
}

enum OpenFOAMSnappyRefinement {
    /// Surface refinement levels 2…4 are relative to the level-0 blockMesh
    /// background: every level halves the local cell edge length.
    static func surfaceCellSizeRangeMillimetres(backgroundCellSize: Double) -> (coarsest: Double, finest: Double) {
        let base = max(backgroundCellSize, 0.001)
        return (coarsest: base / 4, finest: base / 16)
    }

    /// Scale shell distances to the body size so small models (wings, Benchy)
    /// do not refine the entire far-field box (legacy fixed bands were 1.5 / 6 / 20 m).
    static func distanceBands(
        characteristicLengthMetres: Double,
        domain: ComputationalDomain?,
        backgroundCellSizeMillimetres: Double = 20
    ) -> [SnappyDistanceBand] {
        let L = max(characteristicLengthMetres, 1e-3)
        let baseCellMetres = max(backgroundCellSizeMillimetres, 0.001) / 1000

        var near = max(0.08 * L, 3 * baseCellMetres)
        var mid = max(0.25 * L, 6 * baseCellMetres)
        var far = max(0.75 * L, 12 * baseCellMetres)

        if let domain {
            let dx = domain.length * 0.001
            let dy = domain.width * 0.001
            let dz = domain.height * 0.001
            let diag = max(sqrt(dx * dx + dy * dy + dz * dz), L)
            // This is local body refinement, not a second global mesh.
            let farCap = max(0.18 * diag, 12 * baseCellMetres)
            far = min(far, farCap)
            mid = min(mid, far * 0.55)
            near = min(near, mid * 0.45)
        }

        // Keep a strict near < mid < far ordering with a tiny epsilon.
        let eps = max(L * 1e-3, 1e-4)
        if mid <= near { mid = near + eps }
        if far <= mid { far = mid + eps }

        return [
            SnappyDistanceBand(distanceMetres: near, level: 3),
            SnappyDistanceBand(distanceMetres: mid, level: 2),
            SnappyDistanceBand(distanceMetres: far, level: 1)
        ]
    }

    static func distanceLevelsDictText(bands: [SnappyDistanceBand]) -> String {
        bands.map { band in
            let d = OpenFOAMNumberFormatting.formatOpenFOAMNumber(band.distanceMetres)
            return "(\(d) \(band.level))"
        }.joined(separator: "\n                        ")
    }
}
