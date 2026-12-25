//
//  ShellAttachment.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Joins the curved surface of a proposal to the exact faces of the original
/// part. On the voxel raster the preserved faces are only areas with ragged
/// edges. Their real outlines are known, so the raster points along such an
/// edge are moved onto the outline, corners onto corners, and stay there.
extension SmoothPatchBody {
    /// Piece of an exact line between two neighbouring points; `a` belongs to the smaller number.
    struct RimPiece: Sendable { var edge: Int; var a: Double; var b: Double }

    func isShell(_ label: Int) -> Bool { shell != nil && label >= shellBase }

    /// Lays the borders of the preserved areas onto the exact lines.
    mutating func attachShell(cell: Double) {
        guard let shell else { return }
        var beside: [EdgeKey: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { beside[EdgeKey(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        func across(_ i: Int, _ k: Int) -> Int { let pair = beside[EdgeKey(quads[i][k], quads[i][(k + 1) % 4])]!; return pair[0] == i ? pair[1] : pair[0] }
        /// Connected quads with the same answer.
        func patches(_ belongs: (Int) -> Bool) -> [[Int]] {
            var seen = [Bool](repeating: false, count: quads.count), result: [[Int]] = []
            for start in quads.indices where !seen[start] && belongs(start) {
                var part = [start], next = 0; seen[start] = true
                while next < part.count { for k in 0..<4 { let j = across(part[next], k); if !seen[j], belongs(j) { seen[j] = true; part.append(j) } }; next += 1 }
                result.append(part)
            }
            return result
        }

        for round in 0..<6 {
            // Ragged borders and islands of the raster.
            for part in shell.borders.indices {
                let own = shellBase + part
                for _ in 0..<4 {
                    var change: [(Int, Int)] = []
                    for i in quads.indices {
                        let same = (0..<4).filter { label[across(i, $0)] == own }.count
                        if label[i] == own, same <= 1 { change.append((i, -1)) } else if label[i] != own, !isShell(label[i]), same >= 3 { change.append((i, own)) }
                    }
                    if change.isEmpty { break }
                    for (i, l) in change { label[i] = l }
                }
                let areas = patches { label[$0] == own }
                guard let largest = areas.max(by: { $0.count < $1.count }), largest.count >= 4 else { failure = "a preserved face is too small for the raster"; return }
                for a in areas where a.count < largest.count { for i in a { label[i] = -1 } }
                let others = patches { label[$0] != own }
                if others.count > 1 { for o in others where o.count <= 6 && !o.contains(where: { isShell(label[$0]) }) { for i in o { label[i] = own } } }
            }
            separateFlats()

            // Raster border of each part, the part on the left.
            var moves: [Int: V3] = [:], pieces: [EdgeKey: RimPiece] = [:], corners: [Int: Int] = [:], wrong: [Int] = []
            for part in shell.borders.indices {
                let own = shellBase + part
                var next: [Int: Int] = [:]
                for (i, q) in quads.enumerated() where label[i] == own { for k in 0..<4 where label[across(i, k)] != own {
                    guard next[q[k]] == nil else { failure = "border of a preserved face crosses itself"; return }
                    if isShell(label[across(i, k)]) { failure = "preserved faces touch on the raster"; return }
                    next[q[k]] = q[(k + 1) % 4]
                } }
                var loops: [[Int]] = [], used = Set<Int>()
                for start in next.keys.sorted() where !used.contains(start) {
                    var loop: [Int] = [], v = start
                    while used.insert(v).inserted { loop.append(v); guard let n = next[v] else { failure = "open border"; return }; v = n }
                    loops.append(loop)
                }
                let exact = shell.borders[part].map { ShellLine(shell, $0, step: cell / 4) }
                guard loops.count == exact.count else { failure = "\(loops.count) instead of \(exact.count) borders of the preserved faces"; return }
                // Each border with the closest exact line.
                var free = Set(loops.indices)
                for line in exact {
                    let best = free.map { l in (l, loops[l].reduce(0.0) { $0 + line.distance(vertices[$1]) } / Double(loops[l].count)) }.min { $0.1 < $1.1 }!
                    guard best.1 < 1.5 * cell else { failure = "border of a preserved face lies elsewhere"; return }
                    free.remove(best.0)
                    guard let placed = line.place(loops[best.0].map { vertices[$0] }) else { failure = "border of a preserved face is too coarse"; return }
                    let loop = loops[best.0]
                    for (k, at) in placed.enumerated() {
                        let v = loop[k], w = loop[(k + 1) % loop.count], to = placed[(k + 1) % placed.count]
                        if at.isCorner { moves[v] = shell.vertices[shell.edges[at.edge].from]; corners[shell.edges[at.edge].from] = v } else { moves[v] = shell.position(at.edge, at.t).point }
                        let end = to.isCorner ? 1 : to.t
                        pieces[EdgeKey(v, w)] = v < w ? RimPiece(edge: at.edge, a: at.t, b: end) : RimPiece(edge: at.edge, a: end, b: at.t)
                    }
                }
            }
            // A flat face may only meet the exact line if it contains it.
            for (key, piece) in pieces { for i in beside[key]! where label[i] >= 0 && !isShell(label[i]) {
                let s = surfaces[label[i]]
                if s.isRound || [piece.a, (piece.a + piece.b) / 2, piece.b].contains(where: { abs(simd_dot(s.normal, shell.position(piece.edge, $0).point) - s.offset) > 1e-4 }) { wrong.append(i) }
            } }
            if !wrong.isEmpty, round < 5 {
                var near = Set(wrong)
                for i in wrong { for k in 0..<4 { near.insert(across(i, k)) } }
                for i in near where !isShell(label[i]) { label[i] = -1 }
                continue
            }
            guard wrong.isEmpty else { failure = "flat face beside a preserved one"; return }
            for (v, p) in moves { vertices[v] = p; held[v] = true }
            for v in corners.values { isRimCorner[v] = true }
            rim = pieces; rimCorners = corners
            return
        }
    }

    /// Places where the curved surface cuts through a preserved face away from its border.
    func crossingsWithShell() -> Int {
        guard let shell else { return 0 }
        var points = shell.points, triangles = shell.triangles
        let first = triangles.count, n = 4
        for (i, b) in patches.enumerated() {
            // The strip that starts on the border touches the face there.
            let q = quads[i], start = points.count
            func isRim(_ x: Int, _ y: Int) -> Bool { [(0, 0, 0), (n, 0, 1), (n, n, 2), (0, n, 3)].contains { x == $0.0 && y == $0.1 && held[q[$0.2]] }
                || [(y == 0, 0), (x == n, 1), (y == n, 2), (x == 0, 3)].contains { $0.0 && held[q[$0.1]] && held[q[($0.1 + 1) % 4]] } }
            for y in 0...n { for x in 0...n { points.append(Self.point(b, Double(x) / Double(n), Double(y) / Double(n))) } }
            for y in 0..<n { for x in 0..<n where !isRim(x, y) && !isRim(x + 1, y) && !isRim(x, y + 1) && !isRim(x + 1, y + 1) {
                let a = start + y * (n + 1) + x
                triangles += [SIMD3(a, a + 1, a + n + 2), SIMD3(a, a + n + 2, a + n + 1)]
            } }
        }
        return Self.crossings(points, triangles).filter { (Int($0.x) < first) != (Int($0.y) < first) }.count
    }

    /// Bezier patches whose sides along the preserved faces follow the exact lines.
    mutating func fitPatches(_ c: [V3]) {
        patches = bezier(c, creases: creases, corner: corner).patches
        guard let shell, !rim.isEmpty else { return }
        let sides = [[0, 1, 2, 3], [3, 7, 11, 15], [15, 14, 13, 12], [12, 8, 4, 0]]
        for (i, q) in quads.enumerated() { for k in 0..<4 {
            let v = q[k], w = q[(k + 1) % 4]
            if held[v] { patches[i][sides[k][0]] = rimPoint[v]! }
            guard held[v], held[w], let piece = rim[EdgeKey(v, w)] else { continue }
            var b = shell.bezier(piece.edge, piece.a, piece.b)
            if v > w { b.reverse() }
            patches[i][sides[k][1]] = b[1]; patches[i][sides[k][2]] = b[2]
        } }
    }
}

/// Closed line around preserved faces, measured along its length.
private struct ShellLine {
    typealias V3 = SIMD3<Double>
    struct Place { var edge: Int; var t: Double; var isCorner: Bool }
    private let edges: [Int]
    /// Length up to the start of each edge, and the whole.
    private let starts: [Double], whole: Double
    private let samples: [(point: V3, s: Double)]

    init(_ shell: PreservedShell, _ loop: [(edge: Int, forward: Bool)], step: Double) {
        edges = loop.map(\.edge)
        var s = 0.0, begin: [Double] = [], list: [(V3, Double)] = []
        for e in edges {
            let l = shell.edges[e].length, n = max(4, Int(l / step)); begin.append(s)
            for k in 0..<n { let t = Double(k) / Double(n); list.append((shell.position(e, t).point, s + l * t)) }
            s += l
        }
        starts = begin; whole = s; samples = list
        lengths = edges.map { shell.edges[$0].length }
    }
    private let lengths: [Double]

    func distance(_ p: V3) -> Double { samples.reduce(Double.infinity) { min($0, simd_distance_squared($1.point, p)) }.squareRoot() }

    /// Places for the points of a closed border in its order; every corner of the line gets one.
    func place(_ border: [V3]) -> [Place]? {
        let n = border.count, m = edges.count
        guard n >= max(3, m) else { return nil }
        // Follow the line, starting where both are closest.
        func nearest(_ p: V3, around s: Double?, reach: Double) -> (s: Double, d: Double) {
            var best = (s: 0.0, d: Double.infinity)
            for q in samples {
                if let s, abs(remainder(q.s - s, whole)) > reach { continue }
                let d = simd_distance(q.point, p); if d < best.d { best = (q.s, d) }
            }
            return best
        }
        let first = border.indices.min { distance(border[$0]) < distance(border[$1]) }!
        var s = [Double](repeating: 0, count: n + 1)
        s[0] = nearest(border[first], around: nil, reach: 0).s
        for k in 1...n {
            let p = border[(first + k) % n], stride = simd_distance(p, border[(first + k - 1) % n])
            let hit = nearest(p, around: s[k - 1] + stride / 2, reach: 2.5 * stride + whole / Double(4 * n))
            guard hit.d.isFinite else { return nil }
            s[k] = s[k - 1] + remainder(hit.s - s[k - 1], whole)
        }
        // Once around in the same direction.
        guard abs(s[n] - s[0] - whole) < 0.25 * whole else { return nil }

        // Corners: the points closest to them, in order. The first corner opens the line.
        func at(_ k: Int) -> Double { s[((k % n) + n) % n] + whole * Double(k >= n ? 1 : 0) }
        let zero = starts[0]
        let open = (0..<n).min { abs(remainder(s[$0] - zero, whole)) < abs(remainder(s[$1] - zero, whole)) }!
        let turn = ((s[open] - zero) / whole).rounded() * whole
        let along = (0..<n).map { k -> Double in at(open + k) - turn }          // from about 0 to the whole length
        var cost = [[Double]](repeating: [Double](repeating: .infinity, count: n), count: m), back = [[Int]](repeating: [Int](repeating: -1, count: n), count: m)
        cost[0][0] = 0
        for j in 1..<max(1, m) {
            var best = Double.infinity, from = -1
            for i in j..<n {
                if cost[j - 1][i - 1] < best { best = cost[j - 1][i - 1]; from = i - 1 }
                let d = along[i] - starts[j]
                if best.isFinite { cost[j][i] = best + d * d; back[j][i] = from }
            }
        }
        var corner = [Int](repeating: 0, count: m)
        if m > 1 {
            corner[m - 1] = (0..<n).min { cost[m - 1][$0] < cost[m - 1][$1] }!
            for j in stride(from: m - 1, to: 0, by: -1) { corner[j - 1] = back[j][corner[j]] }
        }
        guard corner[0] == 0 else { return nil }

        // Between the corners in rising order and without crowding.
        var result = [Place](repeating: Place(edge: 0, t: 0, isCorner: false), count: n)
        for j in 0..<m {
            let from = corner[j], to = j + 1 < m ? corner[j + 1] : n, l = lengths[j]
            var t = [0.0] + (from + 1..<max(from + 1, to)).map { min(1, max(0, (along[$0] - starts[j]) / l)) } + [1.0]
            for k in 1..<t.count { t[k] = max(t[k], t[k - 1]) }
            for _ in 0..<30 { let old = t; for k in 1..<(t.count - 1) { t[k] = 0.5 * old[k] + 0.25 * (old[k - 1] + old[k + 1]) } }
            for k in 0..<(to - from) { result[((open + from + k + first) % n + n) % n] = Place(edge: edges[j], t: t[k], isCorner: k == 0) }
        }
        return result
    }
}
