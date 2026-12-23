//
//  FEMReferenceHexSolver.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Small independent solver for the C3D8 / DC3D8 decks the app writes. It
//  stands in for CalculiX in unit tests: full 2×2×2 Gauss integration (as
//  CalculiX's C3D8), consistent mass and capacity, Cholesky solves via
//  Accelerate, stresses extrapolated from the Gauss points to the nodes and
//  averaged between elements, backward Euler in time, and subspace iteration
//  for eigenfrequencies.
//

import Accelerate
import Foundation
import simd
@testable import Kernfield___Open_Engineering_Workbench

struct FEMReferenceDeck {
    enum Step: Equatable {
        case staticLinear
        case heatSteady
        case heatTransient(dt: Double, total: Double)
        case coupledSteady
        case frequency(modes: Int, lowerHz: Double)
    }

    var nodes: [Int: SIMD3<Double>] = [:]
    var elementIDs: [Int] = []
    var elements: [[Int]] = []
    var sets: [String: [Int]] = [:]
    var fixedNodes = Set<Int>()
    var forces: [Int: SIMD3<Double>] = [:]
    var youngsModulus = 0.0
    var poissonsRatio = 0.0
    var density = 0.0
    var gravity = SIMD3<Double>(0, 0, 0)
    // Heat transfer
    var conductivity = 0.0
    var specificHeat = 0.0
    var expansion = 0.0
    var expansionZero = 0.0
    var initialTemperature: [Int: Double] = [:]
    var fixedTemperatures: [Int: Double] = [:]
    var heatLoads: [Int: Double] = [:]
    var bodyFlux = 0.0
    var films: [(element: Int, face: Int, sink: Double, h: Double)] = []
    var step: Step = .staticLinear

    enum ParseError: Error { case unsupported(String) }

    init(inp text: String) throws {
        var keyword = ""
        var keywordLine = ""
        var currentSet = ""
        func targets(_ name: String) -> [Int] {
            if let id = Int(name) { return [id] }
            return sets[name] ?? []
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("**") { continue }
            if line.hasPrefix("*") {
                let upper = line.uppercased()
                keywordLine = upper
                keyword = upper.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? upper
                if keyword == "*ELEMENT", !upper.contains("C3D8") || upper.contains("C3D8I") || upper.contains("C3D8R") {
                    throw ParseError.unsupported(line)
                }
                if keyword == "*NSET", let range = line.range(of: "NSET=", options: .caseInsensitive) {
                    currentSet = String(line[range.upperBound...]).split(separator: ",").first.map {
                        $0.trimmingCharacters(in: .whitespaces)
                    } ?? ""
                    sets[currentSet] = []
                }
                if keyword == "*EXPANSION", let range = upper.range(of: "ZERO=") {
                    expansionZero = Double(upper[range.upperBound...].trimmingCharacters(in: .whitespaces)) ?? 0
                }
                if keyword == "*HEAT TRANSFER" || keyword == "*COUPLED TEMPERATURE-DISPLACEMENT", upper.contains("STEADY STATE") {
                    step = keyword == "*HEAT TRANSFER" ? .heatSteady : .coupledSteady
                }
                continue
            }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            switch keyword {
            case "*NODE":
                nodes[Int(fields[0])!] = SIMD3(Double(fields[1])!, Double(fields[2])!, Double(fields[3])!)
            case "*ELEMENT":
                elementIDs.append(Int(fields[0])!)
                elements.append(fields.dropFirst().compactMap { Int($0) })
            case "*NSET":
                sets[currentSet, default: []].append(contentsOf: fields.compactMap { Int($0) })
            case "*BOUNDARY":
                let first = Int(fields[1]) ?? 1
                if first == 11 {
                    let value = fields.count > 3 ? Double(fields[3]) ?? 0 : 0
                    for id in targets(fields[0]) { fixedTemperatures[id] = value }
                } else {
                    for id in targets(fields[0]) { fixedNodes.insert(id) }
                }
            case "*CLOAD":
                let dof = Int(fields[1])! - 1, value = Double(fields[2])!
                for id in targets(fields[0]) { forces[id, default: .zero][dof] += value }
            case "*CFLUX":
                for id in targets(fields[0]) { heatLoads[id, default: 0] += Double(fields[2])! }
            case "*DFLUX" where fields.count >= 3 && fields[1].uppercased() == "BF":
                bodyFlux = Double(fields[2])!
            case "*FILM":
                films.append((Int(fields[0])!, Int(fields[1].dropFirst())!, Double(fields[2])!, Double(fields[3])!))
            case "*ELASTIC":
                youngsModulus = Double(fields[0])!
                poissonsRatio = Double(fields[1])!
            case "*DENSITY":
                density = Double(fields[0])!
            case "*CONDUCTIVITY":
                conductivity = Double(fields[0])!
            case "*SPECIFIC HEAT":
                specificHeat = Double(fields[0])!
            case "*EXPANSION":
                expansion = Double(fields[0])!
            case "*INITIAL CONDITIONS":
                for id in targets(fields[0]) { initialTemperature[id] = Double(fields[1])! }
            case "*DLOAD" where fields.count >= 6 && fields[1].uppercased() == "GRAV":
                gravity = Double(fields[2])! * SIMD3(Double(fields[3])!, Double(fields[4])!, Double(fields[5])!)
            case "*HEAT TRANSFER" where keywordLine.contains("DIRECT"):
                step = .heatTransient(dt: Double(fields[0])!, total: Double(fields[1])!)
            case "*FREQUENCY":
                step = .frequency(modes: Int(fields[0])!, lowerHz: fields.count > 2 ? Double(fields[2]) ?? 0 : 0)
            default:
                continue
            }
        }
    }
}

