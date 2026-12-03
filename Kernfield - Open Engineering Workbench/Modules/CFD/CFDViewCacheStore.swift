//
//  CFDViewCacheStore.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Saves every computed CFD view (surface, streamlines, midplane, vortices)
/// inside its case folder, so reopening a case or a project shows them at once
/// and archiving the case keeps them with the results. A new solve on the case
/// clears them, because they would no longer match the fields.
enum CFDViewCacheStore {
    static let folderName = "kernfield-views"
    private static let version = 1

    static func url(casePath: String, mode: CFDPreviewMode) -> URL {
        URL(fileURLWithPath: casePath)
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("\(mode.rawValue).plist")
    }

    static func save(_ mesh: ResultsMeshData, mode: CFDPreviewMode, casePath: String) throws {
        let target = url(casePath: casePath, mode: mode)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(StoredMesh(mesh)).write(to: target, options: .atomic)
    }

    static func load(mode: CFDPreviewMode, casePath: String) -> ResultsMeshData? {
        guard let data = try? Data(contentsOf: url(casePath: casePath, mode: mode)),
              let stored = try? PropertyListDecoder().decode(StoredMesh.self, from: data),
              stored.version == version else { return nil }
        return stored.mesh
    }

    static func clear(casePath: String) {
        try? FileManager.default.removeItem(
            at: URL(fileURLWithPath: casePath).appendingPathComponent(folderName, isDirectory: true)
        )
    }

    // MARK: - Compact storage (raw float/int blobs instead of per-element plist nodes)

    private struct StoredMesh: Codable {
        var version = CFDViewCacheStore.version
        var vertices: Data
        var displacements: Data?
        var scalars: Data
        var indices: Data
        var scalarLabel: String
        var scalarUnit: String
        var minScalar: Float
        var maxScalar: Float
        var colormap: String
        var streamlines: StoredStreamlines?
        var claySurface: Bool
        var shellOpacity: Float
        var solidVertexMask: Data?
        var overlays: [StoredMesh]

        init(_ mesh: ResultsMeshData) {
            vertices = Blob.pack(mesh.vertices)
            displacements = mesh.displacements.map(Blob.pack)
            scalars = Blob.pack(mesh.scalars)
            indices = Blob.pack(mesh.indices)
            scalarLabel = mesh.scalarLabel
            scalarUnit = mesh.scalarUnit
            minScalar = mesh.minScalar
            maxScalar = mesh.maxScalar
            colormap = mesh.colormapStyle.rawValue
            streamlines = mesh.streamlines.map(StoredStreamlines.init)
            claySurface = mesh.claySurface
            shellOpacity = mesh.shellOpacity
            solidVertexMask = mesh.solidVertexMask.map { Data($0.map { $0 ? 1 : 0 }) }
            overlays = mesh.overlayMeshes.map(StoredMesh.init)
        }

        var mesh: ResultsMeshData {
            var mesh = ResultsMeshData(
                vertices: Blob.points(vertices),
                displacements: displacements.map(Blob.points),
                scalars: Blob.floats(scalars),
                indices: Blob.uints(indices),
                scalarLabel: scalarLabel,
                scalarUnit: scalarUnit,
                minScalar: minScalar,
                maxScalar: maxScalar,
                colormapStyle: FieldColormapStyle(rawValue: colormap) ?? .sequential
            )
            mesh.streamlines = streamlines?.set
            mesh.claySurface = claySurface
            mesh.shellOpacity = shellOpacity
            mesh.solidVertexMask = solidVertexMask.map { $0.map { $0 != 0 } }
            mesh.overlayMeshes = overlays.map(\.mesh)
            return mesh
        }
    }

    private struct StoredStreamlines: Codable {
        var points: Data
        var scalars: Data
        var lineLengths: Data
        var lineIndices: Data
        var scalarLabel: String
        var scalarUnit: String
        var minScalar: Float
        var maxScalar: Float
        var tubeRadiusMetres: Float

        init(_ set: StreamlineSet) {
            points = Blob.pack(set.points)
            scalars = Blob.pack(set.scalars)
            lineLengths = Blob.pack(set.lines.map { UInt32($0.count) })
            lineIndices = Blob.pack(set.lines.flatMap { $0 })
            scalarLabel = set.scalarLabel
            scalarUnit = set.scalarUnit
            minScalar = set.minScalar
            maxScalar = set.maxScalar
            tubeRadiusMetres = set.tubeRadiusMetres
        }

        var set: StreamlineSet {
            let flat = Blob.uints(lineIndices)
            var lines: [[UInt32]] = []
            var cursor = 0
            for length in Blob.uints(lineLengths).map(Int.init) where cursor + length <= flat.count {
                lines.append(Array(flat[cursor..<(cursor + length)]))
                cursor += length
            }
            return StreamlineSet(
                points: Blob.points(points),
                scalars: Blob.floats(scalars),
                lines: lines,
                scalarLabel: scalarLabel,
                scalarUnit: scalarUnit,
                minScalar: minScalar,
                maxScalar: maxScalar,
                tubeRadiusMetres: tubeRadiusMetres
            )
        }
    }

    private enum Blob {
        static func pack<T>(_ values: [T]) -> Data {
            values.withUnsafeBufferPointer { Data(buffer: $0) }
        }

        static func pack(_ points: [SIMD3<Float>]) -> Data {
            pack(points.flatMap { [$0.x, $0.y, $0.z] })
        }

        static func floats(_ data: Data) -> [Float] { array(data) }
        static func uints(_ data: Data) -> [UInt32] { array(data) }

        static func points(_ data: Data) -> [SIMD3<Float>] {
            let flat = floats(data)
            return stride(from: 0, to: flat.count - flat.count % 3, by: 3).map { SIMD3(flat[$0], flat[$0 + 1], flat[$0 + 2]) }
        }

        private static func array<T>(_ data: Data) -> [T] {
            let count = data.count / MemoryLayout<T>.stride
            return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                _ = data.copyBytes(to: buffer)
                initialized = count
            }
        }
    }
}
