//
//  CFDStreamlineIntegrator.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

private final class CFDStreamlineProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Coarse occupancy grid so streamlines stop inside the solid body.
struct CFDBodyOccupancy: Sendable {
    var origin: SIMD3<Float>
    var dx: Float
    var dy: Float
    var dz: Float
    var nx: Int
    var ny: Int
    var nz: Int
    var solid: [Bool]

    func contains(_ p: SIMD3<Float>) -> Bool {
        let ix = Int(floor((p.x - origin.x) / dx))
        let iy = Int(floor((p.y - origin.y) / dy))
        let iz = Int(floor((p.z - origin.z) / dz))
        guard ix >= 0, iy >= 0, iz >= 0, ix < nx, iy < ny, iz < nz else { return false }
        return solid[(iz * ny + iy) * nx + ix]
    }

    /// Voxelize a closed-ish surface point cloud (surface VTK).
    /// - Parameter fillInterior: flood-fill hull interior after sealing the shell (stops cabin tunneling).
    /// - Parameter shellRadius: Chebyshev thicken of the surface shell (larger = fewer tunnels through the hull).
    static func fromSurfacePoints(
        _ points: [SIMD3<Float>],
        maxCellsPerAxis: Int = 96,
        fillInterior: Bool = true,
        shellRadius: Int = 2
    ) -> CFDBodyOccupancy? {
        guard let first = points.first else { return nil }
        var minP = first
        var maxP = first
        for p in points {
            minP = simd_min(minP, p)
            maxP = simd_max(maxP, p)
        }
        let size = maxP - minP
        // Keep padding tiny — large pad + fillInterior becomes an upstream stop box.
        let pad = max(simd_length(size) * 0.005, max(size.x, size.y, size.z) * 0.01 / Float(maxCellsPerAxis), 1e-5)
        let origin = minP - SIMD3(repeating: pad)
        let extent = size + SIMD3(repeating: 2 * pad)
        var nx = max(4, Int(ceil(Double(extent.x) / Double(max(extent.x, extent.y, extent.z)) * Double(maxCellsPerAxis))))
        var ny = max(4, Int(ceil(Double(extent.y) / Double(max(extent.x, extent.y, extent.z)) * Double(maxCellsPerAxis))))
        var nz = max(4, Int(ceil(Double(extent.z) / Double(max(extent.x, extent.y, extent.z)) * Double(maxCellsPerAxis))))
        nx = min(nx, maxCellsPerAxis)
        ny = min(ny, maxCellsPerAxis)
        nz = min(nz, maxCellsPerAxis)
        let dx = extent.x / Float(nx)
        let dy = extent.y / Float(ny)
        let dz = extent.z / Float(nz)
        let radius = max(0, shellRadius)

        var shell = [Bool](repeating: false, count: nx * ny * nz)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
        for p in points {
            let ix = min(nx - 1, max(0, Int(floor((p.x - origin.x) / dx))))
            let iy = min(ny - 1, max(0, Int(floor((p.y - origin.y) / dy))))
            let iz = min(nz - 1, max(0, Int(floor((p.z - origin.z) / dz))))
            for dk in -radius...radius {
                for dj in -radius...radius {
                    for di in -radius...radius {
                        let x = ix + di, y = iy + dj, z = iz + dk
                        guard x >= 0, y >= 0, z >= 0, x < nx, y < ny, z < nz else { continue }
                        shell[index(x, y, z)] = true
                    }
                }
            }
        }

        let solid: [Bool]
        if fillInterior {
            var exterior = [Bool](repeating: false, count: shell.count)
            var queue: [(Int, Int, Int)] = []
            func enqueue(_ x: Int, _ y: Int, _ z: Int) {
                guard x >= 0, y >= 0, z >= 0, x < nx, y < ny, z < nz else { return }
                let i = index(x, y, z)
                if shell[i] || exterior[i] { return }
                exterior[i] = true
                queue.append((x, y, z))
            }
            for x in 0..<nx {
                for y in 0..<ny {
                    enqueue(x, y, 0); enqueue(x, y, nz - 1)
                }
            }
            for x in 0..<nx {
                for z in 0..<nz {
                    enqueue(x, 0, z); enqueue(x, ny - 1, z)
                }
            }
            for y in 0..<ny {
                for z in 0..<nz {
                    enqueue(0, y, z); enqueue(nx - 1, y, z)
                }
            }
            var q = 0
            while q < queue.count {
                let (x, y, z) = queue[q]; q += 1
                enqueue(x - 1, y, z); enqueue(x + 1, y, z)
                enqueue(x, y - 1, z); enqueue(x, y + 1, z)
                enqueue(x, y, z - 1); enqueue(x, y, z + 1)
            }

            var filled = [Bool](repeating: false, count: shell.count)
            for i in 0..<filled.count where !exterior[i] {
                filled[i] = true
            }
            solid = filled
        } else {
            solid = shell
        }
        guard solid.contains(true) else { return nil }
        return CFDBodyOccupancy(origin: origin, dx: dx, dy: dy, dz: dz, nx: nx, ny: ny, nz: nz, solid: solid)
    }
}

