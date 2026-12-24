//
//  FEMMeshSettings.swift
//  Kernfield - Open Engineering Workbench
//
//  Volume mesh options: voxel grid or geometry-conforming tetrahedra with
//  local refinement and stress-driven adaptation.
//

import Foundation

enum FEMMeshMethod: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Hexahedral grid cells inside the part; robust for any STL.
    case voxel
    /// Gmsh tetrahedra whose nodes lie on the CAD surface.
    case tetrahedral

    var id: String { rawValue }
    var title: String {
        switch self {
        case .voxel: return L("Voxel grid (hexahedra)")
        case .tetrahedral: return L("Conforming tetrahedra (Gmsh)")
        }
    }
}

/// Smaller elements near picked faces or their edges.
struct FEMMeshRefinement: Codable, Equatable, Identifiable, Sendable {
    enum Target: String, CaseIterable, Identifiable, Codable, Sendable {
        case faces
        /// Border of the selection, e.g. the rim of a bore.
        case outline
        /// Edges where two picked faces meet at an angle.
        case sharedEdges

        var id: String { rawValue }
        var title: String {
            switch self {
            case .faces: return L("Whole faces")
            case .outline: return L("Outline of the selection")
            case .sharedEdges: return L("Edges between the selected faces")
            }
        }
    }

    var id = UUID()
    var name: String
    var region: FEMFaceRegion
    var target: Target = .faces
    var sizeMillimetres: Double
    /// Distance over which the size grows back to the global one.
    var transitionMillimetres: Double
}

/// Repeated solve → error estimate → remesh.
struct FEMAdaptiveSettings: Codable, Equatable, Sendable {
    /// Estimated relative error in the energy norm at which adaptation stops [%].
    var targetErrorPercent = 5.0
    var maximumPasses = 3
    var maximumNodes = 200_000
}

struct FEMTetMeshSettings: Codable, Equatable, Sendable {
    /// Elements around a full circle; 0 switches curvature refinement off.
    var elementsPerTurn = 16
    /// Lower bound for curvature, refinement and adaptation [mm]; 0 = 1/20 of the element size.
    var minimumSizeMillimetres = 0.0
    var refinements: [FEMMeshRefinement] = []
    var adaptive = FEMAdaptiveSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        elementsPerTurn = try c.decodeIfPresent(Int.self, forKey: .elementsPerTurn) ?? 16
        minimumSizeMillimetres = try c.decodeIfPresent(Double.self, forKey: .minimumSizeMillimetres) ?? 0
        refinements = try c.decodeIfPresent([FEMMeshRefinement].self, forKey: .refinements) ?? []
        adaptive = try c.decodeIfPresent(FEMAdaptiveSettings.self, forKey: .adaptive) ?? .init()
    }

    func effectiveMinimum(elementSize: Double) -> Double {
        let refined = refinements.map(\.sizeMillimetres).filter { $0 > 0 }.min() ?? elementSize
        let automatic = min(elementSize / 20, refined)
        return max(minimumSizeMillimetres > 0 ? min(minimumSizeMillimetres, elementSize) : automatic, 0.01)
    }
}

/// Exact geometry for the tetrahedral mesher.
struct FEMTetGeometrySource: Equatable, Sendable {
    var stepPath: String
    /// Factor from the units of the STEP file to millimetres.
    var unitScale: Double
}

/// How the voxel mesh shows the inside of a printed part.
enum FEMPrintDetail: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Cells wider than a print line; walls and infill become an average stiffness.
    case averaged
    /// Cells as wide as a print line, two layers high.
    case linesTwoLayers
    /// Cells as wide as a print line, one layer high.
    case linesEveryLayer

    var id: String { rawValue }
    /// Layers per cell; nil for averaged cells.
    var layersPerCell: Int? {
        switch self {
        case .averaged: return nil
        case .linesTwoLayers: return 2
        case .linesEveryLayer: return 1
        }
    }
    var title: String {
        switch self {
        case .averaged: return L("Averaged cells")
        case .linesTwoLayers: return L("Print lines, two layers per element")
        case .linesEveryLayer: return L("Print lines, every layer")
        }
    }
}