/// Symmetric positive definite sparse matrix (lower triangle) with its Cholesky factor.
private final class FactoredMatrix {
    let n: Int
    let matrix: SparseMatrix_Double
    let factor: SparseOpaqueFactorization_Double

    init(n: Int, rows: [Int32], cols: [Int32], values: [Double]) throws {
        self.n = n
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        matrix = SparseConvertFromCoordinate(Int32(n), Int32(n), rows.count, 1, attributes, rows, cols, values)
        factor = SparseFactor(SparseFactorizationCholesky, matrix)
        guard factor.status == SparseStatusOK else {
            SparseCleanup(factor)
            SparseCleanup(matrix)
            throw FEMReferenceHexSolver.SolveError.factorizationFailed
        }
    }

    deinit {
        SparseCleanup(factor)
        SparseCleanup(matrix)
    }

    func solve(_ rhs: [Double]) -> [Double] {
        var b = rhs
        var x = [Double](repeating: 0, count: n)
        b.withUnsafeMutableBufferPointer { bp in
            x.withUnsafeMutableBufferPointer { xp in
                SparseSolve(factor, DenseVector_Double(count: Int32(n), data: bp.baseAddress!),
                            DenseVector_Double(count: Int32(n), data: xp.baseAddress!))
            }
        }
        return x
    }

    /// Column-major n × p right-hand sides.
    func solve(columns rhs: [Double], count p: Int) -> [Double] {
        var b = rhs
        var x = [Double](repeating: 0, count: n * p)
        b.withUnsafeMutableBufferPointer { bp in
            x.withUnsafeMutableBufferPointer { xp in
                SparseSolve(factor,
                            DenseMatrix_Double(rowCount: Int32(n), columnCount: Int32(p), columnStride: Int32(n),
                                               attributes: SparseAttributes_t(), data: bp.baseAddress!),
                            DenseMatrix_Double(rowCount: Int32(n), columnCount: Int32(p), columnStride: Int32(n),
                                               attributes: SparseAttributes_t(), data: xp.baseAddress!))
            }
        }
        return x
    }
}

/// Symmetric sparse matrix for products (lower triangle stored).
private final class SymmetricMatrix {
    let n: Int
    let matrix: SparseMatrix_Double

    init(n: Int, rows: [Int32], cols: [Int32], values: [Double]) {
        self.n = n
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        matrix = SparseConvertFromCoordinate(Int32(n), Int32(n), rows.count, 1, attributes, rows, cols, values)
    }

