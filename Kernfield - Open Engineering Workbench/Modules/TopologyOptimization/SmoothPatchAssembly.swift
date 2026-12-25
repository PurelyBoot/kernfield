//
//  SmoothPatchAssembly.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

extension SmoothPatchBody {
    /// Common line of two faces; `other` is -1 for the curved surface.
    struct Chain { var surface: Int; var other: Int; var raster: [Int]; var isClosed: Bool; var nodes: [Int] = []
        /// Exact line of a preserved face with the shares where the chain starts and ends.
        var edge = -1, from = 0.0, to = 0.0
    }
    /// An exact face with its outlines, the material on the left.
    struct Face { var surface: Int; var loops: [[(chain: Int, forward: Bool)]] }

    /// Replaces the raster of the curved parts by a layout that follows the shape,
    /// and that of the exact faces by their outlines.
    mutating func layOut(size: Double, locator: TriangleLocator) {
        var beside: [EdgeKey: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { beside[EdgeKey(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        let isEnd = creases.indices.map { creases[$0].count > 2 || isRimCorner[$0] }
        // Lines between the faces.
        var place: [EdgeKey: (chain: Int, step: Int)] = [:]
        func trace(_ start: Int, _ second: Int) {
            guard place[EdgeKey(start, second)] == nil else { return }
            var path = [start, second]
            while !isEnd[path.last!], path.last! != start { let c = creases[path.last!]; path.append(c[0] == path[path.count - 2] ? c[1] : c[0]) }
            let l = beside[EdgeKey(start, second)]!.map { label[$0] }
            for k in 1..<path.count { place[EdgeKey(path[k - 1], path[k])] = (chains.count, k - 1) }
            chains.append(Chain(surface: max(l[0], l[1]), other: min(l[0], l[1]), raster: path, isClosed: path.first == path.last && !isEnd[start]))
            if let a = rim[EdgeKey(path[0], path[1])], let b = rim[EdgeKey(path[path.count - 2], path[path.count - 1])] {
                chains[chains.count - 1].edge = a.edge
                chains[chains.count - 1].from = path[0] < path[1] ? a.a : a.b
                chains[chains.count - 1].to = path[path.count - 2] < path[path.count - 1] ? b.b : b.a
            }
        }
        for v in creases.indices where isEnd[v] { for w in creases[v] { trace(v, w) } }
        for v in creases.indices where creases[v].count == 2 && !isEnd[v] { trace(v, creases[v][0]) }
        guard !chains.contains(where: { $0.other >= 0 && $0.isClosed || $0.raster.count < 2 }) else { failure = "closed line between exact faces"; return }

        // Exact faces.
        var seen = [Bool](repeating: false, count: quads.count)
        for start in quads.indices where label[start] >= 0 && !seen[start] {
            var part = [start], i = 0; seen[start] = true
            while i < part.count { for k in 0..<4 { for j in beside[EdgeKey(quads[part[i]][k], quads[part[i]][(k + 1) % 4])]! where !seen[j] && label[j] == label[start] { seen[j] = true; part.append(j) } }; i += 1 }
            var done = Set<Int>(), face = Face(surface: label[start], loops: [])
            for i in part { for k in 0..<4 {
                guard let at = place[EdgeKey(quads[i][k], quads[i][(k + 1) % 4])], !done.contains(4 * i + k) else { continue }
                _ = at
                var loop: [(chain: Int, forward: Bool)] = [], q = i, s = k
                repeat {
                    done.insert(4 * q + s)
                    let a = quads[q][s], b = quads[q][(s + 1) % 4], here = place[EdgeKey(a, b)]!
                    let c = chains[here.chain], forward = c.raster[here.step] == a && c.raster[here.step + 1] == b
                    if loop.last?.chain != here.chain || loop.last!.forward != forward { loop.append((here.chain, forward)) }
                    s = (s + 1) % 4
                    var turns = 0
                    while place[EdgeKey(quads[q][s], quads[q][(s + 1) % 4])] == nil {
                        let key = EdgeKey(quads[q][s], quads[q][(s + 1) % 4]), pair = beside[key]!, n = pair[0] == q ? pair[1] : pair[0]
                        s = ((0..<4).first { EdgeKey(quads[n][$0], quads[n][($0 + 1) % 4]) == key }! + 1) % 4; q = n
                        turns += 1; guard turns < 100 else { failure = "open outline"; return }
                    }
                } while q != i || s != k
                if loop.count > 1, loop.first!.chain == loop.last!.chain, loop.first!.forward == loop.last!.forward { loop.removeLast() }
                face.loops.append(loop)
            } }
            if !isShell(face.surface) { faces.append(face) }
        }

        // The curved part as triangles; border points know their place on the grid.
        let raster = vertices, facing = vertexNormals(raster)
        var number = [Int](repeating: -1, count: raster.count), ids: [Int] = [], triangles: [[Int]] = []
        func local(_ v: Int) -> Int { if number[v] < 0 { number[v] = ids.count; ids.append(v) }; return number[v] }
        for (i, q) in quads.enumerated() where label[i] < 0 {
            let p = (0..<4).map { local(q[$0]) }
            // The diagonal should not join two border points.
            let a = [q[0], q[2]].filter { !creases[$0].isEmpty }.count, b = [q[1], q[3]].filter { !creases[$0].isEmpty }.count
            let first = a != b ? a < b : simd_distance(raster[q[0]], raster[q[2]]) < simd_distance(raster[q[1]], raster[q[3]])
            triangles += first ? [[p[0], p[1], p[2]], [p[0], p[2], p[3]]] : [[p[0], p[1], p[3]], [p[1], p[2], p[3]]]
        }
        var layout = PatchLayout(points: ids.map { raster[$0] }, normals: ids.map { facing[$0] }, faces: triangles, fixedPoint: Array(repeating: nil, count: ids.count),
                                 fixedDirection: Array(repeating: nil, count: ids.count), node: Array(repeating: -1, count: ids.count), size: size)
        var isCornerPoint = [Bool](repeating: false, count: ids.count), count = ids.count
        func lengths(_ path: [Int]) -> [Double] { var s = [0.0]; for k in 1..<path.count { s.append(s[k - 1] + max(1e-9, simd_distance(raster[path[k - 1]], raster[path[k]]))) }; return s }
        func along(_ c: Chain, _ s: [Double], _ t: Double) -> V3 {
            if c.edge >= 0, let shell { return shell.position(c.edge, c.from + (c.to - c.from) * t / s.last!).point }
            let path = c.raster
            var k = 1; while k < path.count - 1, s[k] < t { k += 1 }
            return raster[path[k - 1]] + (raster[path[k]] - raster[path[k - 1]]) * min(1, max(0, (t - s[k - 1]) / (s[k] - s[k - 1])))
        }
        for c in chains where c.other < 0 {
            let s = lengths(c.raster), whole = s.last!, steps = min(c.raster.count - 1, max(c.isClosed ? 4 : c.raster.count > 3 ? 2 : 1, Int((whole / size).rounded())))
            for (k, v) in c.raster.enumerated() {
                if c.isClosed, k == c.raster.count - 1 { continue }
                let i = number[v]
                let before = c.raster[max(0, k - 1)], after = c.raster[min(c.raster.count - 1, k + 1)], d = raster[after] - raster[before]
                if simd_length(d) > 1e-9 { layout.fixedDirection[i] = simd_normalize(d) }
                if isEnd[v] { layout.node[i] = i; layout.fixedPoint[i] = raster[v]; isCornerPoint[i] = true; continue }
                var n = Int((s[k] / whole * Double(steps)).rounded()); if c.isClosed { n %= steps } else { n = min(steps - 1, max(1, n)) }
                if steps == 1 { layout.node[i] = s[k] < whole / 2 ? number[c.raster.first!] : number[c.raster.last!]; layout.fixedPoint[i] = raster[s[k] < whole / 2 ? c.raster.first! : c.raster.last!]; continue }
                layout.node[i] = count + n; layout.fixedPoint[i] = along(c, s, whole * Double(n) / Double(steps))
            }
            count += steps
        }
        var angle = [Double](repeating: 0, count: ids.count)
        for t in triangles { for k in 0..<3 {
            let u = layout.points[t[(k + 1) % 3]] - layout.points[t[k]], w = layout.points[t[(k + 2) % 3]] - layout.points[t[k]]
            angle[t[k]] += acos(max(-1, min(1, simd_dot(u, w) / max(1e-12, simd_length(u) * simd_length(w)))))
        } }
        layout.build(isCorner: isCornerPoint, needsEdge: isCornerPoint.indices.map { !isCornerPoint[$0] || angle[$0] > 1.95 })

        // Every polygon becomes four-sided parts around its middle.
        var points: [V3] = [], fresh = [Int](repeating: -1, count: layout.points.count), parts: [SIMD4<Int>] = [], middle: [EdgeKey: Int] = [:]
        func corner(_ v: Int) -> Int { if fresh[v] < 0 { fresh[v] = points.count; points.append(layout.points[v]) }; return fresh[v] }
        for f in layout.faces {
            let p = f.map(corner), center = points.count, n = p.count
            points.append(p.reduce(V3.zero) { $0 + points[$1] } / Double(n))
            var mid: [Int] = []
            for k in 0..<n { let key = EdgeKey(p[k], p[(k + 1) % n]); if middle[key] == nil { middle[key] = points.count; points.append((points[p[k]] + points[p[(k + 1) % n]]) / 2) }; mid.append(middle[key]!) }
            for k in 0..<n { parts.append(SIMD4(p[k], mid[k], center, mid[(k + n - 1) % n])) }
        }
        var ends: [Int: Int] = [:]
        func end(_ v: Int) -> Int {
            if let known = ends[v] { return known }
            let id: Int
            if number[v] >= 0, fresh[number[v]] >= 0 { id = fresh[number[v]]; points[id] = raster[v] } else { id = points.count; points.append(raster[v]) }
            ends[v] = id; return id
        }
        var sets = [Set<Int>](), isCorner = [Bool]()
        for c in chains.indices {
            let path = chains[c].raster
            guard chains[c].other < 0 else { chains[c].nodes = [end(path.first!), end(path.last!)]; continue }
            var kept: [Int] = path.dropLast(chains[c].isClosed ? 1 : 0).compactMap { let v = fresh[number[$0]]; return v >= 0 ? v : nil }
            if chains[c].isClosed { kept.append(kept[0]) } else { _ = end(path.first!); _ = end(path.last!) }
            guard kept.count > 1 else { failure = "lost border"; return }
            var nodes = [kept[0]]
            for k in 1..<kept.count { guard let m = middle[EdgeKey(kept[k - 1], kept[k])] else { failure = "torn border"; return }; nodes += [m, kept[k]] }
            let s = lengths(path)
            for k in 1..<(nodes.count - 1) { points[nodes[k]] = along(chains[c], s, s.last! * Double(k) / Double(nodes.count - 1)) }
            chains[c].nodes = nodes
        }
        sets = Array(repeating: [], count: points.count); isCorner = Array(repeating: false, count: points.count)
        for v in ends.values { isCorner[v] = true }
        for c in chains { for v in c.nodes { sets[v].insert(c.surface); if c.other >= 0 { sets[v].insert(c.other) } } }
        vertices = points; vertexPlanes = sets; quads = parts; label = Array(repeating: -1, count: parts.count); self.corner = isCorner
        creases = Array(repeating: [], count: points.count)
        for c in chains where c.other < 0 { for k in 1..<c.nodes.count { creases[c.nodes[k - 1]].append(c.nodes[k]); creases[c.nodes[k]].append(c.nodes[k - 1]) } }
        held = Array(repeating: false, count: points.count)
        var pieces: [EdgeKey: RimPiece] = [:]
        for c in chains where c.edge >= 0 {
            let n = Double(c.nodes.count - 1)
            for (k, v) in c.nodes.enumerated() {
                held[v] = true; rimPoint[v] = points[v]
                guard k > 0 else { continue }
                let u = c.nodes[k - 1], a = c.from + (c.to - c.from) * Double(k - 1) / n, b = c.from + (c.to - c.from) * Double(k) / n
                pieces[EdgeKey(u, v)] = u < v ? RimPiece(edge: c.edge, a: a, b: b) : RimPiece(edge: c.edge, a: b, b: a)
            }
        }
        rim = pieces
        for (corner, v) in rimCorners { guard let p = ends[v] else { failure = "lost corner"; return }; rimCorners[corner] = p }
        for v in vertices.indices { snap(v) }
        guard checkBorders() else { return }
        shape(locator, size: size / 2)
        untangle()
    }

    private mutating func checkBorders() -> Bool {
        var use: [EdgeKey: Int] = [:]
        for q in quads { guard Set([q[0], q[1], q[2], q[3]]).count == 4 else { failure = "degenerate quad"; return false }; for k in 0..<4 { use[EdgeKey(q[k], q[(k + 1) % 4]), default: 0] += 1 } }
        for (key, n) in use where n != (creases[key.a].contains(key.b) ? 1 : 2) { failure = "edge with \(n) faces"; return false }
        return true
    }

    /// Lays the curved part onto the original without following its ripples.
    private mutating func shape(_ locator: TriangleLocator, size: Double) {
        var ring = [[Int]](repeating: [], count: vertices.count)
        for q in quads { for k in 0..<4 { ring[q[k]].append(q[(k + 1) % 4]) }; for k in 0..<4 where !creases[q[k]].isEmpty { ring[q[k]].append(q[(k + 3) % 4]) } }
        let free = vertices.indices.filter { creases[$0].isEmpty && !corner[$0] && !ring[$0].isEmpty }
        func mean(_ p: [V3], _ v: Int) -> V3 { ring[v].reduce(V3.zero) { $0 + p[$1] } / Double(ring[v].count) }
        // Border lines first.
        for pass in 0..<20 {
            var next = vertices
            for v in vertices.indices where creases[v].count == 2 && !corner[v] && !held[v] { next[v] = vertices[v] + (pass % 2 == 0 ? 0.5 : -0.45) * ((vertices[creases[v][0]] + vertices[creases[v][1]]) / 2 - vertices[v]) }
            vertices = next
            for v in vertices.indices where !creases[v].isEmpty && !corner[v] && !held[v] { snap(v); if vertexPlanes[v].count == 1, let known = plateOutline(vertices[v], vertexPlanes[v].first!) { vertices[v] = known } }
        }
        for _ in 0..<25 {
            var next = vertices
            for v in free { next[v] = vertices[v] + 0.6 * (mean(vertices, v) - vertices[v]) }
            vertices = next
            let facing = vertexNormals(vertices)
            for v in free { let near = locator.nearest(vertices[v], facing: facing[v], within: 2 * size); if near.distance < 2 * size { vertices[v] = near.point } }
        }
        // Control points: the border passes through its points, the inside balances distance against bending.
        let target = vertices
        var c = vertices
        for _ in 0..<30 { for v in c.indices where creases[v].count == 2 && !corner[v] { c[v] += target[v] - (c[creases[v][0]] + 4 * c[v] + c[creases[v][1]]) / 6 } }
        let inner = Set(free)
        for _ in 0..<80 {
            let limit = bezier(c, creases: creases, corner: corner).limit, facing = vertexNormals(limit)
            var bend = [V3](repeating: .zero, count: c.count)
            for v in free { bend[v] = mean(c, v) - c[v] }
            for v in free {
                let near = locator.nearest(limit[v], facing: facing[v], within: size)
                let pull = near.distance < size ? near.point - limit[v] : V3.zero
                // Beside a border there is no bending known on the other side.
                let around = ring[v].filter { inner.contains($0) }
                let stiff: V3 = around.count == ring[v].count ? around.reduce(V3.zero) { $0 + bend[$1] } / Double(around.count) - bend[v] : -0.3 * bend[v]
                // Tight hollows need to bend more than the wide areas.
                c[v] += 0.25 * pull - 0.4 * min(1, 0.12 / max(0.12, simd_length(pull))) * stiff
            }
        }
        vertices = c
        fitPatches(c)
    }

    /// Patches with a corner that is almost flat or almost closed; a CAD kernel finds no normal there.
    func badCorners(among chosen: [Int]? = nil) -> [Int] {
        (chosen ?? Array(patches.indices)).filter { i in
            let b = patches[i]
            return [(0, 1, 4), (3, 7, 2), (15, 14, 11), (12, 8, 13)].contains { o, x, y in
                let u = b[x] - b[o], v = b[y] - b[o], l = simd_length(u) * simd_length(v)
                return l < 1e-6 || abs(simd_dot(u, v)) > 0.966 * l
            }
        }
    }

    /// Relaxes the surroundings of folds, cuts and flat corners until they are gone.
    private mutating func untangle() {
        var ring = [Set<Int>](repeating: [], count: vertices.count)
        for q in quads { for k in 0..<4 { ring[q[k]].formUnion([q[(k + 1) % 4], q[(k + 3) % 4]]) } }
        var quadsAt = [[Int]](repeating: [], count: vertices.count)
        for (i, q) in quads.enumerated() { for k in 0..<4 { quadsAt[q[k]].append(i) } }
        // Between full checks only the moved surroundings are looked at again.
        var watched: [Int]?
        for round in 0..<80 {
            func look() -> Set<Int> { let found = defects(among: watched); return Set(found.folded + found.crossing + badCorners(among: watched)) }
            var bad = look()
            if bad.isEmpty, watched != nil { watched = nil; bad = look() }
            if bad.isEmpty { break }
            var moving = Set(bad.flatMap { i in (0..<4).map { quads[i][$0] } })
            for _ in 0..<min(5, 1 + round / 10) { for v in moving { moving.formUnion(ring[v]) } }
            for _ in 0..<3 {
                let old = vertices
                for v in moving where creases[v].isEmpty && !corner[v] && !ring[v].isEmpty { vertices[v] = old[v] + 0.5 * (ring[v].reduce(V3.zero) { $0 + old[$1] } / Double(ring[v].count) - old[v]) }
            }
            var near = Set(moving.flatMap { quadsAt[$0] })
            for i in near { for k in 0..<4 { near.formUnion(quadsAt[quads[i][k]]) } }
            watched = near.sorted()
            fitPatches(vertices)
        }
    }
}
