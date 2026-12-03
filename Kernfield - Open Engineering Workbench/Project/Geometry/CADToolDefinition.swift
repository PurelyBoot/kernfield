import Foundation

/// Tool definitions are independent of views and kernel implementation.
/// A draft never enters the evaluated feature history until an executor exists.
enum CADPlannedTool: String, Codable, CaseIterable, Identifiable {
    case fillet, chamfer, revolve, sweep, loft, pocket, shell, boolean, circularPattern
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fillet: return L("Fillet")
        case .chamfer: return L("Chamfer")
        case .revolve: return L("Revolve")
        case .sweep: return L("Sweep along path")
        case .loft: return L("Loft")
        case .pocket: return L("Pocket")
        case .shell: return L("Shell")
        case .boolean: return L("Boolean operation")
        case .circularPattern: return L("Circular pattern")
        }
    }
    var group: String {
        switch self {
        case .revolve, .sweep, .loft: return L("Create")
        case .circularPattern: return L("Pattern")
        default: return L("Modify")
        }
    }
    var roles: [CADReferenceRole] {
        switch self {
        case .fillet, .chamfer: return [.body, .edges]
        case .revolve: return [.profile, .axis]
        case .sweep: return [.profile, .path]
        case .loft: return [.profile, .endProfile]
        case .pocket: return [.body, .profile]
        case .shell: return [.body, .faces]
        case .boolean: return [.body, .toolBody]
        case .circularPattern: return [.body, .axis]
        }
    }
    var defaults: [String: Double] {
        switch self {
        case .fillet: return ["radius":2, "edgeIndex":0]
        case .chamfer: return ["distance":2, "edgeIndex":0]
        case .revolve: return ["angle":360]
        case .loft: return ["offset":20]
        case .pocket: return ["depth":20]
        case .shell: return ["thickness":2, "faceIndex":1]
        case .circularPattern: return ["angle":360,"count":6]
        default: return [:]
        }
    }
}

enum CADReferenceRole: String, Codable, CaseIterable {
    case body, toolBody, edges, faces, profile, endProfile, axis, path
    var title: String {
        switch self {
        case .body: return L("Target body")
        case .toolBody: return L("Tool body")
        case .edges: return L("Edges")
        case .faces: return L("Faces")
        case .profile: return L("Profile")
        case .endProfile: return L("End profile")
        case .axis: return L("Axis")
        case .path: return L("Path")
        }
    }
}
struct CADToolReference: Codable, Equatable {
    var role: CADReferenceRole
    var featureID: UUID
    /// Reserved for stable kernel topology identities; never use mesh triangle indices.
    var topologyID: String?
}
struct CADTopologySelection: Equatable {
    var featureID: UUID
    var topologyID: String
    var title: String
}
enum CADBooleanOperation: String, Codable, CaseIterable { case union, subtract, intersect }
struct CADToolDraft: Codable, Equatable, Identifiable {
    var id = UUID()
    var tool: CADPlannedTool
    var name: String
    var parameters: [String: Double]
    var references: [CADToolReference] = []
    var booleanOperation: CADBooleanOperation = .union
    init(tool: CADPlannedTool) { self.tool = tool; name = tool.title; parameters = tool.defaults }
    var validParameters: Bool {
        parameters.allSatisfy { key,value in
            value.isFinite && (key == "edgeIndex" ? (value >= 0 && value.rounded() == value) : value > 0) && (key != "angle" || value <= 360) && (key != "count" || (value >= 2 && value.rounded() == value))
        }
    }
}

extension CADToolDraft {
    /// Turns a validated tool setup into a persistent feature-history entry.
    /// The evaluator receives concrete, stable references rather than a UI-only
    /// draft, so it can report missing inputs deterministically.
    func makeFeature() -> CADFeature? {
        guard validParameters else { return nil }
        func reference(_ role: CADReferenceRole) -> UUID? {
            references.first(where: { $0.role == role })?.featureID
        }
        let kind: CADFeatureKind
        switch tool {
        case .fillet: kind = .fillet
        case .chamfer: kind = .chamfer
        case .revolve: kind = .revolve
        case .sweep: kind = .sweep
        case .loft: kind = .loft
        case .pocket: kind = .pocket
        case .shell: kind = .shell
        case .boolean: kind = .boolean
        case .circularPattern: kind = .pattern
        }
        var parameters = self.parameters
        if tool == .boolean {
            parameters["operation"] = Double(CADBooleanOperation.allCases.firstIndex(of: booleanOperation) ?? 0)
        }
        if tool == .circularPattern { parameters["circular"] = 1 }
        return CADFeature(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            parameters: parameters,
            supportFeatureID: reference(.axis) ?? reference(.path),
            profileFeatureID: reference(.profile),
            sourceFeatureID: reference(.body),
            secondaryFeatureID: reference(.toolBody) ?? reference(.endProfile) ?? reference(.path) ?? reference(.axis)
        )
    }
}
