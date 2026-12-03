import Foundation

/// Stable seam between Kernfield's document model and a geometric constraint
/// backend. A future C++ bridge can conform to this protocol without changing
/// persisted sketches or the CAD editor.
protocol CADConstraintSolving {
    var identifier: String { get }
    func solve(_ document: inout CADPartDocument) throws -> CADConstraintSolveReport
    /// Solves while keeping the given feature parameters (for example the
    /// endpoints under the cursor) unchanged. Backends that cannot hold
    /// parameters solve normally.
    func solve(_ document: inout CADPartDocument, holding held: [UUID: Set<String>]) throws -> CADConstraintSolveReport
}

extension CADConstraintSolving {
    func solve(_ document: inout CADPartDocument, holding held: [UUID: Set<String>]) throws -> CADConstraintSolveReport {
        try solve(&document)
    }
}

struct CADConstraintSolveReport: Equatable, Sendable {
    var solverIdentifier: String
    var constrainedEntityCount: Int
    var relationCount: Int
    var remainingDegreesOfFreedom: Int
}

/// The default backend is deterministic, dependency-free and operates on the
/// same geometric relations that are stored in a project file. It is isolated
/// behind `CADConstraintSolving` so a full nonlinear solver can replace it.
struct KernfieldCADConstraintSolver: CADConstraintSolving {
    let identifier = "kernfield.native-directed-v1"

    func solve(_ document: inout CADPartDocument) throws -> CADConstraintSolveReport {
        try CADSketchRelations.solveDirected(&document)
        let constrained = Set(document.relations.flatMap { $0.entityIDs }).count
        return CADConstraintSolveReport(
            solverIdentifier: identifier,
            constrainedEntityCount: constrained,
            relationCount: document.relations.count,
            remainingDegreesOfFreedom: CADConstraintDiagnostics.remainingDegreesOfFreedom(in: document)
        )
    }
}

enum CADConstraintEngine {
    /// Single integration point for a later dynamically-linked PlaneGCS bridge.
    /// Keeping the backend here preserves old project files and makes fallback
    /// explicit when the optional bridge is unavailable.
    static var solver: any CADConstraintSolving = PlaneGCSConstraintSolver()

    static func solve(_ document: inout CADPartDocument) throws -> CADConstraintSolveReport {
        try solver.solve(&document)
    }

    static func solve(_ document: inout CADPartDocument, holding held: [UUID: Set<String>]) throws -> CADConstraintSolveReport {
        try solver.solve(&document, holding: held)
    }
}

enum CADConstraintDiagnostics {
    /// A transparent count for the current 2D primitives. It is intentionally
    /// conservative: a relation may remove fewer freedoms when redundant.
    static func remainingDegreesOfFreedom(in document: CADPartDocument) -> Int {
        let base = document.features.reduce(into: 0) { result, feature in
            switch feature.kind {
            case .sketchLine: result += 4
            case .sketchCircle: result += 3
            case .sketchRectangle: result += 5
            default: break
            }
        }
        let removed = document.relations.reduce(into: 0) { result, relation in
            switch relation.kind {
            case "fix": result += relation.entityIDs.count == 1 ? degreesOfFreedom(of: relation.entityIDs.first, in: document) : 0
            case "coincident", "concentric": result += 2
            case "parallel", "perpendicular", "equal", "collinear", "lineAngle", "rectangleAngle", "length", "rectangleWidth", "rectangleHeight", "positionX", "positionY": result += 1
            case "distance", "angle", "diameter", "radius", "tangent": result += 1
            default: break
            }
        }
        return max(0, base - removed)
    }

    private static func degreesOfFreedom(of id: UUID?, in document: CADPartDocument) -> Int {
        guard let id, let feature = document.features.first(where: { $0.id == id }) else { return 0 }
        switch feature.kind {
        case .sketchLine: return 4
        case .sketchCircle: return 3
        case .sketchRectangle: return 5
        default: return 0
        }
    }
}

struct CADSketchRelationRecord: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: String
    var entityIDs: Set<UUID>
    var value: Double
    var firstPoint: Int? = nil
    var secondPoint: Int? = nil
    /// A fixed relation stores the exact degree-of-freedom state it constrains.
    /// This intentionally uses model parameters rather than screen coordinates.
    var lockedParameters: [String: Double]? = nil
    /// Formula for a driving dimension (refers to the parameter table).
    var expression: String? = nil
}

