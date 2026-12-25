//
//  VoxelHexSolver.swift
//  Kernfield - Open Engineering Workbench
//
//  Linear-elastic solver for structured voxel grids, used in the inner loop
//  of generative design. All elements are equal bricks, so one 24 × 24
//  element matrix (8-node hexahedron, 2 × 2 × 2 Gauss points like CalculiX's
//  C3D8) serves the whole grid, scaled by the element modulus. The system is
//  never assembled: K·u is evaluated element by element (one matrix product
//  through Accelerate) and solved with preconditioned conjugate gradients.
//

import Accelerate
import Foundation
import simd

/// Structured grid of `nx × ny × nz` brick elements, sizes in metres.
/// Element index `(z * ny + y) * nx + x` (as `VoxelSolid`), node index
/// `(k * (ny + 1) + j) * (nx + 1) + i`, three DOFs per node.
struct VoxelHexGrid: Equatable, Sendable {
    var nx: Int
    var ny: Int
    var nz: Int
    var dx: Double
    var dy: Double
    var dz: Double

    var elementCount: Int { nx * ny * nz }
    var nodeCount: Int { (nx + 1) * (ny + 1) * (nz + 1) }
    var dofCount: Int { 3 * nodeCount }
    var elementVolume: Double { dx * dy * dz }

