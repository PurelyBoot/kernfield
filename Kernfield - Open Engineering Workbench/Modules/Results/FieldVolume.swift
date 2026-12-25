//
//  FieldVolume.swift
//  Kernfield - Open Engineering Workbench
//
//  One volume mesh with values at its points, for FEM and CFD alike. Planes,
//  iso-surfaces, probes, lines and differences all work on it: every cell is
//  split into tetrahedra in a way that neighbouring cells agree on.
//

import Foundation
import simd

/// Values of one quantity at the points of a volume or surface.
struct ResultsField: Identifiable, Equatable, Sendable {
    /// Stable key, e.g. "cp" or "vonMises"; equal keys can be compared.
    var id: String
    var title: String
    var unit: String
    var values: [Float]
    var style: FieldColormapStyle = .sequential
    /// Range of the legend without outliers.
    var range: ClosedRange<Float> = 0...1

    init(id: String, title: String, unit: String, values: [Float], style: FieldColormapStyle = .sequential, range: ClosedRange<Float>? = nil) {
        self.id = id
        self.title = title
        self.unit = unit
        self.values = values
        self.style = style
        self.range = range ?? Self.robustRange(values, style: style)
    }

    /// 1st to 99th percentile; symmetric about zero for signed fields.
    static func robustRange(_ values: [Float], style: FieldColormapStyle) -> ClosedRange<Float> {
        let step = max(1, values.count / 200_000)
        let sample = stride(from: 0, to: values.count, by: step).map { values[$0] }.filter(\.isFinite).sorted()
        guard let first = sample.first, let last = sample.last else { return 0...1 }
        func at(_ p: Double) -> Float { sample[Int((Double(sample.count - 1) * p).rounded())] }
        if style == .diverging {
            let half = max(abs(at(0.01)), abs(at(0.99)))
            return half > 0 ? -half...half : -max(abs(first), abs(last), 1e-9)...max(abs(first), abs(last), 1e-9)
        }
        let low = at(0.01), high = at(0.99)
        if high > low { return low...high }
        return last > first ? first...last : first...(first + max(abs(first) * 1e-3, 1e-9))
    }
}

struct FieldVolume: Sendable {
    var points: [SIMD3<Float>]
    /// Corner points of all cells, one after another; `starts` has one entry more than there are cells.
    var corners: [Int32]
    var starts: [Int32]
    var fields: [ResultsField]
    let low: SIMD3<Float>
    let high: SIMD3<Float>

    var cellCount: Int { max(starts.count - 1, 0) }
    var size: SIMD3<Float> { high - low }
    func field(_ id: String) -> ResultsField? { fields.first { $0.id == id } }

    init(points: [SIMD3<Float>], corners: [Int32], starts: [Int32], fields: [ResultsField] = []) {
        self.points = points
        self.corners = corners
        self.starts = starts
        self.fields = fields
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        // Only points that belong to a cell: mid-side nodes and leftovers do not count.
        for corner in corners { low = simd_min(low, points[Int(corner)]); high = simd_max(high, points[Int(corner)]) }
        self.low = corners.isEmpty ? .zero : low
        self.high = corners.isEmpty ? .zero : high
    }

    // MARK: Tetrahedra

    private static let hexFaces: [[Int]] = [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
    private static let wedgeFaces: [[Int]] = [[0, 1, 2], [3, 4, 5], [0, 1, 4, 3], [1, 2, 5, 4], [2, 0, 3, 5]]
    private static let pyramidFaces: [[Int]] = [[0, 1, 2, 3], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]]

