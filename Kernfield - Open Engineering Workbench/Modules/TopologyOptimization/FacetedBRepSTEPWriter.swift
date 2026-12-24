import Foundation
import simd

/// Writes a closed triangle mesh as a STEP AP214 solid (MANIFOLD_SOLID_BREP):
/// one planar face per triangle, neighbours share their edges. CAD systems read
/// it as a regular body; a tessellated STEP or FACETED_BREP is not supported by
/// all of them. Separate pieces become separate solids, cavities become voids.
enum FacetedBRepSTEPWriter {
    enum Failure: LocalizedError {
        case emptyMesh
        case openSurface
        var errorDescription: String? {
            switch self {
            case .emptyMesh: L("Cannot write a STEP solid from an empty mesh.")
            case .openSurface: L("The surface has gaps, so no STEP solid can be written. Choose another smoothing or export STL.")
            }
        }
    }

    /// Closed shells of a mesh with shared points and edges.
    struct Topology {
        struct Edge { var from: Int; var to: Int }
        var points: [SIMD3<Double>] = []
        var triangles: [SIMD3<Int>] = []
        var edges: [Edge] = []
        /// Per triangle and side: edge index and whether it runs along the edge.
        var sides: [[(edge: Int, forward: Bool)]] = []
        /// Triangles of each solid: outer shell first, then its cavities.
        var solids: [[[Int]]] = []

        init(mesh: STLMesh) throws {
            let count = mesh.vertices.count / 3
            var known: [SIMD3<Float>: Int] = [:]
            var remap = [Int](repeating: 0, count: count)
            for i in 0..<count {
                // Adding zero turns -0 into 0.
                let p = SIMD3<Float>(mesh.vertices[3 * i] + 0, mesh.vertices[3 * i + 1] + 0, mesh.vertices[3 * i + 2] + 0)
                if let index = known[p] {
                    remap[i] = index
                } else {
                    known[p] = points.count
                    remap[i] = points.count
                    points.append(SIMD3<Double>(p))
                }
            }
            for t in 0..<mesh.triangleCount {
                let a = remap[Int(mesh.indices[3 * t])], b = remap[Int(mesh.indices[3 * t + 1])], c = remap[Int(mesh.indices[3 * t + 2])]
                if a != b, b != c, a != c { triangles.append(SIMD3(a, b, c)) }
            }
            guard !triangles.isEmpty else { throw Failure.emptyMesh }
            try connect()
            try group()
        }

        /// Pairs every side with the opposite side of its neighbour.
        private mutating func connect() throws {
            struct Key: Hashable { var low: Int; var high: Int }
            typealias Side = (triangle: Int, side: Int)
            var users: [Key: (up: [Side], down: [Side])] = [:]
            var order: [Key] = []
            for (t, triangle) in triangles.enumerated() {
                for k in 0..<3 {
                    let a = triangle[k], b = triangle[(k + 1) % 3]
                    let key = Key(low: min(a, b), high: max(a, b))
                    if users[key] == nil { order.append(key) }
                    if a < b { users[key, default: ([], [])].up.append((t, k)) } else { users[key, default: ([], [])].down.append((t, k)) }
                }
            }
            sides = Array(repeating: Array(repeating: (edge: -1, forward: true), count: 3), count: triangles.count)
            for key in order {
                guard let user = users[key], user.up.count == user.down.count else { throw Failure.openSurface }
                var free = user.down
                for up in user.up {
                    // Where bodies touch along an edge, the neighbour is the one across the material.
                    var best = 0
                    if free.count > 1 {
                        var smallest = Double.infinity
                        for (i, down) in free.enumerated() {
                            let angle = materialAngle(key.low, key.high, up, down)
                            if angle < smallest { smallest = angle; best = i }
                        }
                    }
                    let down = free.remove(at: best)
                    sides[up.triangle][up.side] = (edges.count, true)
                    sides[down.triangle][down.side] = (edges.count, false)
                    edges.append(Edge(from: key.low, to: key.high))
                }
            }
        }

        private func materialAngle(_ low: Int, _ high: Int, _ up: (triangle: Int, side: Int), _ down: (triangle: Int, side: Int)) -> Double {
            let axis = simd_normalize(points[high] - points[low])
            func across(_ side: (triangle: Int, side: Int)) -> SIMD3<Double> {
                let v = points[triangles[side.triangle][(side.side + 2) % 3]] - points[low]
                return v - axis * simd_dot(v, axis)
            }
            let u = across(up), v = across(down)
            let angle = -atan2(simd_dot(axis, simd_cross(u, v)), simd_dot(u, v))
            return angle > 1e-9 ? angle : angle + 2 * Double.pi
        }

