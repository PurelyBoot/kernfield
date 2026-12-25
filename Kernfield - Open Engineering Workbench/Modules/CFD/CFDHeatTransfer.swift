//
//  CFDHeatTransfer.swift
//  Kernfield - Open Engineering Workbench
//
//  Heat between the flow and the body. The finished flow stays as it is; a
//  second OpenFOAM case in `<case>/heat` carries the temperature through the
//  fluid and, on a mesh of its own, through the material.
//

import Foundation
import simd

/// Box (mm, geometry coordinates) that heats the body or holds a temperature.
struct CFDHeatSource: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Codable, Sendable {
        case power, temperature
        var id: String { rawValue }
        var title: String { self == .power ? L("Heat output [W]") : L("Fixed temperature [°C]") }
    }

    var id = UUID()
    var name = L("Heat source")
    /// The whole body instead of the box.
    var isWholeBody = true
    var minimum = SIMD3<Double>()
    var maximum = SIMD3<Double>(100, 100, 100)
    var kind = Kind.power
    var value = 100.0
}

/// Box with a material of its own.
struct CFDHeatMaterialBox: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name = L("Material")
    var minimum = SIMD3<Double>()
    var maximum = SIMD3<Double>(100, 100, 100)
    var conductivity = 0.2
}

struct CFDHeatSettings: Equatable, Codable, Sendable {
    var materialName = ""
    /// Thermal conductivity of the body [W/(m·K)].
    var conductivity = 167.0
    var sources = [CFDHeatSource()]
    var materialBoxes: [CFDHeatMaterialBox] = []
    /// Cell size of the body mesh [mm]; nil follows the wall thickness.
    var cellSizeMillimetres: Double?
    /// Outside of a duct: heat transfer coefficient [W/(m²·K)] and ambient temperature [°C].
    var outsideCoefficient = 0.0
    var outsideTemperature = 20.0
    /// Only for a fluid that is neither air nor water.
    var customHeatCapacity = 1005.0
    var customConductivity = 0.026
    var maximumIterations = 1500

    var validationMessage: String? {
        guard conductivity.isFinite, conductivity > 0, materialBoxes.allSatisfy({ $0.conductivity.isFinite && $0.conductivity > 0 }) else {
            return L("Thermal conductivities must be greater than zero.")
        }
        guard !sources.isEmpty else { return L("Add at least one heat source.") }
        for source in sources {
            guard source.value.isFinite, source.kind == .temperature ? source.value > -273.15 : source.value != 0 else {
                return L("\(source.name): enter a valid value.")
            }
        }
        let boxes = sources.filter { !$0.isWholeBody }.map { ($0.name, $0.minimum, $0.maximum) } + materialBoxes.map { ($0.name, $0.minimum, $0.maximum) }
        for (name, low, high) in boxes where !(0..<3).allSatisfy({ (high - low)[$0].isFinite && high[$0] > low[$0] }) {
            return L("\(name): the box needs a positive size in every direction.")
        }
        guard cellSizeMillimetres.map({ $0.isFinite && $0 > 0 }) ?? true, outsideCoefficient >= 0, outsideTemperature > -273.15,
              customHeatCapacity > 0, customConductivity > 0, maximumIterations >= 50 else {
            return L("Check the values of the heat calculation.")
        }
        return nil
    }
}

/// Constant fluid properties at the inflow temperature.
struct CFDHeatFluid: Equatable, Codable, Sendable {
    var density: Double
    var viscosity: Double
    var heatCapacity: Double
    var conductivity: Double
    var temperatureCelsius: Double
    /// Thermal expansion [1/K], for the buoyancy estimate.
    var expansion: Double

    var prandtl: Double { viscosity * heatCapacity / conductivity }

    /// The values the flow was calculated with.
    init(case metadata: CaseMetadata, settings: CFDHeatSettings) {
        self.init(kind: metadata.fluidKind.flatMap(CFDFluidKind.init(rawValue:)) ?? .custom, temperatureCelsius: metadata.temperatureCelsius ?? 20,
                  density: metadata.fluidDensity, viscosity: metadata.dynamicViscosity, settings: settings)
    }

    init(kind: CFDFluidKind, temperatureCelsius: Double, density: Double, viscosity: Double, settings: CFDHeatSettings) {
        self.density = density
        self.viscosity = viscosity
        self.temperatureCelsius = temperatureCelsius
        let t = temperatureCelsius + 273.15
        switch kind {
        case .air:
            heatCapacity = 1006
            conductivity = 0.0241 * pow(t / 273.15, 1.5) * (273.15 + 194) / (t + 194)
            expansion = 1 / t
        case .water:
            heatCapacity = 4182
            conductivity = -0.5752 + 6.397e-3 * t - 8.151e-6 * t * t
            expansion = max(0, 2.1e-4 + 9.5e-6 * (temperatureCelsius - 20))
        case .custom:
            heatCapacity = settings.customHeatCapacity
            conductivity = settings.customConductivity
            expansion = 1 / t
        }
    }
}

enum CFDHeatError: LocalizedError, Equatable {
    case unavailable(String)
    var errorDescription: String? { if case .unavailable(let text) = self { return text } else { return nil } }
}

