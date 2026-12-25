//
//  CFDRotatingParts.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// A rotating body or body part in the stationary wind tunnel (rotor shaft,
/// wheel, spinning cylinder). The surface keeps its place in the mesh; its
/// wall velocity is ω × (x − origin), OpenFOAM's `rotatingWallVelocity`.
///
/// `wholeBody` turns the `vehicle` patch itself. A `cylinder` part takes the
/// body triangles whose centroid lies inside a cylinder around the axis
/// (radius, axial length centred on the origin); `CaseBuilder` writes them as
/// an STL region of their own, which snappyHexMesh turns into the wall patch
/// `vehicle_rotorN`. The rest of the body stays still.
///
/// Exact for surfaces of revolution about the axis (shafts, discs, tyres,
/// cones): the wall then slides along itself. Blades, flats and spokes push
/// fluid, which a moving wall cannot do; for those a cylinder part can turn
/// its surrounding air too (`usesRotatingZone`, MRF: frozen rotor position).
struct CFDRotatingPart: Identifiable, Equatable, Codable, Sendable {
    enum Region: String, CaseIterable, Identifiable, Codable, Sendable {
        case wholeBody
        case cylinder

        var id: String { rawValue }
        var title: String {
            switch self {
            case .wholeBody: return L("Whole body")
            case .cylinder: return L("Part inside a cylinder")
            }
        }
    }

    var id = UUID()
    var name = L("Rotor")
    var region: Region = .wholeBody
    /// Rotation axis; the sense follows the right-hand rule about it.
    var axis: CFDFlowDirection = .plusX
    /// Revolutions per minute (≥ 0; reverse the axis to reverse the sense).
    var rpm: Double = 3000
    /// true: the axis runs through the centre of the body's bounding box.
    var usesBodyCentre = true
    /// Point on the axis in millimetres (geometry coordinates).
    var originX: Double = 0
    var originY: Double = 0
    var originZ: Double = 0
    /// Cylinder region (mm): radius around the axis and length along it,
    /// centred on the origin.
    var radiusMillimetres: Double = 100
    var lengthMillimetres: Double = 100
    /// Bladed rotor: solve the air around the part in a rotating frame (MRF).
    var rotatesSurroundingAir = false

    /// MRF needs its own zone, so it applies to cylinder parts only.
    var usesRotatingZone: Bool { rotatesSurroundingAir && region == .cylinder }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case id, name, region, axis, rpm, usesBodyCentre, originX, originY, originZ, radiusMillimetres, lengthMillimetres, rotatesSurroundingAir
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? L("Rotor")
        region = try c.decodeIfPresent(Region.self, forKey: .region) ?? .wholeBody
        axis = try c.decodeIfPresent(CFDFlowDirection.self, forKey: .axis) ?? .plusX
        rpm = try c.decodeIfPresent(Double.self, forKey: .rpm) ?? 3000
        usesBodyCentre = try c.decodeIfPresent(Bool.self, forKey: .usesBodyCentre) ?? true
        originX = try c.decodeIfPresent(Double.self, forKey: .originX) ?? 0
        originY = try c.decodeIfPresent(Double.self, forKey: .originY) ?? 0
        originZ = try c.decodeIfPresent(Double.self, forKey: .originZ) ?? 0
        radiusMillimetres = try c.decodeIfPresent(Double.self, forKey: .radiusMillimetres) ?? 100
        lengthMillimetres = try c.decodeIfPresent(Double.self, forKey: .lengthMillimetres) ?? 100
        rotatesSurroundingAir = try c.decodeIfPresent(Bool.self, forKey: .rotatesSurroundingAir) ?? false
    }

    /// Angular velocity in rad/s.
    var omega: Double { rpm * 2 * .pi / 60 }

    var axisVector: SIMD3<Double> {
        let v = axis.unitVector
        return SIMD3(v.0, v.1, v.2)
    }

    /// Point on the axis in millimetres.
    func originMillimetres(body: STLBoundingBox?) -> SIMD3<Double> {
        if usesBodyCentre, let body {
            return SIMD3((body.minX + body.maxX) / 2, (body.minY + body.maxY) / 2, (body.minZ + body.maxZ) / 2)
        }
        return SIMD3(originX, originY, originZ)
    }

    /// Whether a surface point (mm) belongs to this part.
    func contains(_ point: SIMD3<Double>, origin: SIMD3<Double>) -> Bool {
        guard region == .cylinder else { return true }
        let r = point - origin
        let along = simd_dot(r, axisVector)
        return abs(along) <= lengthMillimetres / 2
            && simd_length(r - along * axisVector) <= radiusMillimetres
    }

    var validationMessage: String? {
        guard rpm.isFinite, rpm >= 0 else { return L("\(name): the speed must be a finite number of revolutions per minute (0 or more).") }
        guard [originX, originY, originZ].allSatisfy(\.isFinite) else { return L("\(name): the rotation origin must be finite.") }
        if region == .cylinder {
            guard radiusMillimetres.isFinite, radiusMillimetres > 0, lengthMillimetres.isFinite, lengthMillimetres > 0 else {
                return L("\(name): radius and length of the cylinder must be greater than zero.")
            }
        }
        return nil
    }

    /// Patch names in the case: the whole body keeps `vehicle`.
    static func patchNames(for parts: [CFDRotatingPart]) -> [String] {
        var rotor = 0
        return parts.map { part in
            guard part.region == .cylinder else { return "vehicle" }
            rotor += 1
            return "vehicle_rotor\(rotor)"
        }
    }

    /// Problems with the list as a whole (nil when it can be written).
    static func validationMessage(for parts: [CFDRotatingPart]) -> String? {
        if let message = parts.lazy.compactMap(\.validationMessage).first { return message }
        if parts.contains(where: { $0.region == .wholeBody }), parts.count > 1 {
            return L("A rotating whole body excludes further rotating parts. Use cylinder regions for several parts.")
        }
        return nil
    }
}