        private mutating func group() throws {
            var neighbours: [[Int]] = Array(repeating: [], count: edges.count)
            for (t, triangle) in sides.enumerated() { for side in triangle { neighbours[side.edge].append(t) } }
            var visited = [Bool](repeating: false, count: triangles.count)
            var outer: [(shell: [Int], volume: Double)] = [], cavities: [[Int]] = []
            for start in triangles.indices where !visited[start] {
                var shell = [start], next = 0
                visited[start] = true
                while next < shell.count {
                    for side in sides[shell[next]] {
                        for t in neighbours[side.edge] where !visited[t] {
                            visited[t] = true
                            shell.append(t)
                        }
                    }
                    next += 1
                }
                let volume = volume(shell)
                // Folded sheets without content are no bodies.
                if volume > 1e-9 { outer.append((shell, volume)) } else if volume < -1e-9 { cavities.append(shell) }
            }
            guard !outer.isEmpty else { throw Failure.openSurface }
            outer.sort { $0.volume > $1.volume }
            solids = outer.map { [$0.shell] }
            for cavity in cavities {
                let point = points[triangles[cavity[0]].x]
                // The smallest body around the cavity.
                if let host = outer.indices.last(where: { winding(outer[$0].shell, around: point) > 0.5 }) { solids[host].append(cavity) }
            }
        }

        private func volume(_ shell: [Int]) -> Double {
            let origin = points[triangles[shell[0]].x]
            var sum = 0.0
            for t in shell {
                let a = points[triangles[t].x] - origin, b = points[triangles[t].y] - origin, c = points[triangles[t].z] - origin
                sum += simd_dot(a, simd_cross(b, c)) / 6
            }
            return sum
        }

        private func winding(_ shell: [Int], around point: SIMD3<Double>) -> Double {
            var sum = 0.0
            for t in shell {
                let a = points[triangles[t].x] - point, b = points[triangles[t].y] - point, c = points[triangles[t].z] - point
                let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
                let below = la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb
                sum += 2 * atan2(simd_dot(a, simd_cross(b, c)), below)
            }
            return sum / (4 * Double.pi)
        }
    }

    static func write(mesh: STLMesh, to url: URL, name: String = "KernfieldBody") throws {
        let body = try Topology(mesh: mesh)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let label = stepText(name)
        var text = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('Kernfield faceted B-rep'),'2;1');
        FILE_NAME('\(label).step','\(stamp)',(''),(''),'Kernfield','Kernfield','');
        FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
        ENDSEC;
        DATA;

