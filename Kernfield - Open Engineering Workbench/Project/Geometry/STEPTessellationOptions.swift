//
//  STEPTessellationOptions.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Quality / unit choices applied when Gmsh turns a STEP master into an STL work mesh.
struct STEPTessellationOptions: Equatable, Sendable {
    /// Multiplier applied while reading the STEP (`Geometry.OCCScaling`).
    /// Use 1000 when the CAD file is in metres and Kernfield expects millimetres.
    var unitScale: Double
    /// Target maximum surface edge length after scaling [mm].
    var characteristicLengthMaxMillimetres: Double
    /// Extra global size factor (`Mesh.MeshSizeFactor` / `-clscale`).
    var meshSizeFactor: Double
    /// Curvature refinement: elements per 2π of a circle.
    var minimumElementsPerTwoPi: Double
    /// Boolean union of all solids before meshing: touching or overlapping
    /// bodies become one closed shell without internal faces (for CFD).
    var fuseBodies = false

    static let draft = STEPTessellationOptions(
        unitScale: 1,
        characteristicLengthMaxMillimetres: 25,
        meshSizeFactor: 1,
        minimumElementsPerTwoPi: 12
    )

    static let medium = STEPTessellationOptions(
        unitScale: 1,
        characteristicLengthMaxMillimetres: 2.5,
        meshSizeFactor: 1,
        minimumElementsPerTwoPi: 28
    )

    static let fine = STEPTessellationOptions(
        unitScale: 1,
        characteristicLengthMaxMillimetres: 0.8,
        meshSizeFactor: 1,
        minimumElementsPerTwoPi: 48
    )

    static let ultra = STEPTessellationOptions(
        unitScale: 1,
        characteristicLengthMaxMillimetres: 0.35,
        meshSizeFactor: 1,
        minimumElementsPerTwoPi: 64
    )

    /// Suggest unit scale from a coarse preview bbox (Kernfield work meshes are millimetres).
    static func suggestedUnitScale(for boundingBox: STLBoundingBox) -> Double {
        let longest = max(boundingBox.length, boundingBox.width, boundingBox.height)
        // Typical car ~2–5 m → if longest < 20 the STEP is almost certainly metres.
        if longest > 0, longest < 20 { return 1_000 }
        // Already looking like millimetres of a full car / wing.
        if longest > 200 { return 1 }
        return 1
    }
}

enum STEPTessellationPreset: String, CaseIterable, Identifiable, Sendable {
    case draft, medium, fine, ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .draft: return L("Draft (fast preview)")
        case .medium: return L("Medium")
        case .fine: return L("Fine")
        case .ultra: return L("Ultra (slow)")
        }
    }

    var options: STEPTessellationOptions {
        switch self {
        case .draft: return .draft
        case .medium: return .medium
        case .fine: return .fine
        case .ultra: return .ultra
        }
    }
}
