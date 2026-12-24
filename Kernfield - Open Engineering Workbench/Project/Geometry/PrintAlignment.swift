//
//  PrintAlignment.swift
//  Kernfield - Open Engineering Workbench
//
//  Finds how a printed part lies in the coordinates of the part it was designed
//  as. A slicer turns and moves parts freely and does not record it.
//

import Foundation
import simd

/// Rigid motion from print bed to design coordinates.
struct PrintPlacement: Equatable, Sendable {
    var rotation = simd_double3x3(1)
    var translation = SIMD3<Double>.zero

    func callAsFunction(_ p: SIMD3<Double>) -> SIMD3<Double> { rotation * p + translation }
    /// Direction in which the layers were stacked.
    var buildDirection: SIMD3<Double> { rotation * SIMD3(0, 0, 1) }
    var angleDegrees: Double { acos(max(-1, min(1, (rotation.columns.0.x + rotation.columns.1.y + rotation.columns.2.z - 1) / 2))) * 180 / .pi }
}

/// Parts are often printed smaller or larger than designed, for example as a model at half size.
enum PrintScale {
    /// Size of the print relative to the design, if it differs and all three edges agree.
    static func guess(_ segments: [PrintToolpath.Segment], design: STLBoundingBox) -> Double? {
        let own = GCodeToolpathReconstructor.bounds(segments, PrintPlacement()), size = own.high - own.low
        let printed = [size.x, size.y, size.z].sorted()
        let designed = [design.maxX - design.minX, design.maxY - design.minY, design.maxZ - design.minZ].sorted()
        guard designed[0] > 0, printed[0] > 0 else { return nil }
        let ratios = zip(printed, designed).map { $0 / $1 }
        let mean = ratios.reduce(0, +) / 3
        guard ratios.allSatisfy({ abs($0 - mean) < 0.02 * mean }), abs(mean - 1) > 0.03 else { return nil }
        return (mean * 100).rounded() / 100
    }
}

extension STLMesh {
    func scaled(by s: Double) -> STLMesh {
        guard s != 1 else { return self }
        let b = boundingBox
        return STLMesh(boundingBox: STLBoundingBox(minX: b.minX * s, maxX: b.maxX * s, minY: b.minY * s, maxY: b.maxY * s, minZ: b.minZ * s, maxZ: b.maxZ * s),
                       vertices: vertices.map { $0 * Float(s) }, indices: indices)
    }
}

struct PrintAlignment: Sendable {
    typealias V3 = SIMD3<Double>
    /// Share of the printed part that lies inside the design part.
    var inside: Double
    /// Share of the loaded and held faces that touch printed material.
    var coverage: Double
    var placement: PrintPlacement
    /// Another clearly different position fits almost as well.
    var isAmbiguous: Bool

    /// Points of a printed part and its distance field, in bed coordinates.
    struct Printed: Sendable {
        /// Straight pieces of the outer walls.
        var wall: [Wall]
        var body: [V3]
        var field: DistanceField
    }

    struct Wall: Sendable {
        /// Middle of the bead.
        var point: V3
        var direction: V3
        var length: Double, width: Double, height: Double
    }

    /// Distance to the nearest filled cell of a grid, 0 inside.
    struct DistanceField: Sendable {
        var low: V3, cell: V3, count: SIMD3<Int>, values: [Float]

