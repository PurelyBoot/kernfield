//
//  CFDAeroMap.swift
//  Kernfield - Open Engineering Workbench
//
//  Attitude of the body in the tunnel (ride height, pitch, yaw), and the
//  aero map built from the runs: ClA, CdA and front balance.
//

import Foundation
import simd

/// Attitude of the body in one case. Stored in the case because the mesh
/// step may tessellate the STEP master again and has to repeat it.
struct CFDBodyPose: Codable, Equatable, Sendable {
    /// Nose-up, about the span axis through `centre`.
    var pitchDegrees = 0.0
    /// About the up axis through `centre`.
    var yawDegrees = 0.0
    /// Shift along the up axis [mm].
    var heaveMillimetres = 0.0
    var flowDirection: CFDFlowDirection
    var upDirection: CFDUpDirection
    /// Centre of the body box before the change [mm].
    var centre: SIMD3<Double>?

    static let fileName = "kernfield-pose.json"

    var isNeutral: Bool { pitchDegrees == 0 && yawDegrees == 0 && heaveMillimetres == 0 }

    static func load(caseURL: URL) -> CFDBodyPose? {
        guard let data = try? Data(contentsOf: caseURL.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func apply(to triangles: [STLIntegrity.Triangle], centre: SIMD3<Double>) -> [STLIntegrity.Triangle] {
        var up = SIMD3<Double>()
        up[upDirection.axis] = upDirection.sign
        let pitched = pitchDegrees == 0 ? triangles : CFDStudyGeometry.rotate(
            triangles, angleOfAttackDegrees: pitchDegrees, flowDirection: flowDirection, upDirection: upDirection, centre: centre)
        let turn = simd_quatd(angle: yawDegrees * .pi / 180, axis: up)
        let shift = up * heaveMillimetres
        func move(_ p: SIMD3<Double>) -> SIMD3<Double> { centre + turn.act(p - centre) + shift }
        return pitched.map { (move($0.0), move($0.1), move($0.2)) }
    }

    /// Applies the attitude to the body STL of a new case and stores it.
    func apply(caseURL: URL) throws {
        guard !isNeutral else { return }
        // Rotating parts and zones would stay behind on their old axes.
        if CFDRotationCaseRecord.load(caseURL: caseURL)?.entries.isEmpty == false {
            throw NSError(domain: "CFDStudy", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("Angle-of-attack studies do not support rotating parts. Pitch the geometry in CAD or remove the rotating parts.")
            ])
        }
        if CFDZoneCaseRecord.load(casePath: caseURL.path)?.porous.isEmpty == false {
            throw NSError(domain: "CFDStudy", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("Studies that move the body do not support radiators and filters: their boxes would stay in place.")
            ])
        }
        if CFDInternalFlowCaseRecord.load(caseURL: caseURL) != nil {
            throw NSError(domain: "CFDStudy", code: 3, userInfo: [
                NSLocalizedDescriptionKey: L("Internal flow has no angle of attack, ride height or yaw. Vary the inlet velocity or the cell size instead.")
            ])
        }
        var stored = self
        try Self.transformBody(caseURL: caseURL) { triangles in
            var low = triangles[0].0, high = triangles[0].0
            for t in triangles { for p in [t.0, t.1, t.2] { low = simd_min(low, p); high = simd_max(high, p) } }
            let centre = self.centre ?? (low + high) / 2
            stored.centre = centre
            return apply(to: triangles, centre: centre)
        }
        try JSONEncoder().encode(stored).write(to: caseURL.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Repeats a stored attitude after the body was tessellated again.
    static func reapply(caseURL: URL) throws {
        guard let pose = load(caseURL: caseURL), let centre = pose.centre else { return }
        try transformBody(caseURL: caseURL) { pose.apply(to: $0, centre: centre) }
    }

    private static func transformBody(caseURL: URL, _ change: ([STLIntegrity.Triangle]) -> [STLIntegrity.Triangle]) throws {
        let folder = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
        let url = folder.appendingPathComponent(try CaseBuilder.preferredSTLFileName(in: folder))
        let triangles = try STLIntegrity.readASCII(url)
        guard !triangles.isEmpty else { return }
        try STLIntegrity.writeASCII(change(triangles), name: url.deletingPathExtension().lastPathComponent, to: url)
    }
}

/// Vehicle data that turn forces into axle loads.
struct CFDAeroMapSetup: Codable, Equatable, Sendable {
    /// Coordinate of the front axle along the flow axis [mm].
    var frontAxleMillimetres: Double
    var wheelbaseMillimetres: Double
    /// Coordinate of the ground along the up axis [mm].
    var groundMillimetres: Double
    var flowDirection: CFDFlowDirection
    var upDirection: CFDUpDirection

    /// Share of the total lift (or downforce) carried by the front axle, from
    /// moment equilibrium about the rear contact point. Drag counts too: it
    /// acts above the ground and unloads the front axle.
    /// - Parameter momentLength: M/(q·A) about the origin and the positive span axis [m].
    func frontBalance(cd: Double, cl: Double, momentLength: Double) -> Double? {
        guard wheelbaseMillimetres > 0, abs(cl) > 1e-6 else { return nil }
        var flow = SIMD3<Double>(), up = SIMD3<Double>(), span = SIMD3<Double>()
        flow[flowDirection.axis] = flowDirection.sign
        up[upDirection.axis] = upDirection.sign
        span[3 - flowDirection.axis - upDirection.axis] = 1
        let wheelbase = wheelbaseMillimetres / 1000
        var rear = SIMD3<Double>()
        rear[flowDirection.axis] = frontAxleMillimetres / 1000 + flowDirection.sign * wheelbase
        rear[upDirection.axis] = groundMillimetres / 1000
        let force = cd * flow + cl * up
        let moment = momentLength - simd_dot(simd_cross(rear, force), span)
        let handedness = simd_dot(simd_cross(flow, up), span)
        return -moment / (wheelbase * handedness) / cl
    }
}

struct CFDAeroMapPoint: Equatable, Sendable, Identifiable {
    var id: UUID
    var rideHeight: Double
    var pitch: Double
    var yaw: Double
    /// Drag area and downforce area (positive downwards) [m²].
    var cdA: Double
    var clA: Double
    var frontBalance: Double?
}

struct CFDAeroMap: Equatable, Sendable {
    var points: [CFDAeroMapPoint]

    init?(study: CFDStudy) {
        guard case .aeroMap(let setup) = study.kind else { return nil }
        points = study.jobs.compactMap { job in
            guard job.status == .done, let cd = job.cd, let cl = job.cl, let area = job.referenceArea, area > 0 else { return nil }
            return CFDAeroMapPoint(id: job.id, rideHeight: job.rideHeightMillimetres ?? 0, pitch: job.angleOfAttackDegrees ?? 0,
                                   yaw: job.yawDegrees ?? 0, cdA: cd * area, clA: -cl * area,
                                   frontBalance: job.momentLength.flatMap { setup.frontBalance(cd: cd, cl: cl, momentLength: $0) })
        }
        if points.isEmpty { return nil }
    }

    init(points: [CFDAeroMapPoint]) { self.points = points }

    /// Runs closest to straight driving on level attitude, by ride height.
    var rideHeightLine: [CFDAeroMapPoint] {
        guard let reference = points.min(by: { abs($0.pitch) + abs($0.yaw) < abs($1.pitch) + abs($1.yaw) }) else { return [] }
        return points.filter { $0.pitch == reference.pitch && $0.yaw == reference.yaw }.sorted { $0.rideHeight < $1.rideHeight }
    }

    /// Linear between the runs, constant outside them.
    static func interpolate(_ line: [CFDAeroMapPoint], at height: Double, _ value: (CFDAeroMapPoint) -> Double) -> Double {
        guard let first = line.first, let last = line.last else { return 0 }
        if height <= first.rideHeight { return value(first) }
        if height >= last.rideHeight { return value(last) }
        guard let i = line.indices.dropFirst().first(where: { line[$0].rideHeight >= height }) else { return value(last) }
        let a = line[i - 1], b = line[i]
        let t = (height - a.rideHeight) / max(b.rideHeight - a.rideHeight, 1e-12)
        return value(a) + t * (value(b) - value(a))
    }

    /// Aero over speed for the lap simulation. Downforce compresses the
    /// springs: k·h = −½·ρ·v²·ClA(h) is solved for every speed.
    /// - Parameter heaveStiffness: vertical stiffness of the whole car [N/mm].
    func speedTable(heaveStiffness: Double, density: Double, maximumSpeed: Double = 40) -> FormulaStudentAeroTable? {
        let line = rideHeightLine
        guard let lowest = line.first, let highest = line.last, heaveStiffness > 0, density > 0 else { return nil }
        var rows: [FormulaStudentAeroTable.Row] = []
        var leavesRange = false
        for speed in stride(from: 0, through: maximumSpeed, by: 2) {
            let q = 0.5 * density * speed * speed
            func residual(_ h: Double) -> Double { heaveStiffness * h + q * Self.interpolate(line, at: h, \.clA) }
            // The residual is negative far down and positive far up; the
            // solution nearest to the static height is found from there.
            let reach = max(q * (line.map { abs($0.clA) }.max() ?? 0) / heaveStiffness, 1e-6)
            let step = reach / 400
            let direction = residual(0) > 0 ? -1.0 : 1.0
            var near = 0.0, far = 0.0
            while residual(far) * direction < 0, abs(far) < reach * 1.01 { near = far; far += direction * step }
            for _ in 0..<40 {
                let middle = (near + far) / 2
                if residual(middle) * direction < 0 { near = middle } else { far = middle }
            }
            let height = (near + far) / 2
            if height < lowest.rideHeight - 0.5 || height > highest.rideHeight + 0.5 { leavesRange = true }
            let balanced = line.filter { $0.frontBalance != nil }
            rows.append(.init(speed: speed, cdA: Self.interpolate(line, at: height, \.cdA), clA: Self.interpolate(line, at: height, \.clA),
                              frontBalance: balanced.isEmpty ? nil : Self.interpolate(balanced, at: height) { $0.frontBalance ?? 0 },
                              rideHeight: height))
        }
        return FormulaStudentAeroTable(rows: rows, leavesMappedRange: leavesRange)
    }
}

/// CdA, ClA and balance over speed from a CFD aero map.
struct FormulaStudentAeroTable: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var speed: Double
        var cdA: Double
        var clA: Double
        var frontBalance: Double?
        /// Change of ride height against standstill [mm].
        var rideHeight: Double
    }