/// What `CaseBuilder` resolved for a case: the parts with their patch and
/// origin in millimetres. Stored as `kernfield-rotation.json`, so the STL
/// split can be redone after a STEP re-tessellation and results are read with
/// the rotation the case was actually written with.
struct CFDRotationCaseRecord: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var part: CFDRotatingPart
        var patch: String
        var originX: Double
        var originY: Double
        var originZ: Double

        /// Set when the body was moved in the tunnel (ride height, pitch, yaw).
        var axis: SIMD3<Double>?

        var origin: SIMD3<Double> { SIMD3(originX, originY, originZ) }
        var axisVector: SIMD3<Double> { axis ?? part.axisVector }
    }

    static let fileName = "kernfield-rotation.json"
    var entries: [Entry]

    var hasRegions: Bool { entries.contains { $0.patch != "vehicle" } }

    init(parts: [CFDRotatingPart], body: STLBoundingBox?) {
        entries = zip(parts, CFDRotatingPart.patchNames(for: parts)).map { part, patch in
            let origin = part.originMillimetres(body: body)
            return Entry(part: part, patch: patch, originX: origin.x, originY: origin.y, originZ: origin.z)
        }
    }

    /// The parts where the moved body has them.
    init(settings: SimulationSettings, body: STLBoundingBox?) {
        self.init(parts: settings.rotatingParts, body: body)
        guard let pose = settings.pose, let centre = pose.centre else { return }
        entries = entries.map { entry in
            var moved = entry
            let own = pose.forPart(entry, body: body)
            let origin = own.move(entry.origin, centre: centre)
            (moved.originX, moved.originY, moved.originZ) = (origin.x, origin.y, origin.z)
            moved.axis = own.turn(entry.part.axisVector)
            return moved
        }
    }

    static func load(caseURL: URL) -> CFDRotationCaseRecord? {
        let url = caseURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CFDRotationCaseRecord.self, from: data)
    }

    func save(caseURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: caseURL.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Splits the body STL into STL regions: the stationary rest as solid
    /// `vehicle`, each cylinder part as `rotorN` (first match wins). Returns
    /// the triangle count per region; a part that catches no triangle is an
    /// error, because its patch would be empty.
    @discardableResult
    func splitBodySTL(at url: URL) throws -> [String: Int] {
        guard hasRegions else { return [:] }
        let triangles = try STLIntegrity.readASCII(url)
        var solids: [(name: String, triangles: [STLIntegrity.Triangle])] = [("vehicle", [])]
        let regions = entries.filter { $0.patch != "vehicle" }
        for entry in regions { solids.append((Self.solidName(forPatch: entry.patch), [])) }
        for triangle in triangles {
            let centre = (triangle.0 + triangle.1 + triangle.2) / 3
            let index = regions.firstIndex { $0.part.contains(centre, origin: $0.origin) }
            solids[index.map { $0 + 1 } ?? 0].triangles.append(triangle)
        }
        for (offset, entry) in regions.enumerated() where solids[offset + 1].triangles.isEmpty {
            throw NSError(domain: "CaseBuilder", code: 9, userInfo: [
                NSLocalizedDescriptionKey: L("The rotating part “\(entry.part.name)” contains no surface of the body. Check its axis, origin, radius and length.")
            ])
        }
        try STLIntegrity.writeASCII(solids: solids.filter { !$0.triangles.isEmpty }, to: url)
        return Dictionary(uniqueKeysWithValues: solids.map { ($0.name, $0.triangles.count) })
    }

    /// snappyHexMesh stops at a region the STL does not contain. The cylinders
    /// can take the whole body, and a new tessellation can change that, so the
    /// entry of the stationary rest follows the split STL.
    static func syncStationaryRegion(caseURL: URL, stl: URL) throws {
        guard load(caseURL: caseURL)?.hasRegions == true else { return }
        let hasRest = try Data(contentsOf: stl, options: .mappedIfSafe).range(of: Data("solid vehicle\n".utf8)) != nil
        let url = caseURL.appendingPathComponent("system/snappyHexMeshDict")
        let text = try String(contentsOf: url, encoding: .utf8)
        let entry = "            vehicle { name vehicle; }\n", start = "                regions\n                {\n"
        var next = text.replacingOccurrences(of: start + entry, with: start)
        if hasRest { next = next.replacingOccurrences(of: start, with: start + entry) }
        if next != text { try next.write(to: url, atomically: true, encoding: .utf8) }
    }

    /// STL solid name of a rotor patch: `vehicle_rotor1` → `rotor1`.
    static func solidName(forPatch patch: String) -> String {
        patch.hasPrefix("vehicle_") ? String(patch.dropFirst("vehicle_".count)) : patch
    }
}

