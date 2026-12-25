//
//  WorkbenchModel+PrintImport.swift
//  Kernfield - Open Engineering Workbench
//
//  A sliced part comes back as it will be printed: with its real walls and
//  infill, in the place of the part it was designed as, with the same loads.
//

import Foundation
import simd

extension WorkbenchModel {
    /// Reads a .bgcode / .gcode beside the interface and makes it the active part.
    func importPrintedPart(from url: URL, projectBundleURL: URL) async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else {
            statusMessage = L("Wait for the running calculation before importing a print.")
            return
        }
        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Reading the print and finding its place on the part…")
        statusMessage = computeDetail
        geometryAnalysisText = computeDetail

        let formerID = project.activeGeometryID, fem = femSettings, topo = topoSettings
        let designPath = importedGeometryPath, cached = cachedImportedSTLMesh
        let designName = activeGeometryReference?.displayName
        let designReference = activeGeometryReference
        let loaded = await Task.detached(priority: .userInitiated) { () -> Result<(ImportedGeometry, FEMAnalysisSettings?, [FEMFaceRegion], [String]), Error> in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return Result {
                let design = cached ?? (designPath.isEmpty ? nil : try? STLAnalyzer().parseSTL(at: designPath))
                let picked = fem.allLoadedRegions + topo.preserveRegions
                let contact = design.map { mesh in picked.flatMap { PrintSetupTransfer.points(on: $0, of: mesh) } } ?? []
                let result = try GeometryImportService().importToolpath(from: url, intoProjectBundle: projectBundleURL, design: design, contact: contact)
                guard result.printAlignment != nil, let design, let solid = result.voxelSolid else { return (result, nil, [], []) }
                let shell = try STLAnalyzer().parseSTL(at: result.storedURL.path)
                var transfer = PrintSetupTransfer(design: design, printed: shell, cell: solid.effectiveCellMillimetres, scale: result.printScale)
                let moved = transfer.settings(fem, cell: solid.effectiveCellMillimetres)
                return (result, moved, transfer.regions(topo.preserveRegions), transfer.lost)
            }
        }.value
        // The project cannot be saved while a calculation is marked as running.
        isComputeBusy = false
        guard self.projectBundleURL?.standardizedFileURL.path == projectBundleURL.standardizedFileURL.path, project.activeGeometryID == formerID else {
            statusMessage = L("The project changed while the print was read. Import it again.")
            geometryAnalysisText = statusMessage
            return
        }
        do {
            var (imported, moved, preserved, lost) = try loaded.get()
            let fill = imported.voxelSolid?.validPrintData
            let material = PrintedFill.catalogID(filament: fill?.filamentType).flatMap { id in availableMaterials.first { $0.catalogID == id } }
            var notes = [imported.detailSummary].compactMap { $0 }
            if let alignment = imported.printAlignment, let moved {
                notes.append(String(format: L("Placed on %@: turned by %.0f°, %.0f %% of the print lies inside it."), designName ?? L("the design part"),
                                    alignment.placement.angleDegrees, (alignment.inside * 100).rounded(.down)))
                notes.append(L("Taken over: \(moved.surfaceLoads.count) loads, \(moved.surfaceSupports.count) supports, \(moved.loadCases.count) load cases, \(preserved.count) preserved faces."))
                if imported.printScale != 1 {
                    notes.append(String(format: L("⚠️ Printed at %.0f %% of the designed size. The part is calculated at its printed size; forces and moments keep their values."), imported.printScale * 100))
                }
                if !lost.isEmpty { notes.append(L("⚠️ Not taken over, set again: \(lost.joined(separator: ", "))")) }
                if alignment.isAmbiguous { notes.append(L("⚠️ The part fits almost as well in another position. Check it in the preview.")) }
            } else if designName != nil {
                notes.append(L("⚠️ The print does not fit the active part, so it stays in the coordinates of the print bed. Set loads and supports again."))
            }
            if let material { notes.append(L("Material from the print file: \(material.name).")) }
            imported.detailSummary = notes.joined(separator: "\n")
            guard applyImportedGeometry(imported, projectBundleURL: projectBundleURL) else {
                computeProgress = 0
                geometryAnalysisText = statusMessage
                return
            }
            if imported.printAlignment != nil, let designReference, designReference.toolpathRelativePath == nil,
               let index = project.geometryReferences.firstIndex(where: { $0.id == project.activeGeometryID }) {
                project.geometryReferences[index].designRelativePath = designReference.relativePath
                project.geometryReferences[index].designScale = imported.printScale
            }
            if let moved {
                femSettings = moved
                var kept = topo
                kept.preserveRegions = preserved
                topoSettings = kept
            } else if let solid = imported.voxelSolid {
                femSettings.elementSizeMillimetres = (solid.effectiveCellMillimetres * 100).rounded(.up) / 100
                femSettings.materialID = fem.materialID
            }
            if let material { femSettings.materialID = material.id }
            adoptBuildDirection(fill)
            try saveProject()
            computeProgress = 1
            statusMessage = L("Print imported: \(imported.storedURL.lastPathComponent)")
            computeDetail = statusMessage
            selection = .geometry
            cfdStep = .domain
        } catch {
            computeProgress = 0
            statusMessage = error.localizedDescription
            geometryAnalysisText = statusMessage
        }
    }

    /// Layers are weaker across than along. The material axes follow the print
    /// when it was built along a main direction of the part.
    private func adoptBuildDirection(_ fill: PrintedFill?) {
        guard let up = fill?.direction, selectedFEMMaterial?.youngsModulusDirectionalPa?.hasAny == true else {
            femSettings.nonlinear.directionalStiffness = false
            return
        }
        let axis = FEMAxis.allCases.max { abs(simd_dot($0.vector, up)) < abs(simd_dot($1.vector, up)) }!
        let isStraight = abs(simd_dot(axis.vector, up)) > cos(10 * Double.pi / 180)
        femSettings.nonlinear.directionalStiffness = isStraight && !femSettings.nonlinear.plasticity
        guard isStraight else {
            geometryAnalysisText += "\n" + L("⚠️ Built at an angle to the main axes: the lower strength across the layers is not checked.")
            return
        }
        femSettings.nonlinear.normalAxis = axis
        femSettings.nonlinear.primaryAxis = axis == .x ? .y : .x
    }

    /// Print file and work mesh of the active part.
    var activePrintPathSource: PrintPathSource? {
        guard !importedGeometryPath.isEmpty, let bundle = projectBundleURL, let path = activeGeometryReference?.toolpathRelativePath else { return nil }
        return PrintPathSource(stlPath: importedGeometryPath, toolpathPath: path.hasPrefix("/") ? path : bundle.appendingPathComponent(path).path)
    }

    /// The FEM settings ask for single print lines and the active part has them.
    var femResolvesPrintLines: Bool { femSettings.resolvesPrintLines && activePrintPathSource != nil }

    /// Mesh cells of single print lines, if the FEM settings ask for them.
    func printLineSolid() async throws -> VoxelSolid? {
        guard femSettings.resolvesPrintLines, let layers = femSettings.printDetail.layersPerCell,
              let source = activePrintPathSource, let box = geometryBoundingBox else { return nil }
        computeDetail = L("Cutting every print line into elements…")
        statusMessage = computeDetail
        return try await Task.detached(priority: .userInitiated) {
            let loaded = try source.load()
            return try GCodeToolpathReconstructor.lineResolved(path: loaded.path, placement: loaded.placement, box: box, layersPerCell: layers)
        }.value
    }

    /// What FEM knows about the inside of the active printed part.
    var printedPartSummary: String? {
        guard !femSettings.usesConformingMesh, let solid = cachedImportedVoxelSolid, let fill = solid.validPrintData else { return nil }
        let envelope = Double(solid.solidCellCount) * solid.dx * solid.dy * solid.dz
        guard envelope > 0 else { return nil }
        if femResolvesPrintLines {
            return L("Printed part: every print line has its own elements, so walls, infill and the gaps between them carry load as printed. Lines and layers count as fully welded.")
        }
        return String(format: L("Printed part: %.0f %% of its volume is plastic (walls and infill from the print file). Infill carries less than walls; stresses refer to the plastic itself."),
                      min(100, fill.depositedVolume / envelope * 100))
    }
}
