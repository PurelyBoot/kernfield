//
//  OptimizationStudy.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// A CAD parameter the optimisation varies.
struct OptimizationVariable: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// Name in the CAD parameter table.
    var parameterName: String
    var lower: Double
    var upper: Double
    /// Grid sampling: values per variable (≥ 2).
    var levels: Int = 3
}

/// What each design is judged by.
enum OptimizationMetric: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable, Sendable {
    case mass, volume, cd, cl, liftToDrag, dragForce, maxStress, maxDisplacement

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mass: return L("Mass")
        case .volume: return L("Volume")
        case .cd: return "Cd"
        case .cl: return "Cl"
        case .liftToDrag: return L("Lift/drag L/D")
        case .dragForce: return L("Drag force")
        case .maxStress: return L("Max. von Mises stress")
        case .maxDisplacement: return L("Max. displacement")
        }
    }

    var unit: String {
        switch self {
        case .mass: return "kg"
        case .volume: return "cm³"
        case .cd, .cl, .liftToDrag: return ""
        case .dragForce: return "N"
        case .maxStress: return "MPa"
        case .maxDisplacement: return "mm"
        }
    }

    var needsCFD: Bool { [.cd, .cl, .liftToDrag, .dragForce].contains(self) }
    var needsFEM: Bool { [.maxStress, .maxDisplacement].contains(self) }
}

struct OptimizationObjective: Codable, Equatable, Sendable {
    var metric: OptimizationMetric
    var maximize: Bool
}

struct OptimizationConstraint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var metric: OptimizationMetric
    /// true: metric ≤ limit; false: metric ≥ limit.
    var isUpperBound: Bool
    var limit: Double

    func isSatisfied(by value: Double?) -> Bool {
        guard let value, value.isFinite else { return false }
        return isUpperBound ? value <= limit : value >= limit
    }
}

enum OptimizationSampling: Codable, Equatable, Sendable {
    /// Every combination of the variables' levels.
    case grid
    /// n designs, stratified per variable (reproducible with the seed).
    case latinHypercube(count: Int, seed: UInt64)
}

struct OptimizationDesign: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable { case queued, running, done, failed, cancelled }

    var id = UUID()
    var index: Int
    var values: [String: Double]
    var status: Status = .queued
    var metrics: [OptimizationMetric: Double] = [:]
    var cfdCasePath: String?
    var femCasePath: String?
    var message: String?
}

struct OptimizationStudy: Codable, Equatable, Sendable {
    var name: String
    var variables: [OptimizationVariable]
    var objectives: [OptimizationObjective]
    var constraints: [OptimizationConstraint] = []
    var sampling: OptimizationSampling = .grid
    var designs: [OptimizationDesign] = []
    var createdAt = Date()

    var needsCFD: Bool { (objectives.map(\.metric) + constraints.map(\.metric)).contains { $0.needsCFD } }
    var needsFEM: Bool { (objectives.map(\.metric) + constraints.map(\.metric)).contains { $0.needsFEM } }

    /// Fills `designs` from the variables and the sampling plan.
    mutating func generateDesigns() {
        // The setup picker can point two rows at the same CAD parameter. One
        // parameter is one design dimension: keep its first row (a duplicate key
        // used to trap in Dictionary(uniqueKeysWithValues:)).
        var seen = Set<String>()
        variables = variables.filter { seen.insert($0.parameterName).inserted }
        let samples: [[Double]]
        switch sampling {
        case .grid:
            samples = Self.grid(variables)
        case .latinHypercube(let count, let seed):
            samples = Self.latinHypercube(variables, count: count, seed: seed)
        }
        designs = samples.enumerated().map { index, row in
            OptimizationDesign(index: index + 1, values: Dictionary(uniqueKeysWithValues: zip(variables.map(\.parameterName), row)))
        }
    }

    static func grid(_ variables: [OptimizationVariable]) -> [[Double]] {
        variables.reduce([[]]) { rows, variable in
            let n = max(variable.levels, 2)
            let values = (0..<n).map { variable.lower + (variable.upper - variable.lower) * Double($0) / Double(n - 1) }
            return rows.flatMap { row in values.map { row + [$0] } }
        }
    }

    /// One sample in every 1/n stratum of every variable, randomly paired.
    static func latinHypercube(_ variables: [OptimizationVariable], count: Int, seed: UInt64) -> [[Double]] {
        let n = max(count, 1)
        var generator = OptimizationRandom(seed: seed)
        let columns = variables.map { variable -> [Double] in
            var strata = Array(0..<n)
            strata.shuffle(using: &generator)
            return strata.map { stratum in
                let u = (Double(stratum) + Double.random(in: 0..<1, using: &generator)) / Double(n)
                return variable.lower + (variable.upper - variable.lower) * u
            }
        }
        return (0..<n).map { i in columns.map { $0[i] } }
    }

