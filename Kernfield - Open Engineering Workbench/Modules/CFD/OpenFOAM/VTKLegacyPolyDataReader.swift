//
//  VTKLegacyPolyDataReader.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum VTKLegacyReaderError: LocalizedError, Equatable {
    case unreadable
    case unsupportedDataset
    case noPoints
    case noCells

    var errorDescription: String? {
        switch self {
        case .unreadable: return L("Could not read VTK file.")
        case .unsupportedDataset: return L("Only VTK POLYDATA files are supported.")
        case .noPoints: return L("VTK file has no POINTS.")
        case .noCells: return L("VTK file has no polygons/triangles.")
        }
    }
}

struct VTKPolyData: Equatable, Sendable {
    var points: [SIMD3<Float>]
    var indices: [UInt32]
    /// Open polyline connectivity (streamlines): each inner array is ordered point indices.
    var polylines: [[UInt32]] = []
    /// Point-data scalars keyed by field name (e.g. "p", "U").
    var pointScalars: [String: [Float]]
    /// Cell-data scalars keyed by field name.
    var cellScalars: [String: [Float]]
    /// The original polygons (point indices), only when the reader was asked
    /// to keep them (`keepsPolygons`), e.g. to draw mesh cells with their edges.
    var polygons: [[UInt32]] = []

    /// Several patch surfaces as one: points appended, connectivity
    /// offset; only fields present on every part with matching sizes survive.
    static func merged(_ parts: [VTKPolyData]) -> VTKPolyData {
        guard var result = parts.first else {
            return VTKPolyData(points: [], indices: [], pointScalars: [:], cellScalars: [:])
        }
        for part in parts.dropFirst() {
            let offset = UInt32(result.points.count)
            let cellOffset = result.indices.count / 3
            result.points += part.points
            result.indices += part.indices.map { $0 + offset }
            result.polylines += part.polylines.map { $0.map { $0 + offset } }
            result.polygons += part.polygons.map { $0.map { $0 + offset } }
            result.pointScalars = result.pointScalars.reduce(into: [:]) { merged, field in
                if let more = part.pointScalars[field.key], more.count == part.points.count,
                   field.value.count == Int(offset) {
                    merged[field.key] = field.value + more
                }
            }
            result.cellScalars = result.cellScalars.reduce(into: [:]) { merged, field in
                if let more = part.cellScalars[field.key], more.count == part.indices.count / 3,
                   field.value.count == cellOffset {
                    merged[field.key] = field.value + more
                }
            }
        }
        return result
    }

    func meshData(
        preferredScalar: ResultsColorQuantity,
        inletVelocityForCp: Double? = nil
    ) -> ResultsMeshData {
        let (name, values, label, unit) = resolveScalars(preferred: preferredScalar)
        var pointValues = values
        if pointValues.count != points.count, let cellValues = cellScalars[name], !cellValues.isEmpty {
            // Promote cell scalars to points by face average (simple).
            pointValues = Array(repeating: 0, count: points.count)
            var counts = Array(repeating: 0, count: points.count)
            let triCount = indices.count / 3
            for t in 0..<min(triCount, cellValues.count) {
                let v = cellValues[t]
                for k in 0..<3 {
                    let idx = Int(indices[t * 3 + k])
                    guard idx < pointValues.count else { continue }
                    pointValues[idx] += v
                    counts[idx] += 1
                }
            }
            for i in pointValues.indices where counts[i] > 0 {
                pointValues[i] /= Float(counts[i])
            }
        }

        if pointValues.count != points.count {
            pointValues = Array(repeating: 0, count: points.count)
        }

        var outLabel = label
        var outUnit = unit
        var colormap: FieldColormapStyle = .sequential
        var minS = pointValues.min() ?? 0
        var maxS = pointValues.max() ?? 0

        if (preferredScalar == .pressure || name == "p" || name.lowercased() == "pressure"),
           let uInf = inletVelocityForCp {
            pointValues = CFDPressureCoefficient.convert(
                kinematicPressure: pointValues,
                inletVelocity: uInf
            )
            outLabel = ResultsColorQuantity.pressure.title
            outUnit = ResultsColorQuantity.pressure.unit
            colormap = .diverging
            let half = CFDPressureCoefficient.robustDivergingHalfRange(values: pointValues)
            minS = -half
            maxS = half
        } else {
            minS = pointValues.min() ?? 0
            maxS = pointValues.max() ?? 0
        }

        return ResultsMeshData(
            vertices: points,
            displacements: nil,
            scalars: pointValues,
            indices: indices,
            scalarLabel: outLabel,
            scalarUnit: outUnit,
            minScalar: minS,
            maxScalar: maxS,
            colormapStyle: colormap
        )
    }

