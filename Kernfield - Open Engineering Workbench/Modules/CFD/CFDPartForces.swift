//
//  CFDPartForces.swift
//  Kernfield - Open Engineering Workbench
//
//  Forces of a finished flow case, part by part: the wall faces of the mesh
//  are assigned to the parts of the geometry (or to boxes the user draws) and
//  pressure and friction are summed for each of them.
//

import Foundation
import simd

/// Box around a part of a body that is modelled in one piece (mm).
struct CFDForceRegion: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name: String
    var minimum: SIMD3<Double>
    var maximum: SIMD3<Double>

    func contains(_ p: SIMD3<Double>) -> Bool { all(p .>= minimum) && all(p .<= maximum) }
}

/// How the forces are grouped. Evaluation only: the case never changes with it.
struct CFDForceBreakdownSettings: Equatable, Codable, Sendable {
    /// Part name → group, where the user changed the suggestion.
    var groups: [String: String] = [:]
    var regions: [CFDForceRegion] = []
    /// Coordinate of the front axle along the flow axis and the wheelbase [mm].
    var frontAxleMillimetres: Double?
    var wheelbaseMillimetres: Double?

    func group(of part: String) -> String {
        if let chosen = groups[part], !chosen.isEmpty { return chosen }
        return CFDVehicleGroup.suggestion(for: part)?.title ?? L("Body")
    }
}

/// Aerodynamic assemblies that part names usually give away.
enum CFDVehicleGroup: String, CaseIterable, Identifiable, Sendable {
    case frontWing, rearWing, diffuser, floor, wheels, cooling, driver

    var id: String { rawValue }
    var title: String {
        switch self {
        case .frontWing: return L("Front wing")
        case .rearWing: return L("Rear wing")
        case .diffuser: return L("Diffuser")
        case .floor: return L("Underbody")
        case .wheels: return L("Wheels")
        case .cooling: return L("Cooling")
        case .driver: return L("Driver")
        }
    }

    /// Text anywhere in the name, and short forms that must be a word of their own.
    private var patterns: (inside: [String], words: [String]) {
        switch self {
        case .frontWing: return (["FRONTFL", "FRONTWING", "FRONTSPOILER"], ["FW", "FF"])
        case .rearWing: return (["HECKFL", "REARWING", "HECKSPOILER", "REARSPOILER"], ["RW", "HF", "DRS"])
        case .diffuser: return (["DIFFUS"], [])
        case .floor: return (["UNTERBODEN", "UNDERBODY", "UNDERTRAY", "UNDERFLOOR"], ["UB", "UT", "FLOOR"])
        case .wheels: return (["WHEEL", "REIFEN", "FELGE", "TYRE", "HINTERRAD", "VORDERRAD"], ["RAD", "RAEDER", "RÄDER", "TIRE", "RIM"])
        case .cooling: return (["RADIATOR", "KUEHLER", "KÜHLER", "SIDEPOD", "SEITENKASTEN"], [])
        case .driver: return (["DRIVER", "FAHRER", "HELMET", "HELM"], [])
        }
    }

    static func suggestion(for name: String) -> CFDVehicleGroup? {
        // "FrontWing_L-02" → words FRONT, WING, L, 02 and joined FRONTWINGL02.
        var spaced = ""
        var previous: Character = " "
        for c in name {
            if c.isUppercase, previous.isLowercase { spaced.append(" ") }
            spaced.append(c.isLetter || c.isNumber ? c : " ")
            previous = c
        }
        let words = spaced.uppercased().split(separator: " ").map(String.init)
        let joined = words.joined()
        return allCases.first { group in
            let (inside, own) = group.patterns
            return inside.contains { joined.contains($0) } || words.contains { word in own.contains { $0 == word.trimmingCharacters(in: .decimalDigits) } }
        }
    }
}

/// Added-up load of some wall faces. Forces in N on the full body.
struct CFDForceSum: Equatable, Sendable {
    var area = 0.0
    var pressure = SIMD3<Double>()
    var friction = SIMD3<Double>()
    /// Moment about the origin [N·m].
    var moment = SIMD3<Double>()
    /// Lift and drag times the place they act at, for the centre of pressure.
    var liftArm = 0.0
    var dragArm = 0.0
    /// Sum of the magnitudes: a small remainder of large opposing loads has no useful centre.
    var grossLift = 0.0
    var grossDrag = 0.0

    var force: SIMD3<Double> { pressure + friction }