/// RK4 streamlines on a scattered point velocity field (nearest-neighbor lookup).
struct CFDStreamlineIntegrator {
    var maxSteps: Int = 500
    var stepLengthFraction: Float = 0.012
    var minSpeed: Float = 1e-4
    /// Abort when the nearest fluid sample is farther than this (inside solid / void).
    var maxSampleDistance: Float = 0.005
    var bodyOccupancy: CFDBodyOccupancy? = nil
    /// Freestream |U| for legend clamp (nil = raw min/max).
    var freestreamSpeed: Float? = nil
    /// Unit freestream direction for coasting before the first real sample (default +X).
    var freestreamDirection: SIMD3<Float> = SIMD3(1, 0, 0)

    func integrate(
        field: VTKVolumeVelocityField,
        seeds: [SIMD3<Float>],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) -> StreamlineSet {
        let box = field.boundingBox
        let extent = max(box.max.x - box.min.x, box.max.y - box.min.y, box.max.z - box.min.z, 1e-3)
        let cellHint = max(extent / max(cbrt(Float(max(field.points.count, 1))), 1), 1e-5)
        // Immutable lookup storage is shared by all seed workers.
        let index = SpatialHash(points: field.points, cellSize: max(cellHint * 1.25, extent * 0.015))
        guard seeds.count > 1 else {
            return integrateSerial(field: field, seeds: seeds, index: index, onProgress: onProgress)
        }

        // Two workers limit extra spatial-hash memory for large volume fields.
        let workerCount = min(2, seeds.count)
        let partitions = (0..<workerCount).map { worker in
            seeds.enumerated().compactMap { index, seed in
                index % workerCount == worker ? seed : nil
            }
        }
        var partial = [StreamlineSet?](repeating: nil, count: workerCount)
        let partialLock = NSLock()
        let progressCounter = CFDStreamlineProgressCounter()
        DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
            let result = integrateSerial(field: field, seeds: partitions[worker], index: index) { _, _ in
                guard let onProgress else { return }
                onProgress(progressCounter.increment(), seeds.count)
            }
            partialLock.lock()
            partial[worker] = result
            partialLock.unlock()
        }

