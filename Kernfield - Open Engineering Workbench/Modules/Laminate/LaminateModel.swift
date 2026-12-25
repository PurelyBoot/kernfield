//
//  LaminateModel.swift
//  Kernfield - Open Engineering Workbench
//
//  Classical laminate theory (Kirchhoff plate): stiffness of a layup, ply
//  stresses under section loads and first-ply-failure reserve (Tsai-Wu,
//  maximum stress). Units: N, mm, MPa.
//

import Foundation

struct PlyMaterial: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// MPa; direction 1 is the fibre or warp direction.
    var e1, e2, g12, nu12: Double
    /// Strengths in MPa, all positive.
    var xt, xc, yt, yc, s: Double
    var densityKgM3: Double
    var defaultThickness: Double

    init(id: String, name: String, e1: Double, e2: Double, g12: Double, nu12: Double, xt: Double, xc: Double, yt: Double, yc: Double, s: Double,
         densityKgM3: Double, defaultThickness: Double) {
        self.id = id; self.name = name
        (self.e1, self.e2, self.g12, self.nu12) = (e1, e2, g12, nu12)
        (self.xt, self.xc, self.yt, self.yc, self.s) = (xt, xc, yt, yc, s)
        self.densityKgM3 = densityKgM3; self.defaultThickness = defaultThickness
    }

    /// Typical textbook values for 60 % (UD) and 50 % (fabric) fibre volume.
    /// They stand in until the data sheet of the actual prepreg is entered.
    static var typical: [PlyMaterial] {
        [
            .init(id: "ud-carbon", name: L("Carbon UD, epoxy"), e1: 135_000, e2: 10_000, g12: 5_000, nu12: 0.30, xt: 1_500, xc: 1_200, yt: 50, yc: 250, s: 70, densityKgM3: 1_600, defaultThickness: 0.2),
            .init(id: "fabric-carbon", name: L("Carbon fabric, epoxy"), e1: 70_000, e2: 70_000, g12: 5_000, nu12: 0.10, xt: 600, xc: 570, yt: 600, yc: 570, s: 90, densityKgM3: 1_600, defaultThickness: 0.25),
            .init(id: "fabric-glass", name: L("Glass fabric, epoxy"), e1: 25_000, e2: 25_000, g12: 4_000, nu12: 0.20, xt: 440, xc: 425, yt: 440, yc: 425, s: 40, densityKgM3: 1_900, defaultThickness: 0.25),
            .init(id: "core-pvc", name: L("PVC foam core, 80 kg/m³"), e1: 80, e2: 80, g12: 27, nu12: 0.35, xt: 2.2, xc: 1.2, yt: 2.2, yc: 1.2, s: 1.0, densityKgM3: 80, defaultThickness: 10)
        ]
    }

    /// Ply from the material library; nil unless stiffness and strength along and across the fibre are known.
    init?(_ m: EngineeringMaterial) {
        guard m.isAnisotropic, let e = m.youngsModulusDirectionalPa, let t = m.tensileStrengthDirectionalPa, let c = m.compressiveStrengthDirectionalPa,
              let e1 = e.v1, let e2 = e.v2, let xt = t.v1, let yt = t.v2, let xc = c.v1, let yc = c.v2, let s = m.shearStrengthPa,
              let g = m.shearModulusDirectionalPa?.v1 ?? m.shearModulusPa else { return nil }
        self.init(id: "library-" + m.id.uuidString, name: m.name, e1: e1 / 1e6, e2: e2 / 1e6, g12: g / 1e6, nu12: m.poissonsRatioDirectional?.v1 ?? m.poissonsRatio,
                  xt: xt / 1e6, xc: xc / 1e6, yt: yt / 1e6, yc: yc / 1e6, s: s / 1e6, densityKgM3: m.densityKgM3, defaultThickness: 0.2)
        guard isValid else { return nil }
    }

    var isValid: Bool {
        [e1, e2, g12, xt, xc, yt, yc, s, densityKgM3].allSatisfy { $0 > 0 && $0.isFinite } && nu12 >= 0 && nu12 * nu12 * e2 / e1 < 1
    }
}

struct LaminatePly: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var materialID: String
    var angleDegrees: Double
    var thickness: Double
}

struct LaminateSettings: Codable, Equatable, Sendable {
    var name = L("Laminate")
    var materials = PlyMaterial.typical
    /// From the bottom to the top; with `symmetric` only the lower half.
    var plies: [LaminatePly] = [0.0, 45, -45, 90].map { LaminatePly(materialID: "ud-carbon", angleDegrees: $0, thickness: 0.2) }
    var symmetric = true
    /// N/mm: Nx, Ny, Nxy
    var forces = [100.0, 0, 0]
    /// N·mm/mm: Mx, My, Mxy
    var moments = [0.0, 0, 0]

    var stack: [LaminatePly] { symmetric ? plies + plies.reversed() : plies }
}

