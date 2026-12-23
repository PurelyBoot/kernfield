//
//  FEMDeckAssembly.swift
//  Kernfield - Open Engineering Workbench
//
//  CalculiX cards for contact, press fits, bolts, bearings, rotation and
//  temperature on a tetrahedral mesh.
//
//  Bolts and bearings use one principle: an auxiliary node carries the
//  weighted mean displacement of a face (*EQUATION) and a SPRING1 element, so
//  its displacement times the stiffness is the bolt or bearing force.
//

import Foundation
import simd

/// Auxiliary nodes written next to the deck; the result reader turns their
/// displacements back into forces.
struct FEMCouplingRecord: Codable, Equatable, Sendable {
    struct Spring: Codable, Equatable, Sendable {
        /// "bolt", "radial1", "radial2", "axial", "tilt1", "tilt2" or "rotation".
        var role: String
        var node: Int
        /// [N/m], or [N·m] for tilt and rotation.
        var stiffness: Double
    }
    struct Contact: Codable, Equatable, Sendable {
        var bodyA: Int
        var bodyB: Int
        var interferenceMillimetres: Double
        /// Outward normal × area per node of the slave surface [m²].
        var areas: [Int: [Double]]
    }
    struct Item: Codable, Equatable, Sendable {
        var id: UUID
        var springs: [Spring]
        /// Clamping length of a bolt [m].
        var clampLengthMetres: Double?
    }
    static let fileName = "kernfield-couplings.json"
    var items: [Item] = []
    var contacts: [Contact] = []
}

struct FEMDeckAssembly: Sendable {
    typealias Term = (node: Int, dof: Int, factor: Double)

    struct ContactCard: Sendable {
        var slave: String
        var master: String
        /// Nil is a *TIE.
        var stiffness: Double?
        var stick = 0.0
        var friction = 0.0
        var clearance: Double?
        var tolerance = 0.0
    }

    var auxiliaryNodes: [CalculiXMeshData.Node] = []
    var springs: [(node: Int, stiffness: Double)] = []
    var equations: [[Term]] = []
    var surfaces: [(name: String, faces: [FEMElementFace])] = []
    var contacts: [ContactCard] = []
    /// Single DOFs held at zero.
    var fixedDOFs: [(node: Int, dof: Int)] = []
    var preloads: [(node: Int, force: Double)] = []
    var centrifugal: String?
    var temperature: FEMTemperatureSettings?
    /// Material per part; parts not listed use the main one.
    var bodyMaterials: [Int: EngineeringMaterial] = [:]
    var record = FEMCouplingRecord()
    var notes: [String] = []

    var hasOpenContact: Bool { contacts.contains { $0.stiffness != nil } }
    var isIncremental: Bool { hasOpenContact || !preloads.isEmpty }

    // MARK: Cards

    func modelLines(firstElement: Int) -> [String] {
        var lines: [String] = []
        for surface in surfaces {
            lines.append("*SURFACE, NAME=\(surface.name), TYPE=ELEMENT")
            lines += surface.faces.map { "\($0.element), S\($0.side)" }
        }
        for (index, spring) in springs.enumerated() {
            lines.append("*ELEMENT, TYPE=SPRING1, ELSET=Kfspring\(index + 1)")
            lines.append("\(firstElement + index), \(spring.node)")
            lines.append("*SPRING, ELSET=Kfspring\(index + 1)")
            lines.append("1")
            // CalculiX reads a value without decimal point as a DOF.
            lines.append(Self.real(spring.stiffness) + ", 0.")
        }
        if !springs.isEmpty {
            lines.append("*NSET, NSET=Kfaux")
            lines += springs.map { "\($0.node)" }
        }
        for equation in equations where !equation.isEmpty {
            lines.append("*EQUATION")
            lines.append("\(equation.count)")
            for start in stride(from: 0, to: equation.count, by: 4) {
                let part = equation[start..<min(start + 4, equation.count)]
                lines.append(part.map { "\($0.node), \($0.dof), " + Self.real($0.factor) }.joined(separator: ", "))
            }
        }
        for (index, contact) in contacts.enumerated() {
            guard let stiffness = contact.stiffness else {
                lines.append("*TIE, NAME=Tie\(index + 1), POSITION TOLERANCE=" + Self.real(contact.tolerance))
                lines.append("\(contact.slave), \(contact.master)")
                continue
            }
            lines.append("*SURFACE INTERACTION, NAME=Int\(index + 1)")
            lines.append("*SURFACE BEHAVIOR, PRESSURE-OVERCLOSURE=LINEAR")
            lines.append(Self.real(stiffness))
            if contact.friction > 0 {
                lines.append("*FRICTION")
                lines.append(Self.real(contact.friction) + ", " + Self.real(contact.stick))
            }
            lines.append("*CONTACT PAIR, INTERACTION=Int\(index + 1), TYPE=SURFACE TO SURFACE")
            lines.append("\(contact.slave), \(contact.master)")
            if let clearance = contact.clearance {
                lines.append("*CLEARANCE, SLAVE=\(contact.slave), MASTER=\(contact.master), VALUE=" + Self.real(clearance))
            }
        }
        return lines
    }

