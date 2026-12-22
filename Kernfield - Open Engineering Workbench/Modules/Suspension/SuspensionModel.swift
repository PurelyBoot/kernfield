//
//  SuspensionModel.swift
//  Kernfield - Open Engineering Workbench
//
//  Double-wishbone corner: kinematics over wheel travel, wheel loads from
//  driving manoeuvres and the joint forces that act on the upright.
//
//  Coordinates (left wheel): x forward, y left, z up; millimetres, origin on
//  the ground below the middle of the axle. Everything is rigid; the joints
//  carry no moment.
//

import Foundation
import simd

struct SuspensionHardpoints: Codable, Equatable, Sendable {
    var upperFront = SIMD3(120.0, 260, 255)
    var upperRear = SIMD3(-130.0, 265, 250)
    var upperOuter = SIMD3(-8.0, 535, 315)
    var lowerFront = SIMD3(130.0, 200, 125)
    var lowerRear = SIMD3(-140.0, 205, 120)
    var lowerOuter = SIMD3(6.0, 555, 130)
    var tieInner = SIMD3(60.0, 215, 150)
    var tieOuter = SIMD3(65.0, 545, 155)
    var pushrodOuter = SIMD3(0.0, 520, 145)
    var pushrodInner = SIMD3(0.0, 300, 420)
    var wheelCentre = SIMD3(0.0, 600, 228)

    static var titles: [(WritableKeyPath<SuspensionHardpoints, SIMD3<Double>>, String)] {
        [(\.upperFront, L("Upper wishbone, front chassis point")), (\.upperRear, L("Upper wishbone, rear chassis point")),
         (\.upperOuter, L("Upper ball joint")), (\.lowerFront, L("Lower wishbone, front chassis point")),
         (\.lowerRear, L("Lower wishbone, rear chassis point")), (\.lowerOuter, L("Lower ball joint")),
         (\.tieInner, L("Tie rod, chassis side")), (\.tieOuter, L("Tie rod, wheel side")),
         (\.pushrodOuter, L("Pushrod, wishbone side")), (\.pushrodInner, L("Pushrod, rocker side")),
         (\.wheelCentre, L("Wheel centre"))]
    }
}

struct SuspensionLoadCase: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Acceleration in g: forward positive.
    var longitudinal = 0.0
    /// Acceleration in g: to the left positive, so a right-hand bend is negative.
    var lateral = 0.0
    /// Multiplies the wheel load only (kerb, bump).
    var verticalFactor = 1.0
}

/// Vehicle axes expressed in the axes of the FEM part.
enum SuspensionPartAxis: String, Codable, CaseIterable, Identifiable, Sendable {
    case plusX = "+X", minusX = "−X", plusY = "+Y", minusY = "−Y", plusZ = "+Z", minusZ = "−Z"
    var id: String { rawValue }
    var vector: SIMD3<Double> {
        switch self {
        case .plusX: return [1, 0, 0]
        case .minusX: return [-1, 0, 0]
        case .plusY: return [0, 1, 0]
        case .minusY: return [0, -1, 0]
        case .plusZ: return [0, 0, 1]
        case .minusZ: return [0, 0, -1]
        }
    }
}

struct SuspensionSettings: Codable, Equatable, Sendable {
    enum Arm: String, Codable, CaseIterable, Identifiable, Sendable { case lower, upper; var id: String { rawValue } }
    enum Axle: String, Codable, CaseIterable, Identifiable, Sendable { case front, rear; var id: String { rawValue } }
    enum Drive: String, Codable, CaseIterable, Identifiable, Sendable { case front, rear, all; var id: String { rawValue } }

    var points = SuspensionHardpoints()
    var pushrodArm = Arm.lower
    var staticCamberDegrees = -1.5
    var staticToeInDegrees = 0.0
    var tyreRadius = 228.0
    var bumpTravel = 30.0
    var reboundTravel = 30.0

    var axle = Axle.front
    var massKg = 270.0
    var frontMassPercent = 48.0
    var centreOfGravityHeight = 280.0
    var wheelbase = 1_550.0
    var frontTrack = 1_200.0
    var rearTrack = 1_180.0
    var frontRollStiffnessPercent = 50.0
    var frontDownforce = 0.0
    var rearDownforce = 0.0
    var drive = Drive.rear
    /// A half shaft from an inboard motor: the drive torque is not carried by the upright.
    var inboardDrive = true
    /// Outboard brakes: the caliper sits on the upright.
    var outboardBrakes = true