    deinit { SparseCleanup(matrix) }

    func multiply(columns x: [Double], count p: Int) -> [Double] {
        var input = x
        var output = [Double](repeating: 0, count: n * p)
        input.withUnsafeMutableBufferPointer { xp in
            output.withUnsafeMutableBufferPointer { yp in
                SparseMultiply(matrix,
                               DenseMatrix_Double(rowCount: Int32(n), columnCount: Int32(p), columnStride: Int32(n),
                                                  attributes: SparseAttributes_t(), data: xp.baseAddress!),
                               DenseMatrix_Double(rowCount: Int32(n), columnCount: Int32(p), columnStride: Int32(n),
                                                  attributes: SparseAttributes_t(), data: yp.baseAddress!))
            }
        }
        return output
    }
}

enum FEMReferenceHexSolver {
    enum SolveError: Error { case factorizationFailed, unsupportedStep }

    static let corners: [SIMD3<Double>] = [
        [-1, -1, -1], [1, -1, -1], [1, 1, -1], [-1, 1, -1],
        [-1, -1, 1], [1, -1, 1], [1, 1, 1], [-1, 1, 1],
    ]

    static func shape(_ xi: SIMD3<Double>) -> [Double] {
        corners.map { (1 + $0.x * xi.x) * (1 + $0.y * xi.y) * (1 + $0.z * xi.z) / 8 }
    }

    static func shapeDerivatives(_ xi: SIMD3<Double>) -> [SIMD3<Double>] {
        corners.map { c in
            SIMD3(c.x * (1 + c.y * xi.y) * (1 + c.z * xi.z),
                  c.y * (1 + c.x * xi.x) * (1 + c.z * xi.z),
                  c.z * (1 + c.x * xi.x) * (1 + c.y * xi.y)) / 8
        }
    }

