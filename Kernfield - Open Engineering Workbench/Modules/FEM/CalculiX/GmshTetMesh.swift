//
//  GmshTetMesh.swift
//  Kernfield - Open Engineering Workbench
//
//  Gmsh script for a geometry-conforming tetrahedral mesh with local sizes.
//

import Foundation
import simd

enum GmshTetMesh {
    static let stepFileName = "geometry.step"
    static let sizeFieldFileName = "size.pos"
    /// Only present while the mesh of the case was made with straight edges.
    static let straightScriptFileName = "mesh-straight.geo"
    /// Gmsh can hang while it rebuilds surfaces from a damaged STL.
    static let timeoutSeconds = 1800
    /// Two coarse curved surfaces do not fit each other closely enough: their
    /// shape error reaches the size of a press-fit interference.
    static let pressFitElementsPerTurn = 36

    struct Input {
        /// Nil meshes `geometry.stl`.
        var stepUnitScale: Double?
        var elementSizeMillimetres: Double
        var elementOrder: FEMElementOrder
        var settings: FEMTetMeshSettings
        /// Parts stay separate solids for contact.
        var keepsBodiesSeparate = false
        /// Sample points per refinement [mm].
        var refinementPoints: [[SIMD3<Double>]] = []
        var usesSizeField = false
        var hasPressFit = false
    }