        var points: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var lines: [[UInt32]] = []
        for result in partial.compactMap({ $0 }) {
            let offset = UInt32(points.count)
            points.append(contentsOf: result.points)
            scalars.append(contentsOf: result.scalars)
            lines.append(contentsOf: result.lines.map { $0.map { $0 + offset } })
        }
        let rawMin = scalars.min() ?? 0
        let legendMax = Self.legendMaximum(scalars: scalars, freestreamSpeed: freestreamSpeed)
        return StreamlineSet(
            points: points,
            scalars: scalars,
            lines: lines,
            scalarLabel: ResultsColorQuantity.velocityMagnitude.title,
            scalarUnit: ResultsColorQuantity.velocityMagnitude.unit,
            minScalar: min(rawMin, legendMax),
            maxScalar: max(legendMax, rawMin + 1e-6)
        )
    }

    private func integrateSerial(
        field: VTKVolumeVelocityField,
        seeds: [SIMD3<Float>],
        index: SpatialHash,
        onProgress: (@Sendable (Int, Int) -> Void)?
    ) -> StreamlineSet {
        let box = field.boundingBox
        let extent = max(box.max.x - box.min.x, box.max.y - box.min.y, box.max.z - box.min.z, 1e-3)
        // Geometric step length in metres — NEVER multiply by |U| (that exits full-scale domains in one step).
        let stepLen = extent * stepLengthFraction
        let cellHint = max(extent / max(cbrt(Float(max(field.points.count, 1))), 1), 1e-5)
        // Prefer the explicit body-scaled limit so we do not die on the body AABB hole.
        let sampleLimit = max(maxSampleDistance, cellHint * 2.5)
        let softLimit = max(sampleLimit * 4, Float(extent) * 0.08)
        let coastDir = {
            let d = freestreamDirection
            let len = simd_length(d)
            return len > 1e-8 ? d / len : SIMD3<Float>(1, 0, 0)
        }()
        let coastVelocity: SIMD3<Float> = {
            let u = max(freestreamSpeed ?? 1, 1e-3)
            return coastDir * u
        }()

        func geometricDelta(_ velocity: SIMD3<Float>) -> SIMD3<Float> {
            let speed = simd_length(velocity)
            guard speed >= minSpeed else { return .zero }
            return (velocity / speed) * stepLen
        }

        var allPoints: [SIMD3<Float>] = []
        var allScalars: [Float] = []
        var lines: [[UInt32]] = []

        for (seedIndex, seed) in seeds.enumerated() {
            if bodyOccupancy?.contains(seed) == true {
                onProgress?(seedIndex + 1, seeds.count)
                continue
            }
            var line: [UInt32] = []
            var position = seed
            var lastVelocity = coastVelocity
            var misses = 0
            var hasRealSample = false
            var hitBody = false
            var slides = 0
            for _ in 0..<maxSteps {
                if bodyOccupancy?.contains(position) == true {
                    hitBody = true
                    break
                }
                if position.x < box.min.x || position.x > box.max.x
                    || position.y < box.min.y || position.y > box.max.y
                    || position.z < box.min.z || position.z > box.max.z {
                    break
                }

                // Both former lookups queried the same nearest point. Since
                // softLimit >= sampleLimit the fallback can be evaluated once.
                let sample = lookup(field, index: index, at: position, maxDistance: softLimit)

                let velocity: SIMD3<Float>
                let speed: Float
                if let here = sample, here.speed >= minSpeed {
                    misses = 0
                    hasRealSample = true
                    velocity = here.velocity
                    speed = here.speed
                    lastVelocity = velocity
                } else {
                    misses += 1
                    // Near the body samples often thin out — coast longer so lines can wrap.
                    if misses > 120 { break }
                    if !hasRealSample {
                        position = position + geometricDelta(lastVelocity)
                        continue
                    }
                    velocity = lastVelocity
                    speed = max(simd_length(lastVelocity), freestreamSpeed ?? 0)
                }

                let idx = UInt32(allPoints.count)
                allPoints.append(position)
                // Real speeds, not capped at 1.1 × U∞: suction peaks must stay visible.
                allScalars.append(speed)
                line.append(idx)

                let stepVelocity: SIMD3<Float>
                if misses == 0,
                   let s2 = lookup(field, index: index, at: position + 0.5 * geometricDelta(velocity), maxDistance: softLimit),
                   let s3 = lookup(field, index: index, at: position + 0.5 * geometricDelta(s2.velocity), maxDistance: softLimit),
                   let s4 = lookup(field, index: index, at: position + geometricDelta(s3.velocity), maxDistance: softLimit) {
                    stepVelocity = (velocity + 2 * s2.velocity + 2 * s3.velocity + s4.velocity) / 6
                } else {
                    stepVelocity = velocity
                }

                let delta = geometricDelta(stepVelocity)
                if simd_length(delta) < extent * 1e-5 { break }
                let next = position + delta
                var blocked = false
                var contact = next
                if let occ = bodyOccupancy {
                    let substeps = 20
                    for s in 1...substeps {
                        let t = Float(s) / Float(substeps)
                        let p = position + delta * t
                        if occ.contains(p) {
                            blocked = true
                            // Last free point along the segment (reach the hull visually).
                            contact = position + delta * (Float(s - 1) / Float(substeps))
                            break
                        }
                    }
                }
                if blocked {
                    // Prefer sliding around the body over dying on the stagnation plane.
                    if slides < 24,
                       let slid = Self.slideAroundOccupancy(
                        from: contact,
                        preferredVelocity: stepVelocity,
                        occupancy: bodyOccupancy!,
                        step: stepLen * 0.85,
                        field: field,
                        index: index,
                        softLimit: softLimit
                       ) {
                        slides += 1
                        position = slid
                        continue
                    }
                    if simd_length(contact - position) > extent * 1e-6 {
                        let cidx = UInt32(allPoints.count)
                        allPoints.append(contact)
                        allScalars.append(speed)
                        line.append(cidx)
                    }
                    hitBody = true
                    break
                }
                position = next
            }
            // Drop tiny ghost stubs, but keep short ribbons that ended on the hull
            // (otherwise the mid-body rake looks empty while edges survive).
            if line.count >= 8 || (hitBody && line.count >= 3) {
                lines.append(line)
            }
            onProgress?(seedIndex + 1, seeds.count)
        }

        let rawMin = allScalars.min() ?? 0
        let legendMax = Self.legendMaximum(scalars: allScalars, freestreamSpeed: freestreamSpeed)
        let legendMin = min(rawMin, legendMax)

        return StreamlineSet(
            points: allPoints,
            scalars: allScalars,
            lines: lines,
            scalarLabel: ResultsColorQuantity.velocityMagnitude.title,
            scalarUnit: ResultsColorQuantity.velocityMagnitude.unit,
            minScalar: legendMin,
            maxScalar: max(legendMax, legendMin + 1e-6)
        )
    }

    /// Legend top: the real speed peaks along the ribbons (99.5th percentile, so a
    /// single noisy sample cannot flatten the scale), but never below 1.1 × U∞ so
    /// a slow-only rake still shows freestream as "fast". Capping at 1.1 × U∞
    /// hid suction peaks, e.g. 64 m/s under a wing at 30 m/s read as 33 m/s.
    static func legendMaximum(scalars: [Float], freestreamSpeed: Float?) -> Float {
        let floor = freestreamSpeed.map { max($0 * 1.1, 1e-3) } ?? 0
        guard !scalars.isEmpty else { return max(floor, 1e-3) }
        return max(floor, Self.percentile(scalars, 0.995))
    }

    private static func percentile(_ values: [Float], _ p: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let t = min(1, max(0, p))
        let idx = Int((Double(sorted.count - 1) * t).rounded(.down))
        return sorted[min(idx, sorted.count - 1)]
    }

    /// Nudge off the solid and take a short tangential step so lines wrap instead of dying at the bow.
    private static func slideAroundOccupancy(
        from contact: SIMD3<Float>,
        preferredVelocity: SIMD3<Float>,
        occupancy: CFDBodyOccupancy,
        step: Float,
        field: VTKVolumeVelocityField,
        index: SpatialHash,
        softLimit: Float
    ) -> SIMD3<Float>? {
        let speed = max(simd_length(preferredVelocity), 1e-6)
        let flow = preferredVelocity / speed
        // Build a rough local frame perpendicular to flow.
        let helper: SIMD3<Float> = abs(flow.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
        let side = simd_normalize(simd_cross(flow, helper))
        let up = simd_normalize(simd_cross(side, flow))
        let radii: [Float] = [0.35, 0.7, 1.1, 1.6].map { $0 * step }
        let angles: [Float] = [0, 0.785, 1.57, 2.356, 3.1416, 3.927, 4.712, 5.498]

        for r in radii {
            for a in angles {
                let offset = side * (r * cos(a)) + up * (r * sin(a))
                let candidate = contact + offset
                guard !occupancy.contains(candidate) else { continue }
                // Prefer samples that still look like fluid near the wall.
                let sample = index.nearest(to: candidate)
                guard let sample, sample.distance <= softLimit,
                      sample.index < field.velocities.count else { continue }
                let v = field.velocities[sample.index]
                guard simd_length(v) > 1e-6 else { continue }
                let next = candidate + simd_normalize(v) * step
                if occupancy.contains(next) { continue }
                return next
            }
        }
        return nil
    }

    private func lookup(
        _ field: VTKVolumeVelocityField,
        index: SpatialHash,
        at point: SIMD3<Float>,
        maxDistance: Float
    ) -> (velocity: SIMD3<Float>, speed: Float)? {
        guard let hit = index.nearest(to: point),
              hit.index < field.velocities.count,
              hit.distance <= maxDistance else { return nil }
        let v = field.velocities[hit.index]
        let speed = simd_length(v)
        guard speed.isFinite else { return nil }
        return (v, speed)
    }
}