    static func + (a: Self, b: Self) -> Self {
        CFDForceSum(area: a.area + b.area, pressure: a.pressure + b.pressure, friction: a.friction + b.friction, moment: a.moment + b.moment,
                    liftArm: a.liftArm + b.liftArm, dragArm: a.dragArm + b.dragArm,
                    grossLift: a.grossLift + b.grossLift, grossDrag: a.grossDrag + b.grossDrag)
    }
}

/// Wall loads of one case and the part every face belongs to.
struct CFDSurfaceLoads: Sendable {
    struct Face: Sendable {
        var centre: SIMD3<Double>
        /// Points into the body, length = face area [m²].
        var area: SIMD3<Double>
        /// p/ρ [m²/s²]
        var pressure: Double
        /// Kinematic wall shear as OpenFOAM writes it: against the flow.
        var shear: SIMD3<Double>
    }

    enum PartSource: Equatable, Sendable { case assembly, bodies }

    var faces: [Face]
    var partOfFace: [Int32]
    var partNames: [String]
    var partSource: PartSource
    var hasFriction: Bool
    var density: Double
    var velocity: Double
    var flow: CFDFlowDirection
    var up: CFDUpDirection
    /// 2 for a half model with a symmetry plane.
    var mirrorFactor: Double
    var fileDate: Date?

    var dynamicPressure: Double { 0.5 * density * velocity * velocity }

    // MARK: Reading

