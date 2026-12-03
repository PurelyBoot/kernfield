import Foundation

@_silgen_name("kernfield_planegcs_solve_lines_held")
private func kernfield_planegcs_solve_lines_held(
    _ coordinates: UnsafeMutablePointer<Double>, _ lineCount: Int32,
    _ kinds: UnsafePointer<Int32>, _ firstLines: UnsafePointer<Int32>, _ secondLines: UnsafePointer<Int32>,
    _ firstPoints: UnsafePointer<Int32>, _ secondPoints: UnsafePointer<Int32>, _ values: UnsafePointer<Double>,
    _ relationCount: Int32, _ heldMask: UnsafePointer<Int32>?, _ degreesOfFreedom: UnsafeMutablePointer<Int32>,
    _ errorBuffer: UnsafeMutablePointer<CChar>, _ errorBufferCapacity: Int32
) -> Int32

/// Numerical PlaneGCS backend. It deliberately accepts only sketches whose
/// persisted feature relations can be translated exactly; unsupported geometry
/// remains with the deterministic native backend until its mapping exists.
struct PlaneGCSConstraintSolver: CADConstraintSolving {
    let identifier = "planegcs.numeric-v1"

    func solve(_ document: inout CADPartDocument) throws -> CADConstraintSolveReport {
        try solve(&document, holding: [:])
    }

    func solve(_ document: inout CADPartDocument, holding held: [UUID: Set<String>]) throws -> CADConstraintSolveReport {
        let lineFeatures = document.features.filter { $0.kind == .sketchLine && $0.isEnabled }
        let supportedKinds: Set<String> = ["parallel", "perpendicular", "equal", "collinear", "coincident", "length", "lineAngle", "positionX", "positionY"]
        let constrainedIDs = Set(document.relations.flatMap(\.entityIDs))
        guard !lineFeatures.isEmpty,
              !document.relations.isEmpty,
              document.relations.allSatisfy({ supportedKinds.contains($0.kind) && $0.entityIDs.isSubset(of: Set(lineFeatures.map(\.id)))
                  && ($0.firstPoint ?? 1) <= 2 && ($0.secondPoint ?? 1) <= 2 }) else {
            return try solveMixed(&document, holding: held)
        }

        try validateRelationSet(document.relations)

        let indexByID = Dictionary(uniqueKeysWithValues: lineFeatures.enumerated().map { ($0.element.id, $0.offset) })
        var coordinates: [Double] = []
        coordinates.reserveCapacity(lineFeatures.count * 4)
        for feature in lineFeatures {
            coordinates.append(feature.parameters["x1"] ?? 0)
            coordinates.append(feature.parameters["y1"] ?? 0)
            coordinates.append(feature.parameters["x2"] ?? 0)
            coordinates.append(feature.parameters["y2"] ?? 0)
        }
        var kinds: [Int32] = []
        var firstLines: [Int32] = []
        var secondLines: [Int32] = []
        var firstPoints: [Int32] = []
        var secondPoints: [Int32] = []
        var values: [Double] = []

        for relation in document.relations {
            let ids = relation.entityIDs.sorted { (indexByID[$0] ?? .max) < (indexByID[$1] ?? .max) }
            guard let firstID = ids.first, let first = indexByID[firstID] else { throw CADSketchRelations.Failure.selection }
            let second = ids.dropFirst().first.flatMap { indexByID[$0] } ?? first
            guard let code = relationCode(relation.kind) else { throw CADSketchRelations.Failure.selection }
            kinds.append(code)
            firstLines.append(Int32(first))
            secondLines.append(Int32(second))
            firstPoints.append(Int32(relation.firstPoint ?? 1))
            secondPoints.append(Int32(relation.secondPoint ?? 1))
            values.append(relation.value)
        }

        let keys = ["x1", "y1", "x2", "y2"]
        let heldMask: [Int32] = lineFeatures.flatMap { feature in
            keys.map { held[feature.id]?.contains($0) == true ? Int32(1) : Int32(0) }
        }
        let dofs = try Self.run(coordinates: &coordinates, kinds: kinds, firstLines: firstLines, secondLines: secondLines,
                                firstPoints: firstPoints, secondPoints: secondPoints, values: values,
                                heldMask: held.isEmpty ? nil : heldMask)
        for (index, feature) in lineFeatures.enumerated() {
            guard let documentIndex = document.features.firstIndex(where: { $0.id == feature.id }) else { continue }
            document.features[documentIndex].parameters["x1"] = coordinates[index * 4]
            document.features[documentIndex].parameters["y1"] = coordinates[index * 4 + 1]
            document.features[documentIndex].parameters["x2"] = coordinates[index * 4 + 2]
            document.features[documentIndex].parameters["y2"] = coordinates[index * 4 + 3]
        }
        return CADConstraintSolveReport(solverIdentifier: identifier, constrainedEntityCount: constrainedIDs.count, relationCount: document.relations.count, remainingDegreesOfFreedom: Int(dofs))
    }

