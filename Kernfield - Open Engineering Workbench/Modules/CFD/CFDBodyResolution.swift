//
//  CFDBodyResolution.swift
//  Kernfield - Open Engineering Workbench
//
//  Background cell size a body needs so its surface cells (1/4 to 1/8 of the
//  background) follow the shape. Reference runs: a NACA 2412 wing lost half its
//  lift slope with chord/5 and was within 3 % with chord/10; cube and sphere
//  were fine with length/5 (docs/VALIDATION.md).
//

import Foundation

enum CFDBodyResolution {
    /// Below this thickness-to-length ratio a body is treated as a wing or plate.
    static let thinBodyRatio = 0.3
    static let cellsPerThinBodyLength = 10.0
    static let cellsPerBodyLength = 5.0

    /// Extents of the body along the flow and across it (the smaller one) [mm].
    static func extents(of box: STLBoundingBox, flowDirection: CFDFlowDirection) -> (length: Double, thickness: Double) {
        let (x, y, z) = (Double(box.length), Double(box.width), Double(box.height))
        switch flowDirection {
        case .plusX, .minusX: return (x, min(y, z))
        case .plusY, .minusY: return (y, min(x, z))
        case .plusZ, .minusZ: return (z, min(x, y))
        }
    }

    static func isThin(_ box: STLBoundingBox, flowDirection: CFDFlowDirection) -> Bool {
        let e = extents(of: box, flowDirection: flowDirection)
        return e.length > 0 && e.thickness < thinBodyRatio * e.length
    }

    /// Coarsest sensible background cell [mm], rounded down to two digits.
    static func recommendedCellSize(for box: STLBoundingBox, flowDirection: CFDFlowDirection) -> Double? {
        let length = extents(of: box, flowDirection: flowDirection).length
        guard length.isFinite, length > 0 else { return nil }
        let raw = length / (isThin(box, flowDirection: flowDirection) ? cellsPerThinBodyLength : cellsPerBodyLength)
        let step = pow(10, floor(log10(raw)) - 1)
        return floor(raw / step + 1e-6) * step
    }

    /// Recommended size if `cellSize` is clearly coarser than the body needs.
    static func finerSizeNeeded(cellSize: Double, box: STLBoundingBox, flowDirection: CFDFlowDirection) -> Double? {
        guard let recommended = recommendedCellSize(for: box, flowDirection: flowDirection),
              cellSize > recommended * 1.1 else { return nil }
        return recommended
    }

    /// The RANS models start with a turbulent boundary layer. Smooth round
    /// bodies stay laminar up to separation at Re ≈ 10⁴…3·10⁵ (reference run:
    /// sphere at 1.4·10⁵ with Cd 0.24 instead of 0.47).
    static func missesLaminarSeparation(turbulenceModel: String, reynolds: Double) -> Bool {
        turbulenceModel != CFDTurbulenceModel.laminar.rawValue && (1e4...3e5).contains(reynolds)
    }

    /// Cell sizes of the two choices in basic mode; large bodies keep 100/50 mm.
    static func basicSizes(for box: STLBoundingBox?, flowDirection: CFDFlowDirection) -> (quick: Double, detailed: Double) {
        guard let box, let recommended = recommendedCellSize(for: box, flowDirection: flowDirection) else { return (100, 50) }
        return (min(100, recommended), min(50, recommended * 0.7))
    }
}
