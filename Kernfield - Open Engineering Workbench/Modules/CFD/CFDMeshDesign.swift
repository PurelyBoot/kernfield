//
//  CFDMeshDesign.swift
//  Kernfield - Open Engineering Workbench
//
//  Mesh inputs that follow from the flow: boxes with finer cells, wall
//  layers for a target y⁺ and the thin parts a mesh would otherwise miss.
//

import Foundation
import simd

/// Box (mm, geometry coordinates) in which the cells are refined.
struct CFDRefinementBox: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name = L("Refinement")
    var minimum = SIMD3<Double>()
    var maximum = SIMD3<Double>(100, 100, 100)
    /// Every level halves the background cell.
    var level = 3

    static let levels = 1...7

    func cellSize(background: Double) -> Double { background / pow(2, Double(level)) }

    /// Cells of this size that fill the box.
    func cellCount(background: Double) -> Double {
        let size = simd_max(maximum - minimum, .zero)
        return size.x * size.y * size.z / pow(cellSize(background: background), 3)
    }

    var validationMessage: String? {
        let size = maximum - minimum
        return (0..<3).allSatisfy { size[$0].isFinite && size[$0] > 0 } ? nil : L("\(name): the box needs a positive size in every direction.")
    }

    // MARK: snappyHexMeshDict

    private static func valid(_ settings: SimulationSettings) -> [(name: String, box: CFDRefinementBox)] {
        settings.refinementBoxes.filter { $0.validationMessage == nil }.enumerated().map { index, box in
            var box = box
            // The box follows the body; it stays aligned with the axes.
            if let pose = settings.pose, let centre = pose.centre {
                let corners = CFDZoneWriter.boxTriangles(min: box.minimum, max: box.maximum).flatMap { [$0.0, $0.1, $0.2] }.map { pose.move($0, centre: centre) }
                box.minimum = corners.reduce(corners[0], simd_min)
                box.maximum = corners.reduce(corners[0], simd_max)
            }
            return ("refinement\(index + 1)", box)
        }
    }

    static func geometryText(settings: SimulationSettings) -> String {
        valid(settings).map { name, box in
            """

                \(name)
                {
                    type box;
                    min \(CFDZoneWriter.vector(box.minimum / 1000));
                    max \(CFDZoneWriter.vector(box.maximum / 1000));
                }
            """
        }.joined()
    }

    static func regionsText(settings: SimulationSettings) -> String {
        valid(settings).map { name, box in
            """

                    \(name)
                    {
                        mode inside;
                        level \(min(max(box.level, levels.lowerBound), levels.upperBound));
                    }
            """
        }.joined()
    }
}