/// Patch of an OpenFOAM mesh as listed in `polyMesh/boundary`.
struct CFDMeshPatch: Equatable, Sendable {
    var name: String
    var type: String
    var faces: Int

    static func read(_ url: URL) throws -> [CFDMeshPatch] { parse(try String(contentsOf: url, encoding: .utf8)) }

    static func parse(_ text: String) -> [CFDMeshPatch] {
        text.matches(of: /([A-Za-z0-9_.:-]+)\s*\{([^{}]*)\}/).compactMap { match in
            guard let type = match.2.firstMatch(of: /\btype\s+([A-Za-z]+)\s*;/), let faces = match.2.firstMatch(of: /\bnFaces\s+(\d+)\s*;/) else { return nil }
            return CFDMeshPatch(name: String(match.1), type: String(type.1), faces: Int(faces.1) ?? 0)
        }
    }
}

/// The body as the heat case meshes it.
struct CFDHeatBody: Sendable {
    typealias Triangle = STLIntegrity.Triangle

    /// STL solids by patch name [mm]. `outside` is the dry surface of a duct.
    var solids: [(name: String, triangles: [Triangle])]
    /// One point in every separate piece of material [mm].
    var insidePoints: [SIMD3<Double>]
    /// [mm³], [mm²]
    var volume: Double
    var area: Double
    var minimum: SIMD3<Double>
    var maximum: SIMD3<Double>

    static let outsidePatch = "outside"

    /// Mean wall thickness of a plate-like body [mm].
    var thickness: Double { area > 0 ? 2 * volume / area : 0 }

    static let maximumCells = 400_000.0

    /// Four cells across the mean wall, within the cell limit.
    var automaticCellSize: Double {
        let size = maximum - minimum
        let smallest = pow(volume / Self.maximumCells, 1.0 / 3)
        return max(min(thickness / 4, size.max() / 12), smallest)
    }

