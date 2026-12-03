import Foundation
import simd

/// Addressable points of sketch geometry, used by relations, snapping and
/// auto-constraints. Indices: line 1/2 = ends, 3 = midpoint; rectangle 1…4 =
/// corners in winding order, 5 = centre; circle 1 = centre.
enum CADSketchPoints {
    struct Point: Equatable {
        var featureID: UUID
        var index: Int
        var position: SIMD2<Double>
    }

    static func points(of feature: CADFeature) -> [Point] {
        let p = feature.parameters
        switch feature.kind {
        case .sketchLine:
            let a = SIMD2(p["x1"] ?? 0, p["y1"] ?? 0), b = SIMD2(p["x2"] ?? 0, p["y2"] ?? 0)
            return [Point(featureID: feature.id, index: 1, position: a), Point(featureID: feature.id, index: 2, position: b),
                    Point(featureID: feature.id, index: 3, position: (a + b) / 2)]
        case .sketchRectangle:
            let corners = (0..<4).map { CADSketchRectangleGeometry.edge($0, of: feature).0 }
            return corners.enumerated().map { Point(featureID: feature.id, index: $0.offset + 1, position: $0.element) }
                + [Point(featureID: feature.id, index: 5, position: SIMD2(p["x"] ?? 0, p["y"] ?? 0))]
        case .sketchCircle:
            return [Point(featureID: feature.id, index: 1, position: SIMD2(p["x"] ?? 0, p["y"] ?? 0))]
        case .sketchArc:
            return [Point(featureID: feature.id, index: 1, position: CADSketchArc.start(feature)),
                    Point(featureID: feature.id, index: 2, position: CADSketchArc.end(feature)),
                    Point(featureID: feature.id, index: 3, position: CADSketchArc.center(feature))]
        case .sketchSpline:
            let points = CADSketchSpline.points(feature)
            guard let first = points.first, let last = points.last else { return [] }
            return CADSketchSpline.isClosed(feature) ? [Point(featureID: feature.id, index: 1, position: first)]
                : [Point(featureID: feature.id, index: 1, position: first), Point(featureID: feature.id, index: 2, position: last)]
        case .sketchNACA:
            let outline = CADNACAProfile.outline(of: feature)
            guard !outline.isEmpty else { return [] }
            let leading = min(outline.count - 1, CADNACAProfile.leadingEdgeIndex(feature))
            return [Point(featureID: feature.id, index: 1, position: outline[leading]), Point(featureID: feature.id, index: 2, position: outline[0])]
        default:
            return []
        }
    }

    static func point(_ index: Int, of feature: CADFeature) -> SIMD2<Double>? {
        points(of: feature).first { $0.index == index }?.position
    }

