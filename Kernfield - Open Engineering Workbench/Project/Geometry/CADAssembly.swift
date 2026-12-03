import Foundation
import simd

/// A component groups bodies of the part document and places them in space.
struct CADComponent: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Features whose bodies belong to the component.
    var featureIDs: [UUID]
    var translation: [Double] = [0, 0, 0]
    var rotationAxis: [Double] = [0, 0, 1]
    var rotationDegrees: Double = 0
    /// A grounded component does not move with joints.
    var isGrounded = false
}

enum CADJointKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case rigid, revolute, slider
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rigid: return L("Rigid")
        case .revolute: return L("Revolute")
        case .slider: return L("Slider")
        }
    }
}

/// A joint places the child component relative to its parent: a revolute
/// joint turns it about the axis by `value` degrees, a slider moves it along
/// the axis by `value`, a rigid joint keeps it fixed to the parent.
struct CADJoint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var kind: CADJointKind
    var parentID: UUID
    var childID: UUID
    var origin: [Double] = [0, 0, 0]
    var axis: [Double] = [0, 0, 1]
    var value: Double = 0
    var minimum: Double?
    var maximum: Double?

    var clampedValue: Double {
        var v = value
        if let minimum { v = max(minimum, v) }
        if let maximum { v = min(maximum, v) }
        return v
    }
}

/// One elementary rigid motion applied to a body.
enum CADPlacementStep: Equatable, Sendable {
    case rotate(axis: SIMD3<Double>, origin: SIMD3<Double>, degrees: Double)
    case translate(SIMD3<Double>)

    func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        switch self {
        case .translate(let t): return p + t
        case .rotate(let axis, let origin, let degrees):
            guard simd_length(axis) > 1e-12, abs(degrees) > 1e-12 else { return p }
            let q = simd_quatd(angle: degrees * .pi / 180, axis: simd_normalize(axis))
            return origin + q.act(p - origin)
        }
    }
}

enum CADAssembly {
    enum Failure: LocalizedError {
        case cycle
        var errorDescription: String? { L("The joints form a loop; every component can have only one parent.") }
    }

    /// Motion steps of every component, own placement first, then the joint
    /// to its parent and the parent's steps.
    static func placements(_ document: CADPartDocument) throws -> [UUID: [CADPlacementStep]] {
        let components = Dictionary(uniqueKeysWithValues: document.components.map { ($0.id, $0) })
        var result: [UUID: [CADPlacementStep]] = [:]
        var visiting: Set<UUID> = []
        func steps(_ id: UUID) throws -> [CADPlacementStep] {
            if let cached = result[id] { return cached }
            guard let component = components[id] else { return [] }
            guard visiting.insert(id).inserted else { throw Failure.cycle }
            var list: [CADPlacementStep] = []
            let axis = SIMD3(component.rotationAxis.count == 3 ? component.rotationAxis : [0, 0, 1])
            if abs(component.rotationDegrees) > 1e-12 { list.append(.rotate(axis: axis, origin: .zero, degrees: component.rotationDegrees)) }
            let t = SIMD3(component.translation.count == 3 ? component.translation : [0, 0, 0])
            if simd_length(t) > 1e-12 { list.append(.translate(t)) }
            if !component.isGrounded, let joint = document.joints.first(where: { $0.childID == id }), components[joint.parentID] != nil {
                let jointAxis = SIMD3(joint.axis.count == 3 ? joint.axis : [0, 0, 1])
                let origin = SIMD3(joint.origin.count == 3 ? joint.origin : [0, 0, 0])
                switch joint.kind {
                case .rigid: break
                case .revolute: list.append(.rotate(axis: jointAxis, origin: origin, degrees: joint.clampedValue))
                case .slider:
                    if simd_length(jointAxis) > 1e-12 { list.append(.translate(simd_normalize(jointAxis) * joint.clampedValue)) }
                }
                list += try steps(joint.parentID)
            }
            visiting.remove(id)
            result[id] = list
            return list
        }
        for component in document.components { _ = try steps(component.id) }
        return result
    }

    /// Motion of each body-producing feature.
    static func featurePlacements(_ document: CADPartDocument) throws -> [UUID: [CADPlacementStep]] {
        let byComponent = try placements(document)
        var result: [UUID: [CADPlacementStep]] = [:]
        for component in document.components {
            let steps = byComponent[component.id] ?? []
            guard !steps.isEmpty else { continue }
            for feature in component.featureIDs { result[feature] = steps }
        }
        return result
    }
}

private extension SIMD3 where Scalar == Double {
    init(_ array: [Double]) { self.init(array[0], array[1], array[2]) }
}

/// Volume shared by two bodies after placement.
struct CADInterference: Equatable, Sendable {
    var firstFeatureID: UUID
    var secondFeatureID: UUID
    var volume: Double
}