    static func readSolids(_ url: URL) throws -> [(name: String, triangles: [Triangle])] {
        var solids: [(name: String, triangles: [Triangle])] = [], corners: [SIMD3<Double>] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let first = words.first else { continue }
            switch first {
            case "solid":
                solids.append((words.count > 1 ? String(words[1]) : "vehicle", []))
            case "vertex" where words.count == 4 && !solids.isEmpty:
                guard let x = Double(words[1]), let y = Double(words[2]), let z = Double(words[3]) else { throw CocoaError(.fileReadCorruptFile) }
                corners.append(SIMD3(x, y, z))
                if corners.count == 3 {
                    solids[solids.count - 1].triangles.append((corners[0], corners[1], corners[2]))
                    corners.removeAll(keepingCapacity: true)
                }
            default: break
            }
        }
        return solids.filter { !$0.triangles.isEmpty }
    }

    /// - Parameter bounds: flow domain [mm]; material outside of it (below the ground, beyond a symmetry plane) is cut off.
    static func make(stl: URL, openings: CFDInternalFlowCaseRecord?, bounds: (low: SIMD3<Double>, high: SIMD3<Double>)?) throws -> CFDHeatBody {
        var solids = try readSolids(stl)
        if let openings {
            let names = Set(openings.openings.map(\.patch))
            let walls = solids.filter { !names.contains($0.name) }.flatMap(\.triangles)
            let caps = openings.openings.map { o in (opening: o, triangles: solids.first { $0.name == o.patch }?.triangles ?? []) }
            let split = splitDuct(walls: walls, caps: caps)
            solids = [("vehicle", split.wet), (outsidePatch, split.dry)].filter { !$0.1.isEmpty }
        } else if solids.count == 1, !solids[0].name.hasPrefix("rotor") {
            solids[0].name = "vehicle"
        } else {
            // Solid `rotorN` is patch `vehicle_rotorN` in the flow case.
            for i in solids.indices where solids[i].name != "vehicle" { solids[i].name = "vehicle_" + solids[i].name }
        }
        let all = oriented(solids.flatMap(\.triangles))
        var next = 0
        for i in solids.indices {
            let count = solids[i].triangles.count
            solids[i].triangles = Array(all[next..<next + count])
            next += count
        }
        guard let start = all.first?.0 else { throw CFDHeatError.unavailable(L("The case has no body surface.")) }
        var low = start, high = start, volume = 0.0, area = 0.0
        for t in all {
            low = simd_min(low, simd_min(t.0, simd_min(t.1, t.2)))
            high = simd_max(high, simd_max(t.0, simd_max(t.1, t.2)))
            volume += simd_dot(t.0 - start, simd_cross(t.1 - start, t.2 - start)) / 6
            area += simd_length(simd_cross(t.1 - t.0, t.2 - t.0)) / 2
        }
        guard STLIntegrity.check(all).openEdges == 0, volume > 0 else {
            throw CFDHeatError.unavailable(L("The body surface is not closed, so there is no inside that could conduct heat. A flow volume without its walls cannot be used either."))
        }
        let points = insidePoints(of: all, low: bounds?.low, high: bounds?.high)
        guard !points.isEmpty else { throw CFDHeatError.unavailable(L("No point inside the material was found.")) }
        return CFDHeatBody(solids: solids, insidePoints: points, volume: volume, area: area, minimum: low, maximum: high)
    }

    /// Corner numbers that ignore rounding differences.
    private struct CornerIDs {
        private let low: SIMD3<Double>, tolerance: Double
        private var ids: [SIMD3<Int>: Int] = [:]
        private var count = 0

        init(_ triangles: [Triangle]) {
            var low = triangles.first?.0 ?? .zero, high = low
            for t in triangles { low = simd_min(low, simd_min(t.0, simd_min(t.1, t.2))); high = simd_max(high, simd_max(t.0, simd_max(t.1, t.2))) }
            self.low = low
            tolerance = max(simd_distance(low, high) * 4e-6, 1e-9)
        }

        mutating func callAsFunction(_ p: SIMD3<Double>) -> Int {
            let q = (p - low) / tolerance
            let key = SIMD3(Int(q.x.rounded()), Int(q.y.rounded()), Int(q.z.rounded()))
            if let known = ids[key] { return known }
            for x in -1...1 { for y in -1...1 { for z in -1...1 { if let near = ids[SIMD3(key.x + x, key.y + y, key.z + z)] { ids[key] = near; return near } } } }
            ids[key] = count
            count += 1
            return count - 1
        }

        mutating func corners(_ t: Triangle) -> [Int] { [self(t.0), self(t.1), self(t.2)] }
    }

    private struct Edge: Hashable {
        var a: Int, b: Int
        init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) }
    }

    /// Triangles turned so that their normals leave the material. STL files do
    /// not guarantee that, and the volume and the inside depend on it.
    static func oriented(_ triangles: [Triangle]) -> [Triangle] {
        var id = CornerIDs(triangles)
        let corners = triangles.map { id.corners($0) }
        var owners: [Edge: [Int]] = [:]
        for (t, c) in corners.enumerated() { for k in 0..<3 { owners[Edge(c[k], c[(k + 1) % 3]), default: []].append(t) } }
        var out = triangles, shell = [Int](repeating: -1, count: triangles.count), flipped = [Bool](repeating: false, count: triangles.count)
        var shells: [[Int]] = []
        for first in triangles.indices where shell[first] < 0 {
            var members = [first], k = 0
            shell[first] = shells.count
            while k < members.count {
                let t = members[k]
                k += 1
                for e in 0..<3 {
                    let (a, b) = (corners[t][e], corners[t][(e + 1) % 3])
                    // Where more than two faces meet, the neighbour is ambiguous.
                    guard let pair = owners[Edge(a, b)], pair.count == 2 else { continue }
                    let n = pair[0] == t ? pair[1] : pair[0]
                    guard shell[n] < 0 else { continue }
                    let sameWay = (0..<3).contains { corners[n][$0] == a && corners[n][($0 + 1) % 3] == b }
                    flipped[n] = sameWay != flipped[t]
                    shell[n] = shells.count
                    members.append(n)
                }
            }
            shells.append(members)
        }
        for t in triangles.indices where flipped[t] { out[t] = (out[t].0, out[t].2, out[t].1) }

        func bounds(_ members: [Int]) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            members.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { box, t in
                (simd_min(box.0, simd_min(out[t].0, simd_min(out[t].1, out[t].2))), simd_max(box.1, simd_max(out[t].0, simd_max(out[t].1, out[t].2))))
            }
        }
        let boxes = shells.map(bounds)
        for (i, members) in shells.enumerated() {
            let origin = out[members[0]].0
            let volume = members.reduce(0.0) { $0 + simd_dot(out[$1].0 - origin, simd_cross(out[$1].1 - origin, out[$1].2 - origin)) }
            // A shell inside another one is a cavity, one inside that is material again.
            let depth = shells.indices.count { j in
                j != i && (0..<3).allSatisfy { boxes[j].low[$0] <= boxes[i].low[$0] && boxes[j].high[$0] >= boxes[i].high[$0] }
                    && boxes[j] != boxes[i] && crossings(from: origin, shells[j].lazy.map { out[$0] }) % 2 == 1
            }
            if (volume > 0) != (depth % 2 == 0) { for t in members { out[t] = (out[t].0, out[t].2, out[t].1) } }
        }
        return out
    }

    /// Faces a ray from a point passes through.
    private static func crossings(from p: SIMD3<Double>, _ triangles: some Sequence<Triangle>) -> Int {
        let direction = simd_normalize(SIMD3(0.5377, 0.8339, 0.1234))
        return triangles.reduce(0) { count, t in
            let a = t.1 - t.0, b = t.2 - t.0, h = simd_cross(direction, b), det = simd_dot(a, h)
            guard abs(det) > 1e-300 else { return count }
            let s = p - t.0, u = simd_dot(s, h) / det, q = simd_cross(s, a), v = simd_dot(direction, q) / det
            return u >= 0 && v >= 0 && u + v <= 1 && simd_dot(b, q) / det > 0 ? count + 1 : count
        }
    }

    /// The thickest place of every closed piece.
    static func insidePoints(of triangles: [Triangle], low: SIMD3<Double>? = nil, high: SIMD3<Double>? = nil, limit: Int = 100) -> [SIMD3<Double>] {
        let corners = triangles.flatMap { [SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)] }
        guard let tree = TriangleTree(corners) else { return [] }
        let bodies = CFDBodyParts.connectedBodies(corners, limit: Int.max)
        var members = [[Int]](repeating: [], count: bodies.count)
        for (t, body) in bodies.owner.enumerated() where members.indices.contains(Int(body)) { members[Int(body)].append(t) }
        let all = corners.reduce((corners[0], corners[0])) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
        let size = simd_distance(all.0, all.1)
        var pieces: [(volume: Double, point: SIMD3<Double>)] = []
        for piece in members where !piece.isEmpty {
            let origin = triangles[piece[0]].0
            let volume = piece.reduce(0.0) { $0 + simd_dot(triangles[$1].0 - origin, simd_cross(triangles[$1].1 - origin, triangles[$1].2 - origin)) / 6 }
            // Cavities are turned inside out; the material around them has its own shell.
            guard volume > 0 else { continue }
            var best: (depth: Float, point: SIMD3<Double>)?
            for t in stride(from: 0, to: piece.count, by: max(1, piece.count / 400)) {
                let (a, b, c) = (corners[3 * piece[t]], corners[3 * piece[t] + 1], corners[3 * piece[t] + 2])
                let cross = simd_cross(b - a, c - a)
                guard simd_length(cross) > 0 else { continue }
                // Off the centre, so that the point does not fall on a cell edge.
                let start = a * 0.36 + b * 0.33 + c * 0.31, inward = -simd_normalize(cross)
                guard let depth = tree.firstHit(from: start, along: inward, offset: size * 1e-6, within: size) else { continue }
                let point = SIMD3<Double>(start + inward * depth * 0.47)
                if let low, !all3(point, above: low + Double(depth) * 0.05) { continue }
                if let high, !all3(high - Double(depth) * 0.05, above: point) { continue }
                if depth > best?.depth ?? 0 { best = (depth, point) }
            }
            if let best { pieces.append((volume, best.point)) }
        }
        return pieces.sorted { $0.volume > $1.volume }.prefix(limit).map(\.point)
    }

    private static func all3(_ a: SIMD3<Double>, above b: SIMD3<Double>) -> Bool { a.x > b.x && a.y > b.y && a.z > b.z }

    /// Wall of a duct towards the fluid and the rest of the part. The rims of the
    /// openings separate the two.
    static func splitDuct(walls: [Triangle], caps: [(opening: CFDInternalFlowCaseRecord.Opening, triangles: [Triangle])]) -> (wet: [Triangle], dry: [Triangle]) {
        var id = CornerIDs(walls)
        let corners = walls.map { id.corners($0) }
        var owners: [Edge: [Int]] = [:]
        for (t, c) in corners.enumerated() { for k in 0..<3 { owners[Edge(c[k], c[(k + 1) % 3]), default: []].append(t) } }
        var rims: [Edge: SIMD3<Double>] = [:]
        for cap in caps {
            var uses: [Edge: Int] = [:]
            for t in cap.triangles {
                let c = id.corners(t)
                for k in 0..<3 { uses[Edge(c[k], c[(k + 1) % 3]), default: 0] += 1 }
            }
            for (edge, n) in uses where n == 1 { rims[edge] = cap.opening.inward }
        }
        var wet = [Bool](repeating: false, count: walls.count), queue: [Int] = []
        for (edge, inward) in rims {
            // Of the two faces at the rim the duct wall is the one that leads inwards.
            let best = (owners[edge] ?? []).max { reach(walls[$0], inward) < reach(walls[$1], inward) }
            if let best, !wet[best] { wet[best] = true; queue.append(best) }
        }
        while let t = queue.popLast() {
            for k in 0..<3 {
                let edge = Edge(corners[t][k], corners[t][(k + 1) % 3])
                guard rims[edge] == nil else { continue }
                for n in owners[edge] ?? [] where !wet[n] { wet[n] = true; queue.append(n) }
            }
        }
        return (walls.indices.filter { wet[$0] }.map { walls[$0] }, walls.indices.filter { !wet[$0] }.map { walls[$0] })
    }

    private static func reach(_ t: Triangle, _ inward: SIMD3<Double>) -> Double {
        let d = [t.0, t.1, t.2].map { simd_dot($0, inward) }
        return d.max()! + d.min()!
    }
}