    /// - Parameters:
    ///   - geometryPath: work mesh of the project; its STEP parts give the names if it is the geometry of this case.
    ///   - rotors: names of the rotating parts, by patch.
    static func load(casePath: String, geometryPath: String?) throws -> CFDSurfaceLoads {
        guard let body = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath) else { throw OpenFOAMSurfacePreviewError.noSurfaceVTK }
        guard let info = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath) else {
            throw OpenFOAMSurfacePreviewError.exportFailed(L("This case has no Kernfield data file; speed and density are unknown."))
        }
        let caseURL = URL(fileURLWithPath: casePath)
        var (faces, hasFriction) = try readFaces(body)
        let flow = CFDFlowDirection(rawValue: info.flowDirection) ?? .plusX
        let up = (info.upDirection.flatMap(CFDUpDirection.init(rawValue:)) ?? .automatic(for: flow)).resolved(for: flow)
        let geometry = try? CFDBodyParts.load(caseURL: caseURL, geometryPath: geometryPath)
        var names = geometry?.names ?? [L("Body")]
        var parts = geometry?.parts(at: faces.map(\.centre)) ?? [Int32](repeating: 0, count: faces.count)

        let rotors = CFDRotationCaseRecord.load(caseURL: caseURL)?.entries ?? []
        for file in OpenFOAMSurfacePreviewPipeline.rotatingPartSurfaceVTKs(besides: body) {
            let patch = file.deletingLastPathComponent().lastPathComponent
            let (own, friction) = try readFaces(file)
            hasFriction = hasFriction && friction
            names.append(rotors.first { $0.patch == patch }?.part.name ?? patch)
            parts += [Int32](repeating: Int32(names.count - 1), count: own.count)
            faces += own
        }
        return CFDSurfaceLoads(
            faces: faces, partOfFace: parts, partNames: unique(names), partSource: geometry?.source ?? .bodies, hasFriction: hasFriction,
            density: info.fluidDensity, velocity: info.inletVelocity, flow: flow, up: up,
            mirrorFactor: 1 / CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL),
            fileDate: (try? body.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
    }

    private static func unique(_ names: [String]) -> [String] {
        var count: [String: Int] = [:]
        return names.map { name in
            count[name, default: 0] += 1
            return count[name] == 1 ? name : "\(name) \(count[name]!)"
        }
    }

    static func readFaces(_ url: URL) throws -> (faces: [Face], hasFriction: Bool) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw VTKLegacyReaderError.unreadable }
        var scanner = VTKLegacyScanner(data: data)
        let document = try VTKLegacyDocument.parse(&scanner)
        guard let pressure = document.cellArrays.first(where: { $0.name == "p" && $0.components == 1 })?.values,
              pressure.count >= document.polygonCount else { throw VTKLegacyReaderError.noCells }
        let shear = document.cellArrays.first { $0.name == "wallShearStress" && $0.components == 3 && $0.values.count >= 3 * document.polygonCount }?.values
        let xyz = document.pointValues, stream = document.polygonStream
        func point(_ i: Int) -> SIMD3<Double> { SIMD3(Double(xyz[3 * i]), Double(xyz[3 * i + 1]), Double(xyz[3 * i + 2])) }
        var faces: [Face] = []
        faces.reserveCapacity(document.polygonCount)
        var cursor = 0
        for f in 0..<document.polygonCount {
            guard cursor < stream.count else { break }
            let n = Int(stream[cursor])
            guard n >= 3, cursor + n < stream.count else { break }
            let corners = (1...n).map { point(Int(stream[cursor + $0])) }
            cursor += n + 1
            let middle = corners.reduce(SIMD3<Double>(), +) / Double(n)
            var area = SIMD3<Double>(), centre = SIMD3<Double>(), weight = 0.0
            for i in 0..<n {
                let a = corners[i], b = corners[(i + 1) % n]
                let part = simd_cross(a - middle, b - middle) / 2, size = simd_length(part)
                area += part
                centre += size * (a + b + middle) / 3
                weight += size
            }
            faces.append(Face(centre: weight > 0 ? centre / weight : middle, area: area, pressure: Double(pressure[f]),
                              shear: shear.map { SIMD3(Double($0[3 * f]), Double($0[3 * f + 1]), Double($0[3 * f + 2])) } ?? .zero))
        }
        guard !faces.isEmpty, faces.allSatisfy({ $0.pressure.isFinite }) else { throw VTKLegacyReaderError.noCells }
        return (faces, shear != nil)
    }

    // MARK: Summing

    private var axes: (flow: SIMD3<Double>, up: SIMD3<Double>) {
        var f = SIMD3<Double>(), u = SIMD3<Double>()
        f[flow.axis] = flow.sign
        u[up.axis] = up.sign
        return (f, u)
    }

    func breakdown(_ settings: CFDForceBreakdownSettings) -> CFDForceBreakdown {
        let (f, u) = axes
        var sums = [CFDForceSum](repeating: CFDForceSum(), count: partNames.count + settings.regions.count)
        var low = Double.infinity, high = -Double.infinity
        for face in faces { let x = simd_dot(face.centre, f); low = min(low, x); high = max(high, x) }
        let bins = 60, step = max(high - low, 1e-12) / Double(bins)
        var along = [SIMD2<Double>](repeating: .zero, count: bins)
        for (face, part) in zip(faces, partOfFace) {
            let pressure = face.pressure * density * mirrorFactor * face.area
            let friction = -simd_length(face.area) * density * mirrorFactor * face.shear
            let force = pressure + friction
            let lift = simd_dot(force, u), drag = simd_dot(force, f)
            let x = simd_dot(face.centre, f)
            let index = settings.regions.firstIndex { $0.contains(face.centre * 1000) }.map { partNames.count + $0 } ?? Int(part)
            sums[index] = sums[index] + CFDForceSum(
                area: simd_length(face.area) * mirrorFactor, pressure: pressure, friction: friction, moment: simd_cross(face.centre, force),
                liftArm: lift * x, dragArm: drag * simd_dot(face.centre, u), grossLift: abs(lift), grossDrag: abs(drag))
            along[min(bins - 1, Int((x - low) / step))] += SIMD2(drag, lift)
        }
        var total = SIMD2<Double>()
        let curve = along.enumerated().map { i, value -> CFDForceBreakdown.Station in
            total += value
            return .init(position: (low + (Double(i) + 1) * step) * flow.sign * 1000, drag: total.x, lift: total.y)
        }
        let parts = sums.indices.compactMap { i -> CFDForceBreakdown.Part? in
            guard sums[i].area > 0 else { return nil }
            if i >= partNames.count {
                let region = settings.regions[i - partNames.count]
                return .init(id: region.id.uuidString, name: region.name, group: region.name, isRegion: true, sum: sums[i])
            }
            return .init(id: partNames[i], name: partNames[i], group: settings.group(of: partNames[i]), isRegion: false, sum: sums[i])
        }
        return CFDForceBreakdown(parts: parts, stations: curve, flow: f, up: u, flowSign: flow.sign, upSign: up.sign, dynamicPressure: dynamicPressure, isHalfModel: mirrorFactor != 1)
    }
}

struct CFDForceBreakdown: Sendable {
    struct Part: Identifiable, Sendable {
        var id: String
        var name: String
        var group: String
        var isRegion: Bool
        var sum: CFDForceSum
    }
    struct Group: Identifiable, Sendable {
        var name: String
        var sum: CFDForceSum
        var parts: [Part]
        var id: String { name }
    }
    /// Force of everything upstream of a position [mm].
    struct Station: Sendable, Equatable { var position: Double; var drag: Double; var lift: Double }

