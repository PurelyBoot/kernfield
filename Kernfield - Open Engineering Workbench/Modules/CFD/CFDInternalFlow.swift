//
//  CFDInternalFlow.swift
//  Kernfield - Open Engineering Workbench
//
//  Flow through a duct: picked faces become inlets and outlets, open pipe
//  ends of a hollow part are closed with a cap, and the mesh is kept inside.
//

import Foundation
import simd

/// What the imported body stands for in an internal-flow case.
enum CFDInternalGeometryKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The part with its walls; a picked ring-shaped end face stands for the hole in it.
    case hollowPart
    /// The body is the flow volume itself; picked faces are the openings.
    case fluidVolume

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hollowPart: return L("Part with a cavity")
        case .fluidVolume: return L("Flow volume")
        }
    }
}

enum CFDInternalFlowError: LocalizedError, Equatable {
    case missingInlet, missingOutlet
    case staleSelection(String)
    case overlappingOpenings(String, String)
    case notClosable(String)
    case invalidValue(String)
    case noInsidePoint
    case leak

    var errorDescription: String? {
        switch self {
        case .missingInlet: return L("Pick at least one inlet face.")
        case .missingOutlet: return L("Pick at least one outlet face.")
        case .staleSelection(let name): return L("The face of “\(name)” no longer matches the geometry. Remove it and pick it again.")
        case .overlappingOpenings(let a, let b): return L("“\(a)” and “\(b)” use the same face.")
        case .notClosable(let name): return L("The opening “\(name)” cannot be closed: the edge of the picked face does not form a closed loop.")
        case .invalidValue(let name): return L("“\(name)” needs a valid value: a velocity above zero for an inlet, a finite pressure for an outlet.")
        case .noInsidePoint: return L("No point inside the duct was found behind the inlet. Check that the picked face belongs to the duct.")
        case .leak: return L("The duct is not tight: from the inlet the flow reaches the outside. Pick every open end as inlet or outlet and close remaining holes in CAD.")
        }
    }
}

/// Stored in the case, so that meshing, streamlines and results use the
/// openings the case was written with.
struct CFDInternalFlowCaseRecord: Codable, Equatable, Sendable {
    struct Opening: Codable, Equatable, Sendable, Identifiable {
        var patch: String
        var name: String
        var role: CFDOpeningRole
        /// Mean inflow velocity [m/s] or outlet gauge pressure [Pa].
        var value: Double
        var areaSquareMillimetres: Double
        var perimeterMillimetres: Double
        var centre: SIMD3<Double>
        /// Unit vector into the duct.
        var inward: SIMD3<Double>
        /// Start points for streamlines (mm), on the opening.
        var seeds: [SIMD3<Double>]

        var id: String { patch }
        var areaSquareMetres: Double { areaSquareMillimetres * 1e-6 }
        /// 4·A/U in mm.
        var hydraulicDiameter: Double { 4 * areaSquareMillimetres / max(perimeterMillimetres, 1e-9) }
    }

    static let fileName = "kernfield-openings.json"

    var openings: [Opening]
    /// Point in the flow volume for `insidePoint` (mm).
    var insidePoint: SIMD3<Double>
    var density: Double
    /// The coarse connection check reached every opening from the first inlet.
    var allOpeningsConnected: Bool

    var inlets: [Opening] { openings.filter { $0.role == .inlet } }
    var outlets: [Opening] { openings.filter { $0.role == .outlet } }
    var mainInlet: Opening? { inlets.max { $0.value * $0.areaSquareMillimetres < $1.value * $1.areaSquareMillimetres } }