    var loadCases: [SuspensionLoadCase] = [
        .init(name: L("Braking"), longitudinal: -1.6),
        .init(name: L("Right-hand bend (outer wheel)"), lateral: -1.6),
        .init(name: L("Braking into the bend"), longitudinal: -1.1, lateral: -1.1),
        .init(name: L("Acceleration"), longitudinal: 1.0),
        .init(name: L("Kerb"), verticalFactor: 3)
    ]
    var partForward = SuspensionPartAxis.plusX
    var partUp = SuspensionPartAxis.plusZ
}

enum SuspensionError: LocalizedError, Equatable {
    case geometry, singular, axes, missingFaces

    var errorDescription: String? {
        switch self {
        case .geometry: return L("The linkage cannot be assembled at this wheel travel. Check the hardpoints.")
        case .singular: return L("The joints cannot carry the wheel load in this position. Check the hardpoints.")
        case .axes: return L("Forward and up need two different axes of the part.")
        case .missingFaces: return L("Choose a face for the upper joint, the lower joint and the tie rod.")
        }
    }
}

struct SuspensionPose: Equatable, Sendable {
    var points: SuspensionHardpoints
    /// Wheel spin axis, pointing outwards.
    var spinAxis: SIMD3<Double>
    var contact: SIMD3<Double>
    /// Change of the contact-point height against the design position.
    var travel: Double

    var camberDegrees: Double { asin(max(-1, min(1, -spinAxis.z))) * 180 / .pi }
    var toeInDegrees: Double { atan2(spinAxis.x, spinAxis.y) * 180 / .pi }
    var pushrodLength: Double { simd_distance(points.pushrodOuter, points.pushrodInner) }
    var casterDegrees: Double {
        let axis = points.upperOuter - points.lowerOuter
        return atan2(-axis.x, axis.z) * 180 / .pi
    }
    var kingpinDegrees: Double {
        let axis = points.upperOuter - points.lowerOuter
        return atan2(-axis.y, axis.z) * 180 / .pi
    }
}

struct SuspensionKinematics: Equatable, Sendable {
    var poses: [SuspensionPose]
    /// Height of the roll centre in the design position.
    var rollCentreHeight: Double
    /// Pushrod shortening per millimetre of wheel travel at the design position.
    var pushrodRatio: Double
}

struct SuspensionForces: Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Tyre force on the wheel at the contact point.
    var wheel: SIMD3<Double>
    var wheelLifted: Bool
    /// Forces on the upright, vehicle axes.
    var upperJoint: SIMD3<Double>
    var lowerJoint: SIMD3<Double>
    var tieRod: SIMD3<Double>
    /// Positive: tension.
    var tieRodAxial: Double
    /// Positive: compression.
    var pushrodCompression: Double
    /// Axial forces (tension positive) of the legs of the wishbone without pushrod.
    var freeArmFront: Double
    var freeArmRear: Double
}

enum SuspensionSolver {
    static let gravity = 9.80665

    // MARK: Kinematics

    private static func spinAxis(_ s: SuspensionSettings) -> SIMD3<Double> {
        let camber = s.staticCamberDegrees * .pi / 180, toe = s.staticToeInDegrees * .pi / 180
        // Negative camber leans the top inwards, so the outward axis points up.
        return simd_normalize(SIMD3(sin(toe) * cos(camber), cos(toe) * cos(camber), -sin(camber)))
    }

    private static func contact(centre: SIMD3<Double>, axis: SIMD3<Double>, radius: Double) -> SIMD3<Double> {
        let down = SIMD3(0.0, 0, -1)
        return centre + simd_normalize(down - axis * simd_dot(down, axis)) * radius
    }

    static func designPose(_ s: SuspensionSettings) -> SuspensionPose {
        let axis = spinAxis(s)
        return SuspensionPose(points: s.points, spinAxis: axis, contact: contact(centre: s.points.wheelCentre, axis: axis, radius: s.tyreRadius), travel: 0)
    }

    private static func rotate(_ p: SIMD3<Double>, about a: SIMD3<Double>, _ b: SIMD3<Double>, by angle: Double) -> SIMD3<Double> {
        a + simd_quatd(angle: angle, axis: simd_normalize(b - a)).act(p - a)
    }

