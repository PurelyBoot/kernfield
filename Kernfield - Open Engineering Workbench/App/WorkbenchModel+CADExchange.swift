import AppKit
import Foundation
import UniformTypeIdentifiers

/// STEP exchange of the CAD studio and the Topo-Opt → CAD → FEM round trip.
extension WorkbenchModel {
    /// Project-relative folder for STEP files used by CAD features.
    nonisolated static let cadImportFolder = "Geometry/CAD/imports"

    /// Copies a STEP file into the project and adds it as an editable body.
    func importSTEPIntoCAD() {
        guard let bundle = projectBundleURL else {
            statusMessage = L("Create or open a project before importing into CAD.")
            return
        }
        let panel = NSOpenPanel()
        panel.title = L("Import STEP into CAD")
        panel.allowedContentTypes = [UTType(filenameExtension: "step"), UTType(filenameExtension: "stp")].compactMap { $0 }
        guard panel.runModal() == .OK, let source = panel.url else { return }
        do {
            try STEPImportLimits.requireCompleteSTEP(at: source)
            let relative = try copyIntoCADImports(source, bundle: bundle)
            var feature = CADFeature.primitive(.importedBody)
            feature.name = source.deletingPathExtension().lastPathComponent
            feature.sourcePath = relative
            cadDocument.features.append(feature)
            try saveProject()
            statusMessage = L("Imported \(source.lastPathComponent) as a body.")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// Writes the evaluated part as STEP into exports/CAD.
    func exportCADSTEP(schema: OpenCASCADEBRepService.STEPSchema) {
        guard let directory = exportsDirectoryURL(for: .cad) else {
            statusMessage = L("Create or open a project before exporting.")
            return
        }
        let stem = ProjectExportNaming.sanitizeStem(cadDocument.name.isEmpty ? "Part" : cadDocument.name)
        let url = ProjectExportNaming.nextVersionedURL(directory: directory, stem: "\(stem)-\(schema.title)", ext: "step")
        let document = cadDocument
        let bundle = projectBundleURL
        isCADEvaluating = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try OpenCASCADEBRepService.exportSTEP(document: document, projectBundleURL: bundle, to: url, schema: schema) }
            await MainActor.run {
                self.isCADEvaluating = false
                switch result {
                case .success:
                    self.statusMessage = L("Exported \(url.lastPathComponent) (\(schema.title)).")
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let error):
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    /// Builds the CAD part as project geometry and opens FEM to re-check it.
    func checkCADInFEM() {
        buildCADBRep { [weak self] in
            guard let self else { return }
            self.calculiXCasePath = ""
            self.femResultsSummary = nil
            self.femNodalResults = nil
            self.femResultsMesh = nil
            self.femStep = .setup
            self.selection = .module("fem.calculix")
            self.statusMessage = L("CAD part active in FEM. Check material, loads and supports, then mesh and solve.")
        }
    }

    /// Takes the smoothed Topo-Opt proposal into the CAD studio as an editable
    /// B-rep body; earlier solid features are suppressed (undo in the timeline).
    func sendTopologyResultToCAD() async {
        guard let bundle = projectBundleURL else {
            topoStatusText = L("Create or open a .kernfield project first.")
            return
        }
        guard let solid = topoProposalDesignSpace, let densities = topoDensityField else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            return
        }
        let smoothing = topoSurfaceSmoothing
        let field = topoOptimizationResult?.surfaceField
        let preserved = topoOptimizationResult?.preservedFaces
        let projectName = project.name
        let run = topoRunHistory.first(where: { $0.id == topoSelectedRunID })?.number
        do {
            let relative = try await Task.detached(priority: .userInitiated) { () -> String in
                let kept = TopologyResultExport.keptSolid(designSpace: solid, densities: densities)
                let mesh = try TopologyResultExport.smoothedShellMesh(from: kept, preserving: solid, smoothing: smoothing, field: field, preserved: preserved)
                let folder = bundle.appendingPathComponent(Self.cadImportFolder, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt")
                let url = ProjectExportNaming.nextVersionedURL(directory: folder, stem: stem, ext: "step")
                _ = try TopologyResultExport.writeSTEP(mesh: mesh, smoothing: smoothing, to: url, name: stem, preserved: preserved)
                return "\(Self.cadImportFolder)/\(url.lastPathComponent)"
            }.value
            for index in cadDocument.features.indices where OpenCASCADEBRepService.solidKinds.contains(cadDocument.features[index].kind) {
                cadDocument.features[index].isEnabled = false
            }
            var feature = CADFeature.primitive(.importedBody)
            feature.name = run.map { L("Topo-Opt run \($0)") } ?? L("Topo-Opt result")
            feature.sourcePath = relative
            cadDocument.features.append(feature)
            try saveProject()
            topoStatusText = L("The proposal is now a CAD body. Edit it in the CAD studio, then use Check in FEM.")
            statusMessage = topoStatusText
            cadStudioRequested = true
            selection = .geometry
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = error.localizedDescription
        }
    }

    private func copyIntoCADImports(_ source: URL, bundle: URL) throws -> String {
        let folder = bundle.appendingPathComponent(Self.cadImportFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = ProjectExportNaming.sanitizeStem(source.deletingPathExtension().lastPathComponent)
        let target = ProjectExportNaming.nextVersionedURL(directory: folder, stem: stem, ext: "step")
        try FileManager.default.copyItem(at: source, to: target)
        return "\(Self.cadImportFolder)/\(target.lastPathComponent)"
    }
}