    /// Splits a cell from its lowest point number: faces that do not touch this
    /// point are cut from their own lowest number. Two cells that share a face
    /// therefore choose the same diagonal and leave no gap.
    @inline(__always)
    private static func forEachTetrahedron(_ cell: UnsafeBufferPointer<Int32>, _ body: (SIMD4<Int32>) -> Void) {
        let faces: [[Int]]
        switch cell.count {
        case 4: body(SIMD4(cell[0], cell[1], cell[2], cell[3])); return
        case 5: faces = pyramidFaces
        case 6: faces = wedgeFaces
        case 8: faces = hexFaces
        default: return
        }
        var apex = cell[0]
        for corner in cell where corner < apex { apex = corner }
        for face in faces {
            var touches = false, lowest = 0
            for (k, local) in face.enumerated() {
                if cell[local] == apex { touches = true; break }
                if cell[local] < cell[face[lowest]] { lowest = k }
            }
            if touches { continue }
            let n = face.count
            for k in 1..<(n - 1) {
                let a = cell[face[lowest]], b = cell[face[(lowest + k) % n]], c = cell[face[(lowest + k + 1) % n]]
                if b != c, a != b, a != c { body(SIMD4(apex, a, b, c)) }
            }
        }
    }

    private struct Results<T>: @unchecked Sendable {
        let buffer: UnsafeMutablePointer<T>
    }

    /// Runs `body` on parts of the cell list at the same time and returns the results in order.
    private func parallel<T: Sendable>(_ empty: T, _ body: @Sendable (Range<Int>) -> T) -> [T] {
        let count = cellCount
        guard count > 0 else { return [] }
        let parts = min(count, max(1, min(ProcessInfo.processInfo.activeProcessorCount, 10) * 2))
        var out = [T](repeating: empty, count: parts)
        out.withUnsafeMutableBufferPointer { buffer in
            let results = Results(buffer: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                results.buffer[part] = body(part * count / parts..<(part + 1) * count / parts)
            }
        }
        return out
    }

    // MARK: Surfaces inside the volume

    /// Triangles where a value is zero; every corner lies between two mesh points.
    struct Contour: Sendable {
        /// (point a, point b, share of b)
        var corners: [(Int32, Int32, Float)] = []
        var triangles: [UInt32] = []
        var isEmpty: Bool { triangles.isEmpty }

        func values(_ field: [Float]) -> [Float] {
            corners.map { field[Int($0.0)] * (1 - $0.2) + field[Int($0.1)] * $0.2 }
        }
        func positions(_ points: [SIMD3<Float>]) -> [SIMD3<Float>] {
            corners.map { points[Int($0.0)] * (1 - $0.2) + points[Int($0.1)] * $0.2 }
        }
    }

    func contour(level: [Float]) -> Contour {
        guard level.count == points.count else { return Contour() }
        struct Part: Sendable { var keys: [(UInt64, Float)] = [], triangles: [UInt32] = [] }
        let parts = parallel(Part()) { range in
            var part = Part()
            var known: [UInt64: UInt32] = [:]
            corners.withUnsafeBufferPointer { corners in
                for cell in range {
                    let own = UnsafeBufferPointer(rebasing: corners[Int(starts[cell])..<Int(starts[cell + 1])])
                    var hasBelow = false, hasAbove = false, valid = true
                    for corner in own {
                        let v = level[Int(corner)]
                        if !v.isFinite { valid = false }
                        if v < 0 { hasBelow = true } else { hasAbove = true }
                    }
                    guard hasBelow, hasAbove, valid else { continue }
                    func corner(_ a: Int32, _ b: Int32) -> UInt32 {
                        let p = min(a, b), q = max(a, b)
                        let key = UInt64(UInt32(p)) << 32 | UInt64(UInt32(q))
                        if let old = known[key] { return old }
                        let vp = level[Int(p)], vq = level[Int(q)]
                        let new = UInt32(part.keys.count)
                        part.keys.append((key, vp / (vp - vq)))
                        known[key] = new
                        return new
                    }
                    Self.forEachTetrahedron(own) { tet in
                        var below: [Int32] = [], above: [Int32] = []
                        for k in 0..<4 { if level[Int(tet[k])] < 0 { below.append(tet[k]) } else { above.append(tet[k]) } }
                        if below.count == 1 {
                            part.triangles += [corner(below[0], above[0]), corner(below[0], above[1]), corner(below[0], above[2])]
                        } else if above.count == 1 {
                            part.triangles += [corner(above[0], below[0]), corner(above[0], below[1]), corner(above[0], below[2])]
                        } else if below.count == 2 {
                            let a = corner(below[0], above[0]), b = corner(below[0], above[1])
                            let c = corner(below[1], above[1]), d = corner(below[1], above[0])
                            part.triangles += [a, b, c, a, c, d]
                        }
                    }
                }
            }
            return part
        }
        var out = Contour()
        var known: [UInt64: UInt32] = [:]
        for part in parts {
            let map = part.keys.map { key, share -> UInt32 in
                if let old = known[key] { return old }
                let new = UInt32(out.corners.count)
                out.corners.append((Int32(key >> 32), Int32(truncatingIfNeeded: key & 0xffff_ffff), share))
                known[key] = new
                return new
            }
            out.triangles += part.triangles.map { map[Int($0)] }
        }
        // Marching leaves the winding open; normals need one direction per surface.
        out.orient(level: level, points: points)
        return out
    }