enum LaminateError: LocalizedError, Equatable {
    case empty, material(String), singular, unsymmetric, poisson

    var errorDescription: String? {
        switch self {
        case .empty: return L("The layup needs at least one ply with a thickness above zero.")
        case .material(let name): return L("The ply material “\(name)” is missing or has invalid values.")
        case .singular: return L("The stiffness of this layup cannot be inverted.")
        case .unsymmetric: return L("Only a symmetric layup can be handed to the FEM as one material; others warp under plain tension.")
        case .poisson: return L("This layup has a Poisson ratio above 0.49, which the FEM material cannot represent. Add 0° or 90° plies.")
        }
    }
}

struct LaminatePlyResult: Equatable, Identifiable, Sendable {
    var id: Int
    var materialName: String
    var angleDegrees: Double
    /// σ1, σ2, τ12 at the face with the smaller reserve, MPa.
    var stress: [Double]
    /// Load factor to failure; infinity without load.
    var tsaiWuReserve: Double
    var maxStressReserve: Double
}

struct LaminateResult: Equatable, Sendable {
    var thickness: Double
    var arealMass: Double
    /// 3×3 each, N/mm, N, N·mm.
    var a, b, d: [[Double]]
    var ex, ey, gxy, nuxy, nuyx: Double
    var flexuralEx, flexuralEy: Double
    var plies: [LaminatePlyResult]
    /// Strains and curvatures of the mid-plane.
    var midplane: [Double]
    var isSymmetric: Bool

    var firstPlyFailure: LaminatePlyResult? { plies.min { $0.tsaiWuReserve < $1.tsaiWuReserve } }
}

enum LaminateSolver {
    /// Plane-stress stiffness of a ply in laminate axes.
    static func qBar(_ m: PlyMaterial, degrees: Double) -> [[Double]] {
        let nu21 = m.nu12 * m.e2 / m.e1, k = 1 - m.nu12 * nu21
        let q11 = m.e1 / k, q22 = m.e2 / k, q12 = m.nu12 * m.e2 / k, q66 = m.g12
        let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
        let c2 = c * c, s2 = s * s, cs = c * s
        let b11 = q11 * c2 * c2 + 2 * (q12 + 2 * q66) * s2 * c2 + q22 * s2 * s2
        let b22 = q11 * s2 * s2 + 2 * (q12 + 2 * q66) * s2 * c2 + q22 * c2 * c2
        let b12 = (q11 + q22 - 4 * q66) * s2 * c2 + q12 * (s2 * s2 + c2 * c2)
        let b66 = (q11 + q22 - 2 * q12 - 2 * q66) * s2 * c2 + q66 * (s2 * s2 + c2 * c2)
        let b16 = (q11 - q12 - 2 * q66) * c2 * cs - (q22 - q12 - 2 * q66) * s2 * cs
        let b26 = (q11 - q12 - 2 * q66) * s2 * cs - (q22 - q12 - 2 * q66) * c2 * cs
        return [[b11, b12, b16], [b12, b22, b26], [b16, b26, b66]]
    }

    static func solve(_ settings: LaminateSettings) throws -> LaminateResult {
        let stack = settings.stack
        guard !stack.isEmpty, stack.allSatisfy({ $0.thickness > 0 && $0.thickness.isFinite && $0.angleDegrees.isFinite }) else { throw LaminateError.empty }
        let plies = try stack.map { ply -> (LaminatePly, PlyMaterial) in
            guard let material = settings.materials.first(where: { $0.id == ply.materialID }), material.isValid else {
                throw LaminateError.material(settings.materials.first { $0.id == ply.materialID }?.name ?? ply.materialID)
            }
            return (ply, material)
        }
        let h = stack.reduce(0) { $0 + $1.thickness }
        var abd = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 6)
        var z = -h / 2
        for (ply, material) in plies {
            let q = qBar(material, degrees: ply.angleDegrees), top = z + ply.thickness
            let da = top - z, db = (top * top - z * z) / 2, dd = (top * top * top - z * z * z) / 3
            for i in 0..<3 {
                for j in 0..<3 {
                    abd[i][j] += q[i][j] * da
                    abd[i][j + 3] += q[i][j] * db
                    abd[i + 3][j] += q[i][j] * db
                    abd[i + 3][j + 3] += q[i][j] * dd
                }
            }
            z = top
        }
        func block(_ r: Int, _ c: Int) -> [[Double]] { (0..<3).map { Array(abd[r + $0][c..<(c + 3)]) } }
        // Coupling is judged against the in-plane stiffness times the thickness.
        let coupling = block(0, 3).flatMap { $0 }.map(abs).max() ?? 0
        let isSymmetric = coupling < 1e-9 * abd[0][0] * h

        func column(_ rhs: [Double]) throws -> [Double] {
            guard let x = SuspensionSolver.solve(abd.enumerated().map { $0.element + [rhs[$0.offset]] }) else { throw LaminateError.singular }
            return x
        }
        let compliance = try (0..<6).map { k in try column((0..<6).map { $0 == k ? 1 : 0 }) }
        let state = try column(settings.forces + settings.moments)

