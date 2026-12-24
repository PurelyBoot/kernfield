//
//  WorkbenchModel+GenerativeDesign.swift
//  Kernfield - Open Engineering Workbench
//
//  Runs, comparison, export and hand-over (CAD studio, FEM) of process-driven
//  generative design.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

extension WorkbenchModel {
    nonisolated static let generativeDesignConfigurationKey = "design.generative"

    /// Design space, boundary conditions and material from the FEM setup.
    func generativeDesignInput() throws -> GenerativeDesignInput {
        guard let material = selectedFEMMaterial, material.youngsModulusPa > 0 else { throw GenerativeDesignError.missingMaterial }
        var mesh = cachedImportedSTLMesh
        if mesh == nil, !importedGeometryPath.isEmpty {
            mesh = try? STLAnalyzer().parseSTL(at: importedGeometryPath)
            cachedImportedSTLMesh = mesh
        }
        let solid: VoxelSolid
        if let cached = cachedImportedVoxelSolid {
            solid = cached.withoutPrintData
        } else if let mesh {
            solid = try STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: max(0.2, femSettings.elementSizeMillimetres))
        } else {
            throw GenerativeDesignError.noDesignSpace
        }
        return GenerativeDesignInput(designSpace: solid, stlMesh: mesh, fem: femSettings, material: material,
                                     preserveRegions: topoSettings.preserveRegions)
    }

    func runGenerativeDesign() {
        startGenerativeDesign(processes: [generativeDesign.settings.process])
    }

    /// Runs all three processes with the same goal and boundary conditions.
    func compareManufacturingProcesses() {
        startGenerativeDesign(processes: ManufacturingProcess.allCases)
    }

    func cancelGenerativeDesign() {
        generativeDesign.cancelFlag.cancel()
        generativeDesign.statusText = L("Stopping after the current iteration…")
    }

    private func startGenerativeDesign(processes: [ManufacturingProcess]) {
        let state = generativeDesign
        guard !state.isRunning, !isComputeBusy, !isFEMSimulationRunning, !isSimulationRunning else { return }
        let input: GenerativeDesignInput
        do { input = try generativeDesignInput() } catch {
            state.statusText = error.localizedDescription
            statusMessage = state.statusText
            return
        }
        let flag = GenerativeCancelFlag()
        state.cancelFlag = flag
        state.isRunning = true
        state.liveHistory = []
        state.step = .run
        isComputeBusy = true
        computeProgress = 0.02
        let base = state.settings
        state.task = Task { [weak self] in
            var finished: [GenerativeDesignResult] = []
            var failure: String?
            for (index, process) in processes.enumerated() {
                guard !flag.isCancelled else { break }
                var settings = base
                settings.process = process
                state.liveProcess = process
                state.liveHistory = []
                let share = 1 / Double(processes.count)
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try GenerativeDesignPipeline.run(
                            input: input, settings: settings, isCancelled: { flag.isCancelled },
                            onProgress: { message, fraction in
                                Task { @MainActor in
                                    self?.computeDetail = "\(process.shortTitle): \(message)"
                                    self?.computeProgress = (Double(index) + fraction) * share
                                    state.statusText = "\(process.shortTitle): \(message)"
                                }
                            },
                            onIterate: { iterate in
                                Task { @MainActor in state.liveHistory.append(iterate) }
                            })
                    }.value
                    finished.append(result)
                    state.results.append(result)
                    if state.results.count > 12 { state.results.removeFirst(state.results.count - 12) }
                } catch is CancellationError {
                    failure = L("Run stopped.")
                    break
                } catch {
                    failure = error.localizedDescription
                    break
                }
            }
            guard let self else { return }
            state.isRunning = false
            state.liveProcess = nil
            self.isComputeBusy = false
            self.computeProgress = failure == nil ? 1 : 0
            if processes.count > 1 { state.comparison = finished }
            if let last = finished.last {
                self.selectGenerativeResult(last.id)
                state.step = .results
            }
            let summary = finished.last.map { result in
                String(format: L("%@: mass −%.0f%%, stiffness %.0f%% of the design space, rules %@."),
                       result.process.shortTitle, result.massReduction * 100, result.relativeStiffness * 100,
                       result.allRulesPassed ? L("met") : L("not all met"))
            }
            state.statusText = failure ?? summary ?? L("No result.")
            self.statusMessage = state.statusText
            self.computeDetail = state.statusText
        }
    }

    func selectGenerativeResult(_ id: UUID) {
        let state = generativeDesign
        state.selectedResultID = id
        guard let result = state.selectedResult else { state.previewMesh = nil; return }
        Task { [weak state] in
            let mesh = try? await Task.detached(priority: .userInitiated) { try GenerativeDesignExport.previewMesh(result) }.value
            guard let state, state.selectedResultID == id else { return }
            state.previewMesh = mesh
        }
    }

    // MARK: Export

    private func generativeExportURL(ext: String, title: String, result: GenerativeDesignResult) throws -> URL {
        let stem = ProjectExportNaming.sanitizeStem("\(project.name)-generative-\(result.process.shortTitle)")
        if let bundle = projectBundleURL {
            let folder = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .generativeDesign)
            return ProjectExportNaming.nextVersionedURL(directory: folder, stem: stem, ext: ext)
        }
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = "\(stem)_v001.\(ext)"
        panel.allowedContentTypes = [UTType(filenameExtension: ext)].compactMap { $0 }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { throw CancellationError() }
        return url
    }

    private func reportExport(_ work: () throws -> URL) {
        do {
            let url = try work()
            generativeDesign.statusText = L("Saved \(url.lastPathComponent).")
        } catch is CancellationError {
            return
        } catch {
            generativeDesign.statusText = error.localizedDescription
        }
        statusMessage = generativeDesign.statusText
    }

    func exportGenerativeSTL() {
        guard let result = generativeDesign.selectedResult else { return }
        reportExport {
            let url = try generativeExportURL(ext: "stl", title: L("Export STL"), result: result)
            try STLMeshPrep.writeBinarySTL(mesh: GenerativeDesignExport.surfaceMesh(result), to: url)
            return url
        }
    }

    func exportGenerative3MF() {
        guard let result = generativeDesign.selectedResult else { return }
        reportExport {
            let url = try generativeExportURL(ext: "3mf", title: L("Export 3MF"), result: result)
            let data = try GenerativeDesignExport.threeMFData(mesh: GenerativeDesignExport.surfaceMesh(result), name: project.name)
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    /// 3-axis: exact B-rep of the feature tree (Gmsh/OpenCASCADE); otherwise a faceted solid.
    func exportGenerativeSTEP() {
        guard let result = generativeDesign.selectedResult else { return }
        reportExport {
            let url = try generativeExportURL(ext: "step", title: L("Export STEP"), result: result)
            if result.process == .milling3Axis {
                var document = CADPartDocument.standard
                document.name = project.name
                document.features = PrismaticContours.cadFeatures(GenerativeDesignExport.prismaticPart(result), name: L("Generative"))
                if (try? OpenCASCADEBRepService.exportSTEP(document: document, projectBundleURL: projectBundleURL, to: url, schema: .ap242)) != nil {
                    return url
                }
            }
            try FacetedBRepSTEPWriter.write(mesh: GenerativeDesignExport.surfaceMesh(result), to: url, name: project.name)
            return url
        }
    }

    func exportGenerativeReportCSV() {
        guard let result = generativeDesign.selectedResult else { return }
        reportExport {
            let url = try generativeExportURL(ext: "csv", title: L("Export report"), result: result)
            try GenerativeDesignExport.reportCSV(result).write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    // MARK: Hand-over

    /// 3-axis results become sketch + extrude features; freeform results an imported faceted body.
    func sendGenerativeResultToCAD() async {
        let state = generativeDesign
        guard let result = state.selectedResult else { return }
        guard let bundle = projectBundleURL else {
            state.statusText = L("Create or open a .kernfield project first.")
            return
        }
        let projectName = project.name
        do {
            var added: [CADFeature]
            if result.process == .milling3Axis {
                let part = await Task.detached(priority: .userInitiated) { GenerativeDesignExport.prismaticPart(result) }.value
                added = PrismaticContours.cadFeatures(part, name: L("Generative 3-axis"))
                if part.reducedFillets > 0 {
                    state.statusText = String(format: L("%d inside corners were too short for the full cutter radius and got a smaller fillet."), part.reducedFillets)
                }
            } else {
                let importFolder = Self.cadImportFolder
                let relative = try await Task.detached(priority: .userInitiated) { () -> String in
                    let mesh = try GenerativeDesignExport.surfaceMesh(result)
                    let folder = bundle.appendingPathComponent(importFolder, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let stem = ProjectExportNaming.sanitizeStem("\(projectName)-generative-\(result.process.shortTitle)")
                    let url = ProjectExportNaming.nextVersionedURL(directory: folder, stem: stem, ext: "step")
                    try SmoothSolidExport.write(mesh: mesh, to: url, name: stem)
                    return "\(importFolder)/\(url.lastPathComponent)"
                }.value
                var feature = CADFeature.primitive(.importedBody)
                feature.name = L("Generative \(result.process.shortTitle)")
                feature.sourcePath = relative
                added = [feature]
            }
            for index in cadDocument.features.indices where OpenCASCADEBRepService.solidKinds.contains(cadDocument.features[index].kind) {
                cadDocument.features[index].isEnabled = false
            }
            cadDocument.features += added
            try saveProject()
            if result.process == .milling3Axis {
                state.statusText = L("The part is now a sketch-and-extrude feature tree in the CAD studio (earlier solids are suppressed). Edit levels and fillets there, then use Check in FEM.")
            } else {
                state.statusText = L("The surface is now a CAD body (earlier solids are suppressed). Edit it in the CAD studio, then use Check in FEM.")
            }
            statusMessage = state.statusText
            cadStudioRequested = true
            selection = .geometry
        } catch {
            state.statusText = error.localizedDescription
            statusMessage = state.statusText
        }
    }

    /// Activates the result surface as project geometry for a CalculiX check.
    func sendGenerativeResultToFEM() async {
        let state = generativeDesign
        do { try ensureProjectCanChange() } catch { state.statusText = error.localizedDescription; return }
        guard let result = state.selectedResult else { return }
        guard let bundle = projectBundleURL else {
            state.statusText = L("Create or open a .kernfield project first.")
            return
        }
        let projectName = project.name
        do {
            let written = try await Task.detached(priority: .userInitiated) { () -> (URL, String, STLMesh) in
                let mesh = try GenerativeDesignExport.surfaceMesh(result)
                let directory = try ProjectExportNaming.geometryDirectory(projectBundleURL: bundle)
                let stem = ProjectExportNaming.sanitizeStem("\(projectName)-generative-\(result.process.shortTitle)")
                let url = ProjectExportNaming.nextVersionedURL(directory: directory, stem: stem, ext: "stl")
                try STLMeshPrep.writeBinarySTL(mesh: mesh, to: url)
                return (url, "\(ProjectExportNaming.geometryFolderName)/\(url.lastPathComponent)", mesh)
            }.value
            let imported = ImportedGeometry(
                sourceURL: written.0, storedURL: written.0, relativePath: written.1, formatHint: "stl",
                boundingBox: written.2.boundingBox, triangleCount: written.2.triangleCount,
                detailSummary: L("Generative design result (\(result.process.shortTitle)) — original geometry kept. FEM remeshes this STL; check material, loads and supports on the new surface before solving."))
            guard applyImportedGeometry(imported, projectBundleURL: bundle) else {
                throw GenerativeDesignError.unmappedRegion(statusMessage)
            }
            try saveProject()
            calculiXCasePath = ""
            femResultsSummary = nil
            femNodalResults = nil
            femResultsMesh = nil
            femStep = .setup
            selection = .module("fem.calculix")
            state.statusText = L("Added \(written.0.lastPathComponent). Check material, loads and supports on this surface, then recreate the FEM case and solve with CalculiX.")
            statusMessage = state.statusText
        } catch {
            state.statusText = error.localizedDescription
            statusMessage = state.statusText
        }
    }
}