    static func elasticity(_ e: Double, _ nu: Double) -> [[Double]] {
        let f = e / ((1 + nu) * (1 - 2 * nu))
        var d = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 6)
        for i in 0..<3 { for j in 0..<3 { d[i][j] = f * (i == j ? 1 - nu : nu) } }
        for i in 3..<6 { d[i][i] = f * (1 - 2 * nu) / 2 }
        return d
    }

    /// Shape-function gradients in x and det J at `xi`.
    static func gradients(_ xi: SIMD3<Double>, _ x: [SIMD3<Double>]) -> (g: [SIMD3<Double>], detJ: Double) {
        let dN = shapeDerivatives(xi)
        var jac = simd_double3x3(0)
        for a in 0..<8 { jac += simd_double3x3(rows: [dN[a].x * x[a], dN[a].y * x[a], dN[a].z * x[a]]) }
        let inverse = jac.inverse
        return (dN.map { inverse * $0 }, jac.determinant)
    }

    /// Strain-displacement matrix (6 × 24, engineering shear) and det J at `xi`.
    static func strainMatrix(_ xi: SIMD3<Double>, _ x: [SIMD3<Double>]) -> (b: [[Double]], detJ: Double) {
        let (gradient, detJ) = gradients(xi, x)
        var b = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 6)
        for a in 0..<8 {
            let g = gradient[a]
            b[0][3 * a] = g.x; b[1][3 * a + 1] = g.y; b[2][3 * a + 2] = g.z
            b[3][3 * a] = g.y; b[3][3 * a + 1] = g.x
            b[4][3 * a + 1] = g.z; b[4][3 * a + 2] = g.y
            b[5][3 * a] = g.z; b[5][3 * a + 2] = g.x
        }
        return (b, detJ)
    }

    static let gaussPoints: [SIMD3<Double>] = corners.map { $0 / 3.0.squareRoot() }

    static func stiffness(_ x: [SIMD3<Double>], _ d: [[Double]]) -> [Double] {
        var k = [Double](repeating: 0, count: 576)
        for gp in gaussPoints {
            let (b, detJ) = strainMatrix(gp, x)
            var db = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 6)
            for i in 0..<6 { for j in 0..<24 { var s = 0.0; for m in 0..<6 { s += d[i][m] * b[m][j] }; db[i][j] = s } }
            for i in 0..<24 { for j in 0..<24 { var s = 0.0; for m in 0..<6 { s += b[m][i] * db[m][j] }; k[i * 24 + j] += s * detJ } }
        }
        return k
    }

    /// Consistent scalar mass ∫ N_a N_b dV (8 × 8, unit density).
    static func scalarMass(_ x: [SIMD3<Double>]) -> [Double] {
        var m = [Double](repeating: 0, count: 64)
        for gp in gaussPoints {
            let n = shape(gp), detJ = gradients(gp, x).detJ
            for a in 0..<8 { for b in 0..<8 { m[a * 8 + b] += n[a] * n[b] * detJ } }
        }
        return m
    }

    /// Conduction ∫ ∇N_a·∇N_b dV (8 × 8, unit conductivity).
    static func conduction(_ x: [SIMD3<Double>]) -> [Double] {
        var k = [Double](repeating: 0, count: 64)
        for gp in gaussPoints {
            let (g, detJ) = gradients(gp, x)
            for a in 0..<8 { for b in 0..<8 { k[a * 8 + b] += simd_dot(g[a], g[b]) * detJ } }
        }
        return k
    }

    private static func key(_ x: [SIMD3<Double>]) -> SIMD3<Int> {
        let size = x[6] - x[0]
        return SIMD3<Int>(Int((size.x * 1e9).rounded()), Int((size.y * 1e9).rounded()), Int((size.z * 1e9).rounded()))
    }

    // MARK: Statics (optionally with thermal strain)

    /// Solves the deck and returns nodal results (metres, pascal) as the app's reader would.
    /// `temperatures` adds the thermal strain α·(T − T₀) of a coupled run.
    static func solve(_ deck: FEMReferenceDeck, temperatures: [Int: Double]? = nil) throws -> FEMNodalResults {
        let d = elasticity(deck.youngsModulus, deck.poissonsRatio)
        let nodeIDs = deck.nodes.keys.sorted()
        var equation: [Int: Int] = [:]
        for id in nodeIDs where !deck.fixedNodes.contains(id) { equation[id] = equation.count }
        let n = equation.count * 3
        func thermalStrain(_ element: [Int], _ gp: SIMD3<Double>) -> Double {
            guard let temperatures else { return 0 }
            let shapeValues = shape(gp)
            let t = (0..<8).reduce(0.0) { $0 + shapeValues[$1] * (temperatures[element[$1]] ?? deck.expansionZero) }
            return deck.expansion * (t - deck.expansionZero)
        }

        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        var load = [Double](repeating: 0, count: n)
        var cache: [SIMD3<Int>: [Double]] = [:]
        for element in deck.elements {
            let x = element.map { deck.nodes[$0]! }
            let k = cache[key(x)] ?? stiffness(x, d)
            cache[key(x)] = k
            let size = x[6] - x[0]
            let volume = size.x * size.y * size.z
            var thermalLoad = [Double](repeating: 0, count: 24)
            if temperatures != nil {
                for gp in gaussPoints {
                    let eps = thermalStrain(element, gp)
                    guard eps != 0 else { continue }
                    let (b, detJ) = strainMatrix(gp, x)
                    let sigma = (0..<6).map { i in (0..<3).reduce(0.0) { $0 + d[i][$1] * eps } }
                    for j in 0..<24 { thermalLoad[j] += (0..<6).reduce(0.0) { $0 + b[$1][j] * sigma[$1] } * detJ }
                }
            }
            for a in 0..<8 {
                guard let ea = equation[element[a]] else { continue }
                for i in 0..<3 { load[ea * 3 + i] += deck.density * deck.gravity[i] * volume / 8 + thermalLoad[a * 3 + i] }
                for bNode in 0..<8 {
                    guard let eb = equation[element[bNode]] else { continue }
                    for i in 0..<3 {
                        for j in 0..<3 {
                            let r = ea * 3 + i, c = eb * 3 + j
                            guard r >= c else { continue }
                            rows.append(Int32(r)); cols.append(Int32(c)); values.append(k[(a * 3 + i) * 24 + bNode * 3 + j])
                        }
                    }
                }
            }
        }
        for (id, force) in deck.forces {
            guard let e = equation[id] else { continue }
            for i in 0..<3 { load[e * 3 + i] += force[i] }
        }
        let solution = try FactoredMatrix(n: n, rows: rows, cols: cols, values: values).solve(load)
        func displacement(_ id: Int) -> SIMD3<Double> {
            guard let e = equation[id] else { return .zero }
            return SIMD3(solution[e * 3], solution[e * 3 + 1], solution[e * 3 + 2])
        }

        // Gauss-point stresses extrapolated to the corners, averaged per node.
        var stressSum: [Int: [Double]] = [:]
        var stressCount: [Int: Int] = [:]
        let extrapolation = corners.map { shape($0 * 3.0.squareRoot()) }
        for element in deck.elements {
            let x = element.map { deck.nodes[$0]! }
            var u = [Double](repeating: 0, count: 24)
            for a in 0..<8 { let v = displacement(element[a]); u[3 * a] = v.x; u[3 * a + 1] = v.y; u[3 * a + 2] = v.z }
            let gaussStress: [[Double]] = gaussPoints.map { gp in
                let b = strainMatrix(gp, x).b
                let eps = thermalStrain(element, gp)
                var strain = [Double](repeating: 0, count: 6)
                for i in 0..<6 {
                    for j in 0..<24 { strain[i] += b[i][j] * u[j] }
                    if i < 3 { strain[i] -= eps }
                }
                var stress = [Double](repeating: 0, count: 6)
                for i in 0..<6 { for j in 0..<6 { stress[i] += d[i][j] * strain[j] } }
                return stress
            }
            for a in 0..<8 {
                var s = [Double](repeating: 0, count: 6)
                for g in 0..<8 { for c in 0..<6 { s[c] += extrapolation[a][g] * gaussStress[g][c] } }
                let id = element[a]
                stressSum[id] = zip(stressSum[id] ?? [0, 0, 0, 0, 0, 0], s).map(+)
                stressCount[id, default: 0] += 1
            }
        }
        let nodes = nodeIDs.map { id -> FEMNodalResults.Node in
            let s = (stressSum[id] ?? [0, 0, 0, 0, 0, 0]).map { $0 / Double(max(stressCount[id] ?? 1, 1)) }
            let xy: Double = s[0] - s[1], yz: Double = s[1] - s[2], zx: Double = s[2] - s[0]
            let normal: Double = xy * xy + yz * yz + zx * zx
            let shear: Double = s[3] * s[3] + s[4] * s[4] + s[5] * s[5]
            let mises: Double = (0.5 * normal + 3 * shear).squareRoot()
            return FEMNodalResults.Node(id: id, position: deck.nodes[id]!, displacement: displacement(id), vonMises: mises)
        }
        let maxU = nodes.map { simd_length($0.displacement) }.max() ?? 0
        let maxS = nodes.compactMap(\.vonMises).max()
        return FEMNodalResults(nodes: nodes, surfaceTriangles: [], maxDisplacementMagnitude: maxU,
                               displayDisplacementMagnitude: maxU, maxVonMises: maxS, displayVonMises: maxS)
    }

    // MARK: Heat conduction

    /// Final temperature per node; steady or backward Euler (as CalculiX *HEAT TRANSFER, DIRECT).
    static func solveTemperatures(_ deck: FEMReferenceDeck) throws -> [Int: Double] {
        let nodeIDs = deck.nodes.keys.sorted()
        var equation: [Int: Int] = [:]
        for id in nodeIDs where deck.fixedTemperatures[id] == nil { equation[id] = equation.count }
        let n = equation.count
        let transient: (dt: Double, steps: Int)?
        switch deck.step {
        case .heatSteady, .coupledSteady: transient = nil
        case .heatTransient(let dt, let total): transient = (dt, Int((total / dt).rounded()))
        default: throw SolveError.unsupportedStep
        }
        let capacity = deck.density * deck.specificHeat
        let elementIndex = Dictionary(uniqueKeysWithValues: deck.elementIDs.enumerated().map { ($1, $0) })

        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        var massRows: [Int32] = [], massCols: [Int32] = [], massValues: [Double] = []
        var rhs = [Double](repeating: 0, count: n)
        func add(_ a: Int, _ b: Int, stiffness k: Double, mass m: Double) {
            // a, b node IDs.
            if let ea = equation[a] {
                if let eb = equation[b] {
                    if ea >= eb {
                        rows.append(Int32(ea)); cols.append(Int32(eb)); values.append(k + (transient.map { m / $0.dt } ?? 0))
                        if m != 0 { massRows.append(Int32(ea)); massCols.append(Int32(eb)); massValues.append(m) }
                    }
                } else if let tb = deck.fixedTemperatures[b] {
                    // Prescribed temperatures are constant in time: only k·T_b moves to the right side.
                    rhs[ea] -= k * tb
                }
            }
        }
        var conductionCache: [SIMD3<Int>: ([Double], [Double])] = [:]
        for element in deck.elements {
            let x = element.map { deck.nodes[$0]! }
            let matrices = conductionCache[key(x)] ?? (conduction(x), scalarMass(x))
            conductionCache[key(x)] = matrices
            for a in 0..<8 {
                if let ea = equation[element[a]] {
                    rhs[ea] += deck.bodyFlux * (0..<8).reduce(0.0) { $0 + matrices.1[a * 8 + $1] }
                }
                for b in 0..<8 {
                    add(element[a], element[b], stiffness: deck.conductivity * matrices.0[a * 8 + b],
                        mass: capacity * matrices.1[a * 8 + b])
                }
            }
        }
        for film in deck.films {
            guard let index = elementIndex[film.element] else { continue }
            let face = ThermalFieldDeck.hexFaces[film.face - 1].map { deck.elements[index][$0] }
            let p = face.map { deck.nodes[$0]! }
            let area = simd_length(simd_cross(p[2] - p[0], p[3] - p[1])) / 2
            for a in 0..<4 {
                if let ea = equation[face[a]] { rhs[ea] += film.h * film.sink * area / 4 }
                for b in 0..<4 {
                    let weight: Double = a == b ? 4 : ((a - b + 4) % 4 == 2 ? 1 : 2)
                    add(face[a], face[b], stiffness: film.h * area / 36 * weight, mass: 0)
                }
            }
        }
        for (id, value) in deck.heatLoads { if let e = equation[id] { rhs[e] += value } }

        let system = try FactoredMatrix(n: n, rows: rows, cols: cols, values: values)
        var free: [Double]
        if let transient {
            let mass = SymmetricMatrix(n: n, rows: massRows, cols: massCols, values: massValues)
            free = equation.sorted { $0.value < $1.value }.map { deck.initialTemperature[$0.key] ?? 0 }
            for _ in 0..<max(1, transient.steps) {
                let inertia = mass.multiply(columns: free, count: 1)
                free = system.solve((0..<n).map { rhs[$0] + inertia[$0] / transient.dt })
            }
        } else {
            free = system.solve(rhs)
        }
        var result = deck.fixedTemperatures
        for (id, e) in equation { result[id] = free[e] }
        return result
    }

    /// The app's result type for the reference temperatures (and thermal stress of a coupled deck).
    static func thermalResult(_ deck: FEMReferenceDeck) throws -> ThermalFieldResult {
        let temperatures = try solveTemperatures(deck)
        let ids = deck.nodes.keys.sorted()
        let stress = deck.step == .coupledSteady ? try solve(deck, temperatures: temperatures) : nil
        return ThermalFieldResult(nodeIDs: ids, positions: ids.map { deck.nodes[$0]! }, surfaceTriangles: [],
                                  frames: [.init(timeSeconds: 0, temperatures: ids.map { temperatures[$0]! })],
                                  stress: stress, notes: "reference")
    }

    // MARK: Eigenfrequencies

    /// Lowest eigenfrequencies [Hz] by subspace iteration with a positive shift,
    /// so free parts (singular stiffness) work as well.
    static func eigenfrequencies(_ deck: FEMReferenceDeck, count: Int) throws -> [Double] {
        let d = elasticity(deck.youngsModulus, deck.poissonsRatio)
        let nodeIDs = deck.nodes.keys.sorted()
        var equation: [Int: Int] = [:]
        for id in nodeIDs where !deck.fixedNodes.contains(id) { equation[id] = equation.count }
        let n = equation.count * 3
        let shift = pow(2 * Double.pi * 5, 2)
        var kRows: [Int32] = [], kCols: [Int32] = [], kValues: [Double] = []
        var mRows: [Int32] = [], mCols: [Int32] = [], mValues: [Double] = []
        var cache: [SIMD3<Int>: ([Double], [Double])] = [:]
        for element in deck.elements {
            let x = element.map { deck.nodes[$0]! }
            let matrices = cache[key(x)] ?? (stiffness(x, d), scalarMass(x))
            cache[key(x)] = matrices
            for a in 0..<8 {
                guard let ea = equation[element[a]] else { continue }
                for b in 0..<8 {
                    guard let eb = equation[element[b]] else { continue }
                    let m = deck.density * matrices.1[a * 8 + b]
                    for i in 0..<3 {
                        for j in 0..<3 {
                            let r = ea * 3 + i, c = eb * 3 + j
                            guard r >= c else { continue }
                            let k = matrices.0[(a * 3 + i) * 24 + b * 3 + j]
                            kRows.append(Int32(r)); kCols.append(Int32(c)); kValues.append(k + (i == j ? shift * m : 0))
                            if i == j { mRows.append(Int32(r)); mCols.append(Int32(c)); mValues.append(m) }
                        }
                    }
                }
            }
        }
        let shifted = try FactoredMatrix(n: n, rows: kRows, cols: kCols, values: kValues)
        let stiffnessOperator = SymmetricMatrix(n: n, rows: kRows, cols: kCols, values: kValues)
        let mass = SymmetricMatrix(n: n, rows: mRows, cols: mCols, values: mValues)
        let p = min(n, 2 * count + 8)
        var x = [Double](repeating: 0, count: n * p)
        var seed: UInt64 = 12345
        for i in 0..<(n * p) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            x[i] = Double(seed >> 11) / Double(1 << 53) - 0.5
        }
        var eigenvalues = [Double](repeating: 0, count: p)
        for _ in 0..<60 {
            let y = shifted.solve(columns: mass.multiply(columns: x, count: p), count: p)
            let ky = stiffnessOperator.multiply(columns: y, count: p)
            let my = mass.multiply(columns: y, count: p)
            let kr = gram(y, ky, n: n, p: p), mr = gram(y, my, n: n, p: p)
            let (values, vectors) = generalizedEigen(kr, mr, p: p)
            // x = y · vectors (n × p)
            x = [Double](repeating: 0, count: n * p)
            y.withUnsafeBufferPointer { yp in
                vectors.withUnsafeBufferPointer { vp in
                    x.withUnsafeMutableBufferPointer { xp in
                        cblas_dgemm(CblasColMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(p), Int32(p), 1,
                                    yp.baseAddress, Int32(n), vp.baseAddress, Int32(p), 0, xp.baseAddress, Int32(n))
                    }
                }
            }
            let converged = zip(values.prefix(count), eigenvalues.prefix(count)).allSatisfy { abs($0 - $1) <= 1e-10 * abs($0) }
            eigenvalues = values
            if converged { break }
        }
        return eigenvalues.prefix(count + 6).map { (max($0 - shift, 0)).squareRoot() / (2 * .pi) }
    }

    /// aᵀ·b for column-major n × p blocks.
    private static func gram(_ a: [Double], _ b: [Double], n: Int, p: Int) -> [Double] {
        var c = [Double](repeating: 0, count: p * p)
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                c.withUnsafeMutableBufferPointer { cp in
                    cblas_dgemm(CblasColMajor, CblasTrans, CblasNoTrans, Int32(p), Int32(p), Int32(n), 1,
                                ap.baseAddress, Int32(n), bp.baseAddress, Int32(n), 0, cp.baseAddress, Int32(p))
                }
            }
        }
        // Symmetrise round-off.
        for i in 0..<p { for j in 0..<i { let v = (c[i + j * p] + c[j + i * p]) / 2; c[i + j * p] = v; c[j + i * p] = v } }
        return c
    }

    /// K·v = λ·M·v for small dense symmetric matrices (column-major), ascending.
    private static func generalizedEigen(_ k: [Double], _ m: [Double], p: Int) -> ([Double], [Double]) {
        // M = L·Lᵀ
        var l = [Double](repeating: 0, count: p * p)
        for j in 0..<p {
            var s = m[j + j * p]
            for q in 0..<j { s -= l[j + q * p] * l[j + q * p] }
            l[j + j * p] = max(s, 1e-300).squareRoot()
            for i in (j + 1)..<max(j + 1, p) {
                var t = m[i + j * p]
                for q in 0..<j { t -= l[i + q * p] * l[j + q * p] }
                l[i + j * p] = t / l[j + j * p]
            }
        }
        func solveLower(_ b: [Double]) -> [Double] {
            var x = b
            for i in 0..<p { for q in 0..<i { x[i] -= l[i + q * p] * x[q] }; x[i] /= l[i + i * p] }
            return x
        }
        func solveUpper(_ b: [Double]) -> [Double] {
            var x = b
            for i in stride(from: p - 1, through: 0, by: -1) {
                for q in (i + 1)..<max(i + 1, p) { x[i] -= l[q + i * p] * x[q] }
                x[i] /= l[i + i * p]
            }
            return x
        }
        // C = L⁻¹ K L⁻ᵀ
        var temp = [Double](repeating: 0, count: p * p)
        for j in 0..<p { let col = solveLower(Array(k[(j * p)..<(j * p + p)])); for i in 0..<p { temp[i + j * p] = col[i] } }
        var c = [Double](repeating: 0, count: p * p)
        for i in 0..<p {
            let row = solveLower((0..<p).map { temp[i + $0 * p] })
            for j in 0..<p { c[i + j * p] = row[j] }
        }
        // Jacobi rotations.
        var v = [Double](repeating: 0, count: p * p)
        for i in 0..<p { v[i + i * p] = 1 }
        for _ in 0..<100 {
            var off = 0.0
            for i in 0..<p { for j in 0..<p where i != j { off += c[i + j * p] * c[i + j * p] } }
            if off < 1e-24 { break }
            for pp in 0..<p {
                for q in (pp + 1)..<max(pp + 1, p) {
                    let apq = c[pp + q * p]
                    guard abs(apq) > 1e-300 else { continue }
                    let theta = (c[q + q * p] - c[pp + pp * p]) / (2 * apq)
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let cs = 1 / (t * t + 1).squareRoot(), sn = t * cs
                    for r in 0..<p {
                        let crp = c[r + pp * p], crq = c[r + q * p]
                        c[r + pp * p] = cs * crp - sn * crq
                        c[r + q * p] = sn * crp + cs * crq
                    }
                    for r in 0..<p {
                        let cpr = c[pp + r * p], cqr = c[q + r * p]
                        c[pp + r * p] = cs * cpr - sn * cqr
                        c[q + r * p] = sn * cpr + cs * cqr
                    }
                    for r in 0..<p {
                        let vrp = v[r + pp * p], vrq = v[r + q * p]
                        v[r + pp * p] = cs * vrp - sn * vrq
                        v[r + q * p] = sn * vrp + cs * vrq
                    }
                }
            }
        }
        let order = (0..<p).sorted { c[$0 + $0 * p] < c[$1 + $1 * p] }
        let values = order.map { c[$0 + $0 * p] }
        // Vectors of the original problem: L⁻ᵀ·v
        var vectors = [Double](repeating: 0, count: p * p)
        for (column, index) in order.enumerated() {
            let back = solveUpper(Array(v[(index * p)..<(index * p + p)]))
            for i in 0..<p { vectors[i + column * p] = back[i] }
        }
        return (values, vectors)
    }
}
