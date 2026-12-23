//
//  WorkbenchModel+STEPImport.swift
//  Kernfield - Open Engineering Workbench
//
//  STEP import as a background job: coarse preview → scale / quality sheet →
//  work mesh. Every Gmsh run reports its phase, can be cancelled and ends
//  either with visible geometry or with a message that says why not.
//

import Foundation

/// A running STEP preview, work-mesh or re-tessellation step.
struct STEPImportJobState: Identifiable {
    enum Stage: Equatable { case preview, workMesh, retessellation, cadBodies }

    let id = UUID()
    var stage: Stage
    var fileName: String
    var fileBytes: Int64
    var startedAt = Date()
    var progress = STEPImportProgress(phase: .copying)
    var isCancelling = false
    let cancellation = STEPImportCancellation()

    var title: String {
        switch stage {
        case .preview: return L("Building STEP preview")
        case .workMesh: return L("Generating work mesh")
        case .retessellation: return L("Re-tessellating STEP master")
        case .cadBodies: return L("Opening STEP in CAD")
        }
    }

    /// Size note for large files: the user should know minutes are normal.
    var sizeNote: String? {
        guard fileBytes >= STEPImportLimits.largeAssemblyBytes else { return nil }
        return String(
            format: L("%@ STEP: reading a large assembly takes several minutes."),
            ByteCountFormatter.string(fromByteCount: fileBytes, countStyle: .file)
        )
    }
}

extension WorkbenchModel {
    var isSTEPImportRunning: Bool { stepImportJob != nil }