    var parts: [Part]
    var stations: [Station]
    var flow: SIMD3<Double>
    var up: SIMD3<Double>
    var flowSign: Double
    var upSign: Double
    var dynamicPressure: Double
    var isHalfModel: Bool

    var total: CFDForceSum { parts.reduce(CFDForceSum()) { $0 + $1.sum } }

    /// Largest contribution first.
    var groups: [Group] {
        Dictionary(grouping: parts, by: \.group).map { name, parts in
            Group(name: name, sum: parts.reduce(CFDForceSum()) { $0 + $1.sum }, parts: parts.sorted { simd_length($0.sum.force) > simd_length($1.sum.force) })
        }
        .sorted { (simd_length($0.sum.force), $1.name) > (simd_length($1.sum.force), $0.name) }
    }

    func drag(_ s: CFDForceSum) -> Double { simd_dot(s.force, flow) }
    func lift(_ s: CFDForceSum) -> Double { simd_dot(s.force, up) }
    /// Without meaning on a half model, whose mirrored half cancels it.
    func side(_ s: CFDForceSum) -> Double { isHalfModel ? 0 : simd_dot(s.force, simd_cross(up, flow)) }

    /// Coordinates [mm] along the flow axis where the lift acts and along the
    /// up axis where the drag acts; nil where opposing loads nearly cancel.
    func centre(_ s: CFDForceSum) -> (flow: Double?, height: Double?) {
        let l = lift(s), d = drag(s)
        return (abs(l) > 0.05 * s.grossLift ? s.liftArm / l * flowSign * 1000 : nil,
                abs(d) > 0.05 * s.grossDrag ? s.dragArm / d * upSign * 1000 : nil)
    }

    /// Lift [N] a load puts on the front and the rear axle (moment balance
    /// about the rear contact, drag included). The parts add up to the total.
    func axleLift(_ s: CFDForceSum, frontAxle: Double, wheelbase: Double, ground: Double) -> (front: Double, rear: Double)? {
        guard wheelbase > 0 else { return nil }
        let span = simd_cross(up, flow)
        let rear = flow * (frontAxle * flowSign + wheelbase) / 1000 + up * (ground * upSign / 1000)
        let moment = simd_dot(s.moment - simd_cross(rear, s.force), span)
        let front = -moment / (wheelbase / 1000) * simd_dot(simd_cross(flow, up), span)
        return (front, lift(s) - front)
    }

    func csv(ground: Double, frontAxle: Double?, wheelbase: Double?) -> String {
        func n(_ v: Double?) -> String { v.map { String(format: "%.6g", $0) } ?? "" }
        var rows = ["group,part,area_m2,drag_N,drag_pressure_N,drag_friction_N,lift_N,side_N,CdA_m2,ClA_m2,cop_flow_mm,cop_height_mm,front_axle_lift_N,rear_axle_lift_N"]
        func row(_ group: String, _ part: String, _ s: CFDForceSum) {
            let c = centre(s), a = frontAxle.flatMap { f in wheelbase.flatMap { axleLift(s, frontAxle: f, wheelbase: $0, ground: ground) } }
            let names = [group, part].map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            rows.append((names + [n(s.area), n(drag(s)), n(simd_dot(s.pressure, flow)), n(simd_dot(s.friction, flow)), n(lift(s)), n(side(s)),
                                  n(drag(s) / dynamicPressure), n(lift(s) / dynamicPressure), n(c.flow), n(c.height), n(a?.front), n(a?.rear)]).joined(separator: ","))
        }
        for group in groups {
            row(group.name, "", group.sum)
            if group.parts.count > 1 { for part in group.parts { row(group.name, part.name, part.sum) } }
        }
        row("total", "", total)
        return rows.joined(separator: "\n") + "\n"
    }
}

/// Parts of the body as triangles, to tell which part a wall face belongs to.
struct CFDBodyParts: Sendable {
    var names: [String]
    var source: CFDSurfaceLoads.PartSource
    private var tree: TriangleTree
    private var partOfTriangle: [Int32]

    /// - Parameter triangles: corners in metres.
    init?(names: [String], source: CFDSurfaceLoads.PartSource, triangles: [SIMD3<Float>], partOfTriangle: [Int32]) {
        guard let tree = TriangleTree(triangles) else { return nil }
        (self.names, self.source, self.tree, self.partOfTriangle) = (names, source, tree, partOfTriangle)
    }

