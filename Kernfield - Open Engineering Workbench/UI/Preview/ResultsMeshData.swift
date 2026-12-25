//
//  ResultsMeshData.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Triangle mesh + per-vertex field data for SceneKit results preview.
struct ResultsMeshData: Equatable, Sendable {
    var vertices: [SIMD3<Float>]
    /// Optional nodal displacements (same count as vertices). Used for FEM deformation.
    var displacements: [SIMD3<Float>]?
    var scalars: [Float]
    var indices: [UInt32]
    var scalarLabel: String
    var scalarUnit: String
    var minScalar: Float
    var maxScalar: Float
    var colormapStyle: FieldColormapStyle = .sequential
    /// Optional streamline ribbons (volume seeds), colored by their own scalars.
    var streamlines: StreamlineSet? = nil
    /// When true, draw the surface as matte clay and rely on streamlines for color.
    var claySurface: Bool = false
    /// Opacity for clay / shell surfaces (0…1). Use ~0.25 for see-through thermal / CHT previews.
    var shellOpacity: Float = 1
    /// When set (same count as vertices), those samples render solid black (body cut on a slice).
    var solidVertexMask: [Bool]? = nil
    /// Extra colored surfaces drawn over this mesh (e.g. CFD vortex iso-surfaces
    /// around a clay body). When present, the first one drives legend and extrema.
    var overlayMeshes: [ResultsMeshData] = []
    /// Line segments (index pairs into `vertices`) drawn on top, e.g. mesh cell edges.
    var edgeIndices: [UInt32]? = nil
    /// Low and high corner of the whole part when only a piece is drawn, so the
    /// camera stays where it is.
    var framingBox: [SIMD3<Float>]? = nil
    /// Colour of a clay surface; nil = grey.
    var clayColor: SIMD3<Float>? = nil
    /// Labels instead of the automatic min/max pair, e.g. probes and local extremes.
    var customMarkers: [FieldExtremumMarker]? = nil

    /// The mesh whose scalars the legend and min/max labels describe.
    var legendSource: ResultsMeshData { overlayMeshes.first ?? self }

    var triangleCount: Int { indices.count / 3 }

    func deformedVertices(scale: Float) -> [SIMD3<Float>] {
        guard let displacements, displacements.count == vertices.count else {
            return vertices
        }
        return zip(vertices, displacements).map { $0 + $1 * scale }
    }

    /// False for a plain clay surface: no legend and no min/max labels then.
    var showsFieldColors: Bool { !claySurface || !overlayMeshes.isEmpty || streamlines?.isEmpty == false }

