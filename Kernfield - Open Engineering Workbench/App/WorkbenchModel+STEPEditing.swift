//
//  WorkbenchModel+STEPEditing.swift
//  Kernfield - Open Engineering Workbench
//
//  Edit an imported STEP in the CAD studio before it is tessellated:
//  STEP import sheet (or an existing part) → CAD bodies → edits → the same
//  import sheet with scale and quality → work mesh.
//

import Foundation

extension WorkbenchModel {
    /// Takes the STEP of the open import sheet into the CAD studio, with the
    /// chosen scale and without the parts left out. No work mesh is built yet.
    func openPendingSTEPInCAD() {
        guard let pending = pendingSTEPImport else { return }
        let selection = pending.assembly == nil || pending.selection.isEmpty ? nil : pending.selection
        var names: [String] = []
        if let structure = pending.assembly {
            let states = pending.selection.partStates(in: structure)
            // Mirrored copies change the order of the bodies: number them then.
            if !states.contains(where: \.mirrored) {
                names = zip(structure.parts, states).filter { $0.1.included }.map { $0.0.name }
            }
        }
        openSTEPInCAD(
            masterURL: pending.masterURL, displayName: pending.sourceURL.deletingPathExtension().lastPathComponent,
            selection: selection, partNames: names, unitScale: { pending.unitScale }
        )
    }

    /// Takes the STEP master of a part that is already in the project into CAD.
    /// The part itself stays as it is.
    func editGeometryInCAD(_ reference: GeometryReference) {
        guard let bundle = projectBundleURL, let master = reference.masterRelativePath else { return }
        let masterURL = master.hasPrefix("/") ? URL(fileURLWithPath: master) : bundle.appendingPathComponent(master)
        guard FileManager.default.fileExists(atPath: masterURL.path) else {
            statusMessage = L("STEP master missing: \(master)")
            return
        }
        let mesh = reference.relativePath.hasPrefix("/") ? URL(fileURLWithPath: reference.relativePath) : bundle.appendingPathComponent(reference.relativePath)
        let selection = reference.stepAssemblySelection.flatMap { $0.isEmpty ? nil : $0 }
        openSTEPInCAD(
            masterURL: masterURL, displayName: masterURL.deletingPathExtension().lastPathComponent,
            selection: selection, partNames: [],
            unitScale: {
                // Older parts carry no scale: compare the sizes of a complete import.
                if let known = (try? STEPFaceCatalog.load(forSTL: mesh))?.unitScale { return known }
                guard selection == nil, let box = try? STLAnalyzer().parseSTL(at: mesh.path).boundingBox else { return 1 }
                return Self.stepUnitScale(step: masterURL, meshBox: box)
            }
        )
    }

    private func openSTEPInCAD(
        masterURL: URL, displayName: String, selection: STEPAssemblySelection?, partNames: [String],
        unitScale: @escaping @Sendable () -> Double
    ) {
        guard let bundle = projectBundleURL else { return }
        guard stepImportJob == nil else {
            statusMessage = L("A STEP import is already running.")
            return
        }
        let bytes = STEPImportLimits.fileSize(masterURL)
        guard selection != nil || bytes < STEPImportLimits.largeAssemblyBytes else {
            stepImportStatusText = STEPForCAD.Failure.tooLarge(bytes).localizedDescription
            statusMessage = stepImportStatusText
            return
        }
        let job = STEPImportJobState(stage: .cadBodies, fileName: masterURL.lastPathComponent, fileBytes: bytes)
        stepImportJob = job
        isSTEPTessellationBusy = true
        stepImportStatusText = ""
        let jobID = job.id
        let cancellation = job.cancellation
        let report = stepImportProgressReporter(jobID: jobID)
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try STEPForCAD.prepare(
                    masterURL: masterURL, bundleURL: bundle, displayName: displayName, selection: selection,
                    partNames: partNames, unitScale: unitScale(), cancellation: cancellation, progress: report
                )
            }
            await MainActor.run {
                if self.stepImportJob?.id == jobID { self.stepImportJob = nil }
                self.isSTEPTessellationBusy = false
                switch result {
                case .success(let features): self.adoptSTEPBodies(features, name: displayName)
                case .failure(let error):
                    if case GeometryImportError.cancelled = error {
                        self.stepImportStatusText = L("Opening in CAD cancelled.")
                    } else {
                        self.stepImportStatusText = error.localizedDescription
                    }
                    self.statusMessage = self.stepImportStatusText
                }
            }
        }
    }

    private func adoptSTEPBodies(_ features: [CADFeature], name: String) {
        var suppressed = false
        for index in cadDocument.features.indices
        where cadDocument.features[index].isEnabled && OpenCASCADEBRepService.solidKinds.contains(cadDocument.features[index].kind) {
            cadDocument.features[index].isEnabled = false
            suppressed = true
        }
        cadDocument.features += features
        cadDocument.name = name
        cadDocument.unitSystem = .millimetres
        // The CAD body has its own copy; the draft of the import can go.
        cancelPendingSTEPImport()
        do { try saveProject() } catch {
            statusMessage = error.localizedDescription
            return
        }
        statusMessage = suppressed
            ? L("STEP opened as \(features.count) CAD bodies; earlier CAD solids are suppressed in the timeline. Edit it, then choose Use as project geometry.")
            : L("STEP opened as \(features.count) CAD bodies. Edit it, then choose Use as project geometry.")
        cadStudioRequested = true
        selection = .geometry
    }

    /// Hands the edited CAD part to the import sheet: scale, parts and mesh
    /// quality are chosen there, then the work mesh is built.
    func meshCADPart() {
        guard let bundle = projectBundleURL else {
            statusMessage = L("Create or open a project before building a CAD solid.")
            return
        }
        let name = ProjectExportNaming.sanitizeStem(cadDocument.name.isEmpty ? "Part" : cadDocument.name)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-cad-\(UUID().uuidString)", isDirectory: true)
        startSTEPImport(from: folder.appendingPathComponent("\(name).step"), projectBundleURL: bundle, cadDocument: cadDocument)
    }

    /// Scale between a STEP file and the work mesh made from all of it.
    nonisolated static func stepUnitScale(step: URL, meshBox: STLBoundingBox) -> Double {
        guard let own = try? GmshSTEPConverter.boundingBox(masterURL: step) else { return 1 }
        let size = own.max - own.min
        let length = (size.x * size.x + size.y * size.y + size.z * size.z).squareRoot()
        let target = (meshBox.length * meshBox.length + meshBox.width * meshBox.width + meshBox.height * meshBox.height).squareRoot()
        return length > 0 && target > 0 && abs(target / length - 1) > 0.02 ? target / length : 1
    }
}