    /// Closest point pair of two features (first refers to the earlier feature in the document).
    static func nearestPair(_ first: CADFeature, _ second: CADFeature) -> (Int, Int)? {
        var best: (Int, Int, Double)?
        for a in points(of: first) {
            for b in points(of: second) where !(a.index == 3 && b.index == 3) {
                let d = simd_distance(a.position, b.position)
                if d < (best?.2 ?? .infinity) { best = (a.index, b.index, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    static func title(_ index: Int, kind: CADFeatureKind) -> String {
        switch (kind, index) {
        case (.sketchLine, 3), (.sketchRectangle, 5), (.sketchCircle, 1), (.sketchArc, 3): return L("centre")
        case (.sketchNACA, 1): return L("leading edge")
        case (.sketchNACA, 2): return L("trailing edge")
        case (.sketchRectangle, _): return L("corner")
        default: return L("end point")
        }
    }
}

/// General PlaneGCS model of a sketch: rectangles become four perpendicular,
/// connected lines plus a centre point, circles a centre–radius line. Every
/// relation the editor stores – also between different shapes – maps to
/// PlaneGCS constraints, so dragging and point relations work across shapes.
enum CADSketchConstraintModel {
    private enum Mapping {
        case line(Int)
        case rectangle(edges: [Int], center: Int, diagonal: Int)
        case circle(Int)
        /// Centre→start and centre→end lines of equal length.
        case arc(start: Int, end: Int)
        /// Spline or NACA outline: a held chord between its end points.
        case fixedCurve(Int)
    }

    private struct Relation {
        var kind: Int32, a: Int, b: Int, pa: Int32 = 1, pb: Int32 = 1, value: Double = 0
    }

    private enum PointRef {
        case point(line: Int, end: Int32)
        case midpoint(line: Int)
    }

    static func solve(_ document: inout CADPartDocument, holding held: [UUID: Set<String>], identifier: String) throws -> CADConstraintSolveReport {
        let ids = Set(document.features.map(\.id))
        let relations = document.relations.filter { $0.entityIDs.isSubset(of: ids) }
        var features = document.features
        // A fixed element keeps its locked parameters and is held by the solver.
        var fixed: Set<UUID> = []
        for relation in relations where relation.kind == "fix" {
            guard let id = relation.entityIDs.first, let index = features.firstIndex(where: { $0.id == id }) else { continue }
            if let locked = relation.lockedParameters { features[index].parameters = locked }
            fixed.insert(id)
        }
        let involved = Set(relations.flatMap(\.entityIDs))
        let sketch = features.filter { $0.isEnabled && involved.contains($0.id) && $0.kind.isSketch }

        var coordinates: [Double] = []
        var heldFlags: [Bool] = []
        var mapping: [UUID: Mapping] = [:]
        var shapeRelations: [Relation] = []
        func addLine(_ a: SIMD2<Double>, _ b: SIMD2<Double>, hold: Bool) -> Int {
            coordinates += [a.x, a.y, b.x, b.y]
            heldFlags += Array(repeating: hold, count: 4)
            return coordinates.count / 4 - 1
        }
        for feature in sketch {
            let isFixed = fixed.contains(feature.id) || feature.parameters["projectedEdge"] != nil
            let grabbed = held[feature.id] ?? []
            let p = feature.parameters
            switch feature.kind {
            case .sketchLine:
                let line = addLine(SIMD2(p["x1"] ?? 0, p["y1"] ?? 0), SIMD2(p["x2"] ?? 0, p["y2"] ?? 0), hold: isFixed)
                for (offset, key) in ["x1", "y1", "x2", "y2"].enumerated() where grabbed.contains(key) { heldFlags[line * 4 + offset] = true }
                mapping[feature.id] = .line(line)
            case .sketchRectangle:
                // Dragging a rectangle moves it rigidly: all corners are held.
                let hold = isFixed || !grabbed.isEmpty
                let corners = (0..<4).map { CADSketchRectangleGeometry.edge($0, of: feature).0 }
                let edges = (0..<4).map { addLine(corners[$0], corners[($0 + 1) % 4], hold: hold) }
                let diagonal = addLine(corners[0], corners[2], hold: hold)
                let center = SIMD2(p["x"] ?? 0, p["y"] ?? 0)
                let centerLine = addLine(center, center + SIMD2(1, 0), hold: hold)
                heldFlags[centerLine * 4 + 2] = true
                heldFlags[centerLine * 4 + 3] = true
                for k in 0..<4 { shapeRelations.append(Relation(kind: 5, a: edges[k], b: edges[(k + 1) % 4], pa: 2, pb: 1)) }
                for k in 0..<3 { shapeRelations.append(Relation(kind: 2, a: edges[k], b: edges[k + 1])) }
                shapeRelations.append(Relation(kind: 5, a: diagonal, b: edges[0], pa: 1, pb: 1))
                shapeRelations.append(Relation(kind: 5, a: diagonal, b: edges[2], pa: 2, pb: 1))
                shapeRelations.append(Relation(kind: 10, a: centerLine, b: diagonal, pa: 1))
                mapping[feature.id] = .rectangle(edges: edges, center: centerLine, diagonal: diagonal)
            case .sketchCircle:
                let center = SIMD2(p["x"] ?? 0, p["y"] ?? 0)
                let line = addLine(center, center + SIMD2((p["diameter"] ?? 0) / 2, 0), hold: isFixed)
                if !grabbed.isEmpty { heldFlags[line * 4] = true; heldFlags[line * 4 + 1] = true }
                mapping[feature.id] = .circle(line)
            case .sketchArc:
                let center = CADSketchArc.center(feature)
                let hold = isFixed || !grabbed.isEmpty
                let start = addLine(center, CADSketchArc.start(feature), hold: hold)
                let end = addLine(center, CADSketchArc.end(feature), hold: hold)
                shapeRelations.append(Relation(kind: 5, a: start, b: end, pa: 1, pb: 1))
                shapeRelations.append(Relation(kind: 15, a: start, b: end))
                mapping[feature.id] = .arc(start: start, end: end)
            case .sketchSpline, .sketchNACA:
                // Curves are not deformed by the solver; other geometry can attach to their end points.
                let points = CADSketchPoints.points(of: feature)
                guard let first = points.first?.position else { break }
                let last = points.count > 1 ? points[1].position : first + SIMD2(1, 0)
                mapping[feature.id] = .fixedCurve(addLine(first, last, hold: true))
            default:
                break
            }
        }
        guard !coordinates.isEmpty else { return CADConstraintSolveReport(solverIdentifier: identifier, constrainedEntityCount: 0, relationCount: 0, remainingDegreesOfFreedom: 0) }

        func pointRef(_ feature: UUID, _ index: Int) throws -> PointRef {
            switch mapping[feature] {
            case .line(let line)?:
                if index == 3 { return .midpoint(line: line) }
                return .point(line: line, end: index == 2 ? 2 : 1)
            case .rectangle(let edges, let center, _)?:
                if index == 5 { return .point(line: center, end: 1) }
                guard (1...4).contains(index) else { throw CADSketchRelations.Failure.selection }
                return .point(line: edges[index - 1], end: 1)
            case .circle(let line)?:
                return .point(line: line, end: 1)
            case .arc(let start, let end)?:
                switch index {
                case 1: return .point(line: start, end: 2)
                case 2: return .point(line: end, end: 2)
                default: return .point(line: start, end: 1)
                }
            case .fixedCurve(let line)?:
                return .point(line: line, end: index == 2 ? 2 : 1)
            case nil:
                throw CADSketchRelations.Failure.selection
            }
        }
        func coincident(_ p: PointRef, _ q: PointRef) throws -> Relation {
            switch (p, q) {
            case (.point(let a, let ea), .point(let b, let eb)): return Relation(kind: 5, a: a, b: b, pa: ea, pb: eb)
            case (.point(let a, let ea), .midpoint(let b)), (.midpoint(let b), .point(let a, let ea)): return Relation(kind: 10, a: a, b: b, pa: ea)
            case (.midpoint, .midpoint): throw CADSketchRelations.Failure.selection
            }
        }
        func onlyLine(_ id: UUID) throws -> Int {
            guard case .line(let line)? = mapping[id] else { throw CADSketchRelations.Failure.selection }
            return line
        }

        var mapped = shapeRelations
        for relation in relations {
            let ordered = sketch.filter { relation.entityIDs.contains($0.id) }.map(\.id)
            guard let first = ordered.first else { continue }
            let second = ordered.count > 1 ? ordered[1] : first
            switch relation.kind {
            case "fix":
                continue
            case "parallel", "perpendicular", "collinear":
                let code: Int32 = relation.kind == "parallel" ? 1 : relation.kind == "perpendicular" ? 2 : 4
                mapped.append(Relation(kind: code, a: try onlyLine(first), b: try onlyLine(second)))
            case "equal":
                switch (mapping[first], mapping[second]) {
                case (.line(let a)?, .line(let b)?), (.circle(let a)?, .circle(let b)?): mapped.append(Relation(kind: 3, a: a, b: b))
                default: throw CADSketchRelations.Failure.selection
                }
            case "concentric":
                guard case .circle(let a)? = mapping[first], case .circle(let b)? = mapping[second] else { throw CADSketchRelations.Failure.selection }
                mapped.append(Relation(kind: 5, a: a, b: b))
            case "coincident":
                guard let a = features.first(where: { $0.id == first }), let b = features.first(where: { $0.id == second }) else { continue }
                let pair = relation.firstPoint.flatMap { fp in relation.secondPoint.map { (fp, $0) } } ?? CADSketchPoints.nearestPair(a, b)
                guard let pair else { throw CADSketchRelations.Failure.selection }
                mapped.append(try coincident(try pointRef(first, pair.0), try pointRef(second, pair.1)))
            case "length":
                mapped.append(Relation(kind: 6, a: try onlyLine(first), b: try onlyLine(first), value: relation.value))
            case "lineAngle":
                mapped.append(Relation(kind: 7, a: try onlyLine(first), b: try onlyLine(first), value: relation.value))
            case "rectangleWidth", "rectangleHeight", "rectangleAngle":
                guard case .rectangle(let edges, _, _)? = mapping[first] else { throw CADSketchRelations.Failure.selection }
                let edge = relation.kind == "rectangleHeight" ? edges[1] : edges[0]
                mapped.append(Relation(kind: relation.kind == "rectangleAngle" ? 7 : 6, a: edge, b: edge, value: relation.value))
            case "positionX", "positionY":
                let code: Int32 = relation.kind == "positionX" ? 8 : 9
                switch mapping[first] {
                case .line(let line)?: mapped.append(Relation(kind: code, a: line, b: line, value: relation.value))
                case .rectangle(_, let center, _)?, .circle(let center)?, .arc(let center, _)?: mapped.append(Relation(kind: code, a: center, b: center, value: relation.value))
                case .fixedCurve?, nil: continue
                }
            case "diameter", "radius":
                let line: Int
                switch mapping[first] {
                case .circle(let l)?: line = l
                case .arc(let l, _)?: line = l
                default: throw CADSketchRelations.Failure.selection
                }
                guard relation.value > 0 else { throw CADSketchRelations.Failure.value }
                mapped.append(Relation(kind: 6, a: line, b: line, value: relation.kind == "diameter" ? relation.value / 2 : relation.value))
            case "tangent":
                // Arcs behave like their circle (centre→start line carries the radius).
                func round(_ map: Mapping?) -> Int? {
                    switch map {
                    case .circle(let l)?: return l
                    case .arc(let l, _)?: return l
                    default: return nil
                    }
                }
                func straight(_ map: Mapping?) -> Int? { if case .line(let l)? = map { return l }; return nil }
                if let l = straight(mapping[first]), let c = round(mapping[second]) { mapped.append(Relation(kind: 13, a: l, b: c)) }
                else if let c = round(mapping[first]), let l = straight(mapping[second]) { mapped.append(Relation(kind: 13, a: l, b: c)) }
                else if let a = round(mapping[first]), let b = round(mapping[second]) { mapped.append(Relation(kind: 14, a: a, b: b)) }
                else { throw CADSketchRelations.Failure.selection }
            case "distance":
                mapped.append(Relation(kind: 11, a: try onlyLine(first), b: try onlyLine(second), pb: 1, value: relation.value))
            case "angle":
                let a = try onlyLine(first), b = try onlyLine(second)
                // Keep the current turning sense so the solver does not mirror the line.
                let u = SIMD2(coordinates[a * 4 + 2] - coordinates[a * 4], coordinates[a * 4 + 3] - coordinates[a * 4 + 1])
                let v = SIMD2(coordinates[b * 4 + 2] - coordinates[b * 4], coordinates[b * 4 + 3] - coordinates[b * 4 + 1])
                let sign: Double = u.x * v.y - u.y * v.x < 0 ? -1 : 1
                mapped.append(Relation(kind: 12, a: a, b: b, value: sign * relation.value))
            default:
                throw CADSketchRelations.Failure.selection
            }
        }

        let dofs = try PlaneGCSConstraintSolver.run(
            coordinates: &coordinates,
            kinds: mapped.map(\.kind), firstLines: mapped.map { Int32($0.a) }, secondLines: mapped.map { Int32($0.b) },
            firstPoints: mapped.map(\.pa), secondPoints: mapped.map(\.pb), values: mapped.map(\.value),
            heldMask: heldFlags.map { $0 ? 1 : 0 }
        )

        func point(_ line: Int, _ end: Int) -> SIMD2<Double> { SIMD2(coordinates[line * 4 + (end - 1) * 2], coordinates[line * 4 + (end - 1) * 2 + 1]) }
        for (id, map) in mapping {
            guard let index = document.features.firstIndex(where: { $0.id == id }) else { continue }
            switch map {
            case .line(let line):
                let a = point(line, 1), b = point(line, 2)
                document.features[index].parameters["x1"] = a.x; document.features[index].parameters["y1"] = a.y
                document.features[index].parameters["x2"] = b.x; document.features[index].parameters["y2"] = b.y
            case .rectangle(let edges, _, _):
                let corners = edges.map { point($0, 1) }
                let center = corners.reduce(.zero, +) / 4
                let width = simd_distance(corners[0], corners[1]), height = simd_distance(corners[1], corners[2])
                guard width > 1e-9, height > 1e-9 else { throw CADSketchRelations.Failure.degenerate }
                let along = corners[1] - corners[0]
                document.features[index].parameters["x"] = center.x
                document.features[index].parameters["y"] = center.y
                document.features[index].parameters["width"] = width
                document.features[index].parameters["height"] = height
                document.features[index].parameters["angle"] = atan2(along.y, along.x) * 180 / .pi
            case .circle(let line):
                let center = point(line, 1)
                document.features[index].parameters["x"] = center.x
                document.features[index].parameters["y"] = center.y
                document.features[index].parameters["diameter"] = 2 * simd_distance(center, point(line, 2))
            case .arc(let startLine, let endLine):
                let center = point(startLine, 1), start = point(startLine, 2), end = point(endLine, 2)
                let a0 = atan2(start.y - center.y, start.x - center.x) * 180 / .pi
                var a1 = atan2(end.y - center.y, end.x - center.x) * 180 / .pi
                while a1 <= a0 { a1 += 360 }
                while a1 - a0 > 360 { a1 -= 360 }
                document.features[index].parameters["x"] = center.x
                document.features[index].parameters["y"] = center.y
                document.features[index].parameters["r"] = simd_distance(center, start)
                document.features[index].parameters["a0"] = a0
                document.features[index].parameters["a1"] = a1
            case .fixedCurve:
                break
            }
        }
        document.relations = document.relations.filter { $0.entityIDs.isSubset(of: ids) }
        return CADConstraintSolveReport(solverIdentifier: identifier + ".general", constrainedEntityCount: involved.count,
                                        relationCount: relations.count, remainingDegreesOfFreedom: Int(max(0, dofs)))
    }
}
