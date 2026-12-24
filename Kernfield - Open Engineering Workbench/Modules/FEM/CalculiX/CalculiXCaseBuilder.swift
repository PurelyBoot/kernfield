//
//  CalculiXCaseBuilder.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct CalculiXCaseManifest: Codable, Equatable, Sendable {
    var caseName: String
    var geometryFileName: String
    var elementSizeMillimetres: Double
    var elementOrder: Int
    var gravityMagnitude: Double
    var materialName: String
    var materialYoungsModulusPa: Double
    var materialPoissonsRatio: Double
    var materialDensityKgM3: Double
    var boundingBox: [String: Double]?
    /// `"pendingVoxel"` = generate at the Mesh step; `"voxel"` = local hex mesh;
    /// `"gmsh"` = generate via VM.
    var meshSource: String?
    /// Actual voxel cell size after axis capping (mm); nil for gmsh path.
    var effectiveVoxelCellMillimetres: Double?
    /// Catalog material id (restored into Problem UI).
    var materialID: UUID?
    /// Stable catalog key (preferred restore path across app versions).
    var materialCatalogID: String?
    var autoFixMinZ: Bool?
    var surfaceLoads: [FEMSurfaceLoad]?
    var surfaceSupports: [FEMSurfaceSupport]?
    /// Set when the elements resolve single print lines.
    var printDetail: FEMPrintDetail? = nil
    var createdAt: Date
}

enum CalculiXCaseBuilderError: LocalizedError {
    case macPathMissing
    case stlMissing(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .macPathMissing:
            return L("Configure the Mac mount path in Settings before creating a FEM case.")
        case .stlMissing(let path):
            return L("STL not found at \(path).")
        case .writeFailed(let detail):
            return L("Could not write CalculiX case: \(detail)")
        }
    }
}

/// Creates a CalculiX case directory on the shared Mac mount (geometry + gmsh script + manifest).
struct CalculiXCaseBuilder {
    static let geometryFileName = "geometry.stl"
    static let meshScriptFileName = "mesh.geo"
    static let manifestFileName = "kernfield-fem.json"
    static let jobName = "job"