/// Prism layers on the walls: the proven default, or sized for a target y⁺.
struct CFDWallLayerSettings: Equatable, Codable, Sendable {
    enum Mode: String, CaseIterable, Identifiable, Codable, Sendable {
        case automatic, targetYPlus, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: return L("Standard (5 layers)")
            case .targetYPlus: return L("From target y⁺")
            case .off: return L("No layers")
            }
        }
    }

    var mode = Mode.automatic
    var targetYPlus = 40.0
    /// Measured ÷ estimated friction velocity of an earlier run, 1 without one.
    var correction = 1.0

    /// Layers for one flow case.
    struct Design: Equatable, Sendable {
        /// Height of the first cell [m]; y⁺ is taken at its centre.
        var firstHeight: Double
        var count: Int
        var expansion: Double
        /// Estimated boundary-layer thickness at the end of the body [m].
        var boundaryLayer: Double
        /// Surface cell the outermost layer has to fit to [m].
        var surfaceCell: Double
        /// The surface cells alone already reach the target.
        var isCoarserThanSurface: Bool

        /// Surface cell ÷ last layer.
        var outerJump: Double { surfaceCell / (firstHeight * pow(expansion, Double(count - 1))) }
        var total: Double { expansion == 1 ? firstHeight * Double(count) : firstHeight * (pow(expansion, Double(count)) - 1) / (expansion - 1) }
    }

    static let maximumLayers = 20

    /// Turbulent flat plate: Cf = 0.058·Re^(−1/5), u_τ = U·√(Cf/2).
    static func frictionVelocity(velocity: Double, length: Double, kinematicViscosity: Double) -> Double? {
        guard velocity > 0, length > 0, kinematicViscosity > 0 else { return nil }
        return velocity * (0.058 * pow(velocity * length / kinematicViscosity, -0.2) / 2).squareRoot()
    }

    func design(velocity: Double, length: Double, kinematicViscosity: Double, cellSizeMillimetres: Double) -> Design? {
        guard mode == .targetYPlus, targetYPlus > 0, correction > 0, cellSizeMillimetres > 0,
              let friction = Self.frictionVelocity(velocity: velocity, length: length, kinematicViscosity: kinematicViscosity) else { return nil }
        let first = 2 * targetYPlus * kinematicViscosity / (friction * correction)
        // The body surface gets cells of level 2 to 4; level 3 is the usual one.
        let surface = cellSizeMillimetres / 1000 / 8
        let thickness = 0.37 * length * pow(velocity * length / kinematicViscosity, -0.2)
        guard first < 0.4 * surface else {
            return Design(firstHeight: min(first, 0.6 * surface), count: 1, expansion: 1.3, boundaryLayer: thickness, surfaceCell: surface, isCoarserThanSurface: true)
        }
        // Edges and refinement boxes have cells 2 to 4 times finer. Layers much
        // thicker than about a third of the usual cell are dropped there (tried
        // with snappyHexMesh: 98 to 100 % of the thickness with this limit, 67 %
        // with three times as much).
        func count(_ expansion: Double) -> Int { Int((log(1 + 0.3 * surface * (expansion - 1) / first) / log(expansion)).rounded()) }
        let expansion = count(1.3) > 12 ? 1.4 : 1.3
        let least = 3.99 * first < 0.7 * surface ? 3 : 2
        return Design(firstHeight: first, count: min(max(count(expansion), least), Self.maximumLayers), expansion: expansion, boundaryLayer: thickness, surfaceCell: surface, isCoarserThanSurface: false)
    }

    /// Takes over how far a finished run was from its target: y⁺ grows with
    /// the height of the first cell and with the friction velocity.
    mutating func correct(measuredYPlus: Double, of written: CFDWallLayerSettings) {
        guard measuredYPlus > 0, written.targetYPlus > 0, written.mode == .targetYPlus else { return }
        correction = min(max(written.correction * measuredYPlus / written.targetYPlus, 0.1), 10)
    }

    /// Thin wall cells fail checks meant for the outer mesh (determinant, volume,
    /// twist); with them most faces lost their layers. Skewness and
    /// non-orthogonality still apply.
    var relaxedQualityText: String {
        mode == .targetYPlus ? "maxNonOrtho 75;\n                minDeterminant 1e-8;\n                minVol 1e-18;\n                minTetQuality -1e30;\n                minTwist -1;" : "maxNonOrtho 75;"
    }

    /// Entries of `addLayersControls` up to `minThickness`.
    func dictText(settings: SimulationSettings, bodyKey: String) -> String {
        func layers(_ count: Int) -> String {
            """
            layers
                        {
                            \(bodyKey)
                            {
                                nSurfaceLayers \(count);
                            }
                        }
            """
        }
        func number(_ v: Double) -> String { String(format: "%.4g", v) }
        if let design = design(velocity: settings.inletVelocity, length: settings.characteristicLength,
                               kinematicViscosity: settings.kinematicViscosity, cellSizeMillimetres: settings.cellSize) {
            return """
            // Sized for y+ = \(number(targetYPlus)); absolute sizes in metres.
                        relativeSizes false;

                        \(layers(design.count))

                        expansionRatio \(number(design.expansion));
                        firstLayerThickness \(number(design.firstHeight));
                        minThickness \(number(design.firstHeight * 0.3));
            """
        }
        return """
        relativeSizes true;

                    \(layers(mode == .off ? 0 : 5))

                    expansionRatio 1.2;
                    finalLayerThickness 0.35;
                    // Relative to the local cell size: thinner layers are dropped instead
                    // of squeezed into slivers (0.0005 allowed cells ~100x thinner than
                    // their neighbours, local Courant ~10 and divergence in pimpleFoam).
                    minThickness 0.1;
        """
    }
}