    func plane(through origin: SIMD3<Float>, normal: SIMD3<Float>) -> Contour {
        let n = simd_normalize(normal)
        return contour(level: points.map { simd_dot($0 - origin, n) })
    }

    // MARK: Values at any point

    /// Weights of the four mesh points around a query; nil outside the volume.
    struct Location: Sendable {
        var nodes: SIMD4<Int32>
        var weights: SIMD4<Float>

        func value(_ field: [Float]) -> Float {
            var sum: Float = 0
            for k in 0..<4 { sum += field[Int(nodes[k])] * weights[k] }
            return sum
        }
    }

    /// - Parameter slack: how far outside a cell a point may lie, as a share of the
    ///   cell. Points on a body surface sit exactly on the edge of the mesh.
    func locate(_ queries: [SIMD3<Float>], slack: Float = 0.02) -> [Location?] {
        guard !queries.isEmpty, cellCount > 0 else { return Array(repeating: nil, count: queries.count) }
        let grid = QueryGrid(queries)
        let parts = parallel([(Int32, Float, Location)]()) { range in
            var best: [Int32: (Float, Location)] = [:]
            corners.withUnsafeBufferPointer { corners in
                for cell in range {
                    let own = UnsafeBufferPointer(rebasing: corners[Int(starts[cell])..<Int(starts[cell + 1])])
                    var low = SIMD3<Float>(repeating: .infinity), high = -low
                    for corner in own { low = simd_min(low, points[Int(corner)]); high = simd_max(high, points[Int(corner)]) }
                    let margin = (high - low) * slack
                    grid.forEach(from: low - margin, to: high + margin) { query in
                        let p = queries[Int(query)]
                        if p.x < low.x - margin.x || p.y < low.y - margin.y || p.z < low.z - margin.z
                            || p.x > high.x + margin.x || p.y > high.y + margin.y || p.z > high.z + margin.z { return }
                        if let found = best[query], found.0 >= 0 { return }
                        Self.forEachTetrahedron(own) { tet in
                            guard let w = Self.weights(p, points[Int(tet[0])], points[Int(tet[1])], points[Int(tet[2])], points[Int(tet[3])]) else { return }
                            let inside = w.min()
                            if inside >= -slack, inside > (best[query]?.0 ?? -.infinity) {
                                let clamped = simd_max(w, .zero)
                                best[query] = (inside, Location(nodes: tet, weights: clamped / clamped.sum()))
                            }
                        }
                    }
                }
            }
            return best.map { ($0.key, $0.value.0, $0.value.1) }
        }
        var out = [Location?](repeating: nil, count: queries.count)
        var quality = [Float](repeating: -.infinity, count: queries.count)
        for (query, inside, location) in parts.joined() where inside > quality[Int(query)] {
            quality[Int(query)] = inside
            out[Int(query)] = location
        }
        return out
    }