    func streamlineSet(preferredScalar: ResultsColorQuantity = .velocityMagnitude) -> StreamlineSet? {
        guard !polylines.isEmpty, !points.isEmpty else { return nil }
        let scalars: [Float]
        let label: String
        let unit: String
        if let u = pointScalars["U"], u.count == points.count {
            scalars = u
            label = ResultsColorQuantity.velocityMagnitude.title
            unit = ResultsColorQuantity.velocityMagnitude.unit
        } else if let u = pointScalars["U_magnitude"], u.count == points.count {
            scalars = u
            label = ResultsColorQuantity.velocityMagnitude.title
            unit = ResultsColorQuantity.velocityMagnitude.unit
        } else if let p = pointScalars["p"], p.count == points.count {
            scalars = p
            label = "p"
            unit = "m²/s²"
        } else {
            scalars = Array(repeating: 0, count: points.count)
            label = preferredScalar.title
            unit = preferredScalar.unit
        }
        return StreamlineSet(
            points: points,
            scalars: scalars,
            lines: polylines,
            scalarLabel: label,
            scalarUnit: unit,
            minScalar: scalars.min() ?? 0,
            maxScalar: scalars.max() ?? 0
        )
    }

    private func resolveScalars(
        preferred: ResultsColorQuantity
    ) -> (name: String, values: [Float], label: String, unit: String) {
        let candidates: [(String, ResultsColorQuantity)]
        switch preferred {
        case .pressure:
            candidates = [("p", .pressure), ("pressure", .pressure), ("U", .velocityMagnitude)]
        case .velocityMagnitude:
            // Walls often have no-slip |U|≈0; fall back to pressure for a useful preview.
            candidates = [("U", .velocityMagnitude), ("U_magnitude", .velocityMagnitude), ("p", .pressure)]
        default:
            candidates = [("p", .pressure), ("U", .velocityMagnitude)]
        }

        var flatFallback: (String, [Float], ResultsColorQuantity)?
        for (key, quantity) in candidates {
            if let values = pointValues(named: key), values.count == points.count {
                if hasUsefulRange(values) {
                    return (key, values, quantity.title, quantity.unit)
                }
                if flatFallback == nil { flatFallback = (key, values, quantity) }
                continue
            }
            if let values = cellScalars[key], !values.isEmpty {
                if hasUsefulRange(values) {
                    return (key, values, quantity.title, quantity.unit)
                }
                if flatFallback == nil { flatFallback = (key, values, quantity) }
            }
        }

        if let flat = flatFallback {
            return (flat.0, flat.1, flat.2.title, flat.2.unit)
        }
        if let first = pointScalars.first {
            return (first.key, first.value, first.key, "")
        }
        if let first = cellScalars.first {
            return (first.key, first.value, first.key, "")
        }
        return ("scalar", Array(repeating: 0, count: points.count), preferred.title, preferred.unit)
    }

    private func pointValues(named key: String) -> [Float]? {
        if let values = pointScalars[key] { return values }
        return pointScalars.first(where: { $0.key.lowercased() == key.lowercased() })?.value
    }

    private func hasUsefulRange(_ values: [Float]) -> Bool {
        guard let minV = values.min(), let maxV = values.max() else { return false }
        return abs(maxV - minV) > 1e-12
    }
}