    var initialTemperatureLines: [String] {
        guard let temperature else { return [] }
        return ["*INITIAL CONDITIONS, TYPE=TEMPERATURE", "Nall, " + Self.real(temperature.referenceCelsius)]
    }

    func temperatureLines(operating: Bool) -> [String] {
        guard let temperature else { return [] }
        return ["*TEMPERATURE", "Nall, " + Self.real(operating ? temperature.operatingCelsius : temperature.referenceCelsius)]
    }

    /// First step: tighten the bolts and engage press fits without working load.
    func preloadStepLines(staticKeyword: String) -> [String] {
        guard !preloads.isEmpty else { return [] }
        var lines = ["*STEP, NLGEOM, INC=500", staticKeyword, "1., 1., 1e-6, 1."]
        lines += temperatureLines(operating: false)
        lines.append("*CLOAD")
        lines += preloads.map { "\($0.node), 1, " + Self.real($0.force) }
        lines += ["*NODE PRINT, NSET=Kfaux", "U", "*END STEP"]
        return lines
    }

    /// Opening of the working step: bolt lengths stay as tightened.
    var lockPreloadLines: [String] {
        guard let first = preloads.first else { return [] }
        return ["*BOUNDARY, FIXED"] + preloads.map { "\($0.node), 1, 1" } + ["*CLOAD, OP=NEW", "\(first.node), 1, 0."]
    }

    static func real(_ value: Double) -> String { String(format: "%.8E", value) }
}

/// Collects the cards from settings, mesh and picks.
struct FEMDeckAssemblyBuilder {
    var mesh: CalculiXMeshData
    var surface: FEMConformingSurface
    var settings: FEMAnalysisSettings
    var material: EngineeringMaterial
    var bodyMaterials: [Int: EngineeringMaterial]
    var stlMesh: STLMesh?
    /// Nodes clamped by a support; they must not become dependent.
    var clamped: Set<Int> = []
    var nextNode: Int

    /// Face nodes that share one coupling. CalculiX couples all of them with
    /// each other, which slows the direct solver down on large seats.
    static let maximumCoupledNodes = 300
    static let rigidStiffness = 1e12

    typealias Failure = CalculiXInpWriterError

    mutating func build() throws -> FEMDeckAssembly {
        var out = FEMDeckAssembly()
        let isStatic = settings.analysisKind == .staticLinear
        for (body, material) in bodyMaterials { out.bodyMaterials[body] = material }
        try addContacts(to: &out, linearised: !isStatic)
        for bearing in settings.bearings { try add(bearing, to: &out) }
        if isStatic {
            for bolt in settings.bolts { try add(bolt, to: &out) }
            if settings.temperature.isEnabled { out.temperature = settings.temperature }
        } else if !settings.bolts.isEmpty {
            out.notes.append("** Bolts are left out: this analysis is linearised about the unloaded state.")
        }
        if settings.analysisKind != .modal, let rotation = settings.rotation, rotation.revolutionsPerMinute != 0 {
            out.centrifugal = try Self.centrifugalLine(rotation, systems: settings.coordinateSystems)
        }
        return out
    }