    /// Volume-weighted mean of the constant gradients in the tetrahedra around each point.
    func gradient(of field: [Float]) -> [SIMD3<Float>] {
        weightedGradient(of: field).map { $0.w > 0 ? SIMD3($0.x, $0.y, $0.z) / $0.w : .zero }
    }

    /// Gradient times weight and the weight itself: six times the volume of
    /// the tetrahedra around a point, so a point's own share is w / 24.
    func weightedGradient(of field: [Float]) -> [SIMD4<Float>] {
        // Every worker needs its own sums for all points, so only few of them run.
        let count = points.count, workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
        var parts = [[SIMD4<Float>]](repeating: [], count: workers)
        parts.withUnsafeMutableBufferPointer { buffer in
            let results = Results(buffer: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: workers) { part in
                var sum = [SIMD4<Float>](repeating: .zero, count: count)
                corners.withUnsafeBufferPointer { corners in
                    for cell in (part * cellCount / workers)..<((part + 1) * cellCount / workers) {
                        let own = UnsafeBufferPointer(rebasing: corners[Int(starts[cell])..<Int(starts[cell + 1])])
                        Self.forEachTetrahedron(own) { tet in
                            let o = SIMD3<Double>(points[Int(tet[0])])
                            let u = SIMD3<Double>(points[Int(tet[1])]) - o, v = SIMD3<Double>(points[Int(tet[2])]) - o, w = SIMD3<Double>(points[Int(tet[3])]) - o
                            let vw = simd_cross(v, w), volume = simd_dot(u, vw)
                            guard abs(volume) > 1e-30 else { return }
                            let f = field[Int(tet[0])]
                            let g = Double(field[Int(tet[1])] - f) * vw + Double(field[Int(tet[2])] - f) * simd_cross(w, u) + Double(field[Int(tet[3])] - f) * simd_cross(u, v)
                            // g / volume · |volume|
                            let share = SIMD4<Float>(SIMD3<Float>(volume > 0 ? g : -g), Float(abs(volume)))
                            for k in 0..<4 { sum[Int(tet[k])] += share }
                        }
                    }
                }
                results.buffer[part] = sum
            }
        }
        return (0..<count).map { i in parts.reduce(SIMD4<Float>.zero) { $0 + $1[i] } }
    }

    private static func weights(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) -> SIMD4<Float>? {
        // Double: thin wall layers have aspect ratios beyond 1000.
        let o = SIMD3<Double>(a), u = SIMD3<Double>(b) - o, v = SIMD3<Double>(c) - o, w = SIMD3<Double>(d) - o, q = SIMD3<Double>(p) - o
        let volume = simd_dot(u, simd_cross(v, w))
        guard abs(volume) > 1e-30 else { return nil }
        let wb = simd_dot(q, simd_cross(v, w)) / volume, wc = simd_dot(u, simd_cross(q, w)) / volume, wd = simd_dot(u, simd_cross(v, q)) / volume
        return SIMD4<Float>(Float(1 - wb - wc - wd), Float(wb), Float(wc), Float(wd))
    }

    /// Sorts the queries into boxes; the cells then look up which queries they contain.
    private struct QueryGrid: Sendable {
        let low: SIMD3<Float>
        let step: SIMD3<Float>
        let dims: SIMD3<Int>
        let first: [Int32]
        let members: [Int32]

        init(_ queries: [SIMD3<Float>]) {
            var low = queries[0], high = queries[0]
            for q in queries { low = simd_min(low, q); high = simd_max(high, q) }
            let size = high - low
            let edge = max(size.max() / max(1, min(128, Float(queries.count).squareRoot())), 1e-9)
            let count = (size / edge).rounded(.up)
            let dims = SIMD3(max(1, Int(count.x)), max(1, Int(count.y)), max(1, Int(count.z)))
            self.dims = dims
            step = SIMD3(repeating: edge)
            self.low = low
            var sizes = [Int32](repeating: 0, count: dims.x * dims.y * dims.z + 1)
            let boxes = queries.map { q -> Int in
                let c = simd_clamp((q - low) / edge, .zero, SIMD3(Float(dims.x - 1), Float(dims.y - 1), Float(dims.z - 1)))
                return Int(c.x) + dims.x * (Int(c.y) + dims.y * Int(c.z))
            }
            for box in boxes { sizes[box + 1] += 1 }
            for i in 1..<sizes.count { sizes[i] += sizes[i - 1] }
            first = sizes
            var next = sizes
            var members = [Int32](repeating: 0, count: queries.count)
            for (query, box) in boxes.enumerated() { members[Int(next[box])] = Int32(query); next[box] += 1 }
            self.members = members
        }