/// Directed geometric constraints: the earlier feature is the reference.
/// Iteration and a residual check reject inconsistent combinations atomically.
enum CADSketchRelations {
    enum Failure: LocalizedError {
        case selection, degenerate, value, conflict
        var errorDescription: String? {
            switch self {
            case .conflict: return L("Conflicting relations. The change was reverted.")
            case .selection: return L("Select compatible elements: two lines, or two circles for concentric.")
            case .degenerate: return L("A line has zero length.")
            case .value: return L("The dimension must be finite and lengths must be positive.")
            }
        }
    }
    static func nearestEndpoints(selected: Set<UUID>, document: CADPartDocument) -> (Int, Int)? {
        let features = document.features.filter { selected.contains($0.id) }
        guard features.count == 2, features.allSatisfy({ $0.kind == .sketchLine }) else { return nil }
        return [(1,1),(1,2),(2,1),(2,2)].min { lhs, rhs in
            func distance(_ pair: (Int,Int)) -> Double {
                let a = features[0].parameters, b = features[1].parameters
                return hypot((a["x\(pair.0)"] ?? 0)-(b["x\(pair.1)"] ?? 0),(a["y\(pair.0)"] ?? 0)-(b["y\(pair.1)"] ?? 0))
            }
            return distance(lhs) < distance(rhs)
        }
    }
    static func resolvedDimension(selected: Set<UUID>, document: CADPartDocument) -> String {
        let lines = document.features.filter { selected.contains($0.id) }
        guard lines.count == 2 else { return "length" }
        func direction(_ f: CADFeature) -> Double { atan2((f.parameters["y2"] ?? 0)-(f.parameters["y1"] ?? 0), (f.parameters["x2"] ?? 0)-(f.parameters["x1"] ?? 0)) }
        return abs(sin(direction(lines[0])-direction(lines[1]))) < 1e-7 ? "distance" : "angle"
    }

    static func isFixed(_ featureID: UUID, in document: CADPartDocument) -> Bool {
        document.relations.contains { $0.kind == "fix" && $0.entityIDs == [featureID] }
    }
    static func solve(_ document: inout CADPartDocument) throws {
        _ = try CADConstraintEngine.solve(&document)
    }

