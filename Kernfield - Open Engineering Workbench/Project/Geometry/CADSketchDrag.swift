import Foundation

/// Interactive sketch dragging. Every pointer update moves the grabbed geometry
/// from its drag-start state by the pointer offset and solves the relations in
/// the same step, with the grabbed parameters held. Connected geometry therefore
/// follows continuously instead of jumping into place when the mouse is released.
enum CADSketchDrag {
    enum Outcome: Equatable {
        /// The grabbed geometry sits exactly under the pointer; relations hold.
        case followed
        /// The relations restrict the motion; the grabbed geometry moved as far as they allow.
        case constrained
        /// No consistent state exists for this pointer position; the last valid frame stays.
        case rejected
    }

    /// Parameter keys the pointer controls for a grabbed feature.
    static func grabbedKeys(of feature: CADFeature, endpoint: String?) -> [String] {
        switch feature.kind {
        case .sketchLine:
            if let endpoint, endpoint == "1" || endpoint == "2" { return ["x" + endpoint, "y" + endpoint] }
            return ["x1", "y1", "x2", "y2"]
        case .sketchCircle, .sketchRectangle, .sketchArc, .sketchNACA:
            return ["x", "y"]
        case .sketchSpline:
            return (0..<Int(feature.parameters["count"] ?? 0)).flatMap { ["p\($0)x", "p\($0)y"] }
        default:
            return []
        }
    }

    /// - Parameters:
    ///   - originals: grabbed features as they were when the drag started.
    ///   - endpoint: "1"/"2" when a single line endpoint is dragged, nil for whole features.
    ///   - delta: pointer offset since the drag started, in sketch units.
    @discardableResult
    static func update(_ document: inout CADPartDocument, originals: [CADFeature], endpoint: String?, delta: SIMD2<Double>) -> Outcome {
        var moved = document
        var held: [UUID: Set<String>] = [:]
        for original in originals where original.parameters["projectedEdge"] == nil {
            guard let index = moved.features.firstIndex(where: { $0.id == original.id }) else { continue }
            let keys = grabbedKeys(of: original, endpoint: original.kind == .sketchLine ? endpoint : nil)
            for key in keys {
                let offset = key.hasPrefix("x") || key.hasSuffix("x") ? delta.x : delta.y
                moved.features[index].parameters[key] = (original.parameters[key] ?? 0) + offset
            }
            held[original.id] = Set(keys)
        }
        guard !held.isEmpty else { return .rejected }
        guard !moved.relations.isEmpty else {
            document = moved
            return .followed
        }

        var candidate = moved
        if (try? CADConstraintEngine.solve(&candidate, holding: held)) != nil {
            document = candidate
            return holdsGrabbedParameters(candidate, target: moved, held: held) ? .followed : .constrained
        }
        // The held pointer position conflicts with a dimension (for example a
        // fixed length): let the solver move the grabbed geometry as well.
        candidate = moved
        if (try? CADConstraintEngine.solve(&candidate)) != nil {
            document = candidate
            return .constrained
        }
        return .rejected
    }

    private static func holdsGrabbedParameters(_ solved: CADPartDocument, target: CADPartDocument, held: [UUID: Set<String>]) -> Bool {
        for (id, keys) in held {
            guard let a = solved.features.first(where: { $0.id == id }),
                  let b = target.features.first(where: { $0.id == id }) else { continue }
            for key in keys where abs((a.parameters[key] ?? 0) - (b.parameters[key] ?? 0)) > 1e-6 { return false }
        }
        return true
    }
}