    func parts(at points: [SIMD3<Double>]) -> [Int32] {
        var out = [Int32](repeating: 0, count: points.count)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            let block = 2048
            DispatchQueue.concurrentPerform(iterations: (points.count + block - 1) / block) { b in
                for i in (b * block)..<min(points.count, (b + 1) * block) {
                    buffer[i] = tree.nearest(SIMD3<Float>(points[i])).map { partOfTriangle[$0] } ?? 0
                }
            }
        }
        return out
    }

    /// Parts of the project geometry in its own attitude, when it came from a STEP assembly.
    static func assembly(nextTo geometryPath: String) -> CFDBodyParts? {
        guard let surface = STEPDisplaySurface.read(STEPDisplaySurface.url(forSTL: URL(fileURLWithPath: geometryPath))), surface.partOffsets.count > 2 else { return nil }
        return CFDBodyParts(surface, corners: surface.corners.map { $0 / 1000 })
    }

    private init?(_ surface: STEPDisplaySurface, corners: [SIMD3<Float>]) {
        var owner = [Int32](repeating: 0, count: corners.count / 3)
        let count = surface.partOffsets.count - 1
        for part in 0..<count { for t in surface.partOffsets[part]..<surface.partOffsets[part + 1] { owner[t] = Int32(part) } }
        let names = (0..<count).map { surface.partNames.indices.contains($0) && !surface.partNames[$0].isEmpty ? surface.partNames[$0] : L("Part \($0 + 1)") }
        self.init(names: names, source: .assembly, triangles: corners, partOfTriangle: owner)
    }

    static func load(caseURL: URL, geometryPath: String?) throws -> CFDBodyParts? {
        let folder = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
        let body = try STLIntegrity.readASCII(folder.appendingPathComponent(try CaseBuilder.preferredSTLFileName(in: folder)))
        guard let first = body.first else { return nil }
        if let geometryPath, !geometryPath.isEmpty,
           let surface = STEPDisplaySurface.read(STEPDisplaySurface.url(forSTL: URL(fileURLWithPath: geometryPath))), surface.partOffsets.count > 2 {
            // The case may show the body in another attitude.
            var low = first.0, high = first.0
            for t in body { for p in [t.0, t.1, t.2] { low = simd_min(low, p); high = simd_max(high, p) } }
            var corners = surface.corners.map { SIMD3<Double>($0) }
            if let pose = CFDBodyPose.load(caseURL: caseURL), let centre = pose.centre {
                let moved = pose.apply(to: stride(from: 0, to: corners.count, by: 3).map { (corners[$0], corners[$0 + 1], corners[$0 + 2]) }, centre: centre)
                corners = moved.flatMap { [$0.0, $0.1, $0.2] }
            }
            var ownLow = corners[0], ownHigh = corners[0]
            for p in corners { ownLow = simd_min(ownLow, p); ownHigh = simd_max(ownHigh, p) }
            let tolerance = 0.01 * simd_length(high - low)
            if simd_length(ownLow - low) < tolerance, simd_length(ownHigh - high) < tolerance {
                return CFDBodyParts(surface, corners: corners.map { SIMD3<Float>($0 / 1000) })
            }
        }
        let corners = body.flatMap { [SIMD3<Float>($0.0 / 1000), SIMD3<Float>($0.1 / 1000), SIMD3<Float>($0.2 / 1000)] }
        let (owner, count) = connectedBodies(corners)
        return CFDBodyParts(names: (0..<count).map { count == 1 ? L("Body") : L("Body \($0 + 1)") }, source: .bodies, triangles: corners, partOfTriangle: owner)
    }

    /// Separate shells of a mesh, largest first; everything beyond the
    /// `limit`th shell is counted with the last one.
    static func connectedBodies(_ corners: [SIMD3<Float>], limit: Int = 200) -> (owner: [Int32], count: Int) {
        guard let start = corners.first else { return ([], 0) }
        var low = start, high = start
        for p in corners { low = simd_min(low, p); high = simd_max(high, p) }
        let grid = max(simd_length(high - low) * 1e-6, 1e-12)
        var ids: [SIMD3<Int32>: Int32] = [:]
        ids.reserveCapacity(corners.count / 5)
        var parent: [Int32] = []
        func root(_ i: Int32) -> Int32 {
            var i = i
            while parent[Int(i)] != i { parent[Int(i)] = parent[Int(parent[Int(i)])]; i = parent[Int(i)] }
            return i
        }
        let vertex = corners.map { p -> Int32 in
            let key = SIMD3<Int32>(((p - low) / grid).rounded(.toNearestOrEven))
            if let id = ids[key] { return id }
            let id = Int32(parent.count)
            ids[key] = id
            parent.append(id)
            return id
        }
        for t in stride(from: 0, to: vertex.count - 2, by: 3) {
            let a = root(vertex[t])
            for k in 1...2 { let b = root(vertex[t + k]); if a != b { parent[Int(b)] = root(a) } }
        }
        var area: [Int32: Float] = [:]
        let roots = stride(from: 0, to: vertex.count - 2, by: 3).map { t -> Int32 in
            let r = root(vertex[t])
            area[r, default: 0] += simd_length(simd_cross(corners[t + 1] - corners[t], corners[t + 2] - corners[t]))
            return r
        }
        let order = area.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, Int32(min($0, limit - 1))) })
        return (roots.map { rank[$0]! }, min(order.count, limit))
    }
}