    static func script(_ input: Input) -> String {
        let h = max(input.elementSizeMillimetres, 0.01)
        var perTurn = max(0, input.settings.elementsPerTurn)
        // Adapted sizes already know the curvature; keep the shape only.
        if input.usesSizeField { perTurn = min(perTurn, 10) }
        if input.hasPressFit { perTurn = max(perTurn, pressFitElementsPerTurn) }
        var lines = ["// Kernfield tetrahedral mesh (generated); lengths in millimetres"]
        if let scale = input.stepUnitScale {
            lines += [
                "SetFactory(\"OpenCASCADE\");",
                "Geometry.OCCImportLabels = 0;",
                "Geometry.OCCScaling = \(number(scale));",
                "Merge \"\(stepFileName)\";",
            ]
            if !input.keepsBodiesSeparate {
                lines += [
                    "v() = Volume{:};",
                    "If (#v() > 1)",
                    "  BooleanUnion{ Volume{v(0)}; Delete; }{ Volume{v({1:#v()-1})}; Delete; }",
                    "EndIf",
                ]
            } else {
                // Touching faces get one common mesh; CalculiXMeshData gives each
                // part its own nodes again. Overlapping parts would fall into
                // extra pieces: load them unchanged.
                lines += [
                    "v() = Volume{:};",
                    "If (#v() > 1)",
                    "  w() = BooleanFragments{ Volume{v()}; Delete; }{};",
                    "  w() = Volume{:};",
                    "  If (#w() != #v())",
                    "    Delete Model;",
                    "    Merge \"\(stepFileName)\";",
                    "  EndIf",
                    "EndIf",
                ]
            }
        } else {
            lines += [
                "Merge \"\(CalculiXCaseBuilder.geometryFileName)\";",
                "ClassifySurfaces{40 * Pi / 180, 1, 1, Pi};",
                "CreateGeometry;",
                "s() = Surface{:};",
                "Surface Loop(1) = {s()};",
                "Volume(1) = {1};",
            ]
        }
        // Only volume elements are saved, so helper points leave no nodes behind.
        lines += [
            "kf() = Volume{:};",
            "Printf(\"KERNFIELD_BODIES %g\", #kf());",
            "For i In {0:#kf()-1}",
            "  Physical Volume(i + 1) = {kf(i)};",
            "EndFor",
            "Mesh.MeshSizeMax = \(number(h));",
            "Mesh.MeshSizeMin = \(number(input.settings.effectiveMinimum(elementSize: h)));",
            "Mesh.MeshSizeFromPoints = 0;",
            "Mesh.MeshSizeFromCurvature = \(perTurn);",
            "Mesh.Algorithm = 6;",
            "Mesh.Algorithm3D = 1;",
            "Mesh.MaxNumThreads2D = 1;",
            "Mesh.ElementOrder = \(input.elementOrder == .second ? 2 : 1);",
            "Mesh.HighOrderOptimize = \(input.elementOrder == .second ? 1 : 0);",
            "Mesh.ScalingFactor = 0.001;",
            "Mesh.MshFileVersion = 2.2;",
        ]
        var fields: [Int] = []
        var point = 1_000_001
        for (refinement, points) in zip(input.settings.refinements, input.refinementPoints) where !points.isEmpty {
            let fine = min(max(refinement.sizeMillimetres, 0.01), h)
            let first = point
            for p in points {
                lines.append("Point(\(point)) = {\(number(p.x)), \(number(p.y)), \(number(p.z))};")
                point += 1
            }
            let spacing = spacing(for: refinement)
            let full = max(fine, spacing)
            let field = fields.count * 2 + 1
            lines += [
                "Field[\(field)] = Distance;",
                "Field[\(field)].PointsList = {\(first):\(point - 1)};",
                "Field[\(field + 1)] = Threshold;",
                "Field[\(field + 1)].InField = \(field);",
                "Field[\(field + 1)].SizeMin = \(number(fine));",
                "Field[\(field + 1)].SizeMax = \(number(h));",
                "Field[\(field + 1)].DistMin = \(number(full));",
                "Field[\(field + 1)].DistMax = \(number(full + max(refinement.transitionMillimetres, 2 * (h - fine), 0.01)));",
            ]
            fields.append(field + 1)
        }
        if input.usesSizeField {
            let field = fields.count * 2 + 1
            lines += ["Merge \"\(sizeFieldFileName)\";", "Field[\(field)] = PostView;", "Field[\(field)].ViewIndex = 0;"]
            fields.append(field)
        }
        if !fields.isEmpty {
            let list = fields.map(String.init).joined(separator: ", ")
            lines += ["Field[1000] = Min;", "Field[1000].FieldsList = {\(list)};", "Background Field = 1000;"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Inverted elements

    /// Gmsh failed because curved second-order elements stayed inside out.
    static func reportsInvertedElements(_ log: String) -> Bool {
        log.contains("Optimization failed (some measures below critical value)")
            || log.contains("Failed to reach critical value")
    }

    /// Same mesh with mid-side nodes halfway along straight element edges.
    static func straightEdged(_ script: String) -> String {
        script + "Mesh.SecondOrderLinear = 1;\nMesh.HighOrderOptimize = 0;\n"
    }

    static func usesStraightEdges(casePath: String) -> Bool {
        !casePath.isEmpty && FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: casePath).appendingPathComponent(straightScriptFileName).path)
    }

    static var straightEdgesNote: String {
        L("Curved elements would have been turned inside out at very small faces. Kernfield meshed again with straight element edges, still 2nd order. Roundings are slightly angular, so check peak stresses there with a finer mesh.")
    }

    // MARK: Refinement samples

    static let maximumSamples = 4000

    /// Distance between samples: the target size, or coarser on large faces.
    static func spacing(for refinement: FEMMeshRefinement) -> Double {
        max(refinement.sizeMillimetres, 0.01, refinement.target == .faces ? (max(refinement.region.area, 0) / 3000).squareRoot() : 0)
    }

    static func samplePoints(_ refinement: FEMMeshRefinement, stlMesh: STLMesh) -> [SIMD3<Double>] {
        let step = spacing(for: refinement)
        var points: [SIMD3<Double>] = []
        var seen = Set<SIMD3<Int>>()
        func add(_ p: SIMD3<Double>) {
            let key = SIMD3(Int((p.x / step * 1.5).rounded()), Int((p.y / step * 1.5).rounded()), Int((p.z / step * 1.5).rounded()))
            if seen.insert(key).inserted { points.append(p) }
        }
        func addSegment(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            let n = max(1, Int((simd_distance(a, b) / step).rounded(.up)))
            for i in 0...n { add(a + (b - a) * (Double(i) / Double(n))) }
        }
        switch refinement.target {
        case .faces:
            for index in refinement.region.triangleIndices where index >= 0 && index < stlMesh.triangleCount {
                let (a, b, c) = corners(stlMesh, index)
                let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
                let n = max(1, min(400, Int((longest / step).rounded(.up))))
                for i in 0...n { for j in 0...(n - i) {
                    add(a + (b - a) * (Double(i) / Double(n)) + (c - a) * (Double(j) / Double(n)))
                } }
            }
        case .outline, .sharedEdges:
            for edge in edges(of: refinement.region, stlMesh: stlMesh, shared: refinement.target == .sharedEdges) { addSegment(edge.0, edge.1) }
        }
        guard points.count > maximumSamples else { return points }
        let stride = Double(points.count) / Double(maximumSamples)
        return (0..<maximumSamples).map { points[Int(Double($0) * stride)] }
    }

    private static func corners(_ mesh: STLMesh, _ triangle: Int) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let v = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: triangle)
        return (SIMD3(v.0.0, v.0.1, v.0.2), SIMD3(v.1.0, v.1.1, v.1.2), SIMD3(v.2.0, v.2.1, v.2.2))
    }

    /// Border edges of the selection, or its inner edges with an angle above 15°.
    static func edges(of region: FEMFaceRegion, stlMesh: STLMesh, shared: Bool) -> [(SIMD3<Double>, SIMD3<Double>)] {
        let box = stlMesh.boundingBox
        let quantum = max(max(box.length, box.width, box.height) * 1e-6, 1e-5)
        struct Edge: Hashable { var a: SIMD3<Int>, b: SIMD3<Int> }
        func key(_ p: SIMD3<Double>) -> SIMD3<Int> {
            SIMD3(Int((p.x / quantum).rounded()), Int((p.y / quantum).rounded()), Int((p.z / quantum).rounded()))
        }
        var found: [Edge: (a: SIMD3<Double>, b: SIMD3<Double>, normals: [SIMD3<Double>])] = [:]
        for index in region.triangleIndices where index >= 0 && index < stlMesh.triangleCount {
            let (a, b, c) = corners(stlMesh, index)
            let cross = simd_cross(b - a, c - a)
            guard simd_length(cross) > 0 else { continue }
            for (p, q) in [(a, b), (b, c), (c, a)] {
                let kp = key(p), kq = key(q)
                guard kp != kq else { continue }
                let ordered = (kp.x, kp.y, kp.z) < (kq.x, kq.y, kq.z)
                let edge = ordered ? Edge(a: kp, b: kq) : Edge(a: kq, b: kp)
                found[edge, default: (p, q, [])].normals.append(simd_normalize(cross))
            }
        }
        let limit = cos(15 * Double.pi / 180)
        return found.values.filter { edge in
            guard shared else { return edge.normals.count == 1 }
            return edge.normals.count == 2 && simd_dot(edge.normals[0], edge.normals[1]) < limit
        }.map { ($0.a, $0.b) }
    }

    // MARK: Adaptive size field

    /// Old mesh as Gmsh view with target sizes [mm] at its corner nodes.
    static func sizeField(mesh: CalculiXMeshData, sizesMillimetres: [Int: Double]) -> String {
        var positions: [Int: String] = [:]
        for n in mesh.nodes where sizesMillimetres[n.id] != nil {
            positions[n.id] = "\(number(n.x * 1000)),\(number(n.y * 1000)),\(number(n.z * 1000))"
        }
        var out = "View \"kernfield size\" {\n"
        for element in mesh.elements {
            let ids = element.nodeIDs.prefix(4)
            let points = ids.compactMap { positions[$0] }
            guard points.count == 4 else { continue }
            let sizes = ids.map { number(sizesMillimetres[$0]!) }
            out += "SS(" + points.joined(separator: ",") + "){" + sizes.joined(separator: ",") + "};\n"
        }
        return out + "};\n"
    }

    private static func number(_ value: Double) -> String { String(format: "%.9g", value) }
}