    /// Root of `f` closest to `start`, by Newton with a numeric slope.
    private static func root(near start: Double, _ f: (Double) -> Double) -> Double? {
        var x = start
        for _ in 0..<40 {
            let value = f(x)
            if abs(value) < 1e-9 { return x }
            let slope = (f(x + 1e-6) - f(x - 1e-6)) / 2e-6
            guard abs(slope) > 1e-6 else { return nil }
            x -= max(-0.1, min(0.1, value / slope))
        }
        return abs(f(x)) < 1e-6 ? x : nil
    }

    /// Moves the lower wishbone from the design position in small steps, so
    /// the linkage stays on the same assembly branch.
    private static func pose(_ s: SuspensionSettings, lowerAngle: Double, upperGuess: inout Double, uprightGuess: inout Double) -> SuspensionPose? {
        let p = s.points
        var moved = p
        moved.lowerOuter = rotate(p.lowerOuter, about: p.lowerFront, p.lowerRear, by: lowerAngle)
        let uprightLength = simd_distance(p.upperOuter, p.lowerOuter)
        let lower = moved.lowerOuter
        guard let upperAngle = root(near: upperGuess, { simd_distance(rotate(p.upperOuter, about: p.upperFront, p.upperRear, by: $0), lower) - uprightLength }) else { return nil }
        upperGuess = upperAngle
        moved.upperOuter = rotate(p.upperOuter, about: p.upperFront, p.upperRear, by: upperAngle)

        // Upright: turn the steering axis onto its new direction, then about it until the tie rod fits.
        let from = simd_normalize(p.upperOuter - p.lowerOuter), to = simd_normalize(moved.upperOuter - lower)
        let tilt = simd_quatd(from: from, to: to)
        let tieLength = simd_distance(p.tieOuter, p.tieInner)
        func turn(_ angle: Double) -> simd_quatd { simd_quatd(angle: angle, axis: to) * tilt }
        guard let steer = root(near: uprightGuess, { simd_distance(lower + turn($0).act(p.tieOuter - p.lowerOuter), p.tieInner) - tieLength }) else { return nil }
        uprightGuess = steer
        let q = turn(steer)
        moved.tieOuter = lower + q.act(p.tieOuter - p.lowerOuter)
        moved.wheelCentre = lower + q.act(p.wheelCentre - p.lowerOuter)
        moved.pushrodOuter = s.pushrodArm == .lower
            ? rotate(p.pushrodOuter, about: p.lowerFront, p.lowerRear, by: lowerAngle)
            : rotate(p.pushrodOuter, about: p.upperFront, p.upperRear, by: upperAngle)
        let axis = q.act(spinAxis(s))
        let touch = contact(centre: moved.wheelCentre, axis: axis, radius: s.tyreRadius)
        return SuspensionPose(points: moved, spinAxis: axis, contact: touch, travel: touch.z - designPose(s).contact.z)
    }

    static func kinematics(_ s: SuspensionSettings) throws -> SuspensionKinematics {
        guard s.tyreRadius > 0, s.bumpTravel >= 0, s.reboundTravel >= 0,
              simd_distance(s.points.lowerFront, s.points.lowerRear) > 1, simd_distance(s.points.upperFront, s.points.upperRear) > 1,
              simd_distance(s.points.upperOuter, s.points.lowerOuter) > 1 else { throw SuspensionError.geometry }
        let design = designPose(s)
        // About a quarter millimetre of travel per step.
        let arm = max(simd_distance(s.points.lowerOuter, (s.points.lowerFront + s.points.lowerRear) / 2), 1)
        let step = 0.25 / arm
        func march(_ direction: Double, to limit: Double) throws -> [SuspensionPose] {
            var result: [SuspensionPose] = []
            var upper = 0.0, steer = 0.0
            for index in 1...20_000 where limit > 0 {
                guard let next = pose(s, lowerAngle: direction * step * Double(index), upperGuess: &upper, uprightGuess: &steer) else { throw SuspensionError.geometry }
                result.append(next)
                if abs(next.travel) >= limit { return result }
            }
            if limit > 0 { throw SuspensionError.geometry }
            return result
        }
        var upper = 0.0, steer = 0.0
        guard let probe = pose(s, lowerAngle: step, upperGuess: &upper, uprightGuess: &steer), abs(probe.travel) > 1e-9 else { throw SuspensionError.geometry }
        let up = probe.travel > 0 ? 1.0 : -1.0
        let bump = try march(up, to: s.bumpTravel), rebound = try march(-up, to: s.reboundTravel)
        upper = 0; steer = 0
        guard let below = pose(s, lowerAngle: -step, upperGuess: &upper, uprightGuess: &steer) else { throw SuspensionError.geometry }
        let dz = probe.travel - below.travel
        // The contact point moves at right angles to the line through the roll centre.
        let slope = (probe.contact.y - below.contact.y) / dz
        return SuspensionKinematics(
            poses: rebound.reversed() + [design] + bump,
            rollCentreHeight: design.contact.z + slope * design.contact.y,
            pushrodRatio: -(probe.pushrodLength - below.pushrodLength) / dz
        )
    }