    static func centrifugalLine(_ rotation: FEMRotationLoad, systems: [FEMCoordinateSystem]) throws -> String {
        guard let resolved = rotation.resolved(in: systems) else {
            throw Failure.writeFailed(L("The rotation has no valid axis or its coordinate system no longer exists."))
        }
        let o = resolved.origin * FEMRegionNodeMapper.stlToMetres, a = resolved.axis
        let values = [rotation.angularVelocity * rotation.angularVelocity, o.x, o.y, o.z, a.x, a.y, a.z]
        return "Eall, CENTRIF, " + values.map(FEMDeckAssembly.real).joined(separator: ", ")
    }

    // MARK: Contact

    private func addContacts(to out: inout FEMDeckAssembly, linearised: Bool) throws {
        let bodies = Set(mesh.elements.map(\.body))
        guard settings.contact.isEnabled, bodies.count > 1 else { return }
        let tolerance = max(settings.contact.searchToleranceMillimetres, 1e-3) * 1e-3
        let pairs = surface.contactPairs(toleranceMetres: tolerance)
        for (index, pair) in pairs.enumerated() {
            let setting = settings.contact.setting(pair.bodyA, pair.bodyB)
            func length(_ faces: [FEMElementFace]) -> Double { faces.reduce(0) { $0 + $1.edgeLength } / Double(max(faces.count, 1)) }
            // The finer side is the slave; a clamped side can not be tied as one.
            let clampedA = pair.facesA.contains { $0.nodes.contains(where: clamped.contains) }
            let clampedB = pair.facesB.contains { $0.nodes.contains(where: clamped.contains) }
            var slaveIsA = length(pair.facesA) <= length(pair.facesB)
            if clampedA != clampedB { slaveIsA = clampedB }
            let slave = slaveIsA ? pair.facesA : pair.facesB, master = slaveIsA ? pair.facesB : pair.facesA
            let slaveName = "Cs\(index + 1)", masterName = "Cm\(index + 1)"
            out.surfaces.append((slaveName, slave))
            out.surfaces.append((masterName, master))
            let isBonded = setting.kind == .bonded || linearised
            var card = FEMDeckAssembly.ContactCard(slave: slaveName, master: masterName)
            let size = max(length(slave), 1e-6)
            if isBonded {
                card.tolerance = tolerance + size * 0.2
            } else {
                let modulus = min((bodyMaterials[pair.bodyA] ?? material).youngsModulusPa, (bodyMaterials[pair.bodyB] ?? material).youngsModulusPa)
                // Penalty stiff enough that the overlap stays far below a press fit.
                card.stiffness = 20 * modulus / size
                card.stick = modulus / size
                card.friction = setting.kind == .frictional ? max(setting.friction, 0) : 0
                if setting.interferenceMillimetres > 0 {
                    // CalculiX sees the round master as flat pieces. Only matching
                    // nodes keep that shape error out of the interference.
                    guard matches(slave, master) else {
                        throw Failure.writeFailed(L("Press fit between part \(setting.bodyA) and part \(setting.bodyB): the faces do not coincide. Draw both parts with exactly the same nominal diameter and without overlap, then mesh again."))
                    }
                    card.clearance = -setting.interferenceMillimetres / 2000
                }
            }
            out.contacts.append(card)
            out.record.contacts.append(.init(bodyA: pair.bodyA, bodyB: pair.bodyB,
                                             interferenceMillimetres: isBonded ? 0 : setting.interferenceMillimetres,
                                             areas: isBonded ? [:] : Self.contactAreas(slave)))
            let area = pair.areaSquareMetres * 1e6
            out.notes.append(String(format: "** Contact part %d - part %d: %@, %.4g mm2, interference %.4g mm on the diameter",
                                    pair.bodyA, pair.bodyB, isBonded ? "tied" : setting.kind.rawValue, area,
                                    isBonded ? 0 : setting.interferenceMillimetres))
        }
        for setting in settings.contact.pairs where setting.interferenceMillimetres > 0 {
            guard !linearised, setting.kind != .bonded else { continue }
            guard pairs.contains(where: { $0.bodyA == setting.bodyA && $0.bodyB == setting.bodyB }) else {
                throw Failure.writeFailed(L("Press fit between part \(setting.bodyA) and part \(setting.bodyB): the parts do not touch. Check the part numbers or raise the search distance."))
            }
        }
        let connected = Set(pairs.flatMap { [$0.bodyA, $0.bodyB] })
        for body in bodies.subtracting(connected).sorted() {
            out.notes.append("** Part \(body) touches no other part.")
        }
    }

