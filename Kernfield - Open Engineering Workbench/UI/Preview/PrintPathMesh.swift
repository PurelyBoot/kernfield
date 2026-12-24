//
//  PrintPathMesh.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SceneKit
import simd

/// Surface of every bead of a print, as wide and high as the slicer laid it.
/// Beads are stored in printing order, so a part can be shown up to any layer.
struct PrintPathMesh: Sendable {
    struct Chunk: Sendable {
        /// x y z, normal, linear colour.
        var vertices: [Float] = []
        var indices: [UInt32] = []
        /// Triangles in this chunk up to and including a layer.
        var layerEnds: [(layer: Int, triangles: Int)] = []

        func triangles(upTo layer: Int) -> Int { layerEnds.last { $0.layer <= layer }?.triangles ?? 0 }
    }

    var chunks: [Chunk] = []
    /// Height of the top of every layer above the bed [mm].
    var layerTops: [Double] = []
    var beadCount = 0
    var lineWidth = 0.45

    static let floatsPerVertex = 9
    static func color(_ role: PrintToolpath.Role) -> NSColor {
        switch role {
        case .outerWall: return NSColor(srgbRed: 1, green: 0.49, blue: 0.22, alpha: 1)
        case .solid: return NSColor(srgbRed: 0.96, green: 0.78, blue: 0.25, alpha: 1)
        case .infill: return NSColor(srgbRed: 0.69, green: 0.19, blue: 0.16, alpha: 1)
        case .support, .helper: return NSColor(srgbRed: 0.35, green: 0.65, blue: 0.45, alpha: 1)
        }
    }

    init(_ path: PrintToolpath, placement: PrintPlacement, chunkVertices: Int = 400_000) {
        let r = placement.rotation, t = SIMD3<Float>(placement.translation)
        let turn = simd_float3x3(SIMD3<Float>(r.columns.0), SIMD3<Float>(r.columns.1), SIMD3<Float>(r.columns.2))
        let colors = [PrintToolpath.Role.outerWall, .solid, .infill, .support, .helper].map { role -> SIMD3<Float> in
            let c = Self.color(role)
            func linear(_ v: CGFloat) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
            return SIMD3(linear(c.redComponent), linear(c.greenComponent), linear(c.blueComponent))
        }
        let heights = Set(path.segments.map { Int(($0.end.z * 200).rounded()) }).sorted()
        layerTops = heights.map { Double($0) / 200 }
        let number = Dictionary(uniqueKeysWithValues: heights.enumerated().map { ($0.element, $0.offset) })
        lineWidth = GCodeToolpathReconstructor.lineWidth(path.segments)

        // Cross-section: flat top and bottom, bulging sides.
        let profile: [(side: Float, height: Float, normal: SIMD2<Float>)] = [
            (1, 0, SIMD2(1, 0)), (0.62, 1, simd_normalize(SIMD2(0.35, 1))), (-0.62, 1, simd_normalize(SIMD2(-0.35, 1))),
            (-1, 0, SIMD2(-1, 0)), (-0.62, -1, simd_normalize(SIMD2(-0.35, -1))), (0.62, -1, simd_normalize(SIMD2(0.35, -1)))
        ]
        let sides = UInt32(profile.count)
        var chunk = Chunk(), layer = -1

        func close() {
            guard !chunk.indices.isEmpty else { return }
            chunk.layerEnds.append((max(layer, 0), chunk.indices.count / 3))
            chunks.append(chunk)
            chunk = Chunk()
        }
        /// Ring of points around the path; `out` points to the right of it, longer in corners.
        func ring(_ p: SIMD3<Float>, out: SIMD3<Float>, _ s: PrintToolpath.Segment) -> UInt32 {
            let base = UInt32(chunk.vertices.count / Self.floatsPerVertex)
            let center = p - SIMD3(0, 0, s.height / 2), flat = simd_normalize(out), color = colors[Int(s.role.rawValue)]
            for c in profile {
                let q = turn * (center + out * (c.side * s.width / 2) + SIMD3(0, 0, c.height * s.height / 2)) + t
                let n = turn * (flat * c.normal.x + SIMD3(0, 0, c.normal.y))
                chunk.vertices.append(contentsOf: [q.x, q.y, q.z, n.x, n.y, n.z, color.x, color.y, color.z])
            }
            return base
        }
        func cap(_ base: UInt32, atStart: Bool) {
            for k in 1..<(sides - 1) { chunk.indices.append(contentsOf: atStart ? [base, base + k, base + k + 1] : [base, base + k + 1, base + k]) }
        }
        func right(_ s: PrintToolpath.Segment) -> SIMD3<Float>? {
            let d = s.end - s.start, l = simd_length(SIMD2(d.x, d.y))
            return l > 1e-5 ? SIMD3(d.y / l, -d.x / l, 0) : nil
        }

        var i = 0
        let segments = path.segments
        while i < segments.count {
            guard right(segments[i]) != nil else { i += 1; continue }
            // One bead: moves that follow each other without lifting off.
            var bead = [segments[i]]
            i += 1
            while i < segments.count, let last = bead.last {
                let next = segments[i]
                guard simd_distance_squared(next.start, last.end) < 1e-6, next.role == last.role, abs(next.height - last.height) < 0.01,
                      abs(next.end.z - last.end.z) < 0.02 else { break }
                i += 1
                guard let a = right(last), let b = right(next) else { continue }
                // Points on a straight line add nothing.
                if simd_dot(a, b) > 0.99995, abs(next.width - last.width) < 0.02 { bead[bead.count - 1].end = next.end } else { bead.append(next) }
            }
            let current = number[Int((bead[0].end.z * 200).rounded())] ?? 0
            if current != layer {
                if layer >= 0, !chunk.indices.isEmpty { chunk.layerEnds.append((layer, chunk.indices.count / 3)) }
                layer = current
            }
            if chunk.vertices.count / Self.floatsPerVertex > chunkVertices { close() }
            beadCount += 1
            var previous: UInt32 = 0
            for (k, s) in bead.enumerated() {
                let out = right(s)!
                if k == 0 { previous = ring(s.start, out: out, s); cap(previous, atStart: true) }
                var end = out, turns = false
                if k + 1 < bead.count {
                    let after = right(bead[k + 1])!, half = simd_length(out + after) / 2
                    if half > 0.45 { end = simd_normalize(out + after) / half } else { turns = true }
                }
                let base = ring(s.end, out: end, s)
                for a in 0..<sides {
                    let b = (a + 1) % sides
                    chunk.indices.append(contentsOf: [previous + a, base + a, base + b, previous + a, base + b, previous + b])
                }
                previous = base
                if turns {
                    // Sharp turn: the bead ends and starts again.
                    cap(base, atStart: false)
                    previous = ring(s.end, out: right(bead[k + 1])!, bead[k + 1])
                    cap(previous, atStart: true)
                }
            }
            cap(previous, atStart: false)
        }
        close()
    }