    // MARK: Loads

    /// Tyre force on the left wheel of the chosen axle. Friction is shared in
    /// proportion to the wheel loads (ideal brake balance, equal grip).
    static func wheelLoad(_ s: SuspensionSettings, _ c: SuspensionLoadCase) -> (force: SIMD3<Double>, lifted: Bool) {
        let weight = s.massKg * gravity
        let frontShare = s.frontMassPercent / 100, rollFront = s.frontRollStiffnessPercent / 100
        let pitch = weight * c.longitudinal * s.centreOfGravityHeight / max(s.wheelbase, 1)
        let roll = weight * c.lateral * s.centreOfGravityHeight
        func load(front: Bool, left: Bool) -> Double {
            let axle = weight * (front ? frontShare : 1 - frontShare) + (front ? s.frontDownforce - pitch : s.rearDownforce + pitch)
            let transfer = roll * (front ? rollFront / max(s.frontTrack, 1) : (1 - rollFront) / max(s.rearTrack, 1))
            return axle / 2 + (left ? -transfer : transfer)
        }
        let raw = load(front: s.axle == .front, left: true)
        let total = weight + s.frontDownforce + s.rearDownforce
        let driven: Double
        if c.longitudinal > 0 {
            let front = load(front: true, left: true) + load(front: true, left: false)
            let rear = load(front: false, left: true) + load(front: false, left: false)
            switch s.drive {
            case .all: driven = total
            case .front: driven = s.axle == .front ? front : .infinity
            case .rear: driven = s.axle == .rear ? rear : .infinity
            }
        } else {
            driven = total
        }
        let vertical = max(raw, 0)
        return (SIMD3(weight * c.longitudinal * vertical / max(driven, 1), weight * c.lateral * vertical / max(total, 1), vertical * c.verticalFactor), raw < 0)
    }

    /// Forces of joints, tie rod and pushrod in the design position. The
    /// wishbones are bodies hinged at the chassis, so the one with the pushrod
    /// passes a force to its ball joint that does not lie in its plane.
    static func forces(_ s: SuspensionSettings, _ c: SuspensionLoadCase) throws -> SuspensionForces {
        let p = s.points, pose = designPose(s)
        let (wheel, lifted) = wheelLoad(s, c)
        let external = wheel
        var moment = simd_cross(pose.contact, external)
        // Brake or drive torque that does not reach the upright: the
        // longitudinal force then acts at the height of the wheel centre.
        let torqueStaysInboard = c.longitudinal > 0 ? s.inboardDrive : !s.outboardBrakes
        if torqueStaysInboard {
            let along = SIMD3(external.x, 0, 0)
            moment += simd_cross(p.wheelCentre - pose.contact, along)
        }
        let tie = simd_normalize(p.tieInner - p.tieOuter)
        let push = simd_normalize(p.pushrodOuter - p.pushrodInner)

        // Unknowns: upper joint (3), lower joint (3), tie rod, pushrod.
        var m = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for axis in 0..<3 {
            m[axis][axis] = 1
            m[axis][3 + axis] = 1
            m[axis][6] = tie[axis]
            m[axis][8] = -external[axis]
            let unit = SIMD3((0..<3).map { $0 == axis ? 1.0 : 0 })
            let upper = simd_cross(p.upperOuter, unit), lower = simd_cross(p.lowerOuter, unit)
            for row in 0..<3 {
                m[3 + row][axis] = upper[row]
                m[3 + row][3 + axis] = lower[row]
            }
        }
        let tieMoment = simd_cross(p.tieOuter, tie)
        for row in 0..<3 {
            m[3 + row][6] = tieMoment[row]
            m[3 + row][8] = -moment[row]
        }
        func hinge(_ row: Int, _ front: SIMD3<Double>, _ rear: SIMD3<Double>, _ joint: SIMD3<Double>, column: Int, carriesPushrod: Bool) {
            let axis = simd_normalize(rear - front)
            // The arm receives the opposite of the force on the upright.
            let arm = simd_cross(axis, joint - front)
            for k in 0..<3 { m[row][column + k] = -arm[k] }
            if carriesPushrod { m[row][7] = simd_dot(axis, simd_cross(p.pushrodOuter - front, push)) }
        }
        hinge(6, p.upperFront, p.upperRear, p.upperOuter, column: 0, carriesPushrod: s.pushrodArm == .upper)
        hinge(7, p.lowerFront, p.lowerRear, p.lowerOuter, column: 3, carriesPushrod: s.pushrodArm == .lower)
        guard let x = solve(m) else { throw SuspensionError.singular }
        let upper = SIMD3(x[0], x[1], x[2]), lower = SIMD3(x[3], x[4], x[5])
        let free = s.pushrodArm == .lower
            ? legs(force: upper, joint: p.upperOuter, front: p.upperFront, rear: p.upperRear)
            : legs(force: lower, joint: p.lowerOuter, front: p.lowerFront, rear: p.lowerRear)
        return SuspensionForces(id: c.id, name: c.name, wheel: wheel, wheelLifted: lifted, upperJoint: upper, lowerJoint: lower,
                                tieRod: tie * x[6], tieRodAxial: x[6], pushrodCompression: x[7], freeArmFront: free.0, freeArmRear: free.1)
    }