    func save(caseURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: caseURL.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func load(caseURL: URL) -> CFDInternalFlowCaseRecord? {
        guard let data = try? Data(contentsOf: caseURL.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

/// Splits the body into walls and openings.
enum CFDInternalFlowBuilder {
    typealias Triangle = STLIntegrity.Triangle

    struct Output {
        var walls: [Triangle]
        /// One closed patch per opening, in the order of the record.
        var openings: [[Triangle]]
        var record: CFDInternalFlowCaseRecord
    }

    static func patchName(_ index: Int) -> String { "opening\(index + 1)" }

    static func triangles(of mesh: STLMesh) -> [Triangle] {
        func vertex(_ i: Int) -> SIMD3<Double> {
            let base = Int(mesh.indices[i]) * 3
            return SIMD3(Double(mesh.vertices[base]), Double(mesh.vertices[base + 1]), Double(mesh.vertices[base + 2]))
        }
        return (0..<mesh.triangleCount).map { (vertex($0 * 3), vertex($0 * 3 + 1), vertex($0 * 3 + 2)) }
    }

    static func build(triangles: [Triangle], openings: [CFDOpeningPatch], geometry: CFDInternalGeometryKind, density: Double) throws -> Output {
        let used = openings.filter { $0.role != .wall }
        guard used.contains(where: { $0.role == .inlet }) else { throw CFDInternalFlowError.missingInlet }
        guard used.contains(where: { $0.role == .outlet }) else { throw CFDInternalFlowError.missingOutlet }

        var box = (low: SIMD3<Double>(repeating: .infinity), high: SIMD3<Double>(repeating: -.infinity))
        for t in triangles { for v in [t.0, t.1, t.2] { box.low = simd_min(box.low, v); box.high = simd_max(box.high, v) } }
        let tolerance = max(simd_length(box.high - box.low) * 1e-6, 1e-9)

        var owner: [Int: String] = [:]
        var opened = Set<Int>()
        var patches: [[Triangle]] = []
        var entries: [CFDInternalFlowCaseRecord.Opening] = []
        for (index, opening) in used.enumerated() {
            guard opening.value.isFinite, opening.role == .outlet || opening.value > 0 else {
                throw CFDInternalFlowError.invalidValue(opening.name)
            }
            guard let region = opening.region, !region.triangleIndices.isEmpty,
                  region.triangleIndices.allSatisfy({ triangles.indices.contains($0) }) else {
                throw CFDInternalFlowError.staleSelection(opening.name)
            }
            let picked = region.triangleIndices.map { triangles[$0] }
            guard abs(area(picked) - region.area) <= 0.02 * max(region.area, 1e-12) else {
                throw CFDInternalFlowError.staleSelection(opening.name)
            }
            for i in region.triangleIndices {
                if let other = owner[i] { throw CFDInternalFlowError.overlappingOpenings(other, opening.name) }
                owner[i] = opening.name
            }
            let normalSum = picked.reduce(SIMD3<Double>()) { $0 + simd_cross($1.1 - $1.0, $1.2 - $1.0) }
            guard simd_length(normalSum) > 0 else { throw CFDInternalFlowError.staleSelection(opening.name) }
            let outward = simd_normalize(normalSum)

            let loops = boundaryLoops(picked, tolerance: tolerance)
            guard !loops.isEmpty else { throw CFDInternalFlowError.notClosable(opening.name) }
            let byArea = loops.sorted { abs(planarArea($0, normal: outward)) > abs(planarArea($1, normal: outward)) }
            let patch: [Triangle]
            let perimeter: Double
            if geometry == .hollowPart, byArea.count >= 2 {
                // Ring-shaped end of a hollow part: the largest hole is the opening
                // (smaller ones are bolt holes), and the ring itself stays wall.
                let hole = byArea[1]
                patch = try cap(hole, normal: outward, name: opening.name)
                perimeter = length(hole)
            } else {
                patch = picked
                perimeter = loops.reduce(0) { $0 + length($1) }
                opened.formUnion(region.triangleIndices)
            }
            patches.append(patch)
            let total = area(patch)
            let centre = patch.reduce(SIMD3<Double>()) { $0 + ($1.0 + $1.1 + $1.2) / 3 * area([$1]) } / max(total, 1e-12)
            entries.append(.init(patch: patchName(index), name: opening.name, role: opening.role, value: opening.value,
                                 areaSquareMillimetres: total, perimeterMillimetres: perimeter, centre: centre,
                                 inward: -outward, seeds: seeds(on: patch, count: 80)))
        }

        let walls = triangles.indices.filter { !opened.contains($0) }.map { triangles[$0] }
        let closed = walls + patches.flatMap { $0 }
        guard let first = entries.firstIndex(where: { $0.role == .inlet }),
              let inside = insidePoint(behind: patches[first], opening: entries[first], in: closed) else {
            throw CFDInternalFlowError.noInsidePoint
        }
        let reach = CFDDuctFlood.run(closed: closed, low: box.low, high: box.high, start: inside, openings: entries)
        guard !reach.leaks else { throw CFDInternalFlowError.leak }
        return Output(walls: walls, openings: patches, record: CFDInternalFlowCaseRecord(
            openings: entries, insidePoint: inside, density: density, allOpeningsConnected: reach.connected))
    }

    // MARK: Geometry

    static func area(_ triangles: [Triangle]) -> Double {
        triangles.reduce(0) { $0 + simd_length(simd_cross($1.1 - $1.0, $1.2 - $1.0)) / 2 }
    }

    static func length(_ loop: [SIMD3<Double>]) -> Double {
        loop.indices.reduce(0) { $0 + simd_length(loop[($1 + 1) % loop.count] - loop[$1]) }
    }

    static func planarArea(_ loop: [SIMD3<Double>], normal: SIMD3<Double>) -> Double {
        guard let origin = loop.first else { return 0 }
        let sum = loop.indices.reduce(SIMD3<Double>()) { $0 + simd_cross(loop[$1] - origin, loop[($1 + 1) % loop.count] - origin) }
        return simd_dot(sum, normal) / 2
    }

    /// Closed boundary loops of a face, in the direction of its triangles.
    /// Empty when an edge chain does not close.
    static func boundaryLoops(_ triangles: [Triangle], tolerance: Double) -> [[SIMD3<Double>]] {
        struct Edge: Hashable { var a: Int, b: Int }
        var ids: [SIMD3<Int>: Int] = [:]
        var points: [SIMD3<Double>] = []
        func id(_ p: SIMD3<Double>) -> Int {
            let q = p / (tolerance * 4)
            let key = SIMD3(Int(q.x.rounded()), Int(q.y.rounded()), Int(q.z.rounded()))
            if let known = ids[key] { return known }
            // Points on both sides of a rounding border are the same point.
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                if let near = ids[SIMD3(key.x + dx, key.y + dy, key.z + dz)], simd_distance(points[near], p) <= tolerance * 4 {
                    ids[key] = near
                    return near
                }
            } } }
            ids[key] = points.count
            points.append(p)
            return points.count - 1
        }
        var edges = Set<Edge>()
        for t in triangles {
            let c = [id(t.0), id(t.1), id(t.2)]
            guard Set(c).count == 3 else { continue }
            for k in 0..<3 {
                let edge = Edge(a: c[k], b: c[(k + 1) % 3])
                if edges.remove(Edge(a: edge.b, b: edge.a)) == nil { edges.insert(edge) }
            }
        }
        var next: [Int: [Int]] = [:]
        for edge in edges.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) { next[edge.a, default: []].append(edge.b) }
        var loops: [[SIMD3<Double>]] = []
        while let start = next.keys.min() {
            var loop: [Int] = [start]
            var current = start
            while true {
                guard var targets = next[current], let target = targets.popLast() else { return [] }
                next[current] = targets.isEmpty ? nil : targets
                if target == start { break }
                loop.append(target)
                current = target
            }
            if loop.count >= 3 { loops.append(loop.map { points[$0] }) }
        }
        return loops
    }