    /// Both sides use the same nodes on nearly the whole joint.
    private func matches(_ a: [FEMElementFace], _ b: [FEMElementFace]) -> Bool {
        func key(_ id: Int) -> SIMD3<Int64>? {
            surface.positions[id].map { SIMD3(Int64(($0.x * 1e8).rounded()), Int64(($0.y * 1e8).rounded()), Int64(($0.z * 1e8).rounded())) }
        }
        let other = Set(b.flatMap(\.nodes).compactMap(key))
        let own = Set(a.flatMap(\.nodes))
        return Double(own.filter { key($0).map(other.contains) ?? false }.count) >= 0.95 * Double(own.count)
    }

    /// Area vectors per slave node for the contact force.
    private static func contactAreas(_ faces: [FEMElementFace]) -> [Int: [Double]] {
        var areas: [Int: SIMD3<Double>] = [:]
        for face in faces {
            let receivers = face.mids.isEmpty ? face.corners : face.mids
            for id in receivers { areas[id, default: .zero] += face.normal * (face.areaSquareMetres / Double(receivers.count)) }
        }
        return areas.mapValues { [$0.x, $0.y, $0.z] }
    }

    // MARK: Couplings

    private mutating func auxiliaryNode(at p: SIMD3<Double>, to out: inout FEMDeckAssembly) -> Int {
        let id = nextNode
        nextNode += 1
        out.auxiliaryNodes.append(.init(id: id, x: p.x, y: p.y, z: p.z))
        out.fixedDOFs += [(id, 2), (id, 3)]
        return id
    }

    /// Area weights summing to 1. Beyond the coupling limit each node hands
    /// its area to the nearest node that stays.
    func weights(_ faces: [FEMElementFace]) -> [(node: Int, weight: Double)] {
        var areas = FEMConformingSurface.nodalAreas(faces).sorted { $0.key < $1.key }
        if areas.count > Self.maximumCoupledNodes {
            let step = Double(areas.count) / Double(Self.maximumCoupledNodes)
            let kept = (0..<Self.maximumCoupledNodes).map { areas[Int(Double($0) * step)].key }
            let places = kept.map { surface.positions[$0]! }
            var sums = [Double](repeating: 0, count: kept.count)
            for (node, area) in areas {
                let p = surface.positions[node]!
                sums[places.indices.min { simd_distance_squared(places[$0], p) < simd_distance_squared(places[$1], p) }!] += area
            }
            areas = zip(kept, sums).map { ($0, $1) }
        }
        let total = areas.reduce(0) { $0 + $1.value }
        return total > 0 ? areas.map { ($0.key, $0.value / total) } : []
    }

    private func faces(_ region: FEMFaceRegion, name: String) throws -> [FEMElementFace] {
        guard let stlMesh else { throw Failure.writeFailed(L("“\(name)” needs the picked geometry, which is missing.")) }
        let found = surface.faces(on: region, stlMesh: stlMesh)
        guard !found.isEmpty else {
            throw Failure.writeFailed(L("“\(name)” matched no element faces — remesh or pick again."))
        }
        return found
    }

    private func cylinder(_ region: FEMFaceRegion) -> FEMCylinderFit? {
        guard let stlMesh, let fit = FEMCylinderFit.fit(mesh: stlMesh, triangleIndices: region.triangleIndices), fit.isCylinder else { return nil }
        return fit
    }