    /// Splits a joint force lying in the wishbone plane into its two legs.
    private static func legs(force: SIMD3<Double>, joint: SIMD3<Double>, front: SIMD3<Double>, rear: SIMD3<Double>) -> (Double, Double) {
        let a = simd_normalize(front - joint), b = simd_normalize(rear - joint)
        let ab = simd_dot(a, b), fa = simd_dot(force, a), fb = simd_dot(force, b), det = 1 - ab * ab
        guard det > 1e-9 else { return (.nan, .nan) }
        return ((fa - ab * fb) / det, (fb - ab * fa) / det)
    }

    /// Gaussian elimination with row scaling; nil for a mechanism.
    static func solve(_ augmented: [[Double]]) -> [Double]? {
        var m = augmented
        let n = m.count
        for row in 0..<n {
            let scale = m[row].prefix(n).map(abs).max() ?? 0
            guard scale > 0 else { return nil }
            m[row] = m[row].map { $0 / scale }
        }
        for column in 0..<n {
            guard let pivot = (column..<n).max(by: { abs(m[$0][column]) < abs(m[$1][column]) }), abs(m[pivot][column]) > 1e-10 else { return nil }
            m.swapAt(column, pivot)
            for row in 0..<n where row != column {
                let factor = m[row][column] / m[column][column]
                if factor != 0 { for k in column...n { m[row][k] -= factor * m[column][k] } }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }

    // MARK: FEM

    /// One FEM load case per manoeuvre with the joint forces on the upright.
    /// Supports and weight come from `base`: hold the part at the wheel bearing.
    static func femLoadCases(_ s: SuspensionSettings, base: FEMLoadCase, upper: FEMFaceRegion?, lower: FEMFaceRegion?, tie: FEMFaceRegion?) throws -> [FEMLoadCase] {
        guard let upper, let lower, let tie else { throw SuspensionError.missingFaces }
        let forward = s.partForward.vector, up = s.partUp.vector
        guard abs(simd_dot(forward, up)) < 0.5 else { throw SuspensionError.axes }
        let left = simd_cross(up, forward)
        let axes: [(FEMLoadDirection, FEMLoadDirection)] = [(.plusX, .minusX), (.plusY, .minusY), (.plusZ, .minusZ)]
        return try s.loadCases.map { manoeuvre in
            let result = try forces(s, manoeuvre)
            var loads: [FEMSurfaceLoad] = []
            for (region, title, force) in [(upper, L("Upper ball joint"), result.upperJoint), (lower, L("Lower ball joint"), result.lowerJoint), (tie, L("Tie rod"), result.tieRod)] {
                let part = forward * force.x + left * force.y + up * force.z
                for axis in 0..<3 where abs(part[axis]) > 0.5 {
                    loads.append(FEMSurfaceLoad(name: "\(title) \(["X", "Y", "Z"][axis])", region: region,
                                                direction: part[axis] > 0 ? axes[axis].0 : axes[axis].1, magnitude: abs(part[axis])))
                }
            }
            return FEMLoadCase(name: manoeuvre.name, gravityMagnitude: base.gravityMagnitude, autoFixMinZ: base.autoFixMinZ,
                               surfaceLoads: loads, surfaceMoments: [], surfaceSupports: base.surfaceSupports)
        }
    }
}