    /// Triangulates a hole (ear clipping in the plane of the face); the cap
    /// faces the same way as the picked face.
    static func cap(_ loop: [SIMD3<Double>], normal: SIMD3<Double>, name: String) throws -> [Triangle] {
        let helper = abs(normal.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        let u = simd_normalize(simd_cross(normal, helper)), v = simd_cross(normal, u)
        var points = loop
        if planarArea(points, normal: normal) < 0 { points.reverse() }
        let flat = points.map { SIMD2(simd_dot($0, u), simd_dot($0, v)) }
        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        var ring = Array(points.indices)
        var result: [Triangle] = []
        while ring.count > 3 {
            var best: (position: Int, quality: Double)?
            for i in ring.indices {
                let a = ring[(i + ring.count - 1) % ring.count], b = ring[i], c = ring[(i + 1) % ring.count]
                let turn = cross(flat[a], flat[b], flat[c])
                guard turn > 0 else { continue }
                let blocked = ring.contains { p in
                    p != a && p != b && p != c
                        && cross(flat[a], flat[b], flat[p]) >= 0 && cross(flat[b], flat[c], flat[p]) >= 0 && cross(flat[c], flat[a], flat[p]) >= 0
                }
                guard !blocked else { continue }
                let longest = max(simd_length_squared(flat[b] - flat[a]), simd_length_squared(flat[c] - flat[b]), simd_length_squared(flat[a] - flat[c]))
                let quality = turn / max(longest, 1e-30)
                if quality > (best?.quality ?? 0) { best = (i, quality) }
            }
            guard let ear = best?.position else { throw CFDInternalFlowError.notClosable(name) }
            result.append((points[ring[(ear + ring.count - 1) % ring.count]], points[ring[ear]], points[ring[(ear + 1) % ring.count]]))
            ring.remove(at: ear)
        }
        result.append((points[ring[0]], points[ring[1]], points[ring[2]]))
        return result
    }

    /// Evenly spread points on a patch, for streamlines.
    static func seeds(on patch: [Triangle], count: Int) -> [SIMD3<Double>] {
        let total = area(patch)
        guard total > 0, count > 0 else { return [] }
        var cumulative = 0.0
        var result: [SIMD3<Double>] = []
        var next = 0.5
        for t in patch {
            cumulative += area([t]) / total * Double(count)
            while next <= cumulative, result.count < count {
                // Low-discrepancy pair inside the triangle.
                let k = Double(result.count)
                var r = (0.5 + k * 0.754_877_666_2).truncatingRemainder(dividingBy: 1)
                var s = (0.5 + k * 0.569_840_290_998).truncatingRemainder(dividingBy: 1)
                if r + s > 1 { r = 1 - r; s = 1 - s }
                result.append(t.0 + (t.1 - t.0) * r + (t.2 - t.0) * s)
                next += 1
            }
        }
        return result
    }

    /// Point behind the inlet: halfway to the next wall, at most 0.4 hydraulic diameters.
    static func insidePoint(behind patch: [Triangle], opening: CFDInternalFlowCaseRecord.Opening, in closed: [Triangle]) -> SIMD3<Double>? {
        let starts = patch.map { ($0.0 + $0.1 + $0.2) / 3 }
            .sorted { simd_distance($0, opening.centre) < simd_distance($1, opening.centre) }
        let diameter = opening.hydraulicDiameter
        for start in [opening.centre] + starts.prefix(12) {
            // The centre of a ring-shaped opening is not on the opening.
            guard patch.contains(where: { rayDistance(from: start - opening.inward * diameter * 0.01, direction: opening.inward, triangle: $0).map { $0 < diameter * 0.02 } ?? false }) else { continue }
            let origin = start + opening.inward * diameter * 0.01
            let hit = closed.compactMap { rayDistance(from: origin, direction: opening.inward, triangle: $0) }.min() ?? 0
            let depth = min(0.4 * diameter, hit / 2)
            if depth > 0.01 * diameter { return origin + opening.inward * depth }
        }
        return nil
    }

    static func rayDistance(from origin: SIMD3<Double>, direction: SIMD3<Double>, triangle: Triangle) -> Double? {
        let e1 = triangle.1 - triangle.0, e2 = triangle.2 - triangle.0
        let p = simd_cross(direction, e2)
        let determinant = simd_dot(e1, p)
        guard abs(determinant) > 1e-14 * simd_length(e1) * simd_length(e2) else { return nil }
        let s = origin - triangle.0
        let a = simd_dot(s, p) / determinant
        let q = simd_cross(s, e1)
        let b = simd_dot(direction, q) / determinant
        guard a >= -1e-9, b >= -1e-9, a + b <= 1 + 1e-9 else { return nil }
        let distance = simd_dot(e2, q) / determinant
        return distance > 0 ? distance : nil
    }
}

/// Coarse voxel flood from the inlet. Reaching the edge of the box proves a
/// hole larger than a voxel; not reaching an opening can also mean that a
/// passage is narrower than the voxels, so that is only a warning.
enum CFDDuctFlood {
    static func run(closed: [STLIntegrity.Triangle], low: SIMD3<Double>, high: SIMD3<Double>, start: SIMD3<Double>,
                    openings: [CFDInternalFlowCaseRecord.Opening], resolution: Int = 160) -> (leaks: Bool, connected: Bool) {
        let extent = high - low
        // At least eight voxels across the narrowest opening, within a memory limit.
        let narrowest = openings.map(\.hydraulicDiameter).min() ?? extent.max()
        var voxel = max(extent.max() / Double(resolution), 1e-9)
        voxel = min(voxel, max(narrowest / 8, extent.max() / 400))
        let origin = low - SIMD3(repeating: 2.5 * voxel)
        let n = SIMD3(Int((extent.x / voxel).rounded(.up)) + 5, Int((extent.y / voxel).rounded(.up)) + 5, Int((extent.z / voxel).rounded(.up)) + 5)
        func cell(_ p: SIMD3<Double>) -> SIMD3<Int> {
            let q = (p - origin) / voxel
            return SIMD3(Int(q.x), Int(q.y), Int(q.z))
        }
        func index(_ c: SIMD3<Int>) -> Int { c.x + n.x * (c.y + n.y * c.z) }
        var state = [UInt8](repeating: 0, count: n.x * n.y * n.z)
        for t in closed {
            let longest = max(simd_distance(t.0, t.1), simd_distance(t.1, t.2), simd_distance(t.2, t.0))
            let steps = max(1, Int((longest / (0.35 * voxel)).rounded(.up)))
            for i in 0...steps {
                for j in 0...(steps - i) {
                    let r = Double(i) / Double(steps), s = Double(j) / Double(steps)
                    state[index(cell(t.0 + (t.1 - t.0) * r + (t.2 - t.0) * s))] = 1
                }
            }
        }
        let first = cell(start)
        guard state[index(first)] == 0 else { return (false, false) }
        state[index(first)] = 2
        var queue = [first]
        var head = 0
        var leaks = false
        let steps = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
        while head < queue.count {
            let c = queue[head]
            head += 1
            for step in steps {
                let d = SIMD3(c.x + step.x, c.y + step.y, c.z + step.z)
                guard d.x >= 0, d.y >= 0, d.z >= 0, d.x < n.x, d.y < n.y, d.z < n.z else { leaks = true; continue }
                let i = index(d)
                if state[i] == 0 { state[i] = 2; queue.append(d) }
            }
            if leaks { return (true, false) }
        }
        let connected = openings.allSatisfy { opening in
            opening.seeds.contains { seed in
                (2...4).contains { k in
                    let c = cell(seed + opening.inward * voxel * Double(k))
                    guard c.x >= 0, c.y >= 0, c.z >= 0, c.x < n.x, c.y < n.y, c.z < n.z else { return false }
                    return state[index(c)] == 2
                }
            }
        }
        return (false, connected)
    }
}

/// Boundary conditions, dictionary entries and monitors of the openings.
enum CFDInternalFlowWriter {
    static func number(_ value: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(value) }

