//
//  SmoothSTEPWriter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum SmoothSTEPWriter {
    private typealias V3 = SIMD3<Double>
    struct Failure: Error { var reason: String }

    /// Writes the patches as large B-spline faces and the exact faces with their outlines.
    static func write(_ body: SmoothPatchBody, bores: [SmoothPatchBody.Bore], to url: URL, name: String) throws -> (faces: Int, solids: Int) {
        typealias Key = SmoothPatchBody.EdgeKey
        let quads = body.quads
        var beside: [Key: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { beside[Key(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        /// Nil at the border to an exact face.
        func across(_ i: Int, _ k: Int) -> (quad: Int, side: Int)? {
            let key = Key(quads[i][k], quads[i][(k + 1) % 4]), pair = beside[key]!
            guard pair.count == 2 else { return nil }
            let j = pair[0] == i ? pair[1] : pair[0]
            return (j, (0..<4).first { Key(quads[j][$0], quads[j][($0 + 1) % 4]) == key }!)
        }
        var valence = [Int](repeating: 0, count: body.vertices.count)
        for q in quads { for k in 0..<4 { valence[q[k]] += 1 } }
        // Neighbouring patches continue each other smoothly here.
        func regular(_ v: Int) -> Bool { !body.corner[v] && valence[v] == (body.creases[v].isEmpty ? 4 : 2) }

        // Largest rectangles of patches first. A cell is a quad and the side that lies at v = 0.
        var faceOf = [Int](repeating: -1, count: quads.count), curved = 0
        struct Cell { var quad: Int; var turn: Int }
        func step(_ c: Cell, _ side: Int, _ turn: Int) -> Cell? { across(c.quad, (c.turn + side) % 4).map { Cell(quad: $0.quad, turn: ($0.side + turn) % 4) } }
        func at(_ c: Cell, _ k: Int) -> Int { quads[c.quad][(c.turn + k) % 4] }
        func grow(_ start: Cell, wide: Bool) -> [[Cell]] {
            var rows = [[start]], used: Set<Int> = [start.quad], corners = Set((0..<4).map { at(start, $0) })
            func free(_ c: Cell) -> Bool { faceOf[c.quad] < 0 && !used.contains(c.quad) }
            func addColumn() -> Bool {
                let last = rows.map { $0.last! }, next = last.compactMap { step($0, 1, 1) }
                guard next.count == last.count, next.allSatisfy(free), Set(next.map(\.quad)).count == next.count else { return false }
                for (k, l) in last.enumerated() {
                    guard regular(at(l, 1)), regular(at(l, 2)), at(next[k], 0) == at(l, 1), at(next[k], 3) == at(l, 2) else { return false }
                    if k > 0, at(next[k], 1) != at(next[k - 1], 2) || !regular(at(next[k], 1)) { return false }
                }
                let new = [at(next[0], 1)] + next.map { at($0, 2) }
                guard Set(new).count == new.count, new.allSatisfy({ !corners.contains($0) }) else { return false }
                corners.formUnion(new); used.formUnion(next.map(\.quad))
                for k in rows.indices { rows[k].append(next[k]) }
                return true
            }
            func addRow() -> Bool {
                let last = rows.last!, next = last.compactMap { step($0, 2, 0) }
                guard next.count == last.count, next.allSatisfy(free), Set(next.map(\.quad)).count == next.count else { return false }
                for (k, l) in last.enumerated() {
                    guard regular(at(l, 3)), regular(at(l, 2)), at(next[k], 0) == at(l, 3), at(next[k], 1) == at(l, 2) else { return false }
                    if k > 0, at(next[k], 3) != at(next[k - 1], 2) || !regular(at(next[k], 3)) { return false }
                }
                let new = [at(next[0], 3)] + next.map { at($0, 2) }
                guard Set(new).count == new.count, new.allSatisfy({ !corners.contains($0) }) else { return false }
                corners.formUnion(new); used.formUnion(next.map(\.quad)); rows.append(next)
                return true
            }
            if wide { while addColumn() {}; while addRow() {} } else {
                var a = true, b = true
                while a || b { if a { a = addColumn() }; if b { b = addRow() } }
            }
            return rows
        }
        var grids: [[[Cell]]] = []
        func options(_ i: Int) -> [[Cell]] { (0..<4).flatMap { [grow(Cell(quad: i, turn: $0), wide: true), grow(Cell(quad: i, turn: $0), wide: false)] }.max { $0.count * $0[0].count < $1.count * $1[0].count }! }
        // Lazy greedy: areas only shrink while others are taken.
        var queue = quads.indices.map { (i: $0, area: { $0.count * $0[0].count }(options($0))) }.sorted { ($0.area, $1.i) < ($1.area, $0.i) }
        while let top = queue.popLast() {
            guard faceOf[top.i] < 0 else { continue }
            let g = options(top.i), area = g.count * g[0].count
            if area < top.area, let next = queue.last, next.area > area {
                var low = 0, high = queue.count
                while low < high { let m = (low + high) / 2; if queue[m].area <= area { low = m + 1 } else { high = m } }
                queue.insert((top.i, area), at: low); continue
            }
            for row in g { for c in row { faceOf[c.quad] = curved } }
            grids.append(g); curved += 1
        }

        // Points where an edge has to end.
        var ends = body.corner, borders = [[Int]](repeating: [], count: valence.count)
        for (key, f) in beside where f.count == 1 || faceOf[f[0]] != faceOf[f[1]] { borders[key.a].append(key.b); borders[key.b].append(key.a) }
        for v in borders.indices where !borders[v].isEmpty {
            let b = borders[v]
            if b.count != 2 || !regular(v) { ends[v] = true; continue }
            if body.creases[v].isEmpty, beside[Key(v, b[0])]!.contains(where: { i in (0..<4).contains { quads[i][$0] == b[1] } }) { ends[v] = true }
        }

        var text = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('Kernfield smooth B-rep'),'2;1');
        FILE_NAME('\(FacetedBRepSTEPWriter.stepText(name)).step','\(ISO8601DateFormatter().string(from: Date()))',(''),(''),'Kernfield','Kernfield','');
        FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
        ENDSEC;
        DATA;

        """
        let label = FacetedBRepSTEPWriter.stepText(name)
        var last = 0
        func add(_ entity: String) -> Int { last += 1; text += "#\(last)=\(entity);\n"; return last }
        func real(_ value: Double) -> String {
            let number = String(format: "%.12G", abs(value) < 1e-12 ? 0 : value)
            if number.contains(".") { return number }
            guard let e = number.firstIndex(of: "E") else { return number + "." }
            return number[..<e] + "." + number[e...]
        }
        func triple(_ v: V3) -> String { "('',(\(real(v.x)),\(real(v.y)),\(real(v.z))))" }
        func list(_ ids: [Int]) -> String { ids.map { "#\($0)" }.joined(separator: ",") }
        func point(_ p: V3) -> Int { add("CARTESIAN_POINT" + triple(p)) }
        func direction(_ p: V3) -> Int { add("DIRECTION" + triple(simd_normalize(p))) }
        func knots(_ n: Int) -> String { "(\((0...n).map { $0 == 0 || $0 == n ? "4" : "2" }.joined(separator: ","))),(" }
        func values(_ n: Int) -> String { (0...n).map { "\($0)." }.joined(separator: ",") }

        // Control points of the line between two neighbouring points.
        var limit = body.vertices, sides: [Key: [V3]] = [:]
        for (i, q) in quads.enumerated() {
            let b = body.patches[i]
            for (k, s) in [[0, 1, 2, 3], [3, 7, 11, 15], [15, 14, 13, 12], [12, 8, 4, 0]].enumerated() {
                let c = s.map { b[$0] }, x = q[k], y = q[(k + 1) % 4]
                limit[x] = c[0]; sides[Key(x, y)] = x < y ? c : c.reversed()
            }
        }
        func side(_ x: Int, _ y: Int) -> [V3] {
            guard let c = sides[Key(x, y)] else { return [limit[x], (2 * limit[x] + limit[y]) / 3, (limit[x] + 2 * limit[y]) / 3, limit[y]] }
            return x < y ? c : c.reversed()
        }
        /// Middle of the round part a line between two exact faces follows, if any.
        func arc(_ c: SmoothPatchBody.Chain) -> (center: V3, axis: V3, radius: Double)? {
            let pair = [body.surfaces[c.surface], body.surfaces[c.other]]
            guard let round = pair.first(where: \.isRound), let flat = pair.first(where: { !$0.isRound }), abs(simd_dot(round.normal, flat.normal)) > 0.999 else { return nil }
            let p = limit[c.nodes[0]], q = limit[c.nodes[1]], m = round.center + round.normal * simd_dot(p - round.center, round.normal), axis = simd_cross(p - m, q - m)
            return simd_length(axis) > 1e-9 ? (m, simd_normalize(axis), round.radius) : nil
        }
        var vertexID: [Int: Int] = [:]
        func vertex(_ v: Int) -> Int { if let id = vertexID[v] { return id }; let p = point(limit[v]); let id = add("VERTEX_POINT('',#\(p))"); vertexID[v] = id; return id }
        var curveID: [[Int]: Int] = [:]
        func oriented(_ path: [Int], _ curve: () -> Int) -> Int {
            if let id = curveID[path] { return add("ORIENTED_EDGE('',*,*,#\(id),.T.)") }
            if let id = curveID[path.reversed()] { return add("ORIENTED_EDGE('',*,*,#\(id),.F.)") }
            let from = vertex(path.first!), to = vertex(path.last!), shape = curve()
            let id = add("EDGE_CURVE('',#\(from),#\(to),#\(shape),.T.)")
            curveID[path] = id
            return add("ORIENTED_EDGE('',*,*,#\(id),.T.)")
        }
        /// Exact line of a preserved face, in the direction of the path; nil if it has no simple shape.
        func exactLine(_ path: [Int]) -> Int? {
            guard let shell = body.shell, let piece = body.rim[Key(path[0], path[1])] else { return nil }
            return shellCurve(shell.edges[piece.edge], from: limit[path.first!], to: limit[path.last!], forward: (path[0] < path[1]) == (piece.a < piece.b))
        }
        func shellCurve(_ e: PreservedShell.Edge, from: V3, to: V3, forward: Bool) -> Int? {
            switch e.curve {
            case .line: return add("LINE('',#\(point(from)),#\(add("VECTOR('',#\(direction(to - from)),1.)")))")
            case let .circle(center, axis, radius, _, _):
                let place = add("AXIS2_PLACEMENT_3D('',#\(point(center)),#\(direction(forward ? axis : -axis)),#\(direction(from - center)))")
                return add("CIRCLE('',#\(place),\(real(radius)))")
            case .free: return nil
            }
        }
        var kinks = 0
        func spline(_ path: [Int]) -> Int {
            oriented(path) {
                if let exact = exactLine(path) { return exact }
                var ids: [Int] = []
                for k in 1..<max(1, path.count - 1) where simd_distance(limit[path[k]], (side(path[k - 1], path[k])[2] + side(path[k], path[k + 1])[1]) / 2) > 1e-7 { kinks += 1 }
                for k in 1..<path.count { let b = side(path[k - 1], path[k]); if k == 1 { ids.append(point(b[0])) }; ids += [point(b[1]), point(b[2])]; if k == path.count - 1 { ids.append(point(b[3])) } }
                return add("B_SPLINE_CURVE_WITH_KNOTS('',3,(\(list(ids))),.UNSPECIFIED.,.F.,.F.,\(knots(path.count - 1))\(values(path.count - 1))),.UNSPECIFIED.)")
            }
        }
        /// Edges along a closed line, split where they have to end.
        func split(_ loop: [Int]) -> [Int] {
            let start = loop.firstIndex { ends[$0] } ?? 0
            let turned = Array(loop[start...] + loop[..<start]) + [loop[start]]
            var result: [Int] = [], path = [turned[0]]
            for v in turned.dropFirst() { path.append(v); if ends[v] || path.count == turned.count { result.append(spline(path)); path = [v] } }
            return result
        }

        // Lines around and between the preserved faces.
        func shellPiece(_ c: SmoothPatchBody.Chain, _ forward: Bool) -> Int {
            let nodes = forward ? c.nodes : c.nodes.reversed(), shell = body.shell!, e = shell.edges[c.edge]
            return oriented(nodes) {
                if let exact = shellCurve(e, from: limit[nodes[0]], to: limit[nodes[1]], forward: (c.from < c.to) == forward) { return exact }
                return freeCurve(c.edge, forward ? c.from : c.to, forward ? c.to : c.from)
            }
        }
        func freeCurve(_ e: Int, _ from: Double, _ to: Double) -> Int {
            let n = 24; var ids: [Int] = []
            for k in 0..<n { let b = body.shell!.bezier(e, from + (to - from) * Double(k) / Double(n), from + (to - from) * Double(k + 1) / Double(n)); if k == 0 { ids.append(point(b[0])) }; ids += [point(b[1]), point(b[2])]; if k == n - 1 { ids.append(point(b[3])) } }
            return add("B_SPLINE_CURVE_WITH_KNOTS('',3,(\(list(ids))),.UNSPECIFIED.,.F.,.F.,\(knots(n))\(values(n))),.UNSPECIFIED.)")
        }
        var chainsOn: [Int: [Int]] = [:], innerEdge: [Int: Int] = [:]
        for (i, c) in body.chains.enumerated() where c.edge >= 0 { chainsOn[c.edge, default: []].append(i) }
        for (e, list) in chainsOn { chainsOn[e] = list.sorted { body.chains[$0].from + body.chains[$0].to < body.chains[$1].from + body.chains[$1].to } }
        let firstShellVertex = limit.count
        if let shell = body.shell { limit += shell.vertices }
        func shellVertex(_ v: Int) -> Int { body.rimCorners[v] ?? firstShellVertex + v }
        /// The pieces of a line of the preserved faces in the given direction.
        func shellEdge(_ e: Int, _ forward: Bool) -> [Int] {
            let shell = body.shell!, edge = shell.edges[e]
            guard let list = chainsOn[e] else {
                if innerEdge[e] == nil {
                    let from = vertex(shellVertex(edge.from)), to = vertex(shellVertex(edge.to))
                    let curve = shellCurve(edge, from: shell.vertices[edge.from], to: shell.vertices[edge.to], forward: true) ?? freeCurve(e, 0, 1)
                    innerEdge[e] = add("EDGE_CURVE('',#\(from),#\(to),#\(curve),.T.)")
                }
                return [add("ORIENTED_EDGE('',*,*,#\(innerEdge[e]!),\(forward ? ".T." : ".F."))")]
            }
            var result: [Int] = []
            for i in forward ? list : list.reversed() {
                let c = body.chains[i], same = (c.from < c.to) == forward
                guard c.other < 0 else { result.append(shellPiece(c, same)); continue }
                let nodes = same ? c.nodes : c.nodes.reversed()
                var path = [nodes[0]]
                for v in nodes.dropFirst() { path.append(v); if ends[v] { result.append(spline(path)); path = [v] } }
            }
            return result
        }

        // Exact faces.
        struct Outline { var edges: [Int]; var line: [V3] }
        func outline(_ loop: [(chain: Int, forward: Bool)]) -> Outline {
            var result = Outline(edges: [], line: [])
            let isWhole = loop.count == 1 && body.chains[loop[0].chain].isClosed
            for part in loop {
                let c = body.chains[part.chain], nodes = part.forward ? c.nodes : c.nodes.reversed()
                if c.other >= 0 {
                    if c.edge >= 0, let shell = body.shell {
                        for k in 0..<12 { let t = Double(part.forward ? k : 12 - k) / 12; result.line.append(shell.position(c.edge, c.from + (c.to - c.from) * t).point) }
                        result.edges.append(shellPiece(c, part.forward)); continue
                    }
                    if let a = arc(c) {
                        let p = limit[nodes[0]], q = limit[nodes[1]], angle = acos(max(-1, min(1, simd_dot(p - a.center, q - a.center) / a.radius / a.radius)))
                        let x = simd_normalize(p - a.center), y = simd_cross(part.forward ? a.axis : -a.axis, x)
                        for k in 0..<12 { let t = angle * Double(k) / 12; result.line.append(a.center + (x * cos(t) + y * sin(t)) * a.radius) }
                    } else { result.line.append(limit[nodes[0]]) }
                    result.edges.append(oriented(nodes) {
                        let p = limit[nodes[0]], q = limit[nodes[1]]
                        if let a = arc(c) {
                            let place = add("AXIS2_PLACEMENT_3D('',#\(point(a.center)),#\(direction(part.forward ? a.axis : -a.axis)),#\(direction(p - a.center)))")
                            return add("CIRCLE('',#\(place),\(real(a.radius)))")
                        }
                        return add("LINE('',#\(point(p)),#\(add("VECTOR('',#\(direction(q - p)),1.)")))")
                    })
                    continue
                }
                for k in 1..<nodes.count { let b = side(nodes[k - 1], nodes[k]); for t in 0..<4 { let x = Double(t) / 4, y = 1 - x, w0 = y * y * y, w1 = 3 * y * y * x, w2 = 3 * y * x * x, w3 = x * x * x; result.line.append(b[0] * w0 + b[1] * w1 + b[2] * w2 + b[3] * w3) } }
                if isWhole { result.edges += split(Array(nodes.dropLast())) } else {
                    var path = [nodes[0]]
                    for v in nodes.dropFirst() { path.append(v); if ends[v] { result.edges.append(spline(path)); path = [v] } }
                }
            }
            return result
        }
        let outlines = body.faces.map { $0.loops.map(outline) }

        var rims: [Int: [Int]] = [:]     // finished hole bounds of exact faces
        var extra: [(face: Int, beside: Int)] = []
        func inside(_ p: V3, _ f: Int, radius: Double) -> Bool {
            let (a, b) = PlateRepair.frame(body.surfaces[body.faces[f].surface].normal)
            var crossings = 0, clear = Double.infinity
            for loop in outlines[f] { for k in loop.line.indices {
                let s = loop.line[k] - p, e = loop.line[(k + 1) % loop.line.count] - p
                let u = SIMD2(simd_dot(s, a), simd_dot(s, b)), v = SIMD2(simd_dot(e, a), simd_dot(e, b)), d = v - u
                if (u.y > 0) != (v.y > 0), u.x - u.y * d.x / d.y > 0 { crossings += 1 }
                clear = min(clear, simd_length(u + d * min(1, max(0, -simd_dot(u, d) / max(simd_length_squared(d), 1e-30)))))
            } }
            return crossings % 2 == 1 && clear > radius + 0.05
        }
        for bore in bores {
            let top = bore.center + bore.axis * (bore.high - simd_dot(bore.center, bore.axis)), bottom = bore.center + bore.axis * (bore.low - simd_dot(bore.center, bore.axis))
            func face(_ p: V3, _ n: V3) -> Int? { body.faces.indices.first { let s = body.surfaces[body.faces[$0].surface]; return !s.isRound && simd_dot(s.normal, n) > 1 - 1e-6 && abs(simd_dot(s.normal, p) - s.offset) < 1e-3 && inside(p, $0, radius: bore.radius) } }
            guard let ft = face(top, bore.axis), let fb = face(bottom, -bore.axis) else { throw Failure(reason: "bore without flat ends at \(bore.center)") }
            let x = PlateRepair.frame(bore.axis).0
            func ring(_ c: V3) -> (vertex: Int, edge: Int) {
                let v = add("VERTEX_POINT('',#\(point(c + x * bore.radius)))")
                let place = add("AXIS2_PLACEMENT_3D('',#\(point(c)),#\(direction(bore.axis)),#\(direction(x)))")
                let circle = add("CIRCLE('',#\(place),\(real(bore.radius)))")
                return (v, add("EDGE_CURVE('',#\(v),#\(v),#\(circle),.T.)"))
            }
            let t = ring(top), b = ring(bottom)
            let seamLine = add("LINE('',#\(point(top + x * bore.radius)),#\(add("VECTOR('',#\(direction(-bore.axis)),1.)")))")
            let seam = add("EDGE_CURVE('',#\(t.vertex),#\(b.vertex),#\(seamLine),.T.)")
            func use(_ e: Int, _ f: Bool) -> Int { add("ORIENTED_EDGE('',*,*,#\(e),\(f ? ".T." : ".F."))") }
            let path = add("EDGE_LOOP('',(\(list([use(t.edge, true), use(seam, true), use(b.edge, false), use(seam, false)]))))")
            let place = add("AXIS2_PLACEMENT_3D('',#\(point(bottom)),#\(direction(bore.axis)),#\(direction(x)))")
            let cylinder = add("CYLINDRICAL_SURFACE('',#\(place),\(real(bore.radius)))")
            extra.append((add("ADVANCED_FACE('',(#\(add("FACE_BOUND('',#\(path),.T.)"))),#\(cylinder),.F.)"), ft))
            rims[ft, default: []].append(add("FACE_BOUND('',#\(add("EDGE_LOOP('',(#\(use(t.edge, false))))")),.T.)"))
            rims[fb, default: []].append(add("FACE_BOUND('',#\(add("EDGE_LOOP('',(#\(use(b.edge, true))))")),.T.)"))
        }

        var faceID: [Int] = []
        for g in grids {
            // Around the rectangle, counterclockwise.
            let rows = g.count, columns = g[0].count
            var loop = g[0].map { at($0, 0) }
            loop += g.map { at($0.last!, 1) }
            loop += g.last!.reversed().map { at($0, 2) }
            loop += g.reversed().map { at($0[0], 3) }
            let bound = add("FACE_OUTER_BOUND('',#\(add("EDGE_LOOP('',(\(list(split(loop)))))")),.T.)")
            var net = [[V3]](repeating: [V3](repeating: .zero, count: 3 * rows + 1), count: 3 * columns + 1)   // [u][v]
            for (y, row) in g.enumerated() { for (xx, c) in row.enumerated() {
                let b = body.patches[c.quad]
                for v in 0..<4 { for u in 0..<4 {
                    let (s, t) = [(u, v), (3 - v, u), (3 - u, 3 - v), (v, 3 - u)][c.turn]
                    net[3 * xx + u][3 * y + v] = b[4 * t + s]
                } }
            } }
            // The points between the patches are left out; they must lie halfway, or the face would leave its edges.
            for u in 0...(3 * columns) { for v in 0...(3 * rows) {
                if u % 3 == 0, u > 0, u < 3 * columns, simd_distance(net[u][v], (net[u - 1][v] + net[u + 1][v]) / 2) > 1e-7 { throw Failure(reason: "kink inside a face") }
                if v % 3 == 0, v > 0, v < 3 * rows, simd_distance(net[u][v], (net[u][v - 1] + net[u][v + 1]) / 2) > 1e-7 { throw Failure(reason: "kink inside a face") }
            } }
            func keep(_ n: Int) -> [Int] { (0...n).filter { $0 == 0 || $0 == n || $0 % 3 != 0 } }
            let ids = keep(3 * columns).map { u in "(" + list(keep(3 * rows).map { point(net[u][$0]) }) + ")" }.joined(separator: ",")
            let ku = knots(columns), kv = knots(rows)
            let surface = add("B_SPLINE_SURFACE_WITH_KNOTS('',3,3,(\(ids)),.UNSPECIFIED.,.F.,.F.,.F.,\(ku.dropLast(1))\(kv.dropLast(1))(\(values(columns))),(\(values(rows))),.UNSPECIFIED.)")
            faceID.append(add("ADVANCED_FACE('',(#\(bound)),#\(surface),.T.)"))
        }
        for (f, face) in body.faces.enumerated() {
            let exact = body.surfaces[face.surface]
            func area(_ line: [V3]) -> Double {
                var sum = V3.zero; for k in line.indices { sum += simd_cross(line[k] - line[0], line[(k + 1) % line.count] - line[0]) }
                return exact.isRound ? simd_length(sum) : simd_dot(sum, exact.normal)
            }
            let areas = outlines[f].map { area($0.line) }
            guard let outer = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[outer] > 0, exact.isRound ? areas.count == 1 : areas.filter({ $0 > 0 }).count == 1 else { throw Failure(reason: "exact face \(f) without a clear outer line") }
            let bounds = areas.indices.sorted { $0 == outer && $1 != outer }.map { add("\($0 == outer ? "FACE_OUTER_BOUND" : "FACE_BOUND")('',#\(add("EDGE_LOOP('',(\(list(outlines[f][$0].edges))))")),.T.)") }
            let base = exact.isRound ? exact.center : outlines[f][outer].line[0]
            let place = add("AXIS2_PLACEMENT_3D('',#\(point(base)),#\(direction(exact.normal)),#\(direction(PlateRepair.frame(exact.normal).0)))")
            let surface = exact.isRound ? add("CYLINDRICAL_SURFACE('',#\(place),\(real(exact.radius)))") : add("PLANE('',#\(place))")
            faceID.append(add("ADVANCED_FACE('',(\(list(bounds + (rims[f] ?? [])))),#\(surface),.T.)"))
        }

        let firstShellFace = faceID.count
        if let shell = body.shell {
            for f in shell.faces {
                var loops = f.loops.map { $0.flatMap { shellEdge($0.edge, $0.forward) } }
                if let seam = f.seam {
                    let a = shellVertex(seam.from), b = shellVertex(seam.to)
                    let line = add("LINE('',#\(point(limit[a])),#\(add("VECTOR('',#\(direction(limit[b] - limit[a])),1.)")))")
                    let id = add("EDGE_CURVE('',#\(vertex(a)),#\(vertex(b)),#\(line),.T.)")
                    loops = [loops[0] + [add("ORIENTED_EDGE('',*,*,#\(id),.T.)")] + loops[1] + [add("ORIENTED_EDGE('',*,*,#\(id),.F.)")]]
                }
                let bounds = loops.enumerated().map { add("\($0 == 0 ? "FACE_OUTER_BOUND" : "FACE_BOUND")('',#\(add("EDGE_LOOP('',(\(list($1))))")),.T.)") }
                let s = f.surface, axis = s.slope < 0 ? -s.axis : s.axis
                let place = add("AXIS2_PLACEMENT_3D('',#\(point(s.center)),#\(direction(axis)),#\(direction(PreservedShell.frame(axis).0)))")
                let surface = s.isPlane ? add("PLANE('',#\(place))") : s.slope == 0 ? add("CYLINDRICAL_SURFACE('',#\(place),\(real(s.radius)))")
                    : add("CONICAL_SURFACE('',#\(place),\(real(s.radius)),\(real(atan(abs(s.slope)))))")
                faceID.append(add("ADVANCED_FACE('',(\(list(bounds))),#\(surface),\(s.isHole ? ".F." : ".T."))"))
            }
        }

        guard kinks == 0 else { throw Failure(reason: "\(kinks) kinks in edges") }

        // Shells: faces that share a line belong together.
        var group = Array(faceID.indices)
        func root(_ f: Int) -> Int { var r = f; while group[r] != r { r = group[r] }; group[f] = r; return r }
        for f in beside.values where f.count == 2 { group[root(faceOf[f[0]])] = root(faceOf[f[1]]) }
        var onChain: [Int: Int] = [:]
        for (f, face) in body.faces.enumerated() { for loop in face.loops { for part in loop { if let g = onChain[part.chain] { group[root(g)] = root(curved + f) } else { onChain[part.chain] = curved + f } } } }
        if let shell = body.shell {
            var firstOf: [Int: Int] = [:]
            for (k, f) in shell.faces.enumerated() { if let g = firstOf[f.part] { group[root(firstShellFace + k)] = root(g) } else { firstOf[f.part] = firstShellFace + k } }
            for (c, chain) in body.chains.enumerated() where chain.edge >= 0 {
                let mine = firstShellFace + shell.edges[chain.edge].left
                if let g = onChain[c] { group[root(g)] = root(mine) } else { onChain[c] = mine }
            }
        }
        for (c, chain) in body.chains.enumerated() where chain.other < 0 { group[root(faceOf[beside[Key(chain.nodes[0], chain.nodes[1])]![0]])] = root(onChain[c]!) }
        let items = Dictionary(grouping: faceID.indices, by: root).sorted { $0.key < $1.key }.map { shell -> Int in
            let ids = shell.value.map { faceID[$0] } + extra.filter { root(curved + $0.beside) == shell.key }.map(\.face)
            return add("MANIFOLD_SOLID_BREP('\(label)',#\(add("CLOSED_SHELL('',(\(list(ids))))")))")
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
        return (faceID.count + extra.count, items.count)
    }
}

/// STEP export of an organic part: large curved faces, exact flat faces and
/// cylindrical bores. Preserved faces of the original part are taken over as they are. If no clean smooth body is found, the part is written
/// with flat facets instead.
enum SmoothSolidExport {
    struct Summary: Sendable, Equatable {
        var faces: Int
        var isSmooth: Bool
        var bores = 0
        /// Faces taken over exactly from the original part.
        var preservedFaces = 0
        /// Distance between export and proposal [mm]: average and 99 % value.
        var meanDeviation = 0.0, deviation99 = 0.0

        var text: String {
            isSmooth && preservedFaces > 0
                ? String(format: L("%d faces taken over exactly from the original part, %d curved and flat faces, average deviation %.2f mm"), preservedFaces, faces - preservedFaces, meanDeviation)
                : isSmooth
                ? String(format: L("%d curved and flat faces, %d exact bores, average deviation %.2f mm"), faces, bores, meanDeviation)
                : L("written with flat facets because no clean smooth body was found")
        }
    }

    @discardableResult
    static func write(mesh: STLMesh, to url: URL, name: String, preserved: PreservedShell? = nil) throws -> Summary {
        let raw = try FacetedBRepSTEPWriter.Topology(mesh: mesh)
        if let preserved, let summary = smooth(raw, to: url, name: name, shell: preserved) { return summary }
        if let summary = smooth(raw, to: url, name: name) { return summary }
        try FacetedBRepSTEPWriter.write(mesh: mesh, to: url, name: name)
        return Summary(faces: 0, isSmooth: false)
    }

    private static func smooth(_ raw: FacetedBRepSTEPWriter.Topology, to url: URL, name: String, shell: PreservedShell? = nil) -> Summary? {
        let points = raw.points, triangles = raw.triangles
        var low = points[0], high = points[0], area = 0.0
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        for t in triangles { area += simd_length(simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x])) / 2 }
        let size = high - low, longest = max(size.x, size.y, size.z)
        guard min(size.x, size.y, size.z) > 1e-3 * longest, area > 0 else { return nil }
        let edge = (2.3 * area / Double(triangles.count)).squareRoot()
        let patch = min(longest / 10, max(2.6 * edge, (area / 6000).squareRoot(), longest / 60))
        var flat = CADReadySurface.flat(points: points, triangles: triangles, sides: raw.sides)
        flat.faceOf = withoutIslands(flat.faceOf, points, triangles, sides: raw.sides, smallest: 12 * patch * patch)
        let shellOf = shell.map { partOf(points, triangles, shell: $0, edge: edge) } ?? []
        let free = shell == nil ? flat.faceOf : flat.faceOf.indices.map { shellOf[$0] >= 0 ? -1 : flat.faceOf[$0] }
        let bores = SmoothPatchBody.bores(points: points, triangles: triangles, planes: flat.planes, faceOf: free)
        let exact = shell == nil ? PlateRepair(points: points, triangles: triangles, planes: flat.planes, faceOf: flat.faceOf, bores: bores)
            : PlateRepair(points: points, triangles: triangles, planes: flat.planes, faceOf: free, shellOf: shellOf, parts: shell!.borders.count)
        var onShell = [Bool](repeating: false, count: points.count)
        if let shell {
            let locator = TriangleLocator(shell.points, shell.triangles, cell: 1.5 * edge)
            for (v, p) in points.enumerated() { onShell[v] = locator.nearest(p, within: 0.5 * edge).distance < 0.5 * edge }
        }
        let original = TriangleLocator(exact.points, triangles, cell: patch / 2)
        let calm = SmoothPatchBody.calm(points: exact.points, triangles: triangles, faceOf: exact.faceOf, surfaces: exact.surfaces, passes: 6)
        let target = TriangleLocator(calm, triangles, cell: patch / 2)
        // Several sizes at a time; the first in the list that gives a clean body is taken.
        // The later ones close pores that are too narrow for smooth faces.
        let tries: [[(factor: Double, closing: Int)]] = [[(1, 0), (0.88, 0), (1.15, 0)], [(1, 1), (0.85, 1), (1.15, 1)]]
        for group in tries {
            let results = Attempts(count: group.count)
            DispatchQueue.concurrentPerform(iterations: group.count) { k in
                let size = group[k].factor * patch
                var body = SmoothPatchBody(points: calm, triangles: triangles, surfaces: exact.surfaces, faceOf: exact.faceOf, outlines: exact.outlines, bores: bores, cell: size / 2.7, closing: group[k].closing, locator: target, shell: shell)
                if body.failure.isEmpty { body.layOut(size: size, locator: target) }
                guard body.failure.isEmpty else { return }
                let quality = body.quality(original, bores: bores, exactPoints: onShell)
                guard quality.folds == 0, quality.crossings == 0, quality.flatCorners == 0, quality.p99 < 0.2 * size, quality.missed < 1.5 * size else { return }
                results.set(k, body, quality)
            }
            for case let (body, quality)? in results.all {
                do {
                    let written = try SmoothSTEPWriter.write(body, bores: bores, to: url, name: name)
                    guard written.solids == raw.solids.count || raw.solids.isEmpty else { continue }
                    return Summary(faces: written.faces, isSmooth: true, bores: bores.count, preservedFaces: shell?.faces.count ?? 0, meanDeviation: quality.mean, deviation99: quality.p99)
                } catch { continue }
            }
        }
        return nil
    }

    /// A small flat spot that runs into its surroundings without an edge is part of
    /// the curved surface; as a face of its own it would only disturb it.
    private static func withoutIslands(_ faceOf: [Int], _ points: [SIMD3<Double>], _ triangles: [SIMD3<Int>], sides: [[(edge: Int, forward: Bool)]], smallest: Double) -> [Int] {
        let areas = triangles.map { simd_cross(points[$0.y] - points[$0.x], points[$0.z] - points[$0.x]) }
        var users: [Int: [Int]] = [:]
        for (t, side) in sides.enumerated() { for s in side { users[s.edge, default: []].append(t) } }
        var area: [Int: Double] = [:], border: [Int: (smooth: Double, all: Double)] = [:]
        for (t, f) in faceOf.enumerated() where f >= 0 {
            area[f, default: 0] += simd_length(areas[t]) / 2
            for k in 0..<3 { for n in users[sides[t][k].edge]! where faceOf[n] != f {
                let l = simd_distance(points[triangles[t][k]], points[triangles[t][(k + 1) % 3]])
                border[f, default: (0, 0)].all += l
                if simd_dot(areas[t], areas[n]) > 0.9 * simd_length(areas[t]) * simd_length(areas[n]) { border[f]!.smooth += l }
            } }
        }
        return faceOf.map { f in f >= 0 && area[f]! < smallest && (border[f].map { $0.smooth > 0.6 * $0.all } ?? false) ? -1 : f }
    }

    /// Connected part of the preserved faces each triangle lies on, or -1.
    private static func partOf(_ points: [SIMD3<Double>], _ triangles: [SIMD3<Int>], shell: PreservedShell, edge: Double) -> [Int] {
        let locator = TriangleLocator(shell.points, shell.triangles, cell: 1.5 * edge)
        var result = [Int](repeating: -1, count: triangles.count)
        for (i, t) in triangles.enumerated() {
            let a = points[t.x], b = points[t.y], c = points[t.z], n = simd_cross(b - a, c - a), l = simd_length(n)
            guard l > 1e-12 else { continue }
            let near = locator.nearest((a + b + c) / 3, facing: n / l, within: 0.4 * edge)
            guard near.triangle >= 0, near.distance < 0.4 * edge, simd_dot(locator.normals[near.triangle], n / l) > 0.7 else { continue }
            result[i] = shell.faces[shell.triangleFace[near.triangle]].part
        }
        return result
    }

    /// Results of attempts that run at the same time.
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(SmoothPatchBody, SmoothPatchBody.Quality)?]
        init(count: Int) { list = Array(repeating: nil, count: count) }
        func set(_ k: Int, _ body: SmoothPatchBody, _ quality: SmoothPatchBody.Quality) { lock.lock(); list[k] = (body, quality); lock.unlock() }
        var all: [(SmoothPatchBody, SmoothPatchBody.Quality)?] { lock.lock(); defer { lock.unlock() }; return list }
    }
}