/// Text files of `<case>/heat`.
struct CFDHeatCaseWriter {
    static let folderName = "heat"
    static let bodySTLName = "body.stl"
    /// Files of the mesh step that the coupled case replaces. sshfs remembers
    /// file sizes for 20 s and would cut a longer new version short, so it gets
    /// a new name here and takes its place on the remote side.
    static let replacements = ["constant/solid/polyMesh/boundary", "system/controlDict"]
    static let replacementSuffix = ".coupled"

    var settings: CFDHeatSettings
    var fluid: CFDHeatFluid
    var turbulenceModel: CFDTurbulenceModel
    var pose: CFDBodyPose?
    /// Meshed share of every source; half models cut some in two.
    var shares: [Double] = []

    /// How much of each source lies in the meshed half. A source beside the
    /// symmetry plane counts fully, its mirror image comes with the symmetry.
    static func shares(_ sources: [CFDHeatSource], body: CFDHeatBody, bounds: (low: SIMD3<Double>, high: SIMD3<Double>)?, isHalfModel: Bool) -> [Double] {
        guard isHalfModel, let bounds else { return sources.map { _ in 1 } }
        return sources.map { source in
            let low = source.isWholeBody ? body.minimum : simd_max(source.minimum, body.minimum)
            let high = source.isWholeBody ? body.maximum : simd_min(source.maximum, body.maximum)
            let size = high - low, kept = simd_min(high, bounds.high) - simd_max(low, bounds.low)
            guard size.min() > 0, kept.min() > 0 else { return 1 }
            return kept.x * kept.y * kept.z / (size.x * size.y * size.z)
        }
    }