    /// `regions` of the body STL: walls keep the patch name `vehicle`.
    static func snappyRegions(_ record: CFDInternalFlowCaseRecord) -> String {
        let entries = (["vehicle"] + record.openings.map(\.patch)).map { "            \($0) { name \($0); }" }.joined(separator: "\n")
        return "\n                regions\n                {\n\(entries)\n                }"
    }

    /// Openings are flow patches, not walls; they need no wall refinement.
    static func snappyRefinement(_ record: CFDInternalFlowCaseRecord) -> String {
        let entries = record.openings.map {
            "                        \($0.patch) { level (2 2); patchInfo { type patch; } }"
        }.joined(separator: "\n")
        return "\n                    regions\n                    {\n\(entries)\n                    }"
    }

    static func pressureFunction(_ patch: String) -> String { "\(patch)_p" }
    static func flowFunction(_ patch: String) -> String { "\(patch)_flow" }

    /// Monitor folders to remove before a run starts over.
    static func outputDirectories(caseURL: URL) -> [String] {
        (CFDInternalFlowCaseRecord.load(caseURL: caseURL)?.openings ?? []).flatMap {
            ["postProcessing/\(pressureFunction($0.patch))", "postProcessing/\(flowFunction($0.patch))"]
        }
    }

    static func functionsText(openingCount: Int) -> String {
        (0..<openingCount).map { index in
            let patch = CFDInternalFlowBuilder.patchName(index)
            func function(_ name: String, _ operation: String, _ field: String) -> String {
                """

                    \(name)
                    {
                        type            surfaceFieldValue;
                        libs            ("libfieldFunctionObjects.so");
                        writeControl    timeStep;
                        writeInterval   1;
                        writeFields     false;
                        log             false;
                        patch           \(patch);
                        operation       \(operation);
                        fields          (\(field));
                    }
                """
            }
            return function(pressureFunction(patch), "areaAverage", "p") + function(flowFunction(patch), "sum", "phi")
        }.joined()
    }