        init(_ solid: VoxelSolid, margin: Int = 6) {
            count = SIMD3(solid.nx + 2 * margin, solid.ny + 2 * margin, solid.nz + 2 * margin)
            cell = V3(solid.dx, solid.dy, solid.dz)
            low = V3(solid.minX, solid.minY, solid.minZ) - Double(margin) * cell
            var values = [Float](repeating: 1e12, count: count.x * count.y * count.z)
            for z in 0..<solid.nz { for y in 0..<solid.ny { for x in 0..<solid.nx where solid.solid[solid.index(x, y, z)] {
                values[((z + margin) * count.y + y + margin) * count.x + x + margin] = 0
            } } }
            // Exact squared distances, one axis after the other (Felzenszwalb).
            let strides = [1, count.x, count.x * count.y], sizes = [count.x, count.y, count.z], steps = [cell.x, cell.y, cell.z]
            for axis in 0..<3 {
                let n = sizes[axis], stride = strides[axis], h = Float(steps[axis] * steps[axis])
                var line = [Float](repeating: 0, count: n), v = [Int](repeating: 0, count: n), edge = [Float](repeating: 0, count: n + 1)
                for start in values.indices where (start / stride) % n == 0 {
                    var any = false
                    for i in 0..<n { line[i] = values[start + i * stride]; if line[i] < 1e11 { any = true } }
                    guard any else { continue }
                    var k = -1
                    for q in 0..<n where line[q] < 1e11 {
                        var s = -Float.infinity
                        while k >= 0 {
                            let p = v[k]
                            s = ((line[q] + h * Float(q * q)) - (line[p] + h * Float(p * p))) / (2 * h * Float(q - p))
                            if s <= edge[k] { k -= 1 } else { break }
                        }
                        k += 1; v[k] = q; edge[k] = k == 0 ? -.infinity : s; edge[k + 1] = .infinity
                    }
                    k = 0
                    for q in 0..<n {
                        while edge[k + 1] < Float(q) { k += 1 }
                        values[start + q * stride] = h * Float((q - v[k]) * (q - v[k])) + line[v[k]]
                    }
                }
            }
            self.values = values.map { $0.squareRoot() }
        }

        func callAsFunction(_ p: V3) -> Double {
            let s = (p - low) / cell
            let x = min(max(s.x, 0), Double(count.x) - 0.001), y = min(max(s.y, 0), Double(count.y) - 0.001), z = min(max(s.z, 0), Double(count.z) - 0.001)
            let outside = simd_length((s - V3(x, y, z)) * cell)
            return outside + Double(values[(Int(z) * count.y + Int(y)) * count.x + Int(x)])
        }
    }