    private mutating func add(_ bearing: FEMBearing, to out: inout FEMDeckAssembly) throws {
        let faces = try faces(bearing.region, name: bearing.name)
        guard let fit = cylinder(bearing.region) else {
            throw Failure.writeFailed(L("Bearing “\(bearing.name)” needs a cylindrical seat."))
        }
        let weights = self.weights(faces)
        let axis = fit.axis
        let seed: SIMD3<Double> = abs(axis.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        let e1 = simd_normalize(seed - simd_dot(seed, axis) * axis), e2 = simd_cross(axis, e1)
        let line = fit.point * FEMRegionNodeMapper.stlToMetres
        var middle = SIMD3<Double>.zero
        for item in weights { middle += item.weight * surface.positions[item.node]! }
        let centre = line + simd_dot(middle - line, axis) * axis

        func stiffness(_ newtonsPerMicrometre: Double) -> Double {
            newtonsPerMicrometre > 0 ? newtonsPerMicrometre * 1e6 : Self.rigidStiffness
        }
        // (role, translation direction or rotation axis, is rotation, stiffness)
        var directions: [(String, SIMD3<Double>, Bool, Double)] = [
            ("radial1", e1, false, stiffness(bearing.radialStiffness)),
            ("radial2", e2, false, stiffness(bearing.radialStiffness)),
        ]
        if bearing.kind == .fixed { directions.append(("axial", axis, false, stiffness(bearing.axialStiffness))) }
        let angular = Self.rigidStiffness * pow(fit.radius * 1e-3, 2)
        if bearing.resistsTilting { directions += [("tilt1", e1, true, angular), ("tilt2", e2, true, angular)] }
        if bearing.locksRotation { directions.append(("rotation", axis, true, angular)) }

        var item = FEMCouplingRecord.Item(id: bearing.id, springs: [])
        for (role, direction, isRotation, k) in directions {
            var terms: [FEMDeckAssembly.Term] = []
            var inertia = 0.0
            if isRotation {
                for (node, weight) in weights { inertia += weight * simd_length_squared(simd_cross(direction, surface.positions[node]! - centre)) }
                guard inertia > 0 else { continue }
            }
            for (node, weight) in weights {
                // Mean rotation: Σ w (n × r)·u / Σ w |n × r|².
                let g = isRotation ? simd_cross(direction, surface.positions[node]! - centre) * (weight / inertia) : direction * weight
                for dof in 0..<3 where abs(g[dof]) > 1e-14 { terms.append((node, dof + 1, g[dof])) }
            }
            let node = auxiliaryNode(at: centre, to: &out)
            out.equations.append([(node, 1, -1)] + terms)
            out.springs.append((node, k))
            item.springs.append(.init(role: role, node: node, stiffness: k))
        }
        out.record.items.append(item)
        out.notes.append(String(format: "** Bearing “%@”: %@, seat r = %.5g mm, %d nodes, axis (%.5f, %.5f, %.5f)",
                                bearing.name, bearing.kind.rawValue, fit.radius, weights.count, axis.x, axis.y, axis.z))
    }

    private mutating func add(_ bolt: FEMBolt, to out: inout FEMDeckAssembly) throws {
        guard bolt.preloadNewtons > 0 else { throw Failure.writeFailed(L("Bolt “\(bolt.name)” needs a preload above 0 N.")) }
        var head = try faces(bolt.headRegion, name: bolt.name)
        var thread = try faces(bolt.threadRegion, name: bolt.name)
        let scale = FEMRegionNodeMapper.stlToMetres
        func centroid(_ r: FEMFaceRegion) -> SIMD3<Double> { SIMD3(r.centroidX, r.centroidY, r.centroidZ) * scale }
        let bore = cylinder(bolt.threadRegion)
        var axis = bore?.axis ?? SIMD3(bolt.headRegion.normalX, bolt.headRegion.normalY, bolt.headRegion.normalZ)
        guard simd_length(axis) > 1e-9 else { throw Failure.writeFailed(L("Bolt “\(bolt.name)” has no clear axis.")) }
        axis = simd_normalize(axis)
        let line = bore.map { $0.point * scale } ?? centroid(bolt.threadRegion)
        if simd_dot(axis, centroid(bolt.headRegion) - centroid(bolt.threadRegion)) < 0 { axis = -axis }
        if bolt.limitsToHead {
            let limit = bolt.thread.headDiameter / 2000 * 1.02
            func isNear(_ face: FEMElementFace) -> Bool {
                let r = face.centre - line
                return simd_length(r - simd_dot(r, axis) * axis) <= limit
            }
            head = head.filter(isNear)
            if bore == nil { thread = thread.filter(isNear) }
            guard !head.isEmpty, !thread.isEmpty else {
                throw Failure.writeFailed(L("Bolt “\(bolt.name)”: no element face lies under the head. Refine the mesh there or check the bolt size."))
            }
        }
        let headWeights = weights(head), threadWeights = weights(thread)
        func height(_ items: [(node: Int, weight: Double)]) -> [Double] { items.map { simd_dot(surface.positions[$0.node]!, axis) } }
        let headLevel = zip(headWeights, height(headWeights)).reduce(0) { $0 + $1.0.weight * $1.1 }
        let clampLength = headLevel - (height(threadWeights).max() ?? headLevel)
        guard clampLength > 0 else {
            throw Failure.writeFailed(L("Bolt “\(bolt.name)”: the head must sit in front of the thread or nut."))
        }
        let k = FEMBolt.stiffness(bolt.thread, clampLengthMetres: clampLength)
        let spring = auxiliaryNode(at: line, to: &out), length = auxiliaryNode(at: line, to: &out)
        // spring elongation = (u_head − u_thread)·a + tightening travel
        var terms: [FEMDeckAssembly.Term] = [(spring, 1, -1), (length, 1, 1)]
        for (items, sign) in [(headWeights, 1.0), (threadWeights, -1.0)] {
            for (node, weight) in items { for dof in 0..<3 where abs(axis[dof]) > 1e-12 { terms.append((node, dof + 1, sign * weight * axis[dof])) } }
        }
        out.equations.append(terms)
        out.springs.append((spring, k))
        out.preloads.append((length, bolt.preloadNewtons))
        out.record.items.append(.init(id: bolt.id, springs: [.init(role: "bolt", node: spring, stiffness: k)], clampLengthMetres: clampLength))
        out.notes.append(String(format: "** Bolt “%@”: %@-%@, preload %.6g N, clamping length %.4g mm, stiffness %.4g N/um",
                                bolt.name, bolt.threadName, bolt.boltClass.rawValue, bolt.preloadNewtons, clampLength * 1000, k / 1e6))
    }

    // MARK: Normal supports

    /// Rollers and symmetry planes: u·n = 0 at every node of the faces.
    static func normalConstraints(_ normalsByNode: [Int: [SIMD3<Double>]], excluding clamped: Set<Int>)
        -> (fixed: [(node: Int, dof: Int)], equations: [[FEMDeckAssembly.Term]]) {
        var fixed: [(node: Int, dof: Int)] = []
        var equations: [[FEMDeckAssembly.Term]] = []
        for (node, normals) in normalsByNode.sorted(by: { $0.key < $1.key }) where !clamped.contains(node) {
            // Reduced row echelon form of the normals at this node.
            var rows = normals
            var pivots: [(row: SIMD3<Double>, dof: Int)] = []
            while !rows.isEmpty {
                var row = rows.removeFirst()
                for p in pivots { row -= row[p.dof] * p.row }
                let dof = (0..<3).max { abs(row[$0]) < abs(row[$1]) }!
                guard abs(row[dof]) > 0.05 else { continue }
                row /= row[dof]
                for i in pivots.indices { pivots[i].row -= pivots[i].row[dof] * row }
                pivots.append((row, dof))
            }
            for p in pivots {
                let others = (0..<3).filter { $0 != p.dof && abs(p.row[$0]) > 1e-9 }
                if others.isEmpty { fixed.append((node, p.dof + 1)); continue }
                equations.append([(node, p.dof + 1, 1)] + others.map { (node, $0 + 1, p.row[$0]) })
            }
        }
        return (fixed, equations)
    }
}
