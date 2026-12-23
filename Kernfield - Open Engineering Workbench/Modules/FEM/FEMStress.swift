//
//  FEMStress.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Stress tensor at a point [Pa], global axes.
struct FEMStress: Equatable, Sendable {
    var xx = 0.0, yy = 0.0, zz = 0.0, xy = 0.0, yz = 0.0, zx = 0.0

    var trace: Double { xx + yy + zz }
    var vonMises: Double { CalculiXResultsReader.vonMises(sxx: xx, syy: yy, szz: zz, sxy: xy, syz: yz, szx: zx) }

    /// Principal stresses, largest first.
    var principal: SIMD3<Double> {
        let m = simd_double3x3(rows: [SIMD3(xx, xy, zx), SIMD3(xy, yy, yz), SIMD3(zx, yz, zz)])
        let scale = max(abs(xx), abs(yy), abs(zz), abs(xy), abs(yz), abs(zx))
        guard scale > 0 else { return .zero }
        // The eigen solver stops at an absolute off-diagonal limit.
        let (values, _) = FEMCylinderFit.symmetricEigen((1 / scale) * m)
        return SIMD3(values[2], values[1], values[0]) * scale
    }

    /// Von Mises with the sign of the principal stress of largest magnitude.
    var signedVonMises: Double {
        let p = principal
        return abs(p.z) > abs(p.x) ? -vonMises : vonMises
    }

    static func + (a: FEMStress, b: FEMStress) -> FEMStress {
        FEMStress(xx: a.xx + b.xx, yy: a.yy + b.yy, zz: a.zz + b.zz, xy: a.xy + b.xy, yz: a.yz + b.yz, zx: a.zx + b.zx)
    }
    static func - (a: FEMStress, b: FEMStress) -> FEMStress { a + b * -1 }
    static func * (a: FEMStress, f: Double) -> FEMStress {
        FEMStress(xx: a.xx * f, yy: a.yy * f, zz: a.zz * f, xy: a.xy * f, yz: a.yz * f, zx: a.zx * f)
    }
}