    /// Speed at which the plain settings show the map's values [m/s].
    static let referenceSpeed = 16.0

    var rows: [Row]
    /// The car sinks below (or rises above) the ride heights that were run.
    var leavesMappedRange = false

    func value(at speed: Double, _ path: (Row) -> Double) -> Double {
        guard let first = rows.first, let last = rows.last else { return 0 }
        if speed <= first.speed { return path(first) }
        if speed >= last.speed { return path(last) }
        // Rows are evenly spaced by construction.
        let step = rows.count > 1 ? rows[1].speed - rows[0].speed : 1
        let i = min(rows.count - 2, max(0, Int((speed - first.speed) / max(step, 1e-9))))
        let t = (speed - rows[i].speed) / max(rows[i + 1].speed - rows[i].speed, 1e-9)
        return path(rows[i]) + t * (path(rows[i + 1]) - path(rows[i]))
    }

    func ratio(at speed: Double, _ path: (Row) -> Double) -> Double {
        let reference = value(at: Self.referenceSpeed, path)
        return abs(reference) > 1e-9 ? value(at: speed, path) / reference : 1
    }
}

extension FormulaStudentSettings {
    /// Takes over the map: the plain values become those at the reference
    /// speed and the table only adds the change with speed, so sensitivity
    /// sweeps over CdA, ClA and balance keep working.
    mutating func apply(_ table: FormulaStudentAeroTable) {
        aeroTable = table
        cdA = table.value(at: FormulaStudentAeroTable.referenceSpeed, \.cdA)
        clA = table.value(at: FormulaStudentAeroTable.referenceSpeed, \.clA)
        if table.rows.allSatisfy({ $0.frontBalance != nil }) {
            frontAeroBalance = table.value(at: FormulaStudentAeroTable.referenceSpeed) { $0.frontBalance ?? 0 }
        }
    }

    func cdA(at speed: Double) -> Double { cdA * (aeroTable?.ratio(at: speed, \.cdA) ?? 1) }
    func clA(at speed: Double) -> Double { clA * (aeroTable?.ratio(at: speed, \.clA) ?? 1) }
    func frontAeroBalance(at speed: Double) -> Double {
        guard let table = aeroTable, table.rows.allSatisfy({ $0.frontBalance != nil }) else { return frontAeroBalance }
        let change = table.value(at: speed) { $0.frontBalance ?? 0 } - table.value(at: FormulaStudentAeroTable.referenceSpeed) { $0.frontBalance ?? 0 }
        return min(0.95, max(0.05, frontAeroBalance + change))
    }
}