    var triangleCount: Int { chunks.reduce(0) { $0 + $1.indices.count / 3 } }
}

/// The drawn beads; the layer limit changes without building anything again.
@MainActor
final class PrintPathNode {
    let node = SCNNode()
    let beadCount: Int
    private var parts: [(chunk: PrintPathMesh.Chunk, node: SCNNode, element: SCNGeometryElement)] = []
    private var shown = Int.max

    init(_ mesh: PrintPathMesh) {
        beadCount = mesh.beadCount
        let material = SCNMaterial()
        material.diffuse.contents = NSColor.white
        material.specular.contents = NSColor(white: 0.18, alpha: 1)
        material.shininess = 0.3
        material.lightingModel = .blinn
        node.name = "print-paths"
        for chunk in mesh.chunks {
            let stride = PrintPathMesh.floatsPerVertex * MemoryLayout<Float>.size
            let data = chunk.vertices.withUnsafeBufferPointer { Data(buffer: $0) }
            func source(_ semantic: SCNGeometrySource.Semantic, _ offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: data, semantic: semantic, vectorCount: chunk.vertices.count / PrintPathMesh.floatsPerVertex, usesFloatComponents: true,
                                  componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: offset * MemoryLayout<Float>.size, dataStride: stride)
            }
            let element = SCNGeometryElement(data: chunk.indices.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: .triangles,
                                             primitiveCount: chunk.indices.count / 3, bytesPerIndex: MemoryLayout<UInt32>.size)
            let geometry = SCNGeometry(sources: [source(.vertex, 0), source(.normal, 3), source(.color, 6)], elements: [element])
            geometry.materials = [material]
            let child = SCNNode(geometry: geometry)
            node.addChildNode(child)
            parts.append((PrintPathMesh.Chunk(layerEnds: chunk.layerEnds), child, element))
        }
    }

    func show(upTo layer: Int) {
        guard layer != shown else { return }
        shown = layer
        for part in parts {
            let count = part.chunk.triangles(upTo: layer)
            part.node.isHidden = count == 0
            part.element.primitiveRange = count == part.element.primitiveCount ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: count)
        }
    }
}

/// Keeps the beads of the part shown last; several views draw the same one.
actor PrintPathCache {
    static let shared = PrintPathCache()
    private var last: (source: PrintPathSource, task: Task<PrintPathMesh, Error>)?

    func mesh(for source: PrintPathSource) async throws -> PrintPathMesh {
        if let last, last.source == source { return try await last.task.value }
        let task = Task.detached(priority: .userInitiated) {
            let loaded = try source.load()
            return PrintPathMesh(loaded.path, placement: loaded.placement)
        }
        last = (source, task)
        do { return try await task.value } catch {
            if last?.source == source { last = nil }
            throw error
        }
    }
}