    static func number(_ v: Double) -> String { OpenFOAMNumberFormatting.formatOpenFOAMNumber(v) }
    static func header(_ type: String, _ object: String) -> String {
        "FoamFile\n{\n    version     2.0;\n    format      ascii;\n    class       \(type);\n    object      \(object);\n}\n\n"
    }
    private func n(_ v: Double) -> String { Self.number(v) }

    // MARK: Mesh of the body

    func writeMeshCase(at heat: URL, body: CFDHeatBody, bounds: (low: SIMD3<Double>, high: SIMD3<Double>)?) throws {
        try makeFolders(heat)
        try STLIntegrity.writeASCII(solids: body.solids.map { ($0.name, $0.triangles) }, to: heat.appendingPathComponent("constant/triSurface/\(Self.bodySTLName)"))
        let cell = settings.cellSizeMillimetres ?? body.automaticCellSize
        try write(blockMeshText(body: body, cell: cell, bounds: bounds), heat, "system/solid/blockMeshDict")
        try write(snappyText(body: body, level: Self.surfaceLevel(body: body, cell: cell)), heat, "system/solid/snappyHexMeshDict")
        try write(zonesText(), heat, "system/solid/topoSetDict")
        try write(controlText(couplings: []), heat, "system/controlDict")
        for region in ["", "/fluid", "/solid"] {
            try write(schemesText(isFluid: region == "/fluid"), heat, "system\(region)/fvSchemes")
            try write(solutionText(region: region), heat, "system\(region)/fvSolution")
        }
    }