/// Thin region of the body (wing, splitter, endplate) with its typical thickness.
struct CFDThinPart: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Name of the part when the geometry knows its parts.
    var name: String
    var minimum: SIMD3<Double>
    var maximum: SIMD3<Double>
    var thickness: Double
    /// Wall area [mm²].
    var area: Double

    /// Refinement so that `cells` cells fit across the thickness.
    func level(background: Double, cells: Double = 3) -> Int {
        min(max(Int((log2(background * cells / max(thickness, 1e-6))).rounded(.up)), CFDRefinementBox.levels.lowerBound), 6)
    }

    func box(background: Double) -> CFDRefinementBox {
        let level = level(background: background)
        let margin = max(thickness, 3 * background / pow(2, Double(level)))
        return CFDRefinementBox(name: name, minimum: minimum - margin, maximum: maximum + margin, level: level)
    }

    /// Finds thin regions by looking from the surface through the material.
    /// Works on a body made of one piece as well as on an assembly.
    /// - Parameters:
    ///   - triangles: corners in mm, three per triangle, normals outward.
    ///   - limit: a wall thinner than this counts as thin [mm].
    static func find(in triangles: [SIMD3<Float>], names: (([SIMD3<Double>]) -> [String])? = nil, limit: Double, maximumSamples: Int = 40_000) -> [CFDThinPart] {
        guard limit > 0, let tree = TriangleTree(triangles), let start = triangles.first else { return [] }
        var low = start, high = start, total: Float = 0
        for t in stride(from: 0, to: triangles.count - 2, by: 3) {
            for k in 0..<3 { low = simd_min(low, triangles[t + k]); high = simd_max(high, triangles[t + k]) }
            total += simd_length(simd_cross(triangles[t + 1] - triangles[t], triangles[t + 2] - triangles[t])) / 2
        }
        guard total > 0 else { return [] }
        // Large triangles get several samples, small ones share one by chance of their area.
        let share = total / Float(maximumSamples)
        struct Sample { var point: SIMD3<Float>; var direction: SIMD3<Float>; var area: Float }
        var samples: [Sample] = [], carry: Float = 0
        for t in stride(from: 0, to: triangles.count - 2, by: 3) {
            let a = triangles[t], b = triangles[t + 1], c = triangles[t + 2]
            let cross = simd_cross(b - a, c - a), size = simd_length(cross)
            guard size > 0 else { continue }
            carry += size / 2
            let count = Int(carry / share)
            guard count > 0 else { continue }
            carry -= Float(count) * share
            for k in 0..<count {
                // Low-discrepancy points, folded into the triangle.
                var u = (0.5 + 0.754_877_7 * Float(k + 1)).truncatingRemainder(dividingBy: 1), v = (0.5 + 0.569_840_3 * Float(k + 1)).truncatingRemainder(dividingBy: 1)
                if u + v > 1 { u = 1 - u; v = 1 - v }
                samples.append(Sample(point: a + u * (b - a) + v * (c - a), direction: -cross / size, area: share))
            }
        }
        let reach = Float(limit)
        var depth = [Float](repeating: .infinity, count: samples.count)
        depth.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            let block = 512, all = samples
            DispatchQueue.concurrentPerform(iterations: (all.count + block - 1) / block) { b in
                for i in (b * block)..<min(all.count, (b + 1) * block) {
                    buffer[i] = tree.firstHit(from: all[i].point, along: all[i].direction, offset: reach * 1e-3, within: reach) ?? .infinity
                }
            }
        }
        let thin = samples.indices.filter { depth[$0].isFinite }
        guard !thin.isEmpty else { return [] }
        let labels = names?(thin.map { SIMD3<Double>(samples[$0].point) }) ?? [String](repeating: "", count: thin.count)

        // Neighbouring thin samples of the same part form one region.
        let step = max(simd_length(high - low) / 40, reach)
        struct Key: Hashable { var cell: SIMD3<Int32>; var name: String }
        var cells: [Key: [Int]] = [:]
        for (n, i) in thin.enumerated() { cells[Key(cell: SIMD3<Int32>(((samples[i].point - low) / step).rounded(.down)), name: labels[n]), default: []].append(i) }
        var open = Set(cells.keys), out: [CFDThinPart] = []
        for seed in cells.keys.sorted(by: { ($0.name, $0.cell.x, $0.cell.y, $0.cell.z) < ($1.name, $1.cell.x, $1.cell.y, $1.cell.z) }) where open.contains(seed) {
            open.remove(seed)
            var queue = [seed], members: [Int] = []
            while let key = queue.popLast() {
                members += cells[key]!
                for x in Int32(-1)...1 { for y in Int32(-1)...1 { for z in Int32(-1)...1 {
                    let next = Key(cell: key.cell &+ SIMD3(x, y, z), name: key.name)
                    if open.remove(next) != nil { queue.append(next) }
                } } }
            }
            let area = members.reduce(Float(0)) { $0 + samples[$1].area }
            // Rounded edges are thin everywhere; only whole surfaces count.
            guard members.count >= 12, area > total * 0.002 else { continue }
            var a = samples[members[0]].point, b = a
            for i in members { a = simd_min(a, samples[i].point); b = simd_max(b, samples[i].point) }
            let sorted = members.map { depth[$0] }.sorted()
            out.append(CFDThinPart(name: seed.name.isEmpty ? L("Thin region \(out.count + 1)") : seed.name, minimum: SIMD3<Double>(a), maximum: SIMD3<Double>(b),
                                   thickness: Double(sorted[sorted.count / 2]), area: Double(area)))
        }
        return out.sorted { $0.area > $1.area }
    }
}