/// Legacy VTK POLYDATA reader for foamToVTK surface patches and Kernfield's
/// own streamline cache. Reads ASCII and BINARY files.
struct VTKLegacyPolyDataReader {
    var keepsPolygons = false

    func read(from url: URL) throws -> VTKPolyData {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw VTKLegacyReaderError.unreadable
        }
        return try parse(data: data)
    }

    func parse(_ text: String) throws -> VTKPolyData {
        var scanner = VTKLegacyScanner(text: text)
        return try build(from: VTKLegacyDocument.parse(&scanner))
    }

    func parse(data: Data) throws -> VTKPolyData {
        var scanner = VTKLegacyScanner(data: data)
        return try build(from: VTKLegacyDocument.parse(&scanner))
    }

    private func build(from document: VTKLegacyDocument) throws -> VTKPolyData {
        guard document.dataset.contains("POLYDATA") else {
            throw VTKLegacyReaderError.unsupportedDataset
        }
        guard let count = document.declaredPointCount,
              count > 0,
              document.pointValues.count >= count * 3 else {
            throw VTKLegacyReaderError.noPoints
        }
        let coordinates = document.pointValues
        var points: [SIMD3<Float>] = []
        points.reserveCapacity(count)
        for k in 0..<count {
            points.append(SIMD3(coordinates[3 * k], coordinates[3 * k + 1], coordinates[3 * k + 2]))
        }

        // Polygons are fan-triangulated, as before.
        var indices: [UInt32] = []
        var keptPolygons: [[UInt32]] = []
        let polygons = document.polygonStream
        var cursor = 0
        for _ in 0..<document.polygonCount {
            guard cursor < polygons.count else { break }
            let n = Int(polygons[cursor])
            guard n >= 3, cursor + n < polygons.count else { break }
            if keepsPolygons {
                keptPolygons.append(polygons[(cursor + 1)...(cursor + n)].map { UInt32(clamping: $0) })
            }
            let first = UInt32(clamping: polygons[cursor + 1])
            for t in 1..<(n - 1) {
                indices.append(first)
                indices.append(UInt32(clamping: polygons[cursor + 1 + t]))
                indices.append(UInt32(clamping: polygons[cursor + 2 + t]))
            }
            cursor += n + 1
        }

        var polylines: [[UInt32]] = []
        let lines = document.lineStream
        cursor = 0
        for _ in 0..<document.lineCount {
            guard cursor < lines.count else { break }
            let n = Int(lines[cursor])
            guard n >= 2, cursor + n < lines.count else { break }
            polylines.append(lines[(cursor + 1)...(cursor + n)].map { UInt32(clamping: $0) })
            cursor += n + 1
        }

        func reduce(_ array: VTKLegacyArray) -> [Float] {
            switch array.components {
            case 1:
                return array.values
            case 3:
                var magnitudes: [Float] = []
                magnitudes.reserveCapacity(array.values.count / 3)
                var k = 0
                while k + 2 < array.values.count {
                    let x = array.values[k], y = array.values[k + 1], z = array.values[k + 2]
                    magnitudes.append(sqrt(x * x + y * y + z * z))
                    k += 3
                }
                return magnitudes
            default:
                // Keep the first component for other vector sizes.
                return stride(from: 0, to: array.values.count, by: array.components).map { array.values[$0] }
            }
        }

        var pointScalars: [String: [Float]] = [:]
        for array in document.pointArrays { pointScalars[array.name] = reduce(array) }
        var cellScalars: [String: [Float]] = [:]
        for array in document.cellArrays { cellScalars[array.name] = reduce(array) }

        guard !indices.isEmpty || !polylines.isEmpty else { throw VTKLegacyReaderError.noCells }

        return VTKPolyData(
            points: points,
            indices: indices,
            polylines: polylines,
            pointScalars: pointScalars,
            cellScalars: cellScalars,
            polygons: keptPolygons
        )
    }
}
