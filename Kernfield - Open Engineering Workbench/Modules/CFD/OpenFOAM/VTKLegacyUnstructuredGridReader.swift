//
//  VTKLegacyUnstructuredGridReader.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum VTKUnstructuredReaderError: LocalizedError, Equatable {
    case unreadable
    case unsupportedDataset
    case noPoints
    case noVelocity
    case truncatedPoints(expectedValues: Int, actualValues: Int)

    var errorDescription: String? {
        switch self {
        case .unreadable: return L("Could not read volume VTK file.")
        case .unsupportedDataset: return L("Only VTK UNSTRUCTURED_GRID files are supported for streamlines.")
        case .noPoints: return L("Volume VTK has no POINTS.")
        case .noVelocity: return L("Volume VTK has no point/cell velocity field U.")
        case .truncatedPoints(let expected, let actual):
            return L("Volume VTK is incomplete: expected \(expected) point values, found \(actual). Rebuild the volume preview.")
        }
    }
}

struct VTKVolumeVelocityField: Equatable, Sendable {
    var points: [SIMD3<Float>]
    /// Velocity vector per point (same count as `points`).
    var velocities: [SIMD3<Float>]
    /// Optional kinematic pressure `p` per point (OpenFOAM incompressible).
    var pressures: [Float]? = nil

    var boundingBox: (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard let first = points.first else {
            return (.zero, .zero)
        }
        return points.reduce(into: (first, first)) { acc, p in
            acc.0 = simd_min(acc.0, p)
            acc.1 = simd_max(acc.1, p)
        }
    }
}

/// Legacy VTK UNSTRUCTURED_GRID reader — points plus point velocity (and
/// pressure) for streamline seeding. Reads ASCII and BINARY files.
///
/// The most recently parsed file is cached by path, size and modification
/// date, so re-seeding streamlines or moving the midplane does not parse the
/// whole volume again.
struct VTKLegacyUnstructuredGridReader {
    func readVelocityField(
        from url: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> VTKVolumeVelocityField {
        let key = VTKVolumeFieldCache.Key(url: url)
        if let key, let cached = VTKVolumeFieldCache.shared.value(for: key) {
            onProgress?(1)
            return cached
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw VTKUnstructuredReaderError.unreadable
        }
        let field = try parse(data: data, onProgress: onProgress)
        if let key { VTKVolumeFieldCache.shared.store(field, for: key) }
        return field
    }

    func parse(
        _ text: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> VTKVolumeVelocityField {
        var scanner = VTKLegacyScanner(text: text)
        return try build(from: VTKLegacyDocument.parse(&scanner, onProgress: onProgress))
    }

    func parse(
        data: Data,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> VTKVolumeVelocityField {
        var scanner = VTKLegacyScanner(data: data)
        return try build(from: VTKLegacyDocument.parse(&scanner, onProgress: onProgress))
    }

    private func build(from document: VTKLegacyDocument) throws -> VTKVolumeVelocityField {
        guard document.dataset.contains("UNSTRUCTURED_GRID") else {
            throw VTKUnstructuredReaderError.unsupportedDataset
        }
        guard let count = document.declaredPointCount, count > 0 else {
            throw VTKUnstructuredReaderError.noPoints
        }
        let expectedValues = count * 3
        guard document.pointValues.count >= expectedValues else {
            throw VTKUnstructuredReaderError.truncatedPoints(
                expectedValues: expectedValues,
                actualValues: document.pointValues.count
            )
        }
        let coordinates = document.pointValues
        var points: [SIMD3<Float>] = []
        points.reserveCapacity(count)
        for k in 0..<count {
            points.append(SIMD3(coordinates[3 * k], coordinates[3 * k + 1], coordinates[3 * k + 2]))
        }

        guard let velocity = document.array(named: "U", in: .point),
              velocity.components == 3,
              velocity.values.count >= count * 3 else {
            throw VTKUnstructuredReaderError.noVelocity
        }
        var velocities: [SIMD3<Float>] = []
        velocities.reserveCapacity(count)
        let u = velocity.values
        for k in 0..<count {
            velocities.append(SIMD3(u[3 * k], u[3 * k + 1], u[3 * k + 2]))
        }

        let pressureArray = document.pointArrays.last {
            ($0.name == "p" || $0.name.lowercased() == "pressure") && $0.components == 1
        }
        let pressures = pressureArray.flatMap { $0.values.count >= count ? Array($0.values.prefix(count)) : nil }
        return VTKVolumeVelocityField(points: points, velocities: velocities, pressures: pressures)
    }
}

/// Keeps the last parsed volume field in memory (one entry).
final class VTKVolumeFieldCache: @unchecked Sendable {
    struct Key: Equatable {
        var path: String
        var size: Int64
        var modified: Date

        init?(url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.path = url.standardizedFileURL.path
            self.size = size
            self.modified = modified
        }
    }

    static let shared = VTKVolumeFieldCache()

    private let lock = NSLock()
    private var entry: (key: Key, field: VTKVolumeVelocityField)?

    func value(for key: Key) -> VTKVolumeVelocityField? {
        lock.lock(); defer { lock.unlock() }
        guard let entry, entry.key == key else { return nil }
        return entry.field
    }

    func store(_ field: VTKVolumeVelocityField, for key: Key) {
        lock.lock(); defer { lock.unlock() }
        entry = (key, field)
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        entry = nil
    }
}