/// Uniform grid hash for nearest-neighbor queries on scattered VTK points.
private struct SpatialHash {
    let points: [SIMD3<Float>]
    let cellSize: Float
    let origin: SIMD3<Float>
    private var buckets: [Int: [Int]] = [:]

    init(points: [SIMD3<Float>], cellSize: Float) {
        self.points = points
        self.cellSize = max(cellSize, 1e-6)
        let minP = points.reduce(SIMD3<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
        self.origin = minP
        for (idx, p) in points.enumerated() {
            let key = hash(p)
            buckets[key, default: []].append(idx)
        }
    }

    func nearest(to point: SIMD3<Float>) -> (index: Int, distance: Float)? {
        let base = cell(point)
        var best: Int?
        var bestDist = Float.greatestFiniteMagnitude
        for dx in -1...1 {
            for dy in -1...1 {
                for dz in -1...1 {
                    let key = hashKey(base.x + dx, base.y + dy, base.z + dz)
                    guard let candidates = buckets[key] else { continue }
                    for idx in candidates {
                        let d = simd_length_squared(points[idx] - point)
                        if d < bestDist {
                            bestDist = d
                            best = idx
                        }
                    }
                }
            }
        }
        guard let best else { return nil }
        return (best, sqrt(bestDist))
    }

    private func cell(_ p: SIMD3<Float>) -> SIMD3<Int> {
        let q = (p - origin) / cellSize
        return SIMD3(Int(floor(q.x)), Int(floor(q.y)), Int(floor(q.z)))
    }

    private func hash(_ p: SIMD3<Float>) -> Int {
        let c = cell(p)
        return hashKey(c.x, c.y, c.z)
    }

    private func hashKey(_ x: Int, _ y: Int, _ z: Int) -> Int {
        x &* 73856093 &+ y &* 19349663 &+ z &* 83492791
    }
}