        @inline(__always)
        func forEach(from a: SIMD3<Float>, to b: SIMD3<Float>, _ body: (Int32) -> Void) {
            let i = ((a - low) / step).rounded(.down), j = ((b - low) / step).rounded(.down)
            let top = SIMD3(Float(dims.x - 1), Float(dims.y - 1), Float(dims.z - 1))
            // The last box also holds the queries on the upper edge.
            guard i.x <= top.x + 1, i.y <= top.y + 1, i.z <= top.z + 1, j.x >= 0, j.y >= 0, j.z >= 0 else { return }
            let from = simd_clamp(i, .zero, top), to = simd_clamp(j, .zero, top)
            for z in Int(from.z)...Int(to.z) {
                for y in Int(from.y)...Int(to.y) {
                    let row = dims.x * (y + dims.y * z)
                    for k in Int(first[row + Int(from.x)])..<Int(first[row + Int(to.x) + 1]) { body(members[k]) }
                }
            }
        }
    }
}

private extension FieldVolume.Contour {
    /// Turns each triangle so that its normal points towards higher values.
    mutating func orient(level: [Float], points: [SIMD3<Float>]) {
        let places = positions(points)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let i = (Int(triangles[t]), Int(triangles[t + 1]), Int(triangles[t + 2]))
            let normal = simd_cross(places[i.1] - places[i.0], places[i.2] - places[i.0])
            let edge = corners[i.0]
            let uphill = (points[Int(edge.1)] - points[Int(edge.0)]) * (level[Int(edge.1)] - level[Int(edge.0)])
            if simd_dot(normal, uphill) < 0 { triangles.swapAt(t + 1, t + 2) }
        }
    }
}

// MARK: - Reading CFD volumes

extension FieldVolume {
    /// Volume written by foamToVTK. Polyhedra arrive already split.
    init(vtk document: VTKLegacyDocument) throws {
        guard document.dataset.contains("UNSTRUCTURED_GRID") else { throw VTKUnstructuredReaderError.unsupportedDataset }
        guard let count = document.declaredPointCount, count > 0 else { throw VTKUnstructuredReaderError.noPoints }
        guard document.pointValues.count >= 3 * count else {
            throw VTKUnstructuredReaderError.truncatedPoints(expectedValues: 3 * count, actualValues: document.pointValues.count)
        }
        let p = document.pointValues
        let points = (0..<count).map { SIMD3(p[3 * $0], p[3 * $0 + 1], p[3 * $0 + 2]) }
        var corners: [Int32] = [], starts: [Int32] = [0]
        corners.reserveCapacity(document.cellStream.count)
        starts.reserveCapacity(document.cellTypes.count + 1)
        var at = 0
        for type in document.cellTypes {
            guard at < document.cellStream.count else { break }
            let n = Int(document.cellStream[at])
            guard n >= 0, at + n < document.cellStream.count else { break }
            let own = document.cellStream[(at + 1)...(at + n)]
            at += n + 1
            guard own.allSatisfy({ $0 >= 0 && Int($0) < count }) else { continue }
            switch (type, n) {
            case (10, 4), (12, 8), (13, 6), (14, 5): corners += own
            case (11, 8):
                let v = Array(own)
                corners += [v[0], v[1], v[3], v[2], v[4], v[5], v[7], v[6]]
            default: continue
            }
            starts.append(Int32(corners.count))
        }
        self.init(points: points, corners: corners, starts: starts)
    }
}