        z = -h / 2
        var results: [LaminatePlyResult] = []
        for (index, (ply, material)) in plies.enumerated() {
            var worst: LaminatePlyResult?
            for height in [z, z + ply.thickness] {
                let strain = (0..<3).map { state[$0] + height * state[$0 + 3] }
                let q = qBar(material, degrees: ply.angleDegrees)
                let global = q.map { row in zip(row, strain).reduce(0) { $0 + $1.0 * $1.1 } }
                let c = cos(ply.angleDegrees * .pi / 180), s = sin(ply.angleDegrees * .pi / 180)
                let local = [
                    c * c * global[0] + s * s * global[1] + 2 * c * s * global[2],
                    s * s * global[0] + c * c * global[1] - 2 * c * s * global[2],
                    -c * s * global[0] + c * s * global[1] + (c * c - s * s) * global[2]
                ]
                let candidate = LaminatePlyResult(id: index, materialName: material.name, angleDegrees: ply.angleDegrees, stress: local,
                                                  tsaiWuReserve: tsaiWu(local, material), maxStressReserve: maxStress(local, material))
                if worst.map({ candidate.tsaiWuReserve < $0.tsaiWuReserve }) ?? true { worst = candidate }
            }
            if let worst { results.append(worst) }
            z += ply.thickness
        }
        let mass = plies.reduce(0) { $0 + $1.0.thickness * 1e-3 * $1.1.densityKgM3 }
        return LaminateResult(
            thickness: h, arealMass: mass, a: block(0, 0), b: block(0, 3), d: block(3, 3),
            ex: 1 / (h * compliance[0][0]), ey: 1 / (h * compliance[1][1]), gxy: 1 / (h * compliance[2][2]),
            nuxy: -compliance[0][1] / compliance[0][0], nuyx: -compliance[0][1] / compliance[1][1],
            flexuralEx: 12 / (h * h * h * compliance[3][3]), flexuralEy: 12 / (h * h * h * compliance[4][4]),
            plies: results, midplane: state, isSymmetric: isSymmetric
        )
    }

    /// Factor on the load at which the Tsai-Wu polynomial reaches one.
    static func tsaiWu(_ stress: [Double], _ m: PlyMaterial) -> Double {
        let f1 = 1 / m.xt - 1 / m.xc, f2 = 1 / m.yt - 1 / m.yc
        let f11 = 1 / (m.xt * m.xc), f22 = 1 / (m.yt * m.yc), f66 = 1 / (m.s * m.s)
        let f12 = -0.5 * (f11 * f22).squareRoot()
        let quadratic = f11 * stress[0] * stress[0] + f22 * stress[1] * stress[1] + f66 * stress[2] * stress[2] + 2 * f12 * stress[0] * stress[1]
        let linear = f1 * stress[0] + f2 * stress[1]
        guard quadratic > 1e-18 else { return .infinity }
        return (-linear + (linear * linear + 4 * quadratic).squareRoot()) / (2 * quadratic)
    }

    static func maxStress(_ stress: [Double], _ m: PlyMaterial) -> Double {
        let use = max(stress[0] / (stress[0] >= 0 ? m.xt : -m.xc), stress[1] / (stress[1] >= 0 ? m.yt : -m.yc), abs(stress[2]) / m.s)
        return use > 1e-12 ? 1 / use : .infinity
    }

    /// Smeared orthotropic material for solid elements: x is direction 1, the
    /// thickness direction 3. In-plane stiffness is kept, the order of the
    /// plies (bending) is not, and strength is left out on purpose: judge the
    /// plies here, not a von Mises stress there.
    static func femMaterial(_ settings: LaminateSettings, id: UUID = UUID()) throws -> EngineeringMaterial {
        let r = try solve(settings)
        guard r.isSymmetric else { throw LaminateError.unsymmetric }
        let nu = max(r.nuxy, r.nuyx)
        guard nu <= 0.49 else { throw LaminateError.poisson }
        // Through the thickness the plies act in series.
        let through = r.thickness / settings.stack.reduce(0) { sum, ply in
            sum + ply.thickness / (settings.materials.first { $0.id == ply.materialID }?.e2 ?? 1)
        }
        return EngineeringMaterial(
            id: id, name: settings.name, category: .composites, family: L("Laminate"),
            densityKgM3: r.arealMass / (r.thickness * 1e-3), youngsModulusPa: r.ex * 1e6, poissonsRatio: max(nu, 0),
            shearModulusPa: r.gxy * 1e6, isAnisotropic: true,
            youngsModulusDirectionalPa: DirectionalScalars(v1: r.ex * 1e6, v2: r.ey * 1e6, v3: through * 1e6),
            notes: L("Smeared from a layup of \(settings.stack.count) plies. In-plane stiffness only; the bending stiffness of the layup and its strength are not included.")
        )
    }
}