    /// - Parameters:
    ///   - contact: points on faces that must have been printed (loads, supports).
    static func find(printed: Printed, design: STLMesh, contact: [V3]) -> PrintAlignment? {
        let box = design.boundingBox
        let designLow = V3(box.minX, box.minY, box.minZ), designHigh = V3(box.maxX, box.maxY, box.maxZ)
        let size = simd_reduce_max(designHigh - designLow)
        guard size > 0, !printed.body.isEmpty,
              let solid = try? STLMeshPrep.voxelize(mesh: design, cellSizeMillimetres: max(size / 90, 0.5)) else { return nil }
        let inside = DistanceField(solid)
        var interior: [V3] = []
        for z in 0..<solid.nz { for y in 0..<solid.ny { for x in 0..<solid.nx where solid.solid[solid.index(x, y, z)] {
            interior.append(V3(solid.minX, solid.minY, solid.minZ) + V3(Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5) * V3(solid.dx, solid.dy, solid.dz))
        } } }
        let limit = size / 12
        func some(_ p: [V3], _ n: Int) -> [V3] {
            guard p.count > n else { return p }
            // Golden-ratio steps avoid patterns of the grid.
            return (0..<n).map { p[Int((Double($0) * 0.6180339887498949).truncatingRemainder(dividingBy: 1) * Double(p.count))] }
        }
        func cost(_ place: PrintPlacement, _ body: [V3], _ contact: [V3], _ all: [V3]) -> Double {
            var out = 0.0
            for p in body { out += min(inside(place(p)), limit) }
            var sum = out / Double(body.count)
            let back = place.rotation.transpose
            func missing(_ points: [V3]) -> Double {
                guard !points.isEmpty else { return 0 }
                var total = 0.0
                for p in points { total += min(printed.field(back * (p - place.translation)), limit) }
                return total / Double(points.count)
            }
            sum += missing(contact) + 0.25 * missing(all)
            return sum
        }
        let coarseBody = some(printed.body, 160), coarseContact = some(contact, 80), coarseAll = some(interior, 80)
        let hull = Self.extremes(printed.body)

        var directions: [V3] = []
        for x in -1...1 { for y in -1...1 { for z in -1...1 where x != 0 || y != 0 || z != 0 { directions.append(simd_normalize(V3(Double(x), Double(y), Double(z)))) } } }
        for i in 0..<90 {
            let z = 1 - (2 * Double(i) + 1) / 90, r = (1 - z * z).squareRoot(), a = Double(i) * 2.399963229728653
            directions.append(V3(r * cos(a), r * sin(a), z))
        }
        var starts = [[(cost: Double, place: PrintPlacement)]](repeating: [], count: directions.count)
        starts.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: directions.count) { d in
                let up = directions[d]
                let tilt = simd_double3x3(simd_quatd(from: V3(0, 0, 1), to: up.z < -0.9999 ? V3(0, 0, -1) : up))
                let base = up.z < -0.9999 ? simd_double3x3(diagonal: V3(1, -1, -1)) : tilt
                var best: [(cost: Double, place: PrintPlacement)] = []
                for spin in 0..<36 {
                    let rotation = base * simd_double3x3(simd_quatd(angle: Double(spin) * .pi / 18, axis: V3(0, 0, 1)))
                    var low = V3(repeating: .infinity), high = -low
                    for p in hull { let q = rotation * p; low = simd_min(low, q); high = simd_max(high, q) }
                    // Slightly larger than the design: turned away from a fitting direction.
                    guard simd_reduce_max((high - low) - (designHigh - designLow)) < 0.2 * size else { continue }
                    let options = (0..<3).map { a -> [Double] in
                        let l = designLow[a] - low[a], h = designHigh[a] - high[a]
                        return abs(l - h) < 0.04 * size ? [(l + h) / 2] : [l, (l + h) / 2, h]
                    }
                    for x in options[0] { for y in options[1] { for z in options[2] {
                        let place = PrintPlacement(rotation: rotation, translation: V3(x, y, z))
                        best.append((cost(place, coarseBody, coarseContact, coarseAll), place))
                    } } }
                    if best.count > 60 { best.sort { $0.cost < $1.cost }; best.removeLast(best.count - 6) }
                }
                best.sort { $0.cost < $1.cost }
                out[d] = Array(best.prefix(6))
            }
        }
        var chosen: [(cost: Double, place: PrintPlacement)] = []
        for start in starts.flatMap({ $0 }).sorted(by: { $0.cost < $1.cost }) where chosen.count < 24 {
            if !chosen.contains(where: { Self.isClose($0.place, start.place, degrees: 9, millimetres: size / 40) }) { chosen.append(start) }
        }
        guard !chosen.isEmpty else { return nil }
        let fineBody = some(printed.body, 1500), fineContact = some(contact, 600), fineAll = some(interior, 600)
        chosen.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: buffer.count) { i in
                var place = out[i].place, best = cost(place, fineBody, fineContact, fineAll)
                let center = printed.body.reduce(V3.zero, +) / Double(printed.body.count)
                var angle = 8 * Double.pi / 180, shift = size / 25
                while shift > size / 3000 {
                    var improved = false
                    for k in 0..<12 {
                        let axis = V3(k % 3 == 0 ? 1 : 0, k % 3 == 1 ? 1 : 0, k % 3 == 2 ? 1 : 0) * (k % 6 < 3 ? 1 : -1)
                        var next = place
                        if k < 6 {
                            // Turned about the middle of the part.
                            let pivot = place(center)
                            next.rotation = simd_double3x3(simd_quatd(angle: angle, axis: axis)) * place.rotation
                            next.translation = pivot - next.rotation * center
                        } else { next.translation += shift * axis }
                        let value = cost(next, fineBody, fineContact, fineAll)
                        if value < best - 1e-9 { best = value; place = next; improved = true }
                    }
                    if !improved { angle /= 2; shift /= 2 }
                }
                out[i] = (best, place)
            }
        }
        chosen.sort { $0.cost < $1.cost }
        let other = chosen.dropFirst().first { !Self.isClose(chosen[0].place, $0.place, degrees: 15, millimetres: size / 20) }
        let cell = simd_reduce_max(inside.cell)
        let isAmbiguous = other.map { $0.cost < chosen[0].cost + 0.12 * cell } ?? false
        let place = polish(chosen[0].place, printed: printed, design: design, reach: cell)
        let back = place.rotation.transpose
        let covered = contact.filter { printed.field(back * ($0 - place.translation)) < 1.5 * cell }.count
        return PrintAlignment(inside: Double(printed.body.filter { inside(place($0)) < 1.2 * cell }.count) / Double(printed.body.count),
                              coverage: contact.isEmpty ? 1 : Double(covered) / Double(contact.count),
                              placement: place, isAmbiguous: isAmbiguous)
    }

    /// Corner points in many directions: enough for the box in any orientation.
    private static func extremes(_ points: [V3]) -> [V3] {
        (0..<200).map { i -> V3 in
            let z = 1 - (2 * Double(i) + 1) / 200, r = (1 - z * z).squareRoot(), a = Double(i) * 2.399963229728653
            let d = V3(r * cos(a), r * sin(a), z)
            return points.max { simd_dot($0, d) < simd_dot($1, d) }!
        }
    }

    /// True if both are practically the same position.
    private static func isClose(_ a: PrintPlacement, _ b: PrintPlacement, degrees: Double, millimetres: Double) -> Bool {
        let turn = PrintPlacement(rotation: a.rotation * b.rotation.transpose)
        return turn.angleDegrees < degrees && simd_distance(a.translation, b.translation) < millimetres + 3 * degrees
    }

    /// Lays printed walls that belong to a face of the design exactly onto it.
    /// Walls elsewhere (an optimised part has many) are left out.
    private static func polish(_ start: PrintPlacement, printed: Printed, design: STLMesh, reach: Double) -> PrintPlacement {
        guard let topology = try? FacetedBRepSTEPWriter.Topology(mesh: design), printed.wall.count > 50 else { return start }
        let locator = TriangleLocator(topology.points, topology.triangles, cell: max(reach, 1))
        var place = start
        var limit = 1.2 * reach
        let step = max(1, printed.wall.count / 12_000)
        for round in 0..<30 {
            var a = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
            var used = 0, total = 0.0
            // Along a flat face the wall runs parallel to it; on a free-form surface only by chance.
            let slope = max(0.01, 0.12 * pow(0.8, Double(round)))
            let up = place.buildDirection
            let pivot = place(printed.wall[0].point)
            for i in stride(from: 0, to: printed.wall.count, by: step) {
                let sample = printed.wall[i], p = place(sample.point)
                let hit = locator.nearest(p, within: limit + 1)
                guard hit.triangle >= 0, hit.distance < limit + 1 else { continue }
                let n = locator.normals[hit.triangle], along = abs(simd_dot(n, up))
                // The bead reaches half its width beyond the path of the nozzle.
                let offset = sample.width / 2 * max(0, 1 - along * along).squareRoot() + sample.height / 2 * along
                let error = simd_dot(p - hit.point, n) + offset
                guard abs(error) < limit, abs(simd_dot(place.rotation * sample.direction, n)) < slope else { continue }
                let weight = min(sample.length, 8)
                used += 1; total += weight
                let turn = simd_cross(p - pivot, n)
                let row = [turn.x, turn.y, turn.z, n.x, n.y, n.z, -error]
                for r in 0..<6 { for c in 0..<7 { a[r][c] += weight * row[r] * row[c] } }
            }
            guard used > 40 else { return start }
            // Directions that no face holds stay as they are.
            for r in 0..<6 { a[r][r] += (r < 3 ? 0.1 : 1e-3) * total }
            guard let x = solve(a) else { return start }
            let w = V3(x[0], x[1], x[2]), angle = simd_length(w)
            if angle > 1e-12 {
                let r = simd_double3x3(simd_quatd(angle: angle, axis: w / angle))
                place.rotation = r * place.rotation
                place.translation = r * (place.translation - pivot) + pivot
            }
            place.translation += V3(x[3], x[4], x[5])
            limit = max(0.15, limit * 0.8)
        }
        return isClose(place, start, degrees: 8, millimetres: 4 * reach) ? place : start
    }

    private static func solve(_ matrix: [[Double]]) -> [Double]? {
        var a = matrix
        let n = a.count
        for i in 0..<n {
            let p = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            guard abs(a[p][i]) > 1e-12 else { return nil }
            a.swapAt(i, p)
            for r in 0..<n where r != i {
                let f = a[r][i] / a[i][i]
                for c in i...n { a[r][c] -= f * a[i][c] }
            }
        }
        return (0..<n).map { a[$0][n] / a[$0][$0] }
    }
}