    // MARK: Results

    func isFeasible(_ design: OptimizationDesign) -> Bool {
        design.status == .done && constraints.allSatisfy { $0.isSatisfied(by: design.metrics[$0.metric]) }
    }

    /// Feasible, finished designs no other design beats in every objective.
    func paretoFront() -> [OptimizationDesign] {
        let candidates = designs.filter { design in
            isFeasible(design) && objectives.allSatisfy { design.metrics[$0.metric]?.isFinite == true }
        }
        func score(_ design: OptimizationDesign) -> [Double] {
            objectives.map { objective in
                let value = design.metrics[objective.metric] ?? .infinity
                return objective.maximize ? -value : value
            }
        }
        let scores = candidates.map(score)
        return candidates.enumerated().filter { i, _ in
            !scores.indices.contains { j in
                j != i && zip(scores[j], scores[i]).allSatisfy { $0 <= $1 } && zip(scores[j], scores[i]).contains { $0 < $1 }
            }
        }
        .map(\.element)
        .sorted { (score($0).first ?? 0) < (score($1).first ?? 0) }
    }

    func csv() -> String {
        let names = variables.map(\.parameterName)
        let metrics = OptimizationMetric.allCases.filter { metric in designs.contains { $0.metrics[metric] != nil } }
        let front = Set(paretoFront().map(\.id))
        var lines = [(["design", "status", "feasible", "pareto"] + names + metrics.map(\.rawValue) + ["cfd_case", "fem_case"]).joined(separator: ",")]
        for design in designs {
            let row = [String(design.index), design.status.rawValue, isFeasible(design) ? "1" : "0", front.contains(design.id) ? "1" : "0"]
                + names.map { design.values[$0].map { String(format: "%.6g", $0) } ?? "" }
                + metrics.map { design.metrics[$0].map { String(format: "%.6g", $0) } ?? "" }
                + [design.cfdCasePath ?? "", design.femCasePath ?? ""]
            lines.append(row.map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Deterministic generator so a study's sample plan can be reproduced.
struct OptimizationRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum OptimizationGeometry {
    /// Enclosed volume of a closed STL mesh in its own units³ (divergence theorem).
    static func volume(of mesh: STLMesh) -> Double {
        var total = 0.0
        for t in 0..<mesh.triangleCount {
            let (a, b, c) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
            let p = SIMD3(a.0, a.1, a.2), q = SIMD3(b.0, b.1, b.2), r = SIMD3(c.0, c.1, c.2)
            total += simd_dot(p, simd_cross(q, r)) / 6
        }
        return abs(total)
    }

    /// Finds a picked face again on a changed geometry: the triangle closest
    /// to the old centroid whose normal still matches, grown to the whole
    /// planar face. nil when the face no longer exists.
    static func remap(_ region: FEMFaceRegion, onto mesh: STLMesh, normalToleranceDegrees: Double = 15) -> FEMFaceRegion? {
        let normal = SIMD3(region.normalX, region.normalY, region.normalZ)
        let centroid = SIMD3(region.centroidX, region.centroidY, region.centroidZ)
        let box = mesh.boundingBox
        let diagonal = max(simd_length(SIMD3(box.maxX - box.minX, box.maxY - box.minY, box.maxZ - box.minZ)), 1e-9)
        let minDot = cos(normalToleranceDegrees * .pi / 180)
        var best: (index: Int, distance: Double)?
        for t in 0..<mesh.triangleCount {
            let n = STLFaceClusterer.triangleNormal(mesh: mesh, triangle: t)
            guard simd_dot(SIMD3(n.0, n.1, n.2), normal) >= minDot else { continue }
            let (a, b, c) = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
            let centre = (SIMD3(a.0, a.1, a.2) + SIMD3(b.0, b.1, b.2) + SIMD3(c.0, c.1, c.2)) / 3
            let distance = simd_length(centre - centroid)
            if distance < (best?.distance ?? .infinity) { best = (t, distance) }
        }
        guard let best, best.distance <= 0.25 * diagonal + 1e-9,
              var remapped = STLFaceClusterer.region(
                from: mesh, seedTriangleIndex: best.index,
                maxTriangles: STLFaceClusterer.fullFaceMaxTriangles, selection: .planar
              ) else { return nil }
        remapped.id = region.id
        return remapped
    }
}