    /// Replaces the wind-tunnel start fields. The faces of the background box
    /// carry no cells after meshing; they get a neutral entry.
    static func writeFields(record: CFDInternalFlowCaseRecord, settings: SimulationSettings, caseURL: URL) throws {
        let zero = caseURL.appendingPathComponent("0")
        for field in ["U", "p", "k", "omega", "epsilon", "nuTilda", "nut"] {
            let url = zero.appendingPathComponent(field)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            try fieldText(field, record: record, settings: settings).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static func fieldText(_ field: String, record: CFDInternalFlowCaseRecord, settings: SimulationSettings) -> String {
        let reference = record.mainInlet
        func turbulence(_ opening: CFDInternalFlowCaseRecord.Opening?) -> (k: Double, omega: Double) {
            let speed = max(opening?.value ?? 1, 1e-6)
            // 5 % intensity, mixing length 0.07·D_h (developed duct flow).
            let k = 1.5 * pow(0.05 * speed, 2)
            let mixing = max(0.07 * (opening?.hydraulicDiameter ?? 1) / 1000, 1e-9)
            return (k, k.squareRoot() / (pow(0.09, 0.25) * mixing))
        }
        func scalar(_ opening: CFDInternalFlowCaseRecord.Opening?) -> Double {
            let t = turbulence(opening)
            switch field {
            case "k": return t.k
            case "omega": return t.omega
            case "epsilon": return 0.09 * t.k * t.omega
            case "nuTilda": return 3 * settings.kinematicViscosity
            default: return 0
            }
        }
        let start = number(scalar(reference))
        let usesSpalart = settings.turbulenceModel == CFDTurbulenceModel.spalartAllmaras.rawValue
        let wall: String
        switch field {
        case "U": wall = "type noSlip;"
        case "p": wall = "type zeroGradient;"
        case "k": wall = "type kqRWallFunction; value uniform \(start);"
        case "omega": wall = "type omegaWallFunction; value uniform \(start);"
        case "epsilon": wall = "type epsilonWallFunction; value uniform \(start);"
        case "nuTilda": wall = "type fixedValue; value uniform 0;"
        default: wall = "type \(usesSpalart ? "nutUSpaldingWallFunction" : "nutkWallFunction"); value uniform 0;"
        }
        var entries = ["    \"(xmin|xmax|ymin|ymax|zmin|zmax)\" { \(field == "nut" ? "type calculated; value uniform 0;" : "type zeroGradient;") }",
                       "    vehicle { \(wall) }"]
        for opening in record.openings {
            let isInlet = opening.role == .inlet
            let value = number(scalar(isInlet ? opening : reference))
            let condition: String
            switch field {
            case "U":
                condition = isInlet
                    // Negative: against the outward normal, into the duct.
                    ? "type surfaceNormalFixedValue; refValue uniform \(number(-opening.value));"
                    : "type pressureInletOutletVelocity; value uniform (0 0 0);"
            case "p":
                condition = isInlet ? "type zeroGradient;" : "type fixedValue; value uniform \(number(opening.value / max(record.density, 1e-9)));"
            case "nut":
                condition = "type calculated; value uniform 0;"
            default:
                condition = isInlet ? "type fixedValue; value uniform \(value);" : "type inletOutlet; inletValue uniform \(value); value uniform \(value);"
            }
            entries.append("    \(opening.patch) { \(condition) }")
        }
        let dimensions = ["U": "[0 1 -1 0 0 0 0]", "p": "[0 2 -2 0 0 0 0]", "k": "[0 2 -2 0 0 0 0]", "omega": "[0 0 -1 0 0 0 0]",
                          "epsilon": "[0 2 -3 0 0 0 0]", "nuTilda": "[0 2 -1 0 0 0 0]", "nut": "[0 2 -1 0 0 0 0]"][field] ?? "[0 0 0 0 0 0 0]"
        let interior = field == "U" ? "(0 0 0)" : (field == "p" || field == "nut" ? "0" : start)
        return """
        FoamFile
        {
            version     2.0;
            format      ascii;
            class       \(field == "U" ? "volVectorField" : "volScalarField");
            object      \(field);
        }

        dimensions      \(dimensions);

        internalField   uniform \(interior);

        boundaryField
        {
        \(entries.joined(separator: "\n"))
        }

        """
    }
}

/// Pressure loss and flow split of a duct.
struct CFDInternalFlowResult: Equatable, Sendable {
    struct Opening: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var role: CFDOpeningRole
        /// Area-averaged gauge pressure [Pa].
        var staticPressure: Double
        /// Flow through the opening, positive into the duct for an inlet and out of it for an outlet [m³/s].
        var volumeFlow: Double
        var meanVelocity: Double
        /// Static pressure plus ½·ρ·v̄² [Pa].
        var totalPressure: Double
    }

    var openings: [Opening]
    /// Flow-weighted inlet minus outlet pressure [Pa].
    var staticPressureLoss: Double
    var totalPressureLoss: Double
    /// Δp_total / (½·ρ·v̄²) of the main inlet.
    var lossCoefficient: Double
    var volumeFlow: Double
    /// (in − out) / in; should be close to zero.
    var massImbalance: Double

    /// Power the flow loses in the duct [W].
    var lostPower: Double { totalPressureLoss * volumeFlow }

    static func read(casePath: String, since: Date? = nil) -> CFDInternalFlowResult? {
        let caseURL = URL(fileURLWithPath: casePath)
        guard let record = CFDInternalFlowCaseRecord.load(caseURL: caseURL) else { return nil }
        func latest(_ function: String) -> Double? {
            let root = caseURL.appendingPathComponent("postProcessing/\(function)")
            let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
                .sorted { (Double($0.lastPathComponent) ?? 0) < (Double($1.lastPathComponent) ?? 0) }
            guard let file = folders.last?.appendingPathComponent("surfaceFieldValue.dat") else { return nil }
            if let since, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast < since { return nil }
            return (try? String(contentsOf: file, encoding: .utf8)).flatMap(lastValue)
        }
        var values: [String: (pressure: Double, flux: Double)] = [:]
        for opening in record.openings {
            guard let p = latest(CFDInternalFlowWriter.pressureFunction(opening.patch)),
                  let flux = latest(CFDInternalFlowWriter.flowFunction(opening.patch)) else { return nil }
            values[opening.patch] = (p, flux)
        }
        return evaluate(record: record, values: values)
    }

    /// Last data row of a `surfaceFieldValue.dat`.
    static func lastValue(_ text: String) -> Double? {
        text.split(whereSeparator: \.isNewline).last { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .flatMap { $0.split(whereSeparator: \.isWhitespace).last }.flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil }
    }

    /// `values`: kinematic pressure [m²/s²] and outward flux [m³/s] per patch.
    static func evaluate(record: CFDInternalFlowCaseRecord, values: [String: (pressure: Double, flux: Double)]) -> CFDInternalFlowResult? {
        let rho = record.density
        let openings = record.openings.compactMap { opening -> Opening? in
            guard let value = values[opening.patch] else { return nil }
            let flow = opening.role == .inlet ? -value.flux : value.flux
            let speed = flow / max(opening.areaSquareMetres, 1e-12)
            let pressure = value.pressure * rho
            return Opening(id: opening.patch, name: opening.name, role: opening.role, staticPressure: pressure,
                           volumeFlow: flow, meanVelocity: speed, totalPressure: pressure + 0.5 * rho * speed * speed)
        }
        let inlets = openings.filter { $0.role == .inlet }, outlets = openings.filter { $0.role == .outlet }
        let flowIn = inlets.reduce(0) { $0 + $1.volumeFlow }, flowOut = outlets.reduce(0) { $0 + $1.volumeFlow }
        guard flowIn > 0, flowOut > 0, let main = inlets.max(by: { $0.volumeFlow < $1.volumeFlow }) else { return nil }
        func mean(_ list: [Opening], _ path: KeyPath<Opening, Double>, _ flow: Double) -> Double {
            list.reduce(0) { $0 + $1[keyPath: path] * $1.volumeFlow } / flow
        }
        let total = mean(inlets, \.totalPressure, flowIn) - mean(outlets, \.totalPressure, flowOut)
        return CFDInternalFlowResult(
            openings: openings,
            staticPressureLoss: mean(inlets, \.staticPressure, flowIn) - mean(outlets, \.staticPressure, flowOut),
            totalPressureLoss: total,
            lossCoefficient: total / max(0.5 * rho * main.meanVelocity * main.meanVelocity, 1e-12),
            volumeFlow: flowIn,
            massImbalance: (flowIn - flowOut) / flowIn
        )
    }
}

extension SimulationSettings {
    /// Speed and length scale of the duct instead of the wind tunnel's:
    /// main inlet velocity and its hydraulic diameter.
    mutating func apply(_ record: CFDInternalFlowCaseRecord) {
        guard let inlet = record.mainInlet else { return }
        inletVelocity = inlet.value
        characteristicLength = inlet.hydraulicDiameter / 1000
    }

    func applying(_ record: CFDInternalFlowCaseRecord) -> SimulationSettings {
        var copy = self
        copy.apply(record)
        return copy
    }
}
