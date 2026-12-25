//
//  STEPDisplaySurface.swift
//  Kernfield - Open Engineering Workbench
//
//  Fine display surface of an imported STEP, stored next to its work mesh.
//  The 3D views draw it instead of the work mesh; picking, selections and
//  the solvers keep using the work mesh.
//

import Foundation
import simd

struct STEPDisplaySurface: Sendable {
    /// Triangle ranges of the parts in `triangles`; normals are smoothed per part.
    var partOffsets: [Int]
    /// Binary-STL triangle records (50 bytes each), in work-mesh units.
    var triangles: Data
    /// Names from the STEP product structure; empty in files up to 1.13.
    var partNames: [String] = []

    var triangleCount: Int { triangles.count / 50 }

    /// Above this the view keeps the simplified work mesh.
    static let maximumTriangles = 6_000_000
    private static let magic = Data("KFSD0001".utf8)
    /// As above, plus the length and the JSON text of the part names behind the offsets.
    private static let magicWithNames = Data("KFSD0002".utf8)

    static func url(forSTL url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("stepdisplay") }

    static let readyNotification = Notification.Name("KernfieldSTEPDisplayReady")

    // MARK: File

    func write(to url: URL) throws {
        var data = partNames.isEmpty ? Self.magic : Self.magicWithNames
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(partOffsets.count))
        partOffsets.forEach { append(UInt32($0)) }
        if !partNames.isEmpty {
            let names = try JSONEncoder().encode(partNames)
            append(UInt32(names.count))
            data.append(names)
        }
        data.append(triangles)
        try data.write(to: url, options: .atomic)
    }

    static func read(_ url: URL) -> STEPDisplaySurface? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 12,
              data.prefix(8) == magic || data.prefix(8) == magicWithNames else { return nil }
        let hasNames = data.prefix(8) == magicWithNames
        func value(_ index: Int) -> Int {
            Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8 + index * 4, as: UInt32.self) }))
        }
        let count = value(0)
        var start = 12 + count * 4
        guard count >= 2, count < 10_000_000, data.count >= start + (hasNames ? 4 : 0) else { return nil }
        var names: [String] = []
        if hasNames {
            let end = start + 4 + value(1 + count)
            guard data.count >= end, let decoded = try? JSONDecoder().decode([String].self, from: data.subdata(in: (start + 4)..<end)) else { return nil }
            names = decoded
            start = end
        }
        guard (data.count - start) % 50 == 0 else { return nil }
        let offsets = (1...count).map(value)
        let triangles = data.subdata(in: start..<data.count)
        guard offsets.first == 0, offsets.last == triangles.count / 50, zip(offsets, offsets.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        return STEPDisplaySurface(partOffsets: offsets, triangles: triangles, partNames: names)
    }

    // MARK: Creation

    /// Kept parts of an assembly preview, mirrored copies included, scaled
    /// like the work mesh.
    static func make(structure: STEPAssemblyStructure, selection: STEPAssemblySelection, unitScale: Double) throws -> STEPDisplaySurface {
        let data = try Data(contentsOf: structure.previewSTLURL, options: .mappedIfSafe)
        guard data.count >= 84 else { throw STLAnalyzerError.unreadable }
        let source = structure.partTriangleOffsets
        let states = selection.partStates(in: structure)
        var offsets = [0], names: [String] = []
        var output = Data()
        output.reserveCapacity(data.count)
        for part in structure.parts.indices where states[part].included && source[part + 1] > source[part] {
            let range = (84 + source[part] * 50)..<(84 + source[part + 1] * 50)
            guard range.upperBound <= data.count else { throw STLAnalyzerError.unreadable }
            let body = data.subdata(in: range)
            output.append(transformed(body) { $0 * Float(unitScale) })
            offsets.append(output.count / 50)
            names.append(structure.parts[part].name)
            if states[part].mirrored {
                let axis = selection.mirrorPlane.axis.index
                let offset = Float(selection.mirrorPlane.offset)
                output.append(transformed(body, flips: true) { p in
                    var q = p
                    q[axis] = 2 * offset - p[axis]
                    return q * Float(unitScale)
                })
                offsets.append(output.count / 50)
                names.append(L("\(structure.parts[part].name) (mirrored)"))
            }
        }
        guard offsets.count >= 2 else { throw STLAnalyzerError.emptyMesh }
        return STEPDisplaySurface(partOffsets: offsets, triangles: output, partNames: names)
    }

    /// Moves the corners of STL records; `flips` keeps the winding outward after mirroring.
    private static func transformed(_ body: Data, flips: Bool = false, _ change: (SIMD3<Float>) -> SIMD3<Float>) -> Data {
        var result = Data(body)
        result.withUnsafeMutableBytes { raw in
            for triangle in 0..<(raw.count / 50) {
                let base = triangle * 50 + 12
                var corners = [SIMD3<Float>](repeating: .zero, count: 3)
                for v in 0..<3 {
                    for axis in 0..<3 {
                        corners[v][axis] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + (v * 3 + axis) * 4, as: UInt32.self)))
                    }
                    corners[v] = change(corners[v])
                }
                if flips { corners.swapAt(1, 2) }
                for v in 0..<3 {
                    for axis in 0..<3 {
                        raw.storeBytes(of: corners[v][axis].bitPattern.littleEndian, toByteOffset: base + (v * 3 + axis) * 4, as: UInt32.self)
                    }
                }
            }
        }
        return result
    }

    /// Tessellates the STEP master once more with OpenCASCADE, only for
    /// display, and scales it onto the work mesh. For projects imported
    /// before the display surface was kept.
    static func tessellate(masterURL: URL, selection: STEPAssemblySelection?, workBounds: STLBoundingBox) throws -> STEPDisplaySurface? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-display-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: output) }
        // Chord error of a thousandth of the size and 10° per facet.
        var options = STEPTessellationOptions.medium
        options.characteristicLengthMaxMillimetres = diagonal(workBounds) / 200
        options.minimumElementsPerTwoPi = 36
        try OCCSTEPTessellator.tessellate(masterURL: masterURL, outputSTL: output, options: options, selection: selection)
        let data = try Data(contentsOf: output)
        guard data.count > 84 else { return nil }
        let count = (data.count - 84) / 50
        var surface = STEPDisplaySurface(partOffsets: [0, count], triangles: data.subdata(in: 84..<(84 + count * 50)))
        guard let bounds = surface.bounds, diagonal(bounds) > 0 else { return nil }
        let scale = diagonal(workBounds) / diagonal(bounds)
        if abs(scale - 1) > 1e-3 { surface.triangles = transformed(surface.triangles) { $0 * Float(scale) } }
        return surface.matches(workBounds) ? surface : nil
    }

    // MARK: Check and drawing

    /// Triangle corners, three per triangle.
    var corners: [SIMD3<Float>] {
        triangles.withUnsafeBytes { raw in
            (0..<(raw.count / 50 * 3)).map { i in
                let at = i / 3 * 50 + 12 + i % 3 * 12
                func value(_ axis: Int) -> Float { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4 * axis, as: UInt32.self))) }
                return SIMD3(value(0), value(1), value(2))
            }
        }
    }

    var bounds: STLBoundingBox? {
        guard triangleCount > 0 else { return nil }
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        triangles.withUnsafeBytes { raw in
            for triangle in 0..<(raw.count / 50) {
                for v in 0..<3 {
                    var p = SIMD3<Float>()
                    for axis in 0..<3 {
                        p[axis] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: triangle * 50 + 12 + (v * 3 + axis) * 4, as: UInt32.self)))
                    }
                    low = simd_min(low, p)
                    high = simd_max(high, p)
                }
            }
        }
        return STLBoundingBox(minX: Double(low.x), maxX: Double(high.x), minY: Double(low.y), maxY: Double(high.y), minZ: Double(low.z), maxZ: Double(high.z))
    }

    /// Whether this surface lies where the work mesh lies. A work mesh that
    /// was moved, scaled or cut afterwards must not be shown as the old STEP.
    func matches(_ work: STLBoundingBox) -> Bool {
        guard let bounds else { return false }
        let tolerance = 0.01 * Self.diagonal(work)
        return (0..<3).allSatisfy { abs(bounds.lower($0) - work.lower($0)) <= tolerance && abs(bounds.upper($0) - work.upper($0)) <= tolerance }
    }

    private static func diagonal(_ box: STLBoundingBox) -> Double {
        simd_length(SIMD3(box.maxX - box.minX, box.maxY - box.minY, box.maxZ - box.minZ))
    }

    /// One indexed mesh of all parts with smooth normals and crisp edges.
    func displayMesh() -> STEPPartDisplayMesh {
        let count = partOffsets.count - 1
        let meshes = UnsafeMutableBufferPointer<STEPPartDisplayMesh?>.allocate(capacity: count)
        meshes.initialize(repeating: nil)
        defer { meshes.deinitialize(); meshes.deallocate() }
        // Same pattern as the import viewer: every iteration writes its own slot.
        nonisolated(unsafe) let slots = meshes
        DispatchQueue.concurrentPerform(iterations: count) { part in
            slots[part] = STEPPartDisplayMesh.build(stlTriangles: triangles, range: partOffsets[part]..<partOffsets[part + 1])
        }
        var result = STEPPartDisplayMesh(positions: [], normals: [], indices: [], boundsMin: SIMD3(repeating: .infinity), boundsMax: SIMD3(repeating: -.infinity))
        for mesh in meshes.compactMap({ $0 }) where !mesh.isEmpty {
            let base = UInt32(result.positions.count)
            result.positions += mesh.positions
            result.normals += mesh.normals
            result.indices += mesh.indices.map { $0 + base }
            result.boundsMin = simd_min(result.boundsMin, mesh.boundsMin)
            result.boundsMax = simd_max(result.boundsMax, mesh.boundsMax)
        }
        return result
    }
}