    private func makeFolders(_ heat: URL) throws {
        for path in ["0/fluid", "0/solid", "constant/fluid/polyMesh", "constant/solid", "constant/triSurface", "system/fluid", "system/solid"] {
            try FileManager.default.createDirectory(at: heat.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    private func write(_ text: String, _ heat: URL, _ path: String) throws {
        try text.write(to: heat.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    /// Uniform cells are much faster to cut out than refined ones. Only thin
    /// shapes in a large box start with cells twice as large.
    static func surfaceLevel(body: CFDHeatBody, cell: Double) -> Int {
        let size = (body.maximum - body.minimum) / cell + 3
        return size.x * size.y * size.z <= 2_500_000 ? 0 : 1
    }

    func blockMeshText(body: CFDHeatBody, cell: Double, bounds: (low: SIMD3<Double>, high: SIMD3<Double>)?) -> String {
        let step = cell * Double(1 << Self.surfaceLevel(body: body, cell: cell))
        var low = body.minimum - 1.37 * step, high = body.maximum + 1.37 * step
        if let bounds { low = simd_max(low, bounds.low); high = simd_min(high, bounds.high) }
        let size = high - low
        let count = (0..<3).map { max(1, Int((size[$0] / step).rounded(.up))) }
        let corners = [(low.x, low.y, low.z), (high.x, low.y, low.z), (high.x, high.y, low.z), (low.x, high.y, low.z),
                       (low.x, low.y, high.z), (high.x, low.y, high.z), (high.x, high.y, high.z), (low.x, high.y, high.z)]
        return Self.header("dictionary", "blockMeshDict") + """
        convertToMeters 0.001;
        vertices
        (
        \(corners.map { "    (\(n($0.0)) \(n($0.1)) \(n($0.2)))" }.joined(separator: "\n"))
        );
        blocks ( hex (0 1 2 3 4 5 6 7) (\(count[0]) \(count[1]) \(count[2])) simpleGrading (1 1 1) );
        boundary
        (
            // Where the ground or a symmetry plane cuts the body; no heat crosses it.
            cut { type patch; faces ((0 4 7 3) (1 2 6 5) (0 1 5 4) (3 7 6 2) (0 3 2 1) (4 5 6 7)); }
        );

        """
    }

    func snappyText(body: CFDHeatBody, level: Int) -> String {
        let points = body.insidePoints.map { "        " + CFDZoneWriter.vector($0 / 1000) }.joined(separator: "\n")
        let regions = body.solids.map { "            \($0.name) { name \($0.name); }" }.joined(separator: "\n")
        return Self.header("dictionary", "snappyHexMeshDict") + """
        castellatedMesh true;
        snap            true;
        addLayers       false;

        geometry
        {
            vehicle
            {
                type triSurfaceMesh;
                file "\(Self.bodySTLName)";
                scale 0.001;
                regions
                {
        \(regions)
                }
            }
        }

        castellatedMeshControls
        {
            maxLocalCells 3000000;
            maxGlobalCells 3000000;
            minRefinementCells 0;
            nCellsBetweenLevels 2;
            features ();
            refinementSurfaces { vehicle { level (\(level) \(level)); patchInfo { type wall; } } }
            resolveFeatureAngle 30;
            refinementRegions {}
            insidePoints
            (
        \(points)
            );
            allowFreeStandingZoneFaces true;
        }

        snapControls
        {
            nSmoothPatch 3;
            tolerance 1.5;
            nSolveIter 50;
            nRelaxIter 5;
            nFeatureSnapIter 10;
            implicitFeatureSnap true;
            explicitFeatureSnap false;
            multiRegionFeatureSnap false;
        }

        addLayersControls
        {
            relativeSizes true;
            layers {}
            expansionRatio 1;
            finalLayerThickness 0.5;
            minThickness 0.1;
        }

        meshQualityControls
        {
            maxNonOrtho 65;
            maxBoundarySkewness 20;
            maxInternalSkewness 4;
            maxConcave 80;
            minVol 1e-18;
            minTetQuality 1e-15;
            minArea -1;
            minTwist 0.02;
            minDeterminant 0.001;
            minFaceWeight 0.02;
            minVolRatio 0.01;
            minTriangleTwist -1;
            nSmoothScale 4;
            errorReduction 0.75;
        }

        mergeTolerance 1e-6;

        """
    }

    static func sourceZone(_ index: Int) -> String { "source\(index + 1)" }
    static func wallMean(_ patch: String) -> String { "wallMean_" + patch }
    static func materialZone(_ index: Int) -> String { "material\(index + 1)" }

    /// Boxes turn with the body, so they are written with their three edges.
    func zonesText() -> String {
        func action(_ zone: String, _ low: SIMD3<Double>, _ high: SIMD3<Double>) -> String {
            let size = high - low
            var corners = [low, low + SIMD3(size.x, 0, 0), low + SIMD3(0, size.y, 0), low + SIMD3(0, 0, size.z)]
            if let pose, let centre = pose.centre { corners = corners.map { pose.move($0, centre: centre) } }
            func v(_ p: SIMD3<Double>) -> String { CFDZoneWriter.vector(p / 1000) }
            return """
                { name \(zone)Cells; type cellSet; action new; source rotatedBoxToCell; origin \(v(corners[0])); i \(v(corners[1] - corners[0])); j \(v(corners[2] - corners[0])); k \(v(corners[3] - corners[0])); }
                { name \(zone); type cellZoneSet; action new; source setToCellZone; set \(zone)Cells; }
            """
        }
        let actions = settings.sources.enumerated().filter { !$0.element.isWholeBody }.map { action(Self.sourceZone($0.offset), $0.element.minimum, $0.element.maximum) }
            + settings.materialBoxes.enumerated().map { action(Self.materialZone($0.offset), $0.element.minimum, $0.element.maximum) }
        return Self.header("dictionary", "topoSetDict") + "actions\n(\n\(actions.joined(separator: "\n"))\n);\n"
    }

    // MARK: Fields and couplings

    /// Wall patches of the flow that touch material.
    static func couplings(flow: [CFDMeshPatch], solid: [CFDMeshPatch]) -> [String] {
        flow.filter { f in f.name.hasPrefix("vehicle") && f.faces > 0 && solid.contains { $0.name == f.name && $0.faces > 0 } }.map(\.name)
    }

    /// `polyMesh/boundary` with the coupled walls mapped to the other region.
    static func coupledBoundary(_ text: String, patches: [String], neighbour: String) -> String {
        patches.reduce(text) { text, name in
            guard let block = text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\s*\\{[^{}]*\\}", options: .regularExpression) else { return text }
            let mapped = text[block].replacingOccurrences(
                of: "\\btype\\s+[A-Za-z]+\\s*;", with: "type mappedWall; neighbourRegion \(neighbour); neighbourPatch \(name); method intersection; matchTolerance 1;", options: .regularExpression)
            return text.replacingCharacters(in: block, with: mapped)
        }
    }

    func writeCoupledCase(at heat: URL, flowBoundary: String, solidBoundary: String) throws {
        let flow = CFDMeshPatch.parse(flowBoundary), solid = CFDMeshPatch.parse(solidBoundary)
        let coupled = Self.couplings(flow: flow, solid: solid)
        guard !coupled.isEmpty else { throw CFDHeatError.unavailable(L("The meshes of flow and body have no common wall.")) }
        try write(Self.coupledBoundary(flowBoundary, patches: coupled, neighbour: "solid"), heat, "constant/fluid/polyMesh/boundary")
        try write(Self.coupledBoundary(solidBoundary, patches: coupled, neighbour: "fluid"), heat, Self.replacements[0] + Self.replacementSuffix)
        try write(controlText(couplings: coupled), heat, Self.replacements[1] + Self.replacementSuffix)
        try write(fluidPropertiesText(), heat, "constant/fluid/physicalProperties")
        try write(turbulenceText(), heat, "constant/fluid/momentumTransport")
        if turbulenceModel != .laminar {
            try write(Self.header("dictionary", "thermophysicalTransport") + "RAS\n{\n    model           eddyDiffusivity;\n    Prt             0.85;\n}\n", heat, "constant/fluid/thermophysicalTransport")
            try write(alphatText(flow), heat, "0/fluid/alphat")
        }
        try write(solidPropertiesText(), heat, "constant/solid/physicalProperties")
        try write(sourcesText(kind: .power), heat, "constant/solid/fvModels")
        try write(sourcesText(kind: .temperature), heat, "system/solid/fvConstraints")
        try write(fluidTemperatureText(flow, coupled: coupled), heat, "0/fluid/T")
        try write(pressureText(flow), heat, "0/fluid/p")
        try write(solidTemperatureText(solid, coupled: coupled), heat, "0/solid/T")
    }

    private static let constraintTypes: Set<String> = ["symmetryPlane", "symmetry", "empty", "wedge", "cyclic"]

    private func fieldText(_ object: String, dimensions: String, value: String, patches: [CFDMeshPatch], entry: (CFDMeshPatch) -> String) -> String {
        let entries = patches.map { patch in
            "    \(patch.name) { \(Self.constraintTypes.contains(patch.type) ? "type \(patch.type);" : entry(patch)) }"
        }.joined(separator: "\n")
        return Self.header("volScalarField", object) + "dimensions      \(dimensions);\n\ninternalField   uniform \(value);\n\nboundaryField\n{\n\(entries)\n}\n"
    }

    func fluidTemperatureText(_ patches: [CFDMeshPatch], coupled: [String]) -> String {
        let inflow = n(fluid.temperatureCelsius + 273.15)
        return fieldText("T", dimensions: "[0 0 0 1 0 0 0]", value: inflow, patches: patches) { patch in
            if coupled.contains(patch.name) { return "type coupledTemperature; value uniform \(inflow);" }
            // Open faces: fluid that enters has the inflow temperature, whatever side it comes from.
            return patch.type == "patch" ? "type inletOutlet; inletValue uniform \(inflow); value uniform \(inflow);" : "type zeroGradient;"
        }
    }

    func solidTemperatureText(_ patches: [CFDMeshPatch], coupled: [String]) -> String {
        let fixed = settings.sources.filter { $0.kind == .temperature }.map(\.value)
        let start = n((fixed.max() ?? fluid.temperatureCelsius + 20) + 273.15)
        return fieldText("T", dimensions: "[0 0 0 1 0 0 0]", value: start, patches: patches) { patch in
            if coupled.contains(patch.name) { return "type coupledTemperature; value uniform \(start);" }
            if patch.name == CFDHeatBody.outsidePatch, settings.outsideCoefficient > 0 {
                return "type externalTemperature; h uniform \(n(settings.outsideCoefficient)); Ta constant \(n(settings.outsideTemperature + 273.15)); value uniform \(start);"
            }
            return "type zeroGradient;"
        }
    }

    /// Only needed to complete the fluid; the density does not depend on it.
    func pressureText(_ patches: [CFDMeshPatch]) -> String {
        fieldText("p", dimensions: "[1 -1 -2 0 0 0 0]", value: "1e5", patches: patches) { _ in "type zeroGradient;" }
    }

    func alphatText(_ patches: [CFDMeshPatch]) -> String {
        fieldText("alphat", dimensions: "[1 -1 -1 0 0 0 0]", value: "0", patches: patches) { patch in
            patch.type == "patch" ? "type calculated; value uniform 0;" : "type compressible::alphatJayatillekeWallFunction; Prt 0.85; value uniform 0;"
        }
    }

    // MARK: Properties

    func fluidPropertiesText() -> String {
        Self.header("dictionary", "physicalProperties") + """
        thermoType
        {
            type            heRhoThermo;
            mixture         pureMixture;
            transport       const;
            thermo          hConst;
            equationOfState rhoConst;
            specie          specie;
            energy          sensibleEnthalpy;
        }

        mixture
        {
            specie          { molWeight 28.96; }
            equationOfState { rho \(n(fluid.density)); }
            thermodynamics  { Cp \(n(fluid.heatCapacity)); hf 0; }
            transport       { mu \(n(fluid.viscosity)); Pr \(n(fluid.prandtl)); }
        }

        """
    }

    func turbulenceText() -> String {
        Self.header("dictionary", "momentumTransport") + (turbulenceModel == .laminar ? "simulationType laminar;\n"
            : "simulationType RAS;\n\nRAS\n{\n    model           \(turbulenceModel.rawValue);\n    turbulence      on;\n}\n")
    }

    /// Density and heat capacity do not matter for a steady temperature.
    func solidPropertiesText() -> String {
        let zones = settings.materialBoxes.enumerated().map { "        \(Self.materialZone($0.offset)) \(n($0.element.conductivity));" }.joined(separator: "\n")
        let kappa = zones.isEmpty ? "type uniform; value \(n(settings.conductivity));" : "type zonal; value \(n(settings.conductivity));\n    zones\n    {\n\(zones)\n    }"
        return Self.header("dictionary", "physicalProperties") + "thermoType constSolidThermo;\n\nrho { type uniform; value 1000; }\nCv { type uniform; value 1000; }\nkappa\n{\n    \(kappa)\n}\n"
    }

    func sourcesText(kind: CFDHeatSource.Kind) -> String {
        let entries = settings.sources.enumerated().filter { $0.element.kind == kind }.map { index, source in
            let zone = source.isWholeBody ? "all" : Self.sourceZone(index)
            return kind == .power
                ? "\(Self.sourceZone(index)) { type heatSource; cellZone \(zone); Q \(n(source.value * (shares.indices.contains(index) ? shares[index] : 1))); }"
                : "\(Self.sourceZone(index)) { type fixedTemperature; cellZone \(zone); mode uniform; temperature constant \(n(source.value + 273.15)); }"
        }
        return Self.header("dictionary", kind == .power ? "fvModels" : "fvConstraints") + entries.joined(separator: "\n") + "\n"
    }

    // MARK: Numerics

    func controlText(couplings: [String]) -> String {
        func volume(_ name: String, _ zone: String, _ operation: String) -> String {
            "    \(name) { type volFieldValue; libs (\"libfieldFunctionObjects.so\"); region solid; cellZone \(zone); operation \(operation); fields (T); writeFields no; log no; writeControl timeStep; writeInterval 1; }"
        }
        var functions: [String] = []
        if !couplings.isEmpty {
            let patches = couplings.joined(separator: " ")
            functions = [
                "    heatToFluid { type wallHeatFlux; libs (\"libfieldFunctionObjects.so\"); region fluid; patches (\(patches)); objects (); writeControl timeStep; writeInterval 5; }",
                "    heatFluxField { type writeObjects; libs (\"libutilityFunctionObjects.so\"); region fluid; objects (wallHeatFlux); writeControl writeTime; }",
                "    heatFromSolid { type wallHeatFlux; libs (\"libfieldFunctionObjects.so\"); region solid; patches (\"(\((couplings + [CFDHeatBody.outsidePatch]).joined(separator: "|")))\"); executeControl writeTime; writeControl writeTime; }",
                volume("bodyMean", "all", "volAverage"), volume("bodyMax", "all", "max"),
            ]
            functions += couplings.map {
                "    \(Self.wallMean($0)) { type surfaceFieldValue; libs (\"libfieldFunctionObjects.so\"); region fluid; select patch; patch \($0); operation areaAverage; fields (T); writeFields no; log no; writeControl writeTime; }"
            }
            for (index, source) in settings.sources.enumerated() where !source.isWholeBody {
                let zone = Self.sourceZone(index)
                functions += [volume(zone + "Mean", zone, "volAverage"), volume(zone + "Max", zone, "max")]
            }
        }
        return Self.header("dictionary", "controlDict") + """
        regionSolvers { fluid fluid; solid solid; }

        startFrom       startTime;
        startTime       0;
        stopAt          endTime;
        endTime         \(settings.maximumIterations);
        deltaT          1;
        writeControl    timeStep;
        writeInterval   \(settings.maximumIterations);
        writeFormat     binary;
        writePrecision  8;
        timeFormat      general;
        timePrecision   8;
        runTimeModifiable true;

        functions
        {
        \(functions.joined(separator: "\n"))
        }

        """
    }

    func schemesText(isFluid: Bool) -> String {
        Self.header("dictionary", "fvSchemes") + """
        ddtSchemes { default steadyState; }
        gradSchemes { default cellLimited Gauss linear 1; }
        divSchemes
        {
            default none;
        \(isFluid ? "    div(phi,h) bounded Gauss limitedLinear 1;\n    div(phi,K) bounded Gauss linear;\n    div(phi,U) bounded Gauss upwind;\n    div(((rho*nuEff)*dev2(T(grad(U))))) Gauss linear;" : "")
        }
        // Harmonic: right at the border between two materials.
        laplacianSchemes { default Gauss \(isFluid ? "linear" : "harmonic") limited corrected 0.33; }
        interpolationSchemes { default linear; }
        snGradSchemes { default limited corrected 0.33; }
        wallDist { method meshWave; }

        """
    }

    func solutionText(region: String) -> String {
        let head = Self.header("dictionary", "fvSolution")
        switch region {
        case "/fluid":
            // `flow no` keeps velocity and turbulence as the flow run left them.
            return head + """
            solvers
            {
                ".*" { solver PBiCGStab; preconditioner DILU; tolerance 1e-11; relTol 0.02; maxIter 200; }
            }
            PIMPLE { flow no; pRefCell 0; pRefValue 1e5; residualControl { h 1e-7; } }
            relaxationFactors { equations { h 0.98; } }

            """
        case "/solid":
            return head + """
            solvers
            {
                ".*" { solver GAMG; smoother symGaussSeidel; tolerance 1e-11; relTol 0.01; maxIter 100; }
            }
            PIMPLE { nNonOrthogonalCorrectors 0; residualControl { e 1e-6; } }

            """
        default: return head + "PIMPLE {}\n"
        }
    }
}