    func element(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
    func node(_ i: Int, _ j: Int, _ k: Int) -> Int { (k * (ny + 1) + j) * (nx + 1) + i }

    /// Corner offsets in the local node order of the element matrix.
    static let cornerOffsets: [SIMD3<Int>] = [
        [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0],
        [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
    ]

    func elementNodes(_ e: Int) -> [Int] {
        let x = e % nx, y = (e / nx) % ny, z = e / (nx * ny)
        return Self.cornerOffsets.map { node(x + $0.x, y + $0.y, z + $0.z) }
    }
}

enum VoxelHexElement {
    static let corners: [SIMD3<Double>] = [
        [-1, -1, -1], [1, -1, -1], [1, 1, -1], [-1, 1, -1],
        [-1, -1, 1], [1, -1, 1], [1, 1, 1], [-1, 1, 1],
    ]

    /// Isotropic elasticity matrix (Voigt order xx, yy, zz, xy, yz, zx; engineering shear).
    static func elasticity(youngsModulus e: Double, poissonsRatio nu: Double) -> [Double] {
        let f = e / ((1 + nu) * (1 - 2 * nu))
        var d = [Double](repeating: 0, count: 36)
        for i in 0..<3 { for j in 0..<3 { d[i * 6 + j] = f * (i == j ? 1 - nu : nu) } }
        for i in 3..<6 { d[i * 6 + i] = f * (1 - 2 * nu) / 2 }
        return d
    }

    /// Printed material with layers normal to `axis`: E = 1 within a layer and `ratio`
    /// across the layers. Same estimates as `FEMMaterialCards.orthotropicConstants`.
    static func layeredElasticity(ratio: Double, axis: Int, poissonsRatio nu: Double) -> [Double] {
        let r = min(1, max(0.05, ratio))
        var compliance = simd_double3x3(diagonal: SIMD3(repeating: 1))
        for i in 0..<3 { for j in 0..<3 { compliance[i][j] = i == j ? (i == axis ? 1 / r : 1) : -nu } }
        let normal = compliance.inverse
        var d = [Double](repeating: 0, count: 36)
        for i in 0..<3 { for j in 0..<3 { d[i * 6 + j] = normal[i][j] } }
        // Shear order xy, yz, zx; the pair without the layer normal is the stiff one.
        for (i, normalAxis) in [(3, 2), (4, 0), (5, 1)] {
            d[i * 6 + i] = (normalAxis == axis ? 1 : r.squareRoot()) / (2 * (1 + nu))
        }
        return d
    }

    /// Strain–displacement matrix (6 × 24, row-major) at `xi` of a brick with edge lengths `h`.
    static func strainMatrix(at xi: SIMD3<Double>, size h: SIMD3<Double>) -> [Double] {
        var b = [Double](repeating: 0, count: 144)
        for a in 0..<8 {
            let c = corners[a]
            // ∂N/∂x = (∂N/∂ξ)·2/h for an axis-aligned brick.
            let gx = c.x * (1 + c.y * xi.y) * (1 + c.z * xi.z) / 8 * 2 / h.x
            let gy = c.y * (1 + c.x * xi.x) * (1 + c.z * xi.z) / 8 * 2 / h.y
            let gz = c.z * (1 + c.x * xi.x) * (1 + c.y * xi.y) / 8 * 2 / h.z
            b[0 * 24 + 3 * a] = gx
            b[1 * 24 + 3 * a + 1] = gy
            b[2 * 24 + 3 * a + 2] = gz
            b[3 * 24 + 3 * a] = gy; b[3 * 24 + 3 * a + 1] = gx
            b[4 * 24 + 3 * a + 1] = gz; b[4 * 24 + 3 * a + 2] = gy
            b[5 * 24 + 3 * a] = gz; b[5 * 24 + 3 * a + 2] = gx
        }
        return b
    }

    /// 24 × 24 element stiffness (row-major) for modulus `e`.
    static func stiffness(size h: SIMD3<Double>, youngsModulus e: Double = 1, poissonsRatio nu: Double) -> [Double] {
        stiffness(size: h, elasticity: elasticity(youngsModulus: e, poissonsRatio: nu))
    }

    static func stiffness(size h: SIMD3<Double>, elasticity d: [Double]) -> [Double] {
        let detJ = h.x * h.y * h.z / 8
        var k = [Double](repeating: 0, count: 576)
        for corner in corners {
            let b = strainMatrix(at: corner / 3.0.squareRoot(), size: h)
            var db = [Double](repeating: 0, count: 144)
            for i in 0..<6 { for j in 0..<24 { var s = 0.0; for m in 0..<6 { s += d[i * 6 + m] * b[m * 24 + j] }; db[i * 24 + j] = s } }
            for i in 0..<24 { for j in 0..<24 { var s = 0.0; for m in 0..<6 { s += b[m * 24 + i] * db[m * 24 + j] }; k[i * 24 + j] += s * detJ } }
        }
        return k
    }
}

/// Boundary conditions on grid nodes.
struct VoxelHexLoads: Sendable {
    /// Per DOF; true = held at zero displacement.
    var fixed: [Bool]
    /// Nodal forces [N] per DOF.
    var force: [Double]

    init(grid: VoxelHexGrid) {
        fixed = [Bool](repeating: false, count: grid.dofCount)
        force = [Double](repeating: 0, count: grid.dofCount)
    }
}

struct VoxelHexSolution: Sendable {
    var displacement: [Double]
    /// Fᵀu [J]; twice the strain energy.
    var compliance: Double
    var iterations: Int
    var relativeResidual: Double
    var converged: Bool
}

/// Matrix-free solver for one grid and one set of boundary conditions.
/// Element moduli change between solves (the optimiser's density field).
final class VoxelHexSolver: @unchecked Sendable {
    let grid: VoxelHexGrid
    let poissonsRatio: Double
    /// Elasticity matrix for E = 1.
    let elasticity: [Double]
    /// Element matrix for E = 1.
    let elementMatrix: [Double]
    private(set) var loads: VoxelHexLoads
    /// Element → 8 node indices (row-major, elements × 8).
    fileprivate let elementNodeTable: [Int32]
    /// Elements that belong to the mesh at all (design space and passive solid).
    let inMesh: [Bool]
    fileprivate let meshElements: [Int32]
    /// DOFs that are free (not fixed and attached to at least one mesh element).
    private(set) var freeMask: [Double]

    /// `elasticity` replaces the isotropic material (6 × 6 for E = 1).
    init(grid: VoxelHexGrid, poissonsRatio: Double, inMesh: [Bool], loads: VoxelHexLoads, elasticity: [Double]? = nil) {
        self.grid = grid
        self.poissonsRatio = poissonsRatio
        self.inMesh = inMesh
        self.loads = loads
        let material = elasticity ?? VoxelHexElement.elasticity(youngsModulus: 1, poissonsRatio: poissonsRatio)
        self.elasticity = material
        elementMatrix = VoxelHexElement.stiffness(size: SIMD3(grid.dx, grid.dy, grid.dz), elasticity: material)
        var table = [Int32](repeating: 0, count: grid.elementCount * 8)
        var members: [Int32] = []
        var attached = [Bool](repeating: false, count: grid.nodeCount)
        for z in 0..<grid.nz {
            for y in 0..<grid.ny {
                for x in 0..<grid.nx {
                    let e = grid.element(x, y, z)
                    for (a, o) in VoxelHexGrid.cornerOffsets.enumerated() {
                        let n = grid.node(x + o.x, y + o.y, z + o.z)
                        table[e * 8 + a] = Int32(n)
                        if inMesh[e] { attached[n] = true }
                    }
                    if inMesh[e] { members.append(Int32(e)) }
                }
            }
        }
        elementNodeTable = table
        meshElements = members
        var mask = [Double](repeating: 0, count: grid.dofCount)
        for n in 0..<grid.nodeCount where attached[n] {
            for c in 0..<3 where !loads.fixed[3 * n + c] { mask[3 * n + c] = 1 }
        }
        freeMask = mask
    }

    var meshElementCount: Int { meshElements.count }

    /// Gathers element displacement vectors (rows of 24) for the mesh elements.
    private func gather(_ u: UnsafePointer<Double>, into buffer: UnsafeMutablePointer<Double>) {
        meshElements.withUnsafeBufferPointer { elements in
            elementNodeTable.withUnsafeBufferPointer { table in
                for (row, e) in elements.enumerated() {
                    let base = Int(e) * 8
                    let out = buffer + row * 24
                    for a in 0..<8 {
                        let n = Int(table[base + a]) * 3
                        out[3 * a] = u[n]; out[3 * a + 1] = u[n + 1]; out[3 * a + 2] = u[n + 2]
                    }
                }
            }
        }
    }

    /// V = U · Kₑ for all gathered rows (Kₑ is symmetric).
    private func multiplyElementMatrix(_ u: UnsafePointer<Double>, _ v: UnsafeMutablePointer<Double>, rows: Int) {
        elementMatrix.withUnsafeBufferPointer { k in
            vDSP_mmulD(u, 1, k.baseAddress!, 1, v, 1, vDSP_Length(rows), 24, 24)
        }
    }

    /// y = K(E) · u on free DOFs (fixed DOFs read as zero and return zero).
    func multiply(_ u: [Double], moduli: [Double], into y: inout [Double], scratch: inout (u: [Double], v: [Double])) {
        let rows = meshElements.count
        if scratch.u.count != rows * 24 { scratch = ([Double](repeating: 0, count: rows * 24), [Double](repeating: 0, count: rows * 24)) }
        var masked = u
        vDSP.multiply(u, freeMask, result: &masked)
        masked.withUnsafeBufferPointer { m in scratch.u.withUnsafeMutableBufferPointer { gather(m.baseAddress!, into: $0.baseAddress!) } }
        scratch.u.withUnsafeBufferPointer { su in
            scratch.v.withUnsafeMutableBufferPointer { sv in multiplyElementMatrix(su.baseAddress!, sv.baseAddress!, rows: rows) }
        }
        vDSP.fill(&y, with: 0)
        y.withUnsafeMutableBufferPointer { out in
            scratch.v.withUnsafeBufferPointer { v in
                meshElements.withUnsafeBufferPointer { elements in
                    elementNodeTable.withUnsafeBufferPointer { table in
                        moduli.withUnsafeBufferPointer { modulus in
                            for (row, e) in elements.enumerated() {
                                let scale = modulus[Int(e)]
                                let base = Int(e) * 8
                                let local = v.baseAddress! + row * 24
                                for a in 0..<8 {
                                    let n = Int(table[base + a]) * 3
                                    out[n] += scale * local[3 * a]
                                    out[n + 1] += scale * local[3 * a + 1]
                                    out[n + 2] += scale * local[3 * a + 2]
                                }
                            }
                        }
                    }
                }
            }
        }
        vDSP.multiply(y, freeMask, result: &y)
    }

    func diagonal(moduli: [Double]) -> [Double] {
        var d = [Double](repeating: 0, count: grid.dofCount)
        for e in meshElements {
            let scale = moduli[Int(e)]
            let base = Int(e) * 8
            for a in 0..<8 {
                let n = Int(elementNodeTable[base + a]) * 3
                for c in 0..<3 { d[n + c] += scale * elementMatrix[(3 * a + c) * 25] }
            }
        }
        for i in d.indices where freeMask[i] == 0 || d[i] <= 0 { d[i] = 1 }
        return d
    }

    /// Systems up to this many free DOFs are factorised directly.
    static let directLimit = 12_000

    var freeDOFCount: Int { Int(vDSP.sum(freeMask)) }

    /// Solves K(E) u = f. Small systems are factorised (sparse Cholesky);
    /// larger ones use CG preconditioned with a geometric multigrid V-cycle
    /// (Jacobi CG as fallback). `initial` warm-starts the iteration.
    /// `force` replaces the solver's own load; `prepared` reuses a factorisation of the same moduli.
    func solve(moduli: [Double], initial: [Double]? = nil, tolerance: Double = 1e-8, maxIterations: Int = 5_000,
               force: [Double]? = nil, prepared: Prepared? = nil) -> VoxelHexSolution {
        let n = grid.dofCount
        var f = force ?? loads.force
        vDSP.multiply(f, freeMask, result: &f)
        let fNorm = sqrt(vDSP.sumOfSquares(f))
        guard fNorm > 0 else {
            return VoxelHexSolution(displacement: [Double](repeating: 0, count: n), compliance: 0, iterations: 0, relativeResidual: 0, converged: true)
        }
        let prepared = prepared ?? prepare(moduli: moduli)
        if let factor = prepared.factor {
            let u = factor.solve(f)
            var scratch: (u: [Double], v: [Double]) = ([], [])
            var ku = [Double](repeating: 0, count: n)
            multiply(u, moduli: moduli, into: &ku, scratch: &scratch)
            let residual = sqrt(vDSP.sumOfSquares(vDSP.subtract(f, ku))) / fNorm
            return VoxelHexSolution(displacement: u, compliance: vDSP.dot(f, u), iterations: 1,
                                    relativeResidual: residual, converged: residual <= max(tolerance, 1e-8))
        }
        let cycle = prepared.cycle, jacobi = prepared.jacobi
        let precondition: ([Double]) -> [Double] = { r in cycle?.apply(r) ?? vDSP.multiply(r, jacobi) }
        var u = initial ?? [Double](repeating: 0, count: n)
        if u.count != n { u = [Double](repeating: 0, count: n) }
        vDSP.multiply(u, freeMask, result: &u)
        var scratch: (u: [Double], v: [Double]) = ([], [])
        var ku = [Double](repeating: 0, count: n)
        multiply(u, moduli: moduli, into: &ku, scratch: &scratch)
        var r = vDSP.subtract(f, ku)
        var z = precondition(r)
        var p = z
        var rz = vDSP.dot(r, z)
        var q = [Double](repeating: 0, count: n)
        var iterations = 0
        var residual = sqrt(vDSP.sumOfSquares(r)) / fNorm
        let limit = cycle == nil ? max(maxIterations, 20_000) : maxIterations
        while residual > tolerance && iterations < limit {
            multiply(p, moduli: moduli, into: &q, scratch: &scratch)
            let pq = vDSP.dot(p, q)
            guard pq > 0, pq.isFinite else { break }
            let alpha = rz / pq
            vDSP.add(multiplication: (p, alpha), u, result: &u)
            vDSP.add(multiplication: (q, -alpha), r, result: &r)
            iterations += 1
            residual = sqrt(vDSP.sumOfSquares(r)) / fNorm
            if residual <= tolerance { break }
            let zNew = precondition(r)
            // Flexible (Polak–Ribière) β: robust when the V-cycle is not exactly symmetric.
            let rzNew = vDSP.dot(r, zNew)
            let beta = max(0, (rzNew - vDSP.dot(r, z)) / rz)
            z = zNew
            rz = rzNew
            vDSP.add(multiplication: (p, beta), z, result: &p)
        }
        let compliance = vDSP.dot(f, u)
        return VoxelHexSolution(displacement: u, compliance: compliance, iterations: iterations,
                                relativeResidual: residual, converged: residual <= tolerance)
    }

    /// Everything that depends on the stiffness alone, shared by load cases with the same supports.
    struct Prepared {
        var factor: DirectFactor?
        var cycle: VoxelMultigridCycle?
        var jacobi: [Double] = []
    }

    func prepare(moduli: [Double]) -> Prepared {
        if freeDOFCount <= Self.directLimit, let factor = directFactor(moduli: moduli) { return Prepared(factor: factor) }
        return Prepared(cycle: multigridCycle(moduli: moduli), jacobi: diagonal(moduli: moduli).map { 1 / $0 })
    }

    // MARK: Direct factorisation

    /// Sparse Cholesky factor of K(E) restricted to the free DOFs.
    final class DirectFactor {
        private var factor: SparseOpaqueFactorization_Double
        private let equation: [Int32]
        private let size: Int
        private let dofCount: Int

        fileprivate init?(solver: VoxelHexSolver, moduli: [Double]) {
            var equation = [Int32](repeating: -1, count: solver.grid.dofCount)
            var next: Int32 = 0
            for i in 0..<solver.grid.dofCount where solver.freeMask[i] != 0 { equation[i] = next; next += 1 }
            size = Int(next)
            dofCount = solver.grid.dofCount
            guard size > 0 else { return nil }
            var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
            rows.reserveCapacity(solver.meshElements.count * 300)
            cols.reserveCapacity(solver.meshElements.count * 300)
            values.reserveCapacity(solver.meshElements.count * 300)
            for e in solver.meshElements {
                let scale = moduli[Int(e)]
                guard scale > 0 else { continue }
                let base = Int(e) * 8
                var dofs = [Int32](repeating: -1, count: 24)
                for a in 0..<8 {
                    let n = Int(solver.elementNodeTable[base + a]) * 3
                    for c in 0..<3 { dofs[3 * a + c] = equation[n + c] }
                }
                for i in 0..<24 where dofs[i] >= 0 {
                    for j in 0..<24 where dofs[j] >= 0 && dofs[i] >= dofs[j] {
                        rows.append(dofs[i]); cols.append(dofs[j])
                        values.append(scale * solver.elementMatrix[i * 24 + j])
                    }
                }
            }
            var attributes = SparseAttributes_t()
            attributes.triangle = SparseLowerTriangle
            attributes.kind = SparseSymmetric
            let matrix = SparseConvertFromCoordinate(Int32(size), Int32(size), rows.count, 1, attributes, rows, cols, values)
            defer { SparseCleanup(matrix) }
            factor = SparseFactor(SparseFactorizationCholesky, matrix)
            guard factor.status == SparseStatusOK else { SparseCleanup(factor); return nil }
            self.equation = equation
        }

        deinit { SparseCleanup(factor) }

        func solve(_ rhs: [Double]) -> [Double] {
            var b = [Double](repeating: 0, count: size)
            for i in 0..<dofCount where equation[i] >= 0 { b[Int(equation[i])] = rhs[i] }
            var x = [Double](repeating: 0, count: size)
            b.withUnsafeMutableBufferPointer { bb in
                x.withUnsafeMutableBufferPointer { xx in
                    SparseSolve(factor, DenseVector_Double(count: Int32(size), data: bb.baseAddress!),
                                DenseVector_Double(count: Int32(size), data: xx.baseAddress!))
                }
            }
            var out = [Double](repeating: 0, count: dofCount)
            for i in 0..<dofCount where equation[i] >= 0 { out[i] = x[Int(equation[i])] }
            return out
        }
    }

    func directFactor(moduli: [Double]) -> DirectFactor? { DirectFactor(solver: self, moduli: moduli) }

    // MARK: Multigrid

    /// A V-cycle for the given moduli (nil for grids too small to coarsen or
    /// when the coarsest factorisation fails). Coarse operators are Galerkin
    /// products PᵀKP, so the preconditioner stays SPD for any stiffness contrast.
    func multigridCycle(moduli: [Double]) -> VoxelMultigridCycle? {
        var levels: [VoxelGalerkinLevel] = []
        var level = VoxelGalerkinLevel.firstCoarse(of: self, moduli: moduli)
        while true {
            levels.append(level)
            guard level.freeCount > Self.directLimit / 2, levels.count < 6, level.grid.nx > 1 || level.grid.ny > 1 || level.grid.nz > 1 else { break }
            let next = level.coarsened()
            guard next.grid.dofCount < level.grid.dofCount else { break }
            level = next
        }
        guard let bottom = levels.last!.factor() else { return nil }
        return VoxelMultigridCycle(fine: self, moduli: moduli, levels: levels, bottom: bottom)
    }

    /// uₑᵀ Kₑ uₑ per element for E = 1 (zero outside the mesh). The element's
    /// strain energy is half of this times its modulus.
    func elementEnergies(_ u: [Double]) -> [Double] {
        let rows = meshElements.count
        var gathered = [Double](repeating: 0, count: rows * 24)
        var product = [Double](repeating: 0, count: rows * 24)
        u.withUnsafeBufferPointer { m in gathered.withUnsafeMutableBufferPointer { gather(m.baseAddress!, into: $0.baseAddress!) } }
        gathered.withUnsafeBufferPointer { su in product.withUnsafeMutableBufferPointer { multiplyElementMatrix(su.baseAddress!, $0.baseAddress!, rows: rows) } }
        var energies = [Double](repeating: 0, count: grid.elementCount)
        for (row, e) in meshElements.enumerated() {
            var s = 0.0
            for j in 0..<24 { s += gathered[row * 24 + j] * product[row * 24 + j] }
            energies[Int(e)] = s
        }
        return energies
    }

    /// Von Mises stress [Pa] at the element centres for the given moduli.
    func elementVonMises(_ u: [Double], moduli: [Double]) -> [Double] {
        elementStress(u, moduli: moduli).map(Self.vonMises)
    }

    static func vonMises(_ s: SIMD8<Double>) -> Double {
        let vm = 0.5 * ((s[0] - s[1]) * (s[0] - s[1]) + (s[1] - s[2]) * (s[1] - s[2]) + (s[2] - s[0]) * (s[2] - s[0]))
            + 3 * (s[3] * s[3] + s[4] * s[4] + s[5] * s[5])
        return vm.squareRoot()
    }

    /// Stress xx, yy, zz, xy, yz, zx [Pa] at the element centres; the last two entries are 0.
    func elementStress(_ u: [Double], moduli: [Double]) -> [SIMD8<Double>] {
        let b = VoxelHexElement.strainMatrix(at: .zero, size: SIMD3(grid.dx, grid.dy, grid.dz))
        let d = elasticity
        var result = [SIMD8<Double>](repeating: .zero, count: grid.elementCount)
        for e in meshElements {
            let nodes = Int(e) * 8
            var ue = [Double](repeating: 0, count: 24)
            for a in 0..<8 {
                let n = Int(elementNodeTable[nodes + a]) * 3
                for c in 0..<3 { ue[3 * a + c] = u[n + c] * freeMask[n + c] }
            }
            var strain = [Double](repeating: 0, count: 6)
            for i in 0..<6 { var s = 0.0; for j in 0..<24 { s += b[i * 24 + j] * ue[j] }; strain[i] = s }
            var s = SIMD8<Double>.zero
            for i in 0..<6 { var v = 0.0; for j in 0..<6 { v += d[i * 6 + j] * strain[j] }; s[i] = v * moduli[Int(e)] }
            result[Int(e)] = s
        }
        return result
    }

    /// Largest nodal displacement magnitude [m].
    func maxDisplacement(_ u: [Double]) -> Double {
        var best = 0.0
        for n in 0..<grid.nodeCount {
            let v = SIMD3(u[3 * n], u[3 * n + 1], u[3 * n + 2]) * SIMD3(freeMask[3 * n], freeMask[3 * n + 1], freeMask[3 * n + 2])
            best = max(best, simd_length(v))
        }
        return best
    }
}

/// Trilinear transfer between a grid and its coarsening (element size × 2).
enum VoxelGridTransfer {
    static func coarse(of g: VoxelHexGrid) -> VoxelHexGrid {
        VoxelHexGrid(nx: (g.nx + 1) / 2, ny: (g.ny + 1) / 2, nz: (g.nz + 1) / 2, dx: 2 * g.dx, dy: 2 * g.dy, dz: 2 * g.dz)
    }

    private static func weights(_ fineNodes: Int) -> [[(Int, Double)]] {
        (0..<fineNodes).map { i in i % 2 == 0 ? [(i / 2, 1)] : [((i - 1) / 2, 0.5), ((i + 1) / 2, 0.5)] }
    }

    /// Pᵀ r.
    static func restrict(_ r: [Double], fine g: VoxelHexGrid, coarse c: VoxelHexGrid) -> [Double] {
        let wx = weights(g.nx + 1), wy = weights(g.ny + 1), wz = weights(g.nz + 1)
        var out = [Double](repeating: 0, count: c.dofCount)
        for k in 0...g.nz { for j in 0...g.ny { for i in 0...g.nx {
            let n = 3 * g.node(i, j, k)
            let v = SIMD3(r[n], r[n + 1], r[n + 2])
            if v == .zero { continue }
            for (kk, a) in wz[k] { for (jj, b) in wy[j] { for (ii, w) in wx[i] {
                let m = 3 * c.node(ii, jj, kk)
                let f = a * b * w
                out[m] += f * v.x; out[m + 1] += f * v.y; out[m + 2] += f * v.z
            } } }
        } } }
        return out
    }

    /// P e.
    static func prolong(_ e: [Double], fine g: VoxelHexGrid, coarse c: VoxelHexGrid) -> [Double] {
        let wx = weights(g.nx + 1), wy = weights(g.ny + 1), wz = weights(g.nz + 1)
        var out = [Double](repeating: 0, count: g.dofCount)
        for k in 0...g.nz { for j in 0...g.ny { for i in 0...g.nx {
            let n = 3 * g.node(i, j, k)
            var v = SIMD3<Double>(0, 0, 0)
            for (kk, a) in wz[k] { for (jj, b) in wy[j] { for (ii, w) in wx[i] {
                let m = 3 * c.node(ii, jj, kk)
                v += a * b * w * SIMD3(e[m], e[m + 1], e[m + 2])
            } } }
            out[n] = v.x; out[n + 1] = v.y; out[n + 2] = v.z
        } } }
        return out
    }

    /// 24 × 24 local prolongation of child position `p` ∈ {0,1}³ inside its coarse element.
    static func localProlongation(_ p: SIMD3<Int>) -> [Double] {
        var m = [Double](repeating: 0, count: 576)
        for (a, fo) in VoxelHexGrid.cornerOffsets.enumerated() {
            let f = p &+ fo // fine coordinate in {0,1,2}
            for (b, co) in VoxelHexGrid.cornerOffsets.enumerated() {
                var w = 1.0
                for axis in 0..<3 { w *= max(0, 1 - abs(Double(f[axis]) / 2 - Double(co[axis]))) }
                guard w > 0 else { continue }
                for i in 0..<3 { m[(3 * a + i) * 24 + 3 * b + i] = w }
            }
        }
        return m
    }

    static let localProlongations: [[Double]] = (0..<8).map { localProlongation(SIMD3($0 & 1, ($0 >> 1) & 1, ($0 >> 2) & 1)) }

    /// Pᵀ K P for one child (all 24 × 24, row-major).
    static func galerkin(_ k: UnsafePointer<Double>, child: Int, into out: UnsafeMutablePointer<Double>) {
        var kp = [Double](repeating: 0, count: 576)
        localProlongations[child].withUnsafeBufferPointer { p in
            kp.withUnsafeMutableBufferPointer { t in vDSP_mmulD(k, 1, p.baseAddress!, 1, t.baseAddress!, 1, 24, 24, 24) }
            var pt = [Double](repeating: 0, count: 576)
            for i in 0..<24 { for j in 0..<24 { pt[j * 24 + i] = p[i * 24 + j] } }
            pt.withUnsafeBufferPointer { ptb in kp.withUnsafeBufferPointer { t in vDSP_mmulD(ptb.baseAddress!, 1, t.baseAddress!, 1, out, 1, 24, 24, 24) } }
        }
    }
}

/// A coarse multigrid level with one dense 24 × 24 matrix per element.
final class VoxelGalerkinLevel {
    let grid: VoxelHexGrid
    /// Element matrices, elementCount × 576 (zero for empty elements).
    private(set) var matrices: [Double]
    private(set) var active: [Int32] = []
    private(set) var mask: [Double] = []
    private(set) var inverseDiagonal: [Double] = []
    var freeCount: Int { Int(vDSP.sum(mask)) }

    private init(grid: VoxelHexGrid, matrices: [Double]) {
        self.grid = grid
        self.matrices = matrices
        finish()
    }

    private func finish() {
        var diagonal = [Double](repeating: 0, count: grid.dofCount)
        active = []
        for e in 0..<grid.elementCount {
            let base = e * 576
            var any = false
            let nodes = grid.elementNodes(e)
            for i in 0..<24 {
                let d = matrices[base + i * 25]
                if d != 0 { any = true }
                diagonal[3 * nodes[i / 3] + i % 3] += d
            }
            if any { active.append(Int32(e)) }
        }
        mask = diagonal.map { $0 > 0 ? 1 : 0 }
        inverseDiagonal = diagonal.map { $0 > 0 ? 1 / $0 : 0 }
    }

    /// Galerkin coarsening of the matrix-free fine level (held DOFs removed).
    static func firstCoarse(of fine: VoxelHexSolver, moduli: [Double]) -> VoxelGalerkinLevel {
        let g = fine.grid
        let c = VoxelGridTransfer.coarse(of: g)
        var matrices = [Double](repeating: 0, count: c.elementCount * 576)
        // Pᵀ Kₑ P for an unrestrained element, per child position.
        let unit: [[Double]] = (0..<8).map { child in
            var out = [Double](repeating: 0, count: 576)
            fine.elementMatrix.withUnsafeBufferPointer { k in out.withUnsafeMutableBufferPointer { VoxelGridTransfer.galerkin(k.baseAddress!, child: child, into: $0.baseAddress!) } }
            return out
        }
        var local = [Double](repeating: 0, count: 576)
        var product = [Double](repeating: 0, count: 576)
        for z in 0..<g.nz { for y in 0..<g.ny { for x in 0..<g.nx {
            let e = g.element(x, y, z)
            guard fine.inMesh[e], moduli[e] > 0 else { continue }
            let child = (x & 1) | ((y & 1) << 1) | ((z & 1) << 2)
            let target = c.element(x / 2, y / 2, z / 2) * 576
            let nodes = g.elementNodes(e)
            var restrained = false
            for a in 0..<24 where fine.freeMask[3 * nodes[a / 3] + a % 3] == 0 { restrained = true; break }
            var scale = moduli[e]
            if restrained {
                for i in 0..<24 {
                    let mi = fine.freeMask[3 * nodes[i / 3] + i % 3]
                    for j in 0..<24 { local[i * 24 + j] = fine.elementMatrix[i * 24 + j] * mi * fine.freeMask[3 * nodes[j / 3] + j % 3] }
                }
                local.withUnsafeBufferPointer { k in product.withUnsafeMutableBufferPointer { VoxelGridTransfer.galerkin(k.baseAddress!, child: child, into: $0.baseAddress!) } }
                matrices.withUnsafeMutableBufferPointer { m in vDSP_vsmaD(product, 1, &scale, m.baseAddress! + target, 1, m.baseAddress! + target, 1, 576) }
            } else {
                matrices.withUnsafeMutableBufferPointer { m in vDSP_vsmaD(unit[child], 1, &scale, m.baseAddress! + target, 1, m.baseAddress! + target, 1, 576) }
            }
        } } }
        return VoxelGalerkinLevel(grid: c, matrices: matrices)
    }

    func coarsened() -> VoxelGalerkinLevel {
        let g = grid
        let c = VoxelGridTransfer.coarse(of: g)
        var out = [Double](repeating: 0, count: c.elementCount * 576)
        var product = [Double](repeating: 0, count: 576)
        var one = 1.0
        for e in active {
            let x = Int(e) % g.nx, y = (Int(e) / g.nx) % g.ny, z = Int(e) / (g.nx * g.ny)
            let child = (x & 1) | ((y & 1) << 1) | ((z & 1) << 2)
            let target = c.element(x / 2, y / 2, z / 2) * 576
            matrices.withUnsafeBufferPointer { m in product.withUnsafeMutableBufferPointer { VoxelGridTransfer.galerkin(m.baseAddress! + Int(e) * 576, child: child, into: $0.baseAddress!) } }
            out.withUnsafeMutableBufferPointer { m in vDSP_vsmaD(product, 1, &one, m.baseAddress! + target, 1, m.baseAddress! + target, 1, 576) }
        }
        return VoxelGalerkinLevel(grid: c, matrices: out)
    }

    func multiply(_ u: [Double]) -> [Double] {
        var y = [Double](repeating: 0, count: grid.dofCount)
        var ue = [Double](repeating: 0, count: 24)
        var ye = [Double](repeating: 0, count: 24)
        for e in active {
            let nodes = grid.elementNodes(Int(e))
            for a in 0..<8 { let n = 3 * nodes[a]; ue[3 * a] = u[n] * mask[n]; ue[3 * a + 1] = u[n + 1] * mask[n + 1]; ue[3 * a + 2] = u[n + 2] * mask[n + 2] }
            matrices.withUnsafeBufferPointer { m in vDSP_mmulD(m.baseAddress! + Int(e) * 576, 1, ue, 1, &ye, 1, 24, 1, 24) }
            for a in 0..<8 { let n = 3 * nodes[a]; y[n] += ye[3 * a]; y[n + 1] += ye[3 * a + 1]; y[n + 2] += ye[3 * a + 2] }
        }
        return vDSP.multiply(y, mask)
    }

    /// Sparse Cholesky factor of the assembled level matrix.
    func factor() -> VoxelSparseCholesky? {
        var equation = [Int32](repeating: -1, count: grid.dofCount)
        var next: Int32 = 0
        for i in 0..<grid.dofCount where mask[i] != 0 { equation[i] = next; next += 1 }
        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        for e in active {
            let nodes = grid.elementNodes(Int(e))
            let dofs: [Int32] = (0..<24).map { index in
                let base = 3 * nodes[index / 3]
                return equation[base + index % 3]
            }
            for i in 0..<24 where dofs[i] >= 0 {
                for j in 0..<24 where dofs[j] >= 0 && dofs[i] >= dofs[j] {
                    rows.append(dofs[i]); cols.append(dofs[j]); values.append(matrices[Int(e) * 576 + i * 24 + j])
                }
            }
        }
        return VoxelSparseCholesky(equation: equation, size: Int(next), rows: rows, cols: cols, values: values)
    }
}

/// Sparse Cholesky of a symmetric matrix given by its lower triangle in coordinates.
final class VoxelSparseCholesky {
    private var factor: SparseOpaqueFactorization_Double
    private let equation: [Int32]
    private let size: Int

    init?(equation: [Int32], size: Int, rows: [Int32], cols: [Int32], values: [Double]) {
        guard size > 0 else { return nil }
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        let matrix = SparseConvertFromCoordinate(Int32(size), Int32(size), rows.count, 1, attributes, rows, cols, values)
        defer { SparseCleanup(matrix) }
        factor = SparseFactor(SparseFactorizationCholesky, matrix)
        guard factor.status == SparseStatusOK else { SparseCleanup(factor); return nil }
        self.equation = equation
        self.size = size
    }

    deinit { SparseCleanup(factor) }

    func solve(_ rhs: [Double]) -> [Double] {
        var b = [Double](repeating: 0, count: size)
        for i in equation.indices where equation[i] >= 0 { b[Int(equation[i])] = rhs[i] }
        var x = [Double](repeating: 0, count: size)
        b.withUnsafeMutableBufferPointer { bb in
            x.withUnsafeMutableBufferPointer { xx in
                SparseSolve(factor, DenseVector_Double(count: Int32(size), data: bb.baseAddress!),
                            DenseVector_Double(count: Int32(size), data: xx.baseAddress!))
            }
        }
        var out = [Double](repeating: 0, count: equation.count)
        for i in equation.indices where equation[i] >= 0 { out[i] = x[Int(equation[i])] }
        return out
    }
}

/// One multigrid V-cycle (damped Jacobi smoothing, direct coarsest solve) as a CG preconditioner.
final class VoxelMultigridCycle {
    private let fine: VoxelHexSolver
    private let moduli: [Double]
    private let fineInverseDiagonal: [Double]
    private let levels: [VoxelGalerkinLevel]
    private let bottom: VoxelSparseCholesky
    /// Jacobi damping per level, ω = 1.2 / λmax(D⁻¹K) (estimated).
    private var damping: [Double] = []
    var smoothingSteps = 2

    fileprivate init(fine: VoxelHexSolver, moduli: [Double], levels: [VoxelGalerkinLevel], bottom: VoxelSparseCholesky) {
        self.fine = fine
        self.moduli = moduli
        self.levels = levels
        self.bottom = bottom
        fineInverseDiagonal = vDSP.multiply(fine.diagonal(moduli: moduli).map { 1 / $0 }, fine.freeMask)
        damping = (0..<levels.count).map { 1.2 / largestEigenvalue(level: $0) }
    }

    /// Power iteration for λmax(D⁻¹K) on a level (a few steps, with 10 % margin).
    private func largestEigenvalue(level: Int) -> Double {
        let inverse = level == 0 ? fineInverseDiagonal : levels[level - 1].inverseDiagonal
        let mask = level == 0 ? fine.freeMask : levels[level - 1].mask
        var generator = SystemRandomNumberGenerator()
        var v = mask.map { $0 * Double.random(in: 0.5...1.5, using: &generator) }
        var lambda = 1.0
        for _ in 0..<12 {
            let w = vDSP.multiply(multiply(level, v), inverse)
            let norm = sqrt(vDSP.sumOfSquares(w))
            guard norm > 0 else { return 1 }
            lambda = norm / max(sqrt(vDSP.sumOfSquares(v)), 1e-300)
            v = vDSP.multiply(1 / norm, w)
        }
        return max(lambda * 1.1, 1e-12)
    }

    func apply(_ r: [Double]) -> [Double] { cycle(level: 0, r) }

    private func grid(_ level: Int) -> VoxelHexGrid { level == 0 ? fine.grid : levels[level - 1].grid }

    private func multiply(_ level: Int, _ u: [Double]) -> [Double] {
        if level == 0 {
            var scratch: (u: [Double], v: [Double]) = ([], [])
            var y = [Double](repeating: 0, count: u.count)
            fine.multiply(u, moduli: moduli, into: &y, scratch: &scratch)
            return y
        }
        return levels[level - 1].multiply(u)
    }

    private func cycle(level: Int, _ r: [Double]) -> [Double] {
        if level == levels.count { return bottom.solve(r) }
        let inverse = level == 0 ? fineInverseDiagonal : levels[level - 1].inverseDiagonal
        let mask = level == 0 ? fine.freeMask : levels[level - 1].mask
        let omega = damping[level]
        var z = vDSP.multiply(omega, vDSP.multiply(r, inverse))
        for _ in 1..<smoothingSteps {
            vDSP.add(multiplication: (vDSP.multiply(vDSP.subtract(r, multiply(level, z)), inverse), omega), z, result: &z)
        }
        let residual = vDSP.subtract(r, multiply(level, z))
        let coarseMask = levels[level].mask
        let rc = vDSP.multiply(VoxelGridTransfer.restrict(residual, fine: grid(level), coarse: grid(level + 1)), coarseMask)
        let ec = cycle(level: level + 1, rc)
        z = vDSP.add(z, vDSP.multiply(VoxelGridTransfer.prolong(ec, fine: grid(level), coarse: grid(level + 1)), mask))
        for _ in 0..<smoothingSteps {
            vDSP.add(multiplication: (vDSP.multiply(vDSP.subtract(r, multiply(level, z)), inverse), omega), z, result: &z)
        }
        return z
    }
}