    /// Sketches with rectangles, circles or point relations across shapes. Applied
    /// relations keep the directed native behaviour (the earlier element is the
    /// reference); combinations it cannot express – for example a line end on a
    /// rectangle corner – and every interactive drag use the general PlaneGCS model.
    private func solveMixed(_ document: inout CADPartDocument, holding held: [UUID: Set<String>]) throws -> CADConstraintSolveReport {
        guard !document.relations.isEmpty else { return try KernfieldCADConstraintSolver().solve(&document) }
        if held.isEmpty {
            do {
                var candidate = document
                let report = try KernfieldCADConstraintSolver().solve(&candidate)
                document = candidate
                return report
            } catch CADSketchRelations.Failure.selection {
                return try CADSketchConstraintModel.solve(&document, holding: held, identifier: identifier)
            }
        }
        var candidate = document
        if let report = try? CADSketchConstraintModel.solve(&candidate, holding: held, identifier: identifier) {
            document = candidate
            return report
        }
        return try KernfieldCADConstraintSolver().solve(&document)
    }

    /// Calls the PlaneGCS bridge. Coordinates are four per solver line.
    static func run(coordinates: inout [Double], kinds: [Int32], firstLines: [Int32], secondLines: [Int32],
                    firstPoints: [Int32], secondPoints: [Int32], values: [Double], heldMask: [Int32]?) throws -> Int32 {
        var dofs: Int32 = -1
        var message = Array<CChar>(repeating: 0, count: 512)
        let lineCount = Int32(coordinates.count / 4)
        let relationCount = Int32(kinds.count)
        let mask = heldMask ?? []
        // Empty relation arrays still need valid pointers.
        let safeKinds = kinds.isEmpty ? [0] : kinds, safeFirst = firstLines.isEmpty ? [0] : firstLines
        let safeSecond = secondLines.isEmpty ? [0] : secondLines, safeFirstPoints = firstPoints.isEmpty ? [0] : firstPoints
        let safeSecondPoints = secondPoints.isEmpty ? [0] : secondPoints, safeValues = values.isEmpty ? [0] : values
        let status = coordinates.withUnsafeMutableBufferPointer { coordinates in
            safeKinds.withUnsafeBufferPointer { kinds in
                safeFirst.withUnsafeBufferPointer { firstLines in
                    safeSecond.withUnsafeBufferPointer { secondLines in
                        safeFirstPoints.withUnsafeBufferPointer { firstPoints in
                            safeSecondPoints.withUnsafeBufferPointer { secondPoints in
                                safeValues.withUnsafeBufferPointer { values in
                                    mask.withUnsafeBufferPointer { heldMask in
                                        kernfield_planegcs_solve_lines_held(
                                            coordinates.baseAddress!, lineCount, kinds.baseAddress!, firstLines.baseAddress!, secondLines.baseAddress!,
                                            firstPoints.baseAddress!, secondPoints.baseAddress!, values.baseAddress!, relationCount,
                                            heldMask.isEmpty ? nil : heldMask.baseAddress, &dofs,
                                            &message, Int32(message.count)
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        guard status == 0 else {
            let detail = String(cString: message)
            throw PlaneGCSFailure(message: detail.isEmpty ? L("PlaneGCS could not solve the sketch.") : detail)
        }
        return dofs
    }

    private func relationCode(_ kind: String) -> Int32? {
        switch kind {
        case "parallel": return 1
        case "perpendicular": return 2
        case "equal": return 3
        case "collinear": return 4
        case "coincident": return 5
        case "length": return 6
        case "lineAngle": return 7
        case "positionX": return 8
        case "positionY": return 9
        default: return nil
        }
    }

    private func validateRelationSet(_ relations: [CADSketchRelationRecord]) throws {
        let byPair = Dictionary(grouping: relations.filter { $0.entityIDs.count == 2 }, by: { $0.entityIDs })
        for (_, pairRelations) in byPair {
            let kinds = Set(pairRelations.map(\.kind))
            if kinds.contains("parallel") && kinds.contains("perpendicular") {
                throw CADSketchRelations.Failure.conflict
            }
        }
    }
}

struct PlaneGCSFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}
