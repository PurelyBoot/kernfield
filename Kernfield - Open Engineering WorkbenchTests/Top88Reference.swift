//
//  Top88Reference.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Literal Swift port of Andreassen, Clausen, Schevenels, Lazarov & Sigmund,
//  "Efficient topology optimization in MATLAB using 88 lines of code",
//  Struct. Multidisc. Optim. 43 (2011) — Q4 plane-stress elements, density
//  filter (ft = 2), OC update. It is an independent reference for the
//  generative design optimiser: own element matrix, own assembly (sparse
//  Cholesky), own filter and own OC loop, in top88's column-major numbering.
//

import Accelerate
import Foundation
@testable import Kernfield___Open_Engineering_Workbench

struct Top88Problem {
    enum Case { case mbb, cantilever }
    let nelx: Int
    let nely: Int
    let nu = 0.3
    let ke: [Double]
    let edof: [[Int]]
    let force: [Double]
    let free: [Int]

    init(nelx: Int, nely: Int, case problem: Case) {
        self.nelx = nelx
        self.nely = nely
        let a11: [[Double]] = [[12, 3, -6, -3], [3, 12, 3, 0], [-6, 3, 12, -3], [-3, 0, -3, 12]]
        let a12: [[Double]] = [[-6, -3, 0, 3], [-3, -6, -3, -6], [0, -3, -6, 3], [3, -6, 3, -6]]
        let b11: [[Double]] = [[-4, 3, -2, 9], [3, -4, -9, 4], [-2, -9, -4, -3], [9, 4, -3, -4]]
        let b12: [[Double]] = [[2, -3, 4, -9], [-3, 2, 9, -2], [4, 9, 2, 3], [-9, -2, 3, 2]]
        func block(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
            var m = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8)
            for i in 0..<4 { for j in 0..<4 { m[i][j] = a[i][j]; m[i][j + 4] = b[i][j]; m[i + 4][j] = b[j][i]; m[i + 4][j + 4] = a[i][j] } }
            return m
        }
        let a = block(a11, a12), b = block(b11, b12)
        var k: [Double] = []
        for i in 0..<8 { for j in 0..<8 { k.append(1 / (1 - nu * nu) / 24 * (a[i][j] + nu * b[i][j])) } }
        ke = k
        // edofMat = repmat(2*nodenrs(1:end-1,1:end-1)+1, 1, 8) + [0 1 2*nely+[2 3 0 1] -2 -1]  (1-based)
        var table: [[Int]] = []
        for elx in 0..<nelx {
            for ely in 0..<nely {
                let node = (nely + 1) * elx + ely + 1
                let first = 2 * node + 1
                table.append([0, 1, 2 * nely + 2, 2 * nely + 3, 2 * nely, 2 * nely + 1, -2, -1].map { first + $0 - 1 })
            }
        }
        edof = table
        let ndof = 2 * (nely + 1) * (nelx + 1)
        var f = [Double](repeating: 0, count: ndof)
        var fixed = Set<Int>()
        switch problem {
        case .mbb:
            // F = sparse(2,1,-1); fixeddofs = union(1:2:2*(nely+1), 2*(nelx+1)*(nely+1))
            f[1] = -1
            for i in stride(from: 0, to: 2 * (nely + 1), by: 2) { fixed.insert(i) }
            fixed.insert(ndof - 1)
        case .cantilever:
            // Clamped left edge, unit load down at the middle of the right edge.
            for i in 0..<(2 * (nely + 1)) { fixed.insert(i) }
            f[2 * ((nely + 1) * nelx + nely / 2) + 1] = -1
        }
        force = f
        free = (0..<ndof).filter { !fixed.contains($0) }
    }

    /// U for element moduli in top88 numbering (e = elx * nely + ely).
    func solve(_ moduli: [Double]) -> [Double] {
        let ndof = force.count
        var equation = [Int](repeating: -1, count: ndof)
        for (k, d) in free.enumerated() { equation[d] = k }
        let n = free.count
        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        for (e, dofs) in edof.enumerated() {
            for a in 0..<8 {
                let r = equation[dofs[a]]
                guard r >= 0 else { continue }
                for b in 0..<8 {
                    let c = equation[dofs[b]]
                    guard c >= 0, r >= c else { continue }
                    rows.append(Int32(r)); cols.append(Int32(c)); values.append(moduli[e] * ke[a * 8 + b])
                }
            }
        }
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        let matrix = SparseConvertFromCoordinate(Int32(n), Int32(n), rows.count, 1, attributes, rows, cols, values)
        defer { SparseCleanup(matrix) }
        let factor = SparseFactor(SparseFactorizationCholesky, matrix)
        defer { SparseCleanup(factor) }
        var rhs = free.map { force[$0] }
        var x = [Double](repeating: 0, count: n)
        rhs.withUnsafeMutableBufferPointer { b in
            x.withUnsafeMutableBufferPointer { s in
                SparseSolve(factor, DenseVector_Double(count: Int32(n), data: b.baseAddress!), DenseVector_Double(count: Int32(n), data: s.baseAddress!))
            }
        }
        var u = [Double](repeating: 0, count: ndof)
        for (k, d) in free.enumerated() { u[d] = x[k] }
        return u
    }

    func elementEnergies(_ u: [Double]) -> [Double] {
        edof.map { dofs in
            var s = 0.0
            for a in 0..<8 { for b in 0..<8 { s += u[dofs[a]] * ke[a * 8 + b] * u[dofs[b]] } }
            return s
        }
    }

    /// top88(nelx, nely, volfrac, penal, rmin, ft = 2): final compliance and xPhys (top88 numbering).
    func optimize(volfrac: Double, penal: Double, rmin: Double, maxLoops: Int = 1000) -> (compliance: Double, xPhys: [Double], loops: Int) {
        let count = nelx * nely
        var h: [[(Int, Double)]] = Array(repeating: [], count: count)
        var hs = [Double](repeating: 0, count: count)
        let reach = Int(ceil(rmin)) - 1
        for i1 in 0..<nelx {
            for j1 in 0..<nely {
                let e1 = i1 * nely + j1
                for i2 in max(i1 - reach, 0)...min(i1 + reach, nelx - 1) {
                    for j2 in max(j1 - reach, 0)...min(j1 + reach, nely - 1) {
                        let w = max(0, rmin - (Double((i1 - i2) * (i1 - i2) + (j1 - j2) * (j1 - j2))).squareRoot())
                        if w > 0 { h[e1].append((i2 * nely + j2, w)); hs[e1] += w }
                    }
                }
            }
        }
        func filter(_ v: [Double]) -> [Double] { (0..<count).map { e in h[e].reduce(0) { $0 + $1.1 * v[$1.0] } / hs[e] } }
        func filterSensitivity(_ v: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: count)
            for e in 0..<count { for (j, w) in h[e] { out[j] += w * v[e] / hs[e] } }
            return out
        }
        let eMin = 1e-9, e0 = 1.0
        var x = [Double](repeating: volfrac, count: count)
        var xPhys = x
        var change = 1.0, loop = 0, c = 0.0
        while change > 0.01 && loop < maxLoops {
            loop += 1
            let moduli = xPhys.map { eMin + pow($0, penal) * (e0 - eMin) }
            let ce = elementEnergies(solve(moduli))
            c = zip(moduli, ce).reduce(0) { $0 + $1.0 * $1.1 }
            let dc = filterSensitivity((0..<count).map { -penal * (e0 - eMin) * pow(xPhys[$0], penal - 1) * ce[$0] })
            let dv = filterSensitivity([Double](repeating: 1, count: count))
            var l1 = 0.0, l2 = 1e9
            var xnew = x
            while (l2 - l1) / (l1 + l2) > 1e-3 {
                let lmid = 0.5 * (l2 + l1)
                for e in 0..<count {
                    xnew[e] = max(0, max(x[e] - 0.2, min(1, min(x[e] + 0.2, x[e] * (-dc[e] / dv[e] / lmid).squareRoot()))))
                }
                xPhys = filter(xnew)
                if xPhys.reduce(0, +) > volfrac * Double(count) { l1 = lmid } else { l2 = lmid }
            }
            change = zip(xnew, x).map { abs($0 - $1) }.max() ?? 0
            x = xnew
        }
        return (c, xPhys, loop)
    }
}

/// The top88 Q4 model as a backend of the generative design optimiser
/// (grid element (x, y) ↔ top88 element x·nely + y, y counted from the top).
final class Top88Evaluator: ComplianceEvaluator {
    let problem: Top88Problem
    init(_ problem: Top88Problem) { self.problem = problem }

    func evaluate(moduli: [Double]) -> (compliance: Double, energies: [Double]) {
        let nelx = problem.nelx, nely = problem.nely
        var e88 = [Double](repeating: 0, count: nelx * nely)
        for x in 0..<nelx { for y in 0..<nely { e88[x * nely + y] = moduli[y * nelx + x] } }
        let ce = problem.elementEnergies(problem.solve(e88))
        var out = [Double](repeating: 0, count: e88.count)
        for x in 0..<nelx { for y in 0..<nely { out[y * nelx + x] = ce[x * nely + y] } }
        return (zip(e88, ce).reduce(0) { $0 + $1.0 * $1.1 }, out)
    }
}