    var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        if let framingBox, framingBox.count == 2 { return (framingBox[0], framingBox[1]) }
        guard var low = vertices.first else { return (.zero, .zero) }
        var high = low
        for vertex in vertices {
            low = simd_min(low, vertex)
            high = simd_max(high, vertex)
        }
        return (low, high)
    }

    /// Drops vertices no triangle or edge uses. A volume mesh has far more nodes
    /// inside than on its surface, and the view would move all of them.
    func withoutUnusedVertices() -> ResultsMeshData {
        var newIndex = [Int32](repeating: -1, count: vertices.count)
        var used: [Int] = []
        func compact(_ list: [UInt32]) -> [UInt32] {
            list.map { old in
                let i = Int(old)
                if newIndex[i] < 0 {
                    newIndex[i] = Int32(used.count)
                    used.append(i)
                }
                return UInt32(newIndex[i])
            }
        }
        var mesh = self
        mesh.indices = compact(indices)
        mesh.edgeIndices = edgeIndices.map(compact)
        guard used.count < vertices.count else { return self }
        mesh.vertices = used.map { vertices[$0] }
        mesh.scalars = used.map { scalars[$0] }
        mesh.displacements = displacements.map { all in used.map { all[$0] } }
        mesh.solidVertexMask = solidVertexMask.map { all in used.map { all[$0] } }
        return mesh
    }

    /// Contiguous xyz floats for SceneKit (`SIMD3` stride is 16, not 12).
    func deformedVertexFloats(scale: Float) -> [Float] {
        Self.packVertices(deformedVertices(scale: scale))
    }

    static func packVertices(_ points: [SIMD3<Float>]) -> [Float] {
        var out = [Float](repeating: 0, count: points.count * 3)
        for (i, p) in points.enumerated() {
            out[3 * i] = p.x
            out[3 * i + 1] = p.y
            out[3 * i + 2] = p.z
        }
        return out
    }

    static func empty(label: String = "—", unit: String = "") -> ResultsMeshData {
        ResultsMeshData(
            vertices: [],
            displacements: nil,
            scalars: [],
            indices: [],
            scalarLabel: label,
            scalarUnit: unit,
            minScalar: 0,
            maxScalar: 0
        )
    }

    /// Min/max sample locations for Ansys-style callouts (surface field, or streamlines when present).
    func fieldExtrema(deformationScale: Float = 0) -> [FieldExtremumMarker] {
        if let customMarkers { return customMarkers }
        if let overlay = overlayMeshes.first {
            return overlay.fieldExtrema()
        }
        if let lines = streamlines, !lines.isEmpty, !lines.scalars.isEmpty {
            return Self.extrema(
                positions: lines.points,
                scalars: lines.scalars,
                label: lines.scalarLabel,
                unit: lines.scalarUnit
            )
        }
        guard !scalars.isEmpty, scalars.count == vertices.count else { return [] }
        let positions = deformedVertices(scale: deformationScale)
        return Self.extrema(
            positions: positions,
            scalars: scalars,
            label: scalarLabel,
            unit: scalarUnit,
            skip: solidVertexMask
        )
    }

    private static func extrema(
        positions: [SIMD3<Float>],
        scalars: [Float],
        label: String,
        unit: String,
        skip: [Bool]? = nil
    ) -> [FieldExtremumMarker] {
        guard positions.count == scalars.count, let firstIdx = scalars.indices.first(where: { skip?[$0] != true && scalars[$0].isFinite }) else {
            return []
        }
        var minI = firstIdx
        var maxI = firstIdx
        var minV = scalars[firstIdx]
        var maxV = scalars[firstIdx]
        for i in scalars.indices where skip?[i] != true && scalars[i].isFinite {
            let v = scalars[i]
            if v < minV { minV = v; minI = i }
            if v > maxV { maxV = v; maxI = i }
        }
        guard minI != maxI || positions.count == 1 else {
            return [
                FieldExtremumMarker(kind: .max, position: positions[maxI], value: maxV, quantityLabel: label, unit: unit)
            ]
        }
        return [
            FieldExtremumMarker(kind: .min, position: positions[minI], value: minV, quantityLabel: label, unit: unit),
            FieldExtremumMarker(kind: .max, position: positions[maxI], value: maxV, quantityLabel: label, unit: unit)
        ]
    }
}

struct FieldExtremumMarker: Equatable, Sendable {
    enum Kind: String, Sendable { case min, max, probe }
    var kind: Kind
    var position: SIMD3<Float>
    var value: Float
    var quantityLabel: String
    var unit: String

    /// Number of a probe.
    var name: String? = nil

    var title: String { name ?? (kind == .min ? "min" : "max") }
}

/// Polyline ribbons for CFD volume streamlines.
struct StreamlineSet: Equatable, Sendable {
    /// Flattened points for all lines.
    var points: [SIMD3<Float>]
    /// Per-point scalar (typically |U|).
    var scalars: [Float]
    /// Line connectivity: each element is a run of point indices (open polylines).
    var lines: [[UInt32]]
    var scalarLabel: String
    var scalarUnit: String
    var minScalar: Float
    var maxScalar: Float
    /// Suggested tube radius in metres for SceneKit rendering.
    var tubeRadiusMetres: Float = 0.0002

    var isEmpty: Bool { lines.isEmpty || points.isEmpty }
}

enum ResultsColorQuantity: String, CaseIterable, Identifiable, Hashable {
    case displacementMagnitude
    case vonMises
    /// Yield strength ÷ von Mises per node (FEM).
    case safetyFactor
    case pressure
    case velocityMagnitude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .displacementMagnitude: return L("Displacement |u|")
        case .vonMises: return L("von Mises")
        case .safetyFactor: return L("Safety factor")
        case .pressure: return "Cp"
        case .velocityMagnitude: return "|U|"
        }
    }

    var unit: String {
        switch self {
        case .displacementMagnitude: return "m"
        case .vonMises: return "Pa"
        case .safetyFactor: return "—"
        case .pressure: return "—"
        case .velocityMagnitude: return "m/s"
        }
    }
}

enum ResultsPreviewBackground: String, Sendable {
    case adaptive
    /// Presentation / report style (STAR-CCM style white).
    case reportWhite
}