/// How well a rotating part fits a surface of revolution about its axis:
/// share of its area whose normal has a component along the wall velocity
/// ω × r (an axisymmetric surface has none).
struct CFDRotationAssessment: Equatable, Sendable {
    /// Area share whose normal deviates by more than ~3° from ⟂ to ω × r.
    var nonRevolvedAreaShare: Double
    /// Surface area the part takes from the body (mm²); 0 = it misses the body.
    var area: Double

    static let tolerance = 0.05

    var isSurfaceOfRevolution: Bool { area > 0 && nonRevolvedAreaShare <= Self.tolerance }

    var message: String {
        guard area > 0 else {
            return L("This part contains no surface of the body. Check axis, origin, radius and length.")
        }
        let percent = String(format: "%.0f %%", nonRevolvedAreaShare * 100)
        return isSurfaceOfRevolution
            ? L("Surface of revolution about this axis: the rotating wall describes it exactly.")
            : L("\(percent) of this surface is not rotationally symmetric about the axis (blades, spokes, flats — or the wrong axis or origin). A rotating wall drags fluid along the surface but cannot push it with blades; for a bladed rotor the result underestimates the flow it drives.")
    }

    static func evaluate(mesh: STLMesh, part: CFDRotatingPart) -> CFDRotationAssessment {
        let origin = part.originMillimetres(body: mesh.boundingBox)
        let axis = part.axisVector
        let vertexCount = UInt32(mesh.vertices.count / 3)
        func vertex(_ index: UInt32) -> SIMD3<Double> {
            let i = Int(index) * 3
            return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        var total = 0.0, off = 0.0
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let ids = (mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2])
            guard ids.0 < vertexCount, ids.1 < vertexCount, ids.2 < vertexCount else { continue }
            let a = vertex(ids.0), b = vertex(ids.1), c = vertex(ids.2)
            let centre = (a + b + c) / 3
            guard part.contains(centre, origin: origin) else { continue }
            let cross = simd_cross(b - a, c - a)
            let area = simd_length(cross) / 2
            guard area > 0, area.isFinite else { continue }
            total += area
            let r = centre - origin
            let velocity = simd_cross(axis, r)
            let speed = simd_length(velocity)
            // On the axis the wall does not move; nothing to compare there.
            guard speed > 1e-9 * max(simd_length(r), 1) else { continue }
            if abs(simd_dot(cross / (2 * area), velocity / speed)) > 0.05 { off += area }
        }
        return CFDRotationAssessment(nonRevolvedAreaShare: total > 0 ? off / total : 0, area: total)
    }
}

/// Torque of the fluid on one rotating part about its axis, from the
/// `shaftTorque_<patch>` forces function object, and the drive power.
struct CFDShaftTorqueResult: Identifiable, Equatable, Sendable {
    static func functionName(patch: String) -> String { "shaftTorque_\(patch)" }