/// Bounding-volume tree for the triangle nearest to a point.
struct TriangleTree: Sendable {
    private struct Node: Sendable {
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        /// Leaf: first entry in `order`; inner node: index of the second child.
        var start: Int32
        var count: Int32
    }
    private var corners: [SIMD3<Float>]
    private var order: [Int32]
    private var nodes: [Node] = []

    init?(_ corners: [SIMD3<Float>]) {
        guard corners.count >= 3 else { return nil }
        self.corners = corners
        order = (0..<Int32(corners.count / 3)).map { $0 }
        nodes.reserveCapacity(corners.count / 6)
        let centres = stride(from: 0, to: corners.count - 2, by: 3).map { (corners[$0] + corners[$0 + 1] + corners[$0 + 2]) / 3 }
        build(0..<order.count, centres)
    }

    private mutating func build(_ range: Range<Int>, _ centres: [SIMD3<Float>]) {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var centreLow = low, centreHigh = high
        for i in range {
            let t = Int(order[i])
            for k in 0..<3 { low = simd_min(low, corners[3 * t + k]); high = simd_max(high, corners[3 * t + k]) }
            centreLow = simd_min(centreLow, centres[t])
            centreHigh = simd_max(centreHigh, centres[t])
        }
        let index = nodes.count
        nodes.append(Node(low: low, high: high, start: Int32(range.lowerBound), count: Int32(range.count)))
        let size = centreHigh - centreLow
        guard range.count > 6, size.max() > 0 else { return }
        let axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2)
        let cut = (centreLow[axis] + centreHigh[axis]) / 2
        var middle = order[range].partition { centres[Int($0)][axis] >= cut }
        if middle == range.lowerBound || middle == range.upperBound { middle = (range.lowerBound + range.upperBound) / 2 }
        nodes[index].count = 0
        build(range.lowerBound..<middle, centres)
        nodes[index].start = Int32(nodes.count)
        build(middle..<range.upperBound, centres)
    }

    /// Every triangle whose boxes pass `enters`.
    func visit(enters: (SIMD3<Float>, SIMD3<Float>) -> Bool, triangle: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) -> Void) {
        var stack = [0]
        while let i = stack.popLast() {
            let node = nodes[i]
            guard enters(node.low, node.high) else { continue }
            if node.count > 0 {
                for k in Int(node.start)..<Int(node.start + node.count) {
                    let t = Int(order[k])
                    triangle(corners[3 * t], corners[3 * t + 1], corners[3 * t + 2])
                }
            } else {
                stack.append(Int(node.start))
                stack.append(i + 1)
            }
        }
    }

    func nearest(_ p: SIMD3<Float>) -> Int? {
        func reach(_ n: Node) -> Float { simd_length_squared(simd_max(simd_max(n.low - p, p - n.high), .zero)) }
        var best = Float.infinity, found: Int?
        var stack: [(Int, Float)] = [(0, reach(nodes[0]))]
        while let (i, distance) = stack.popLast() {
            if distance >= best { continue }
            let node = nodes[i]
            if node.count > 0 {
                for k in Int(node.start)..<Int(node.start + node.count) {
                    let t = Int(order[k])
                    let d = FieldSurfaceSampler.closest(p, corners[3 * t], corners[3 * t + 1], corners[3 * t + 2]).1
                    if d * d < best { best = d * d; found = t }
                }
            } else {
                let a = (i + 1, reach(nodes[i + 1])), b = (Int(node.start), reach(nodes[Int(node.start)]))
                if a.1 < b.1 { stack.append(b); stack.append(a) } else { stack.append(a); stack.append(b) }
            }
        }
        return found
    }
}