    /// Starts the STEP preview in the background and opens the import sheet,
    /// which shows progress until the preview is ready.
    /// With `cadDocument`, the edited CAD part is first written to `url`.
    func startSTEPImport(from url: URL, projectBundleURL: URL, cadDocument: CADPartDocument? = nil) {
        guard stepImportJob == nil else {
            statusMessage = L("A STEP import is already running.")
            return
        }
        let job = STEPImportJobState(stage: .preview, fileName: url.lastPathComponent, fileBytes: STEPImportLimits.fileSize(url))
        stepImportJob = job
        stepImportFailure = nil
        pendingSTEPImport = nil
        stepImportStatusText = ""
        isSTEPTessellationBusy = true
        isPresentingSTEPImportSheet = true
        selection = .geometry
        statusMessage = L("Reading STEP and building a coarse preview…")
        let jobID = job.id
        let cancellation = job.cancellation
        let report = stepImportProgressReporter(jobID: jobID)
        Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result: Result<PendingSTEPImport, Error>
            defer { if cadDocument != nil { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
            do {
                if let cadDocument {
                    report(STEPImportProgress(phase: .healing))
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try OpenCASCADEBRepService.exportSTEP(
                        document: cadDocument, projectBundleURL: projectBundleURL, to: url, schema: .ap214, cancellation: cancellation
                    )
                }
                var pending = try GeometryImportService().beginSTEPImport(
                    from: url, intoProjectBundle: projectBundleURL, cancellation: cancellation, progress: report
                )
                if let cadDocument {
                    // CAD dimensions are known; nothing to guess from the size.
                    pending.unitScale = cadDocument.unitSystem == .metres ? 1000 : 1
                    pending.isFromCAD = true
                }
                result = .success(pending)
            } catch {
                result = .failure(error)
            }
            await MainActor.run { self.completeSTEPPreview(jobID: jobID, result: result) }
        }
    }

    private func completeSTEPPreview(jobID: UUID, result: Result<PendingSTEPImport, Error>) {
        let current = stepImportJob?.id == jobID
        if current { stepImportJob = nil }
        isSTEPTessellationBusy = false
        switch result {
        case .success(let pending):
            guard current else {
                // Cancelled after Gmsh had finished: drop the files again.
                try? FileManager.default.removeItem(at: pending.previewSTLURL)
                try? FileManager.default.removeItem(at: pending.masterURL)
                return
            }
            var pending = pending
            if let structure = pending.assembly, structure.isAssembly, pending.selection.isEmpty, !pending.isFromCAD {
                // Construction helpers found by name start out hidden, so the
                // first view shows the vehicle, not its envelopes and jigs.
                for node in STEPAssemblySelection.suggestedHelperNodes(in: structure) {
                    pending.selection.setIncluded(false, path: node.path, in: structure)
                }
            }
            pendingSTEPImport = pending
            isPresentingSTEPImportSheet = true
            statusMessage = pending.assembly?.isAssembly == true
                ? String(format: L("Assembly read: %d parts. Leave out what does not belong in the mesh, then generate the work mesh."), pending.assembly?.partCount ?? 0)
                : L("Preview ready — set unit scale and mesh quality, then generate the work mesh.")
        case .failure(let error):
            pendingSTEPImport = nil
            isPresentingSTEPImportSheet = false
            if case GeometryImportError.cancelled = error {
                statusMessage = L("STEP import cancelled.")
                return
            }
            reportSTEPImportFailure(error)
        }
    }

    /// Stops the running Gmsh step. The preview stage closes the sheet; the
    /// work-mesh stage returns to the sheet with the chosen settings.
    func cancelSTEPImportJob() {
        guard var job = stepImportJob else { return }
        job.isCancelling = true
        stepImportJob = job
        job.cancellation.cancel()
        statusMessage = L("Cancelling STEP import…")
        if job.stage == .preview { isPresentingSTEPImportSheet = false }
    }

    func cancelPendingSTEPImport() {
        if stepImportJob != nil { cancelSTEPImportJob() }
        if let pending = pendingSTEPImport {
            try? FileManager.default.removeItem(at: pending.previewSTLURL)
            // The master is a fresh copy made by this import (never an
            // existing project file), so a cancelled import takes it away
            // again instead of leaving a 400 MB duplicate in geometry/.
            try? FileManager.default.removeItem(at: pending.masterURL)
        }
        pendingSTEPImport = nil
        isPresentingSTEPImportSheet = false
        isSTEPTessellationBusy = false
        stepImportStatusText = ""
    }

    func confirmPendingSTEPImport() {
        guard let pending = pendingSTEPImport, let projectBundleURL, stepImportJob == nil else { return }
        let options = pending.options
        let job = STEPImportJobState(stage: .workMesh, fileName: pending.masterURL.lastPathComponent, fileBytes: pending.masterBytes)
        stepImportJob = job
        isSTEPTessellationBusy = true
        stepImportStatusText = L("Tessellating work mesh (scale ×\(String(format: "%.4g", options.unitScale)), clmax \(String(format: "%.2f", options.characteristicLengthMaxMillimetres)) mm)…")
        statusMessage = stepImportStatusText
        let jobID = job.id
        let cancellation = job.cancellation
        let report = stepImportProgressReporter(jobID: jobID)
        Task.detached(priority: .userInitiated) {
            let result: Result<ImportedGeometry, Error>
            do {
                result = .success(try GeometryImportService().finishSTEPImport(
                    pending: pending, intoProjectBundle: projectBundleURL, options: options,
                    cancellation: cancellation, progress: report
                ))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                if self.stepImportJob?.id == jobID { self.stepImportJob = nil }
                self.isSTEPTessellationBusy = false
                switch result {
                case .success(let imported):
                    self.applyImportedGeometry(imported, projectBundleURL: projectBundleURL)
                    do { try self.saveProject() } catch {
                        self.statusMessage = error.localizedDescription
                    }
                    self.pendingSTEPImport = nil
                    self.isPresentingSTEPImportSheet = false
                    self.stepImportStatusText = ""
                    self.statusMessage = imported.detailSummary
                        ?? L("STEP work mesh ready (\(imported.triangleCount) triangles).")
                    self.selection = .geometry
                    self.cfdStep = .domain
                    if pending.isFromCAD { self.cadStudioCloseRequested = true }
                case .failure(let error):
                    // Keep the sheet with the chosen scale / quality usable.
                    var restored = pending
                    restored.unitScale = options.unitScale
                    restored.characteristicLengthMaxMillimetres = options.characteristicLengthMaxMillimetres
                    self.pendingSTEPImport = restored
                    if case GeometryImportError.cancelled = error {
                        self.stepImportStatusText = L("Work-mesh generation cancelled.")
                    } else {
                        self.stepImportStatusText = error.localizedDescription
                    }
                    self.statusMessage = self.stepImportStatusText
                }
            }
        }
    }

    /// Re-run Gmsh on the active STEP master with new scale / quality.
    func retessellateActiveSTEP(options: STEPTessellationOptions) {
        guard let projectBundleURL else {
            statusMessage = L("Open a project first.")
            return
        }
        guard stepImportJob == nil else {
            statusMessage = L("A STEP import is already running.")
            return
        }
        guard let reference = project.geometryReferences.first(where: { isActiveGeometryReference($0) }),
              let masterRel = reference.masterRelativePath else {
            statusMessage = L("Active part has no STEP master to re-tessellate.")
            return
        }
        let masterURL = projectBundleURL.appendingPathComponent(masterRel)
        guard FileManager.default.fileExists(atPath: masterURL.path) else {
            statusMessage = L("STEP master missing: \(masterRel)")
            return
        }
        let job = STEPImportJobState(stage: .retessellation, fileName: masterURL.lastPathComponent, fileBytes: STEPImportLimits.fileSize(masterURL))
        stepImportJob = job
        isSTEPTessellationBusy = true
        stepImportStatusText = L("Re-tessellating…")
        statusMessage = stepImportStatusText
        let stem = reference.displayName
        let stepSelection = reference.stepAssemblySelection
        let jobID = job.id
        let cancellation = job.cancellation
        let report = stepImportProgressReporter(jobID: jobID)
        Task.detached(priority: .userInitiated) {
            let result: Result<ImportedGeometry, Error>
            do {
                result = .success(try GeometryImportService().retessellateSTEPMaster(
                    masterURL: masterURL, intoProjectBundle: projectBundleURL, displayStem: stem, options: options,
                    selection: stepSelection, cancellation: cancellation, progress: report
                ))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                if self.stepImportJob?.id == jobID { self.stepImportJob = nil }
                self.isSTEPTessellationBusy = false
                switch result {
                case .success(let imported):
                    do {
                        try self.saveProject()
                        try self.backUpProject(.retessellation)
                    } catch {
                        self.stepImportStatusText = error.localizedDescription
                        self.statusMessage = error.localizedDescription
                        return
                    }
                    self.applyImportedGeometry(imported, projectBundleURL: projectBundleURL)
                    do { try self.saveProject() } catch {
                        self.statusMessage = error.localizedDescription
                    }
                    self.stepImportStatusText = ""
                    self.statusMessage = imported.detailSummary ?? L("Re-tessellation finished.")
                case .failure(let error):
                    if case GeometryImportError.cancelled = error {
                        self.stepImportStatusText = L("Re-tessellation cancelled.")
                    } else {
                        self.stepImportStatusText = error.localizedDescription
                    }
                    self.statusMessage = self.stepImportStatusText
                }
            }
        }
    }

    /// Projects imported before the display surface was kept: tessellate the
    /// STEP master once more in the background, only for the 3D views.
    /// Large assemblies would need minutes and gigabytes; they keep the work
    /// mesh until they are imported again.
    func prepareSTEPDisplaySurface() {
        Task { @MainActor [weak self] in
            guard let self, let bundle = self.projectBundleURL, !self.importedGeometryPath.isEmpty,
                  let reference = self.project.geometryReferences.first(where: { self.isActiveGeometryReference($0) }),
                  let master = reference.masterRelativePath, OCCSTEPTessellator.drawExecutable() != nil else { return }
            let work = URL(fileURLWithPath: self.importedGeometryPath)
            let output = STEPDisplaySurface.url(forSTL: work)
            let masterURL = master.hasPrefix("/") ? URL(fileURLWithPath: master) : bundle.appendingPathComponent(master)
            let bytes = STEPImportLimits.fileSize(masterURL)
            guard bytes > 0, bytes < STEPImportLimits.largeAssemblyBytes,
                  !FileManager.default.fileExists(atPath: output.path), self.stepDisplayJobs.insert(work.path).inserted else { return }
            let selection = reference.stepAssemblySelection
            await Task.detached(priority: .utility) {
                guard let bounds = try? STLAnalyzer().analyzeSTL(at: work.path),
                      let surface = try? STEPDisplaySurface.tessellate(masterURL: masterURL, selection: selection, workBounds: bounds) else { return }
                try? surface.write(to: output)
            }.value
            if FileManager.default.fileExists(atPath: output.path) {
                NotificationCenter.default.post(name: STEPDisplaySurface.readyNotification, object: work.path)
            }
        }
    }

    /// Shows a failed import as an alert and in the geometry panel, so the
    /// user never ends up with an empty view and no explanation.
    func reportSTEPImportFailure(_ error: Error) {
        let message = error.localizedDescription
        stepImportFailure = message
        statusMessage = message
        geometryAnalysisText = message
    }

    /// Progress callback for a background Gmsh run; ignores stale jobs.
    func stepImportProgressReporter(jobID: UUID) -> @Sendable (STEPImportProgress) -> Void {
        { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.stepImportJob?.id == jobID else { return }
                self.stepImportJob?.progress = progress
            }
        }
    }
}