    var id: String { patch }
    var name: String
    var patch: String
    var rpm: Double
    /// Moment of the fluid on the part about its axis (N·m). Negative while
    /// the fluid brakes a part turning in the positive sense.
    var torque: Double
    /// Power the drive must supply against the fluid (W): −M·ω.
    var power: Double
    var isTimeAveraged: Bool

    /// All parts of a case, with the rotation the case was written with.
    static func readAll(casePath: String, transient: Bool) -> [CFDShaftTorqueResult] {
        guard let record = CFDRotationCaseRecord.load(caseURL: URL(fileURLWithPath: casePath)) else { return [] }
        return record.entries.compactMap { read(casePath: casePath, entry: $0, transient: transient) }
    }

    /// Reads `postProcessing/shaftTorque_<patch>/<time>/moment*.dat`
    /// (time, total xyz, pressure xyz, viscous xyz) or OpenFOAM 13's
    /// `forces.dat` (time, forces and moments as pressure and viscous parts). Steady: last value; transient: mean of the
    /// second half. Continued runs are joined in time order.
    static func read(casePath: String, entry: CFDRotationCaseRecord.Entry, transient: Bool) -> CFDShaftTorqueResult? {
        let root = URL(fileURLWithPath: casePath).appendingPathComponent("postProcessing/\(functionName(patch: entry.patch))")
        guard let times = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        var samples: [(time: Double, moment: SIMD3<Double>)] = []
        for folder in times.sorted(by: { (Double($0.lastPathComponent) ?? 0) < (Double($1.lastPathComponent) ?? 0) }) {
            guard let file = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .filter({ $0.pathExtension == "dat" && ["moment", "forces"].contains(where: $0.lastPathComponent.lowercased().hasPrefix) })
                .max(by: { $0.lastPathComponent < $1.lastPathComponent }),
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            samples += file.lastPathComponent.lowercased().hasPrefix("forces") ? parseForces(text) : parse(text)
        }
        guard !samples.isEmpty else { return nil }
        let window = transient && samples.count >= 2 ? Array(samples[(samples.count / 2)...]) : [samples[samples.count - 1]]
        let mean = window.map(\.moment).reduce(SIMD3<Double>(repeating: 0), +) / Double(window.count)
        let torque = simd_dot(mean, entry.axisVector)
        return CFDShaftTorqueResult(
            name: entry.part.name, patch: entry.patch, rpm: entry.part.rpm,
            torque: torque, power: -torque * entry.part.omega, isTimeAveraged: window.count > 1
        )
    }

    /// `time ((pressure) (viscous) …) ((pressure) (viscous) …)`: forces, then moments.
    static func parseForces(_ text: String) -> [(time: Double, moment: SIMD3<Double>)] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { return nil }
            let numbers = line.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" }).compactMap { Double($0) }
            guard numbers.count >= 13, (numbers.count - 1) % 6 == 0, numbers.allSatisfy(\.isFinite) else { return nil }
            var moment = SIMD3<Double>()
            for (index, value) in numbers[(1 + (numbers.count - 1) / 2)...].enumerated() { moment[index % 3] += value }
            return (numbers[0], moment)
        }
    }

    static func parse(_ text: String) -> [(time: Double, moment: SIMD3<Double>)] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            let numbers = trimmed.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                .split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
            guard numbers.count >= 4, numbers[0...3].allSatisfy(\.isFinite) else { return nil }
            return (numbers[0], SIMD3(numbers[1], numbers[2], numbers[3]))
        }
    }
}

extension STLIntegrity {
    /// Multi-solid ASCII STL: one `solid … endsolid` block per region.
    static func writeASCII(solids: [(name: String, triangles: [Triangle])], to url: URL) throws {
        var out = ""
        for solid in solids {
            out += "solid \(solid.name)\n"
            for (a, b, c) in solid.triangles {
                let n = simd_cross(b - a, c - a)
                let unit = simd_length(n) > 0 ? simd_normalize(n) : SIMD3<Double>(0, 0, 1)
                out += "  facet normal \(unit.x) \(unit.y) \(unit.z)\n    outer loop\n"
                for v in [a, b, c] { out += "      vertex \(v.x) \(v.y) \(v.z)\n" }
                out += "    endloop\n  endfacet\n"
            }
            out += "endsolid \(solid.name)\n"
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
    }
}
