//
//  ThermalResultsPreview.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum ThermalPreviewField: String, CaseIterable, Identifiable, Codable, Sendable {
    case temperature
    case velocity
    case pressure
    case vorticity
    case enthalpy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .temperature: return L("Temperature")
        case .velocity: return "|U|"
        case .pressure: return L("Pressure")
        case .vorticity: return L("Vorticity")
        case .enthalpy: return L("Enthalpy")
        }
    }

    var unit: String {
        switch self {
        case .temperature: return "°C"
        case .velocity: return "m/s"
        case .pressure: return "Pa"
        case .vorticity: return "1/s"
        case .enthalpy: return "kJ/kg"
        }
    }

    var isFromLumpedSolve: Bool { self == .temperature }

    var placeholderNote: String {
        switch self {
        case .temperature:
            return L("Mapped from the lumped body temperatures onto interior ribbons (placeholder continuum).")
        case .velocity, .pressure, .vorticity, .enthalpy:
            return L("Illustrative internal field — real values require conjugate CFD / chtMultiRegion.")
        }
    }
}

/// Transparent shell + interior ribbons for Thermal results (CHT look, MVP data).
enum ThermalResultsPreview {
    static func build(
        stlPath: String?,
        settings: ThermalAnalysisSettings,
        result: ThermalNetworkResult,
        field: ThermalPreviewField
    ) throws -> ResultsMeshData {
        guard let stlPath, !stlPath.isEmpty,
              let mesh = try? STLAnalyzer().parseSTL(at: stlPath),
              mesh.triangleCount > 0 else {
            throw ThermalPreviewError.noGeometry
        }

        let box = mesh.boundingBox
        let verts: [SIMD3<Float>] = stride(from: 0, to: mesh.vertices.count, by: 3).map {
            SIMD3(mesh.vertices[$0], mesh.vertices[$0 + 1], mesh.vertices[$0 + 2])
        }
        // Surface carries dummy scalars; color comes from clay + opacity.
        let surfaceScalars = [Float](repeating: 0, count: verts.count)

        let temps = settings.bodies.map { result.temperaturesCelsius[$0.id] ?? $0.temperatureCelsius }
        let tMin = Float(temps.min() ?? settings.ambientCelsius)
        let tMax = Float(max((temps.max() ?? Double(tMin)) + 1e-3, Double(tMin) + 1e-3))

        let stream = interiorRibbons(
            box: box,
            field: field,
            tMin: tMin,
            tMax: tMax,
            ambient: Float(settings.ambientCelsius)
        )

        return ResultsMeshData(
            vertices: verts,
            displacements: nil,
            scalars: surfaceScalars,
            indices: mesh.indices,
            scalarLabel: field.title,
            scalarUnit: field.unit,
            minScalar: stream.minScalar,
            maxScalar: stream.maxScalar,
            colormapStyle: .sequential,
            streamlines: stream,
            claySurface: true,
            shellOpacity: 0.28,
            solidVertexMask: nil
        )
    }

    /// Seed a few axial ribbons inside the AABB and paint a placeholder scalar field.
    private static func interiorRibbons(
        box: STLBoundingBox,
        field: ThermalPreviewField,
        tMin: Float,
        tMax: Float,
        ambient: Float
    ) -> StreamlineSet {
        let minP = SIMD3(Float(box.minX), Float(box.minY), Float(box.minZ))
        let maxP = SIMD3(Float(box.maxX), Float(box.maxY), Float(box.maxZ))
        let size = maxP - minP
        let extent = max(size.x, max(size.y, size.z))
        let nLines = 7
        let nSeg = 28
        var points: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var lines: [[UInt32]] = []
        points.reserveCapacity(nLines * nSeg)
        scalars.reserveCapacity(nLines * nSeg)

        for li in 0..<nLines {
            let v = Float(li + 1) / Float(nLines + 1)
            let y = minP.y + size.y * v
            let z = minP.z + size.z * (0.35 + 0.3 * sin(Float(li)))
            var line: [UInt32] = []
            for si in 0..<nSeg {
                let u = Float(si) / Float(nSeg - 1)
                let x = minP.x + size.x * (0.08 + 0.84 * u)
                // Mild swirl so ribbons look like internal flow (coordinates match STL mm).
                let swirlY = y + 0.02 * extent * sin(u * 4 * .pi + Float(li))
                let swirlZ = z + 0.02 * extent * cos(u * 4 * .pi + Float(li))
                let p = SIMD3(x, swirlY, swirlZ)
                let idx = UInt32(points.count)
                points.append(p)
                line.append(idx)

                let s: Float
                switch field {
                case .temperature:
                    s = tMax + (tMin - tMax) * u
                case .velocity:
                    s = 0.4 + 1.8 * (0.5 + 0.5 * sin(u * .pi)) * (0.7 + 0.3 * v)
                case .pressure:
                    s = 1200 * (1 - 0.75 * u) + 80 * sin(u * 6)
                case .vorticity:
                    s = abs(sin(u * 8 * .pi + Float(li))) * (12 + 8 * v)
                case .enthalpy:
                    let t = tMax + (tMin - tMax) * u
                    s = 1.005 * (t - ambient)
                }
                scalars.append(s)
            }
            lines.append(line)
        }

        let minS = scalars.min() ?? 0
        let maxS = max(scalars.max() ?? 1, minS + 1e-6)
        // tubeRadius in same units as points (mm) — SceneKit doesn't care; scale visually.
        return StreamlineSet(
            points: points,
            scalars: scalars,
            lines: lines,
            scalarLabel: field.title,
            scalarUnit: field.unit,
            minScalar: minS,
            maxScalar: maxS,
            tubeRadiusMetres: max(extent * 0.008, 0.15)
        )
    }
}

enum ThermalPreviewError: LocalizedError {
    case noGeometry

    var errorDescription: String? {
        switch self {
        case .noGeometry:
            return L("Import and activate a geometry part to preview a transparent shell with interior fields.")
        }
    }
}