extension TriangleTree {
    /// Distance to the first triangle along a ray, ignoring hits closer than `offset`.
    func firstHit(from origin: SIMD3<Float>, along direction: SIMD3<Float>, offset: Float, within reach: Float) -> Float? {
        var best = reach, found = false
        let inverse = 1 / direction
        visit { low, high in
            let a = (low - origin) * inverse, b = (high - origin) * inverse
            // A ray inside a box face gives NaN; such an axis does not limit it.
            let near = simd_min(a, b), far = simd_max(a, b)
            let enter = max(near.x.isNaN ? -.infinity : near.x, near.y.isNaN ? -.infinity : near.y, near.z.isNaN ? -.infinity : near.z)
            let leave = min(far.x.isNaN ? .infinity : far.x, far.y.isNaN ? .infinity : far.y, far.z.isNaN ? .infinity : far.z)
            return leave >= max(enter, 0) && enter <= best
        } triangle: { a, b, c in
            let u = b - a, v = c - a, p = simd_cross(direction, v), det = simd_dot(u, p)
            guard abs(det) > 1e-12 * simd_length(u) * simd_length(v) else { return }
            let s = origin - a, x = simd_dot(s, p) / det, q = simd_cross(s, u), y = simd_dot(direction, q) / det
            guard x >= -1e-6, y >= -1e-6, x + y <= 1 + 1e-6 else { return }
            let t = simd_dot(v, q) / det
            if t > offset, t < best { best = t; found = true }
        }
        return found ? best : nil
    }
}