        """
        var last = 0
        func add(_ entity: String) -> Int {
            last += 1
            text += "#\(last)=\(entity);\n"
            return last
        }
        func real(_ value: Double) -> String {
            let number = String(format: "%.12G", value)
            if number.contains(".") { return number }
            guard let e = number.firstIndex(of: "E") else { return number + "." }
            return number[..<e] + "." + number[e...]
        }
        func triple(_ v: SIMD3<Double>) -> String { "('',(\(real(v.x)),\(real(v.y)),\(real(v.z))))" }
        func list(_ ids: [Int]) -> String { ids.map { "#\($0)" }.joined(separator: ",") }

        let pointIDs = body.points.map { add("CARTESIAN_POINT" + triple($0)) }
        let vertexIDs = pointIDs.map { add("VERTEX_POINT('',#\($0))") }
        var edgeIDs: [Int] = []
        edgeIDs.reserveCapacity(body.edges.count)
        for edge in body.edges {
            let direction = add("DIRECTION" + triple(simd_normalize(body.points[edge.to] - body.points[edge.from])))
            let vector = add("VECTOR('',#\(direction),1.)")
            let line = add("LINE('',#\(pointIDs[edge.from]),#\(vector))")
            edgeIDs.append(add("EDGE_CURVE('',#\(vertexIDs[edge.from]),#\(vertexIDs[edge.to]),#\(line),.T.)"))
        }
        func shell(_ triangles: [Int], reversed: Bool = false) -> Int {
            var faces: [Int] = []
            faces.reserveCapacity(triangles.count)
            for t in triangles {
                let triangle = body.triangles[t]
                let corner = reversed ? SIMD3(triangle.x, triangle.z, triangle.y) : triangle
                let a = body.points[corner.x], b = body.points[corner.y], c = body.points[corner.z]
                let along = simd_normalize(b - a)
                var normal = simd_cross(b - a, c - a)
                if simd_length(normal) < 1e-14 {
                    // Three points on a line: any plane through them keeps the shell closed.
                    normal = simd_cross(along, abs(along.x) < 0.7 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))
                }
                let axis = add("DIRECTION" + triple(simd_normalize(normal)))
                let reference = add("DIRECTION" + triple(along))
                let placement = add("AXIS2_PLACEMENT_3D('',#\(pointIDs[corner.x]),#\(axis),#\(reference))")
                let plane = add("PLANE('',#\(placement))")
                let sides = reversed ? Array(body.sides[t].reversed()) : body.sides[t]
                let oriented = sides.map { add("ORIENTED_EDGE('',*,*,#\(edgeIDs[$0.edge]),\($0.forward != reversed ? ".T." : ".F."))") }
                let loop = add("EDGE_LOOP('',(\(list(oriented))))")
                let bound = add("FACE_OUTER_BOUND('',#\(loop),.T.)")
                faces.append(add("ADVANCED_FACE('',(#\(bound)),#\(plane),.T.)"))
            }
            return add("CLOSED_SHELL('',(\(list(faces))))")
        }
        var items: [Int] = []
        for solid in body.solids {
            let outer = shell(solid[0])
            if solid.count == 1 {
                items.append(add("MANIFOLD_SOLID_BREP('\(label)',#\(outer))"))
            } else {
                // As OpenCASCADE writes it: the shell of a cavity faces outwards and is used reversed.
                let voids = solid.dropFirst().map { cavity -> Int in
                    let closed = shell(cavity, reversed: true)
                    return add("ORIENTED_CLOSED_SHELL('',*,#\(closed),.F.)")
                }
                items.append(add("BREP_WITH_VOIDS('\(label)',#\(outer),(\(list(voids))))"))
            }
        }

        let lengthUnit = add("(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))")
        let angleUnit = add("(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.))")
        let solidAngle = add("(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT())")
        let uncertainty = add("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-06),#\(lengthUnit),'distance_accuracy_value','')")
        let context = add("(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#\(uncertainty)))GLOBAL_UNIT_ASSIGNED_CONTEXT((#\(lengthUnit),#\(angleUnit),#\(solidAngle)))REPRESENTATION_CONTEXT('',''))")
        let origin = add("CARTESIAN_POINT('',(0.,0.,0.))")
        let zAxis = add("DIRECTION('',(0.,0.,1.))")
        let xAxis = add("DIRECTION('',(1.,0.,0.))")
        let world = add("AXIS2_PLACEMENT_3D('',#\(origin),#\(zAxis),#\(xAxis))")
        let representation = add("ADVANCED_BREP_SHAPE_REPRESENTATION('\(label)',(\(list([world] + items))),#\(context))")
        let application = add("APPLICATION_CONTEXT('automotive_design')")
        _ = add("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#\(application))")
        let productContext = add("PRODUCT_CONTEXT('',#\(application),'mechanical')")
        let product = add("PRODUCT('\(label)','\(label)','',(#\(productContext)))")
        let formation = add("PRODUCT_DEFINITION_FORMATION('','',#\(product))")
        let definitionContext = add("PRODUCT_DEFINITION_CONTEXT('part definition',#\(application),'design')")
        let definition = add("PRODUCT_DEFINITION('design','',#\(formation),#\(definitionContext))")
        let shape = add("PRODUCT_DEFINITION_SHAPE('','',#\(definition))")
        _ = add("SHAPE_DEFINITION_REPRESENTATION(#\(shape),#\(representation))")
        text += "ENDSEC;\nEND-ISO-10303-21;\n"
        try text.write(to: url, atomically: true, encoding: .ascii)
    }

    /// STEP text is ASCII; quotes are doubled and other characters are escaped.
    static func stepText(_ text: String) -> String {
        var result = ""
        for unit in text.utf16 {
            switch unit {
            case 39: result += "''"
            case 92: result += "\\\\"
            case 32..<127: result += String(UnicodeScalar(UInt8(unit)))
            default: result += "\\X2\\" + String(format: "%04X", Int(unit)) + "\\X0\\"
            }
        }
        return result.replacingOccurrences(of: "\\X0\\\\X2\\", with: "")
    }
}