    func createCase(
        caseName: String,
        macRoot: String,
        stlPath: String,
        settings: FEMAnalysisSettings,
        material: EngineeringMaterial,
        boundingBox: STLBoundingBox?,
        prebuiltSolid: VoxelSolid? = nil,
        deferVoxelMesh: Bool = false
    ) throws -> URL {
        guard !macRoot.isEmpty else { throw CalculiXCaseBuilderError.macPathMissing }

        let fileManager = FileManager.default
        let sourceSTL = URL(fileURLWithPath: stlPath)
        guard fileManager.fileExists(atPath: sourceSTL.path) else {
            throw CalculiXCaseBuilderError.stlMissing(stlPath)
        }
        let caseURL = try CaseDirectoryAllocator.create(in: URL(fileURLWithPath: macRoot), name: caseName)
        let safeCaseName = caseURL.lastPathComponent

        let destinationSTL = caseURL.appendingPathComponent(Self.geometryFileName)
        let elementOrder = settings.elementOrder == .second ? 2 : 1
        let lcMetres = max(settings.elementSizeMillimetres, STLMeshPrep.minCellMillimetres) / 1000.0
        let meshSource: String
        var effectiveVoxelCellMillimetres: Double?

        if deferVoxelMesh || settings.usesConformingMesh {
            try fileManager.copyItem(at: sourceSTL, to: destinationSTL)
            if let prebuiltSolid {
                _ = try? VoxelSolidStore.write(prebuiltSolid, nextToSTL: destinationSTL)
            }
            meshSource = "pendingVoxel"
        } else if let solid = prebuiltSolid, solid.solidCellCount > 0,
           solid.effectiveCellMillimetres <= max(settings.elementSizeMillimetres, STLMeshPrep.minCellMillimetres) * 1.05 {
            // Reuse the import-time solid only when it is already fine enough.
            // Otherwise voxelize the source STL at the requested resolution.
            try fileManager.copyItem(at: sourceSTL, to: destinationSTL)
            _ = try CalculiXVoxelMesher.writeMSH2(
                solid: solid,
                to: caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName)
            )
            _ = try? VoxelSolidStore.write(solid, nextToSTL: destinationSTL)
            meshSource = "voxel"
            effectiveVoxelCellMillimetres = solid.effectiveCellMillimetres
        } else {
            // Always voxelize for FEM. gmsh hangs/crashes on thin CAD (cranes, lattices)
            // and on dense print STLs — local hex mesh is the reliable CalculiX path.
            let prep = try STLMeshPrep.writeMeshReadyBinarySTL(
                from: sourceSTL,
                to: destinationSTL,
                targetEdgeMillimetres: max(settings.elementSizeMillimetres, STLMeshPrep.minCellMillimetres),
                denseTriangleThreshold: 0,
                maxCellsPerAxis: STLMeshPrep.femMaxCellsPerAxis,
                maxGridCells: STLMeshPrep.femMaxGridCells
            )
            if prep.usedVoxelization, let solid = prep.voxelSolid, solid.solidCellCount > 0 {
                _ = try CalculiXVoxelMesher.writeMSH2(
                    solid: solid,
                    to: caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName)
                )
                _ = try? VoxelSolidStore.write(solid, nextToSTL: destinationSTL)
                meshSource = "voxel"
                effectiveVoxelCellMillimetres = solid.effectiveCellMillimetres
            } else {
                meshSource = "gmsh"
            }
        }

        let geo = Self.meshGeoContents(
            geometryFileName: Self.geometryFileName,
            characteristicLengthMetres: lcMetres,
            elementOrder: elementOrder
        )
        try geo.write(
            to: caseURL.appendingPathComponent(Self.meshScriptFileName),
            atomically: true,
            encoding: .utf8
        )

        let manifest = CalculiXCaseManifest(
            caseName: safeCaseName,
            geometryFileName: Self.geometryFileName,
            elementSizeMillimetres: settings.elementSizeMillimetres,
            elementOrder: elementOrder,
            gravityMagnitude: settings.gravityMagnitude,
            materialName: material.name,
            materialYoungsModulusPa: material.youngsModulusPa,
            materialPoissonsRatio: material.poissonsRatio,
            materialDensityKgM3: material.densityKgM3,
            boundingBox: boundingBox.map {
                [
                    "minX": $0.minX, "maxX": $0.maxX,
                    "minY": $0.minY, "maxY": $0.maxY,
                    "minZ": $0.minZ, "maxZ": $0.maxZ
                ]
            },
            meshSource: meshSource,
            effectiveVoxelCellMillimetres: effectiveVoxelCellMillimetres,
            materialID: settings.materialID,
            materialCatalogID: material.catalogID,
            autoFixMinZ: settings.autoFixMinZ,
            surfaceLoads: settings.surfaceLoads,
            surfaceSupports: settings.surfaceSupports,
            printDetail: prebuiltSolid?.printed?.resolvesLines == true ? settings.printDetail : nil,
            createdAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: caseURL.appendingPathComponent(Self.manifestFileName), options: .atomic)

        return caseURL
    }

    /// Gmsh script: merge mesh-ready STL (mm), scale to metres, tet volume mesh.
    ///
    /// gmsh 4.14 .geo parser needs `1`/`0` (not `true`/`false`).
    /// Mesh sizes are in millimetres (same units as the merged STL); ScalingFactor
    /// converts coordinates to metres when writing the mesh.
    static func meshGeoContents(
        geometryFileName: String,
        characteristicLengthMetres: Double,
        elementOrder: Int
    ) -> String {
        let order = max(1, min(2, elementOrder))
        // Geometry is still in mm when MeshSize is applied.
        let lcMM = max(characteristicLengthMetres * 1000.0, 0.25)
        let lcMin = lcMM * 0.6
        let lcMax = lcMM * 1.25
        return """
        // Kernfield CalculiX mesh script (generated)
        // STL is assumed authored in millimetres; Mesh.ScalingFactor converts to metres.
        SetFactory("Built-in");
        Merge "\(geometryFileName)";

        Mesh.Algorithm = 6;
        Mesh.Algorithm3D = 1;
        Mesh.ElementOrder = \(order);
        Mesh.SecondOrderLinear = 0;
        Mesh.CharacteristicLengthMin = \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(lcMin));
        Mesh.CharacteristicLengthMax = \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(lcMax));
        Mesh.ScalingFactor = 0.001;
        Mesh.Format = 2;
        Mesh.MshFileVersion = 2.2;
        General.Terminal = 1;

        CreateTopology;
        // forReparametrization=0 skips CAD reparam (avoids gmsh partition hangs)
        ClassifySurfaces{Pi, 1, 0};
        s() = Surface{:};
        Surface Loop(1) = {s()};
        Volume(1) = {1};
        Physical Volume("part") = {1};
        Physical Surface("skin") = {s()};

        Mesh 3;
        """
    }
}