    fileprivate static func solveDirected(_ document: inout CADPartDocument) throws {
        var candidate = document
        CADSketchProjection.refresh(&candidate)
        let ids = Set(candidate.features.map(\.id))
        candidate.relations.removeAll { !$0.entityIDs.isSubset(of: ids) }
        for _ in 0..<32 {
            for relation in candidate.relations {
                try apply(relation.kind, selected: relation.entityIDs, value: relation.value, firstPoint: relation.firstPoint, secondPoint: relation.secondPoint, lockedParameters: relation.lockedParameters, document: &candidate)
            }
            var satisfied = true
            for relation in candidate.relations {
                var checked = candidate
                try apply(relation.kind, selected: relation.entityIDs, value: relation.value, firstPoint: relation.firstPoint, secondPoint: relation.secondPoint, lockedParameters: relation.lockedParameters, document: &checked)
                for (a,b) in zip(candidate.features,checked.features) {
                    for key in Set(a.parameters.keys).union(b.parameters.keys) {
                        let av = a.parameters[key] ?? 0, bv = b.parameters[key] ?? 0
                        if !bv.isFinite || abs(av-bv) > 1e-7 { satisfied = false }
                    }
                }
            }
            if satisfied { document = candidate; return }
        }
        throw Failure.conflict
    }
    static func apply(_ relation: String, selected: Set<UUID>, value: Double, firstPoint: Int? = nil, secondPoint: Int? = nil, lockedParameters: [String: Double]? = nil, document: inout CADPartDocument) throws {
        let indices = document.features.indices.filter { selected.contains(document.features[$0].id) }
        let singleFeatureRelations: Set<String> = ["dimension", "length", "rectangleWidth", "rectangleHeight", "positionX", "positionY", "rectangleAngle", "lineAngle", "fix", "diameter", "radius"]
        guard let first = indices.first, (indices.count == 2 || (singleFeatureRelations.contains(relation) && indices.count == 1)) else { throw Failure.selection }
        let a = document.features[first]
        let second = indices.last!
        var b = document.features[second]
        guard b.parameters["projectedEdge"] == nil else { throw Failure.selection }
        if indices.count == 1 {
            guard value.isFinite else { throw Failure.value }
            switch relation {
            case "fix":
                guard let lockedParameters else { throw Failure.selection }
                b.parameters = lockedParameters
            case "positionX" where b.kind == .sketchLine && (firstPoint ?? 1) != 1,
                 "positionY" where b.kind == .sketchLine && (firstPoint ?? 1) != 1:
                // Positions of a line's second end need the general solver model.
                throw Failure.selection
            case "positionX":
                if b.kind == .sketchLine {
                    let delta = value - (b.parameters["x1"] ?? 0)
                    b.parameters["x1"] = value
                    b.parameters["x2"] = (b.parameters["x2"] ?? 0) + delta
                } else {
                    b.parameters["x"] = value
                }
            case "positionY":
                if b.kind == .sketchLine {
                    let delta = value - (b.parameters["y1"] ?? 0)
                    b.parameters["y1"] = value
                    b.parameters["y2"] = (b.parameters["y2"] ?? 0) + delta
                } else {
                    b.parameters["y"] = value
                }
            case "diameter", "radius":
                guard b.kind == .sketchCircle else { throw Failure.selection }
                guard value > 0 else { throw Failure.value }
                b.parameters["diameter"] = relation == "diameter" ? value : 2 * value
                document.features[second] = b
                return
            case "rectangleAngle":
                guard b.kind == .sketchRectangle else { throw Failure.selection }
                b.parameters["angle"] = value
            case "lineAngle":
                guard b.kind == .sketchLine else { throw Failure.selection }
                let length = hypot((b.parameters["x2"] ?? 0) - (b.parameters["x1"] ?? 0), (b.parameters["y2"] ?? 0) - (b.parameters["y1"] ?? 0))
                guard length > 1e-9 else { throw Failure.degenerate }
                let radians = value * .pi / 180
                b.parameters["x2"] = (b.parameters["x1"] ?? 0) + length * cos(radians)
                b.parameters["y2"] = (b.parameters["y1"] ?? 0) + length * sin(radians)
            default:
                break
            }
            if ["fix", "positionX", "positionY", "rectangleAngle", "lineAngle"].contains(relation) {
                document.features[second] = b
                return
            }
        }
        if indices.count == 1 && a.kind == .sketchRectangle && ["rectangleWidth", "rectangleHeight"].contains(relation) {
            guard value.isFinite && value > 0 else { throw Failure.value }
            b.parameters[relation == "rectangleWidth" ? "width" : "height"] = value
            document.features[second] = b
            return
        }
        if a.kind == .sketchCircle && b.kind == .sketchCircle && indices.count == 2 {
            switch relation {
            case "concentric": b.parameters["x"] = a.parameters["x"] ?? 0; b.parameters["y"] = a.parameters["y"] ?? 0
            case "equal": b.parameters["diameter"] = a.parameters["diameter"]
            default: throw Failure.selection
            }
            document.features[second] = b; return
        }
        guard a.kind == .sketchLine, b.kind == .sketchLine else { throw Failure.selection }
        func point(_ f: CADFeature, _ n: String) -> SIMD2<Double> { SIMD2(f.parameters["x"+n] ?? 0, f.parameters["y"+n] ?? 0) }
        func length(_ v: SIMD2<Double>) -> Double { hypot(v.x,v.y) }
        let a0 = point(a,"1"), a1 = point(a,"2"), b0 = point(b,"1"), b1 = point(b,"2")
        let al = length(a1-a0), bl = length(b1-b0)
        guard al > 1e-9, bl > 1e-9 else { throw Failure.degenerate }
        let u = (a1-a0)/al, v = (b1-b0)/bl, n = SIMD2(-u.y,u.x)
        var start = b0, end = b1
        switch relation {
        case "parallel": end = start + u * bl * (u.x*v.x+u.y*v.y < 0 ? -1 : 1)
        case "perpendicular": end = start + n * bl * (n.x*v.x+n.y*v.y < 0 ? -1 : 1)
        case "equal": end = start + v * al
        case "collinear":
            let offset = b0-a0
            start = a0 + u * (offset.x*u.x+offset.y*u.y)
            end = start + u * bl * (u.x*v.x+u.y*v.y < 0 ? -1 : 1)
        case "coincident":
            // Midpoints and other shapes' points need the general solver model.
            if (firstPoint ?? 1) > 2 || (secondPoint ?? 1) > 2 { throw Failure.selection }
            if let firstPoint, let secondPoint {
                if secondPoint == 1 { start = firstPoint == 1 ? a0 : a1 }
                else { end = firstPoint == 1 ? a0 : a1 }
            } else {
            let pairs = [(a0,b0,false),(a0,b1,true),(a1,b0,false),(a1,b1,true)]
            let nearest = pairs.min { length($0.0-$0.1) < length($1.0-$1.1) }!
            if nearest.2 { end = nearest.0 } else { start = nearest.0 }
            }
            guard length(end-start) > 1e-9 else { throw Failure.degenerate }
        case "dimension", "length", "distance", "angle":
            guard value.isFinite else { throw Failure.value }
            if indices.count == 1 {
                guard value > 0 else { throw Failure.value }
                end = start + v * value
            } else if relation == "distance" || (relation == "dimension" && abs(u.x*v.y-u.y*v.x) < 1e-7) {
                guard value >= 0 else { throw Failure.value }
                let delta = b0-a0, old = delta.x*n.x+delta.y*n.y
                let shift = n * (value * (old < 0 ? -1 : 1)-old)
                start += shift; end += shift
            } else {
                guard value > 0 && value < 180 else { throw Failure.value }
                // Rotate around the actual intersection of the supporting lines.
                let cross = u.x*v.y-u.y*v.x, delta = b0-a0
                let intersection = abs(cross) < 1e-9 ? b0 : a0 + u * ((delta.x*v.y-delta.y*v.x)/cross)
                let desired = atan2(u.y,u.x) + (cross < 0 ? -1 : 1) * value * .pi/180
                let rotation = desired - atan2(v.y,v.x)
                func rotate(_ p: SIMD2<Double>) -> SIMD2<Double> {
                    let d = p-intersection
                    return intersection + SIMD2(d.x*cos(rotation)-d.y*sin(rotation), d.x*sin(rotation)+d.y*cos(rotation))
                }
                start = rotate(b0); end = rotate(b1)
            }
        default: throw Failure.selection
        }
        b.parameters["x1"] = start.x; b.parameters["y1"] = start.y
        b.parameters["x2"] = end.x; b.parameters["y2"] = end.y
        document.features[second] = b
    }
}
