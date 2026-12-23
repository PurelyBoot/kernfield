//
//  WorkbenchModel+CFDChannel.swift
//  Kernfield - Open Engineering Workbench
//
//  Case kind selection, setup validation summary and the geometry-free
//  Couette-Poiseuille channel pipeline (blockMesh → checkMesh → icoFoam → u(y)).
//

import Foundation

struct CFDSetupIssue: Identifiable, Hashable {
    enum Severity { case error, warning }
    var severity: Severity
    var message: String
    var id: String { "\(severity)-\(message)" }
}

extension WorkbenchModel {
    // MARK: Case kind

    func selectCFDCaseKind(_ kind: CFDCaseKind) {
        guard kind.isAvailable, kind != cfdSettings.caseKind else { return }
        cfdSettings.caseKind = kind
        cfdChannelStatus = ""
        cfdBoxChannelSelectedFaces = []
        cfdBoxChannelEditorPresented = false
    }

    // MARK: Setup summary

    /// Effective settings shown on the Case page before anything is written.
    var cfdSetupSummary: [(title: String, value: String)] {
        switch cfdSettings.caseKind {
        case .channel:
            let c = cfdSettings.channel
            return [
                (L("Case type"), cfdSettings.caseKind.title),
                (L("Experiment"), c.preset.title),
                (L("Channel L × h × depth"), String(format: "%.4g × %.4g × %.4g mm", c.lengthMillimetres, c.heightMillimetres, c.depthMillimetres)),
                (L("Cells X × Y × Z"), "\(c.cellsX) × \(c.cellsY) × 1 (empty)"),
                (L("Boundaries"), String(format: L("lower wall %.4g m/s · upper wall %.4g m/s · inlet/outlet Δp = %.4g Pa"), c.lowerWallSpeed, c.wallSpeed, c.pressureDropPascal)),
                (L("Fluid"), String(format: "Luft · %.4g °C · ρ = %.4f kg/m³ · μ = %.4g Pa·s", c.temperatureCelsius, c.density, c.dynamicViscosity)),
                (L("Solver"), String(format: "icoFoam (laminar, transient) · Δt = %.3g s · end %.4g s", c.timeStep, c.endTime)),
                ("Re (h, u_max)", String(format: "%.0f", c.reynoldsNumber))
            ]
        case .boxChannel:
            let b = cfdSettings.boxChannel
            let faces = CFDBoxFace.allCases.map { "\($0.title): \(b.boundary($0).kind.title)" }.joined(separator: " · ")
            return [
                (L("Case type"), cfdSettings.caseKind.title),
                (L("Box size"), String(format: "%.4g × %.4g × %.4g mm", b.sizeMillimetres.x, b.sizeMillimetres.y, b.sizeMillimetres.z)),
                (L("Cells X × Y × Z"), "\(b.cellsX) × \(b.cellsY) × \(b.cellsZ) (\(b.totalCells))"),
                (L("Boundaries"), faces),
                (L("Fluid"), String(format: "ρ = %.4f kg/m³ · μ = %.4g Pa·s", b.density, b.dynamicViscosity)),
                (L("Solver"), b.solver == .simpleFoam
                    ? "simpleFoam (laminar, steady) · \(b.iterations) iterations · \(b.convectionScheme.title)"
                    : String(format: "icoFoam (laminar, transient) · Δt = %.3g s · end %.4g s", b.timeStep, b.endTime)),
                ("Re", String(format: "%.0f", b.reynoldsNumber))
            ]
        case .internalFlow:
            let s = cfdSettings
            var rows: [(String, String)] = [
                (L("Case type"), s.caseKind.title),
                (L("Geometry"), importedGeometryPath.isEmpty ? "—" : URL(fileURLWithPath: importedGeometryPath).lastPathComponent),
                (L("Fluid"), "\(s.fluid.title) · \(s.fluidPropertySummary)")
            ]
            rows += s.openings.map { ($0.name, $0.role == .inlet ? String(format: "%.4g m/s", $0.value) : String(format: "%.4g Pa", $0.value)) }
            rows += [
                (L("Solver"), "\(s.solver.rawValue) · \(s.turbulenceModel)"),
                (s.solver.isTransient ? L("Time steps") : L("Iterations"), String(format: "%.0f", s.endTimeOrIterations)),
                (L("Cell size"), String(format: "%.4g mm", s.cellSizeMillimetres))
            ]
            if let reynolds = cfdDuctReynoldsNumber { rows.append(("Re", String(format: "%.0f", reynolds))) }
            return rows
        case .externalFlow:
            let s = cfdSettings
            var rows: [(String, String)] = [
                (L("Case type"), s.caseKind.title),
                (L("Geometry"), importedGeometryPath.isEmpty ? "—" : URL(fileURLWithPath: importedGeometryPath).lastPathComponent),
                (L("Fluid"), "\(s.fluid.title) · \(s.fluidPropertySummary)"),
                (L("Inflow"), "\(s.velocityDescription) · \(s.flowDirection.rawValue)"),
                (L("Ground"), s.groundMode.title),
                (L("Orientation"), s.orientationSummary),
                (L("Solver"), "\(s.solver.rawValue) · \(s.turbulenceModel)"),
                (s.solver.isTransient ? L("Time steps") : L("Iterations"), String(format: "%.0f · write every %.0f", s.endTimeOrIterations, s.writeInterval)),
                (L("Cell size"), String(format: "%.4g mm", s.cellSizeMillimetres)),
                (L("Mesh topology"), s.meshTopology.title),
                ("Re", String(format: "%.0f", s.reynoldsNumber))
            ]
            if let domain = currentComputationalDomain {
                rows.insert((L("Domain"), String(format: "%.1f × %.1f × %.1f mm", domain.length, domain.width, domain.height)), at: 2)
            }
            let changedSides = s.sideBoundaries.filter { $0.value.kind != .slip }.keys.sorted()
            if !changedSides.isEmpty {
                rows.append((L("Side boundaries"), changedSides.map { "\($0): \(s.sideBoundaries[$0]!.kind.title)" }.joined(separator: ", ")))
            }
            if let estimate = meshCellEstimate {
                rows.append((L("Estimated cells"), "\(estimate.totalText) background · \(estimate.finalMeshRangeText)"))
            }
            if s.evaluationBlend.isEnabled {
                let weights = CFDEvaluationMethod.allCases
                    .map { "\($0.title)=\(String(format: "%.2f", s.evaluationBlend.weight($0)))" }
                    .joined(separator: " · ")
                rows.append((L("Evaluation blend"), weights))
            }
            return rows
        }
    }

    /// Errors block case creation; warnings are shown only.
    var cfdSetupIssues: [CFDSetupIssue] {
        var issues: [CFDSetupIssue] = []
        func error(_ text: String) { issues.append(.init(severity: .error, message: text)) }
        func warning(_ text: String) { issues.append(.init(severity: .warning, message: text)) }
        if computeSettings.macPath.isEmpty { error(L("Set the Mac mount path in Settings.")) }
        switch cfdSettings.caseKind {
        case .internalFlow:
            cfdInternalFlowIssues(error: error, warning: warning)
        case .channel:
            if let message = cfdSettings.channel.validationMessage { error(message) }
            cfdSettings.channel.warnings.forEach(warning)
            if cfdChannelCasePath.isEmpty, !cfdChannelUnavailablePath.isEmpty {
                warning(L("Recorded channel case is unavailable: \(cfdChannelUnavailablePath). Use “Reconnect latest channel case…” or create a new case."))
            }
        case .boxChannel:
            for issue in cfdBoxChannelIssues where issue.message != L("Set the Mac mount path in Settings.") {
                issues.append(issue)
            }
        case .externalFlow:
            let s = cfdSettings
            if importedGeometryPath.isEmpty { error(L("Import geometry first.")) }
            if let box = geometryBoundingBox, let message = s.domainSizing.validationMessage(for: box) { error(message) }
            if !(s.inletVelocity.isFinite && s.inletVelocity > 0) { error(L("Inlet velocity must be greater than zero.")) }
            if !(s.cellSizeMillimetres.isFinite && s.cellSizeMillimetres > 0) { error(L("Cell size must be greater than zero.")) }
            if !(s.fluidDensity.isFinite && s.fluidDensity > 0 && s.dynamicViscosity.isFinite && s.dynamicViscosity > 0) {
                error(L("Density and viscosity must be finite positive numbers."))
            }
            if !(s.characteristicLengthMetres.isFinite && s.characteristicLengthMetres > 0) {
                error(L("Characteristic length must be a finite positive number."))
            }
            if !(s.endTimeOrIterations >= 1 && s.writeInterval >= 1) { error(L("Steps and write interval must be at least 1.")) }
            if CFDTurbulenceModel(rawValue: s.turbulenceModel) == nil { error(L("Unsupported turbulence model.")) }
            if let turbulence = CFDTurbulenceModel(rawValue: s.turbulenceModel), !s.solver.supports(turbulence) {
                error(L("icoFoam requires the Laminar turbulence setting."))
            }
            let movingOK = s.sideBoundaries.values.allSatisfy {
                $0.kind != .movingWall || [$0.velocityX, $0.velocityY, $0.velocityZ].allSatisfy(\.isFinite)
            }
            if !movingOK { error(L("Moving-wall velocities must be finite numbers.")) }
            s.ignoredSideBoundaryOverrides.forEach { warning(L("The boundary setting stored for \($0.patch) is ignored because, with the current flow and up direction, that face is: \($0.role.title).")) }
            if s.groundMode != .freeFlow, s.domainSizing.mode == .manualBounds,
               let box = geometryBoundingBox, let gap = s.manualFloorGap(for: box), gap > 1e-6 {
                warning(L("The ground (\(s.effectiveUpDirection.floorPatch)) lies \(String(format: "%.4g", gap)) mm below the geometry. Use “Use calculated limits” to put the floor at the underside of the body."))
            }
            if let size = cfdFinerCellSizeNeeded, let box = geometryBoundingBox {
                let text = String(format: "%.3g", size)
                warning(CFDBodyResolution.isThin(box, flowDirection: s.flowDirection)
                    ? L("The cells are too coarse for this thin body: lift can come out up to 50 % too low. Use \(text) mm or less (1/10 of the length along the flow).")
                    : L("The cells are coarse for this body. Use \(text) mm or less (1/5 of the length along the flow)."))
            }
            if s.turbulenceModel == CFDTurbulenceModel.laminar.rawValue, s.reynoldsNumber > 2300 {
                warning(L("Laminar selected at Re > 2300."))
            }
            if CFDBodyResolution.missesLaminarSeparation(turbulenceModel: s.turbulenceModel, reynolds: s.reynoldsNumber) {
                warning(L("At this Reynolds number the flow around round bodies separates laminar. The turbulence models cannot show that: drag of spheres and cylinders comes out up to half too low. Bodies with sharp edges are not affected."))
            }
            cfdSymmetryPlanarity.filter { !$0.isPlanar }.map(\.message).forEach(error)
            if let check = cfdMeshTopologyCheck {
                check.errors.forEach(error)
                check.warnings.forEach(warning)
            }
            if let estimate = meshCellEstimate, estimate.level == .red {
                warning(L("The estimated cell count exceeds this Mac's comfortable budget."))
            }
        }
        return issues
    }

    /// Topology input from the current geometry and domain (external flow).
    var cfdMeshTopologyInput: CFDMeshTopologyBuilder.Input? {
        guard cfdSettings.caseKind == .externalFlow,
              let domain = currentComputationalDomain, let box = geometryBoundingBox else { return nil }
        return CaseBuilder().topologyInput(settings: cfdSettings.asSimulationSettings(), domain: domain, body: box)
    }

    /// Errors and warnings of the selected background topology; nil for Cartesian.
    var cfdMeshTopologyCheck: CFDMeshTopologyCheck? {
        guard cfdSettings.meshTopology != .cartesian, let input = cfdMeshTopologyInput else { return nil }
        return CFDMeshTopologyBuilder.check(input)
    }

    /// Planarity of the chosen symmetry faces in the background mesh.
    var cfdSymmetryPlanarity: [CFDPatchPlanarity] {
        guard cfdSettings.caseKind == .externalFlow, !cfdSettings.symmetryPatchNames.isEmpty,
              let domain = currentComputationalDomain, let box = geometryBoundingBox else { return [] }
        return CaseBuilder().symmetryPlanarity(settings: cfdSettings.asSimulationSettings(), domain: domain, body: box)
    }

    /// Block layout of the selected topology for the mesh summary.
    var cfdMeshTopologyLayout: CFDBlockMeshLayout? {
        guard let input = cfdMeshTopologyInput, cfdMeshTopologyCheck?.isValid ?? true else { return nil }
        return try? CFDMeshTopologyBuilder.build(input)
    }

    var cfdSetupHasErrors: Bool { cfdSetupIssues.contains { $0.severity == .error } }

    // MARK: User-defined box channel

    /// Errors and warnings of the freely defined box channel; errors block export.
    var cfdBoxChannelIssues: [CFDSetupIssue] {
        var issues: [CFDSetupIssue] = []
        if computeSettings.macPath.isEmpty {
            issues.append(.init(severity: .error, message: L("Set the Mac mount path in Settings.")))
        }
        let box = cfdSettings.boxChannel
        issues += box.validationErrors.map { CFDSetupIssue(severity: .error, message: $0) }
        issues += box.warnings.map { CFDSetupIssue(severity: .warning, message: $0) }
        return issues
    }

    /// Applies one boundary to all selected faces of the box channel.
    func setBoxChannelBoundary(_ boundary: CFDBoxFaceBoundary, for faces: Set<CFDBoxFace>) {
        cfdSettings.boxChannel.setBoundary(boundary, for: faces)
    }

    /// Writes an editor draft to the selected faces (each face gets its own
    /// normal inlet/outlet velocity) and closes the editor.
    func applyBoxChannelDraft(_ draft: CFDBoxBoundaryDraft, to faces: Set<CFDBoxFace>) {
        guard !faces.isEmpty else { return }
        cfdSettings.boxChannel = draft.applied(to: cfdSettings.boxChannel, faces: faces)
        cfdBoxChannelEditorPresented = false
    }

    /// Opens the boundary editor for the current face selection.
    func openBoxChannelEditor() {
        guard !cfdBoxChannelSelectedFaces.isEmpty else { return }
        cfdBoxChannelEditorPresented = true
    }

    /// Writes the box channel as an OpenFOAM case below the Mac mount path.
    @discardableResult
    func createBoxChannelCase() -> URL? {
        guard !isComputeBusy, !cfdBoxChannelIssues.contains(where: { $0.severity == .error }) else { return nil }
        do {
            let root = URL(fileURLWithPath: computeSettings.macPath, isDirectory: true)
            let folder = try CFDBoxChannelCase.create(in: root, name: "BoxChannel", settings: cfdSettings.boxChannel)
            cfdChannelCasePath = folder.path
            cfdChannelCaseSettings = nil
            cfdChannelProfile = nil
            cfdChannelUnavailablePath = ""
            cfdChannelStatus = L("Box channel case created. Generate the mesh next.")
            project.recordAnalysisCase(
                moduleID: Self.boxChannelAnalysisModuleID,
                name: folder.lastPathComponent,
                caseDirectoryPath: folder.path,
                status: .ready
            )
            if projectBundleURL != nil {
                do { try saveProject() } catch {
                    cfdChannelStatus = String(format: L("Box channel case could not be saved in the project: %@"), error.localizedDescription)
                }
            }
            return folder
        } catch {
            cfdChannelStatus = error.localizedDescription
            return nil
        }
    }

    static let boxChannelAnalysisModuleID = "cfd.boxChannel"

    /// blockMesh + checkMesh for the bound box-channel case.
    func meshBoxChannelCase() async {
        guard !cfdChannelCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        let path = cfdChannelCasePath
        let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: path)) ?? cfdSettings.boxChannel
        isComputeBusy = true
        computeProgress = 0.05
        defer { isComputeBusy = false }
        do {
            let adapter = try await prepareChannelCompute(path: path)
            cfdChannelStatus = L("blockMesh + checkMesh…")
            try await adapter.mesh(casePath: path) { [weak self] message, progress in
                Task { @MainActor in
                    self?.computeProgress = progress
                    self?.cfdChannelStatus = message
                }
            }
            cfdChannelStatus = String(format: L("Box mesh ready (%lld × %lld × %lld)."), box.cellsX, box.cellsY, box.cellsZ)
        } catch {
            cfdChannelStatus = error.localizedDescription
        }
    }

    /// Runs the selected solver for the bound box-channel case.
    func runBoxChannelCase(continuing: Bool = false) async {
        guard !cfdChannelCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        let path = cfdChannelCasePath
        let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: path)) ?? cfdSettings.boxChannel
        isSimulationRunning = true
        computeProgress = 0.05
        defer { isSimulationRunning = false }
        do {
            let adapter = try await prepareChannelCompute(path: path)
            if !cfdChannelHasMesh {
                cfdChannelStatus = L("blockMesh + checkMesh…")
                try await adapter.mesh(casePath: path) { _, _ in }
            }
            let latest = continuing ? OpenFOAMSolverPipeline.latestResultTime(casePath: path) : nil
            if continuing {
                guard box.solver == .simpleFoam, let latest else {
                    throw ComputeBackendError.notReady(L("A completed simpleFoam time directory is needed to continue."))
                }
                try ControlDictPatcher.updateTiming(
                    casePath: path, endTime: latest + Double(box.iterations),
                    writeInterval: Double(max(1, box.iterations / box.writeCount)))
            }
            try ControlDictPatcher.setStartFrom(casePath: path, continuing: continuing)
            cfdChannelStatus = "\(box.solver.rawValue) running…"
            try await adapter.runSolver(
                casePath: path, solver: box.solver.rawValue,
                endTime: box.solver == .simpleFoam ? (latest ?? 0) + Double(box.iterations) : box.endTime,
                timeStepSeconds: box.solver == .simpleFoam ? nil : box.timeStep,
                continuingFrom: latest
            ) { [weak self] message, progress in
                self?.cfdChannelStatus = message
                self?.computeProgress = progress
            }
            var inputs = cfdSettings
            inputs.boxChannel = box
            inputs.solver = box.solver
            recordChannelRun(inputs, path: path, profileError: nil)
            cfdChannelStatus = L("Box channel solve finished.")
        } catch {
            cfdChannelStatus = error.localizedDescription
        }
    }

    // MARK: Channel pipeline

    var cfdChannelHasMesh: Bool {
        !cfdChannelCasePath.isEmpty && CouetteChannelCase.hasMesh(at: URL(fileURLWithPath: cfdChannelCasePath))
    }

    func createChannelCase() {
        guard !isComputeBusy, !cfdSetupHasErrors else { return }
        do {
            let root = URL(fileURLWithPath: computeSettings.macPath, isDirectory: true)
            let settings = cfdSettings.channel
            let name = "Couette_\(settings.preset.rawValue)".replacingOccurrences(of: " ", with: "_")
            let folder = try CouetteChannelCase.create(in: root, name: name, settings: settings)
            bindChannelCase(at: folder, settings: settings, status: .ready,
                            message: L("Case created. Generate the 2D mesh next."))
        } catch {
            cfdChannelStatus = error.localizedDescription
        }
    }

    /// Analysis record key of the geometry-free channel case (no geometry ID).
    static let channelAnalysisModuleID = "cfd.channel"

    /// Records the channel case in the project document so it is restored on reopen.
    func persistChannelCaseBinding(status: AnalysisStatus) {
        guard !cfdChannelCasePath.isEmpty else { return }
        project.recordAnalysisCase(
            moduleID: Self.channelAnalysisModuleID,
            name: URL(fileURLWithPath: cfdChannelCasePath).lastPathComponent,
            caseDirectoryPath: cfdChannelCasePath,
            status: status
        )
        guard projectBundleURL != nil else { return }
        do { try saveProject() } catch {
            cfdChannelStatus = L("Channel case could not be saved in the project: \(error.localizedDescription)")
        }
    }

    /// Restores the recorded channel case (path, settings snapshot, profile) after opening a project.
    func restoreChannelCaseBinding() {
        cfdChannelUnavailablePath = ""
        guard let recorded = project.analysisCasePath(moduleID: Self.channelAnalysisModuleID) else { return }
        guard let url = resolveChannelCaseDirectory(recorded: recorded),
              let stored = CouetteChannelCase.storedSettings(at: url) else {
            cfdChannelUnavailablePath = recorded
            cfdChannelStatus = L("Recorded channel case is unavailable: \(recorded). Use “Reconnect latest channel case…” or create a new case.")
            return
        }
        let remapped = url.path != recorded
        cfdChannelCasePath = url.path
        cfdChannelCaseSettings = stored
        cfdChannelUnavailablePath = ""
        cfdChannelStatus = L("Restored channel case \(url.lastPathComponent).")
        loadChannelProfile(silently: true)
        if remapped {
            persistChannelCaseBinding(status: cfdChannelProfile == nil ? .ready : .completed)
        }
    }

    /// Reattach the newest channel case on the mount.
    func reconnectLatestChannelCase() {
        let root = URL(fileURLWithPath: computeSettings.macPath, isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let latest = folders.filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(CouetteChannelCase.settingsFileName).path)
        }.max {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        guard let latest, let stored = CouetteChannelCase.storedSettings(at: latest) else {
            cfdChannelStatus = L("No channel case found under \(computeSettings.macPath).")
            return
        }
        cfdChannelCasePath = latest.path
        cfdChannelCaseSettings = stored
        cfdChannelUnavailablePath = ""
        cfdChannelStatus = L("Reconnected \(latest.lastPathComponent).")
        loadChannelProfile(silently: true)
        persistChannelCaseBinding(status: cfdChannelProfile == nil ? .ready : .completed)
    }

    /// Binds a newly created channel folder into the session and project document.
    private func bindChannelCase(
        at folder: URL,
        settings: CouetteChannelSettings,
        status: AnalysisStatus,
        message: String
    ) {
        cfdChannelCasePath = folder.path
        cfdChannelCaseSettings = settings
        cfdChannelUnavailablePath = ""
        cfdChannelProfile = nil
        cfdChannelStatus = message
        persistChannelCaseBinding(status: status)
    }

    /// Resolves a recorded channel path, including copies under the managed work/archive roots.
    private func resolveChannelCaseDirectory(recorded: String) -> URL? {
        let name = URL(fileURLWithPath: recorded).lastPathComponent
        var candidates: [URL] = [
            URL(fileURLWithPath: recorded, isDirectory: true),
            caseWorkspace.workingRoot.appendingPathComponent(name, isDirectory: true),
            caseWorkspace.archiveRoot.appendingPathComponent(name, isDirectory: true)
        ]
        if !computeSettings.macPath.isEmpty {
            candidates.append(URL(fileURLWithPath: computeSettings.macPath, isDirectory: true)
                .appendingPathComponent(name, isDirectory: true))
        }
        var seen = Set<String>()
        for url in candidates {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            if CouetteChannelCase.storedSettings(at: url) != nil { return url }
        }
        return nil
    }

    private func prepareChannelCompute(path: String) async throws -> OpenFOAMSolverAdapter {
        let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
        try await preflight.ensureRemoteTools([.multipass, .openFOAM], casePath: path) { [weak self] message in
            self?.cfdChannelStatus = message
        }
        if !computeBackend.status.isReady { try await computeBackend.start() }
        return OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
    }

    func meshChannelCase() async {
        guard !cfdChannelCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        let path = cfdChannelCasePath
        isComputeBusy = true
        computeProgress = 0.05
        defer { isComputeBusy = false }
        do {
            let adapter = try await prepareChannelCompute(path: path)
            cfdChannelStatus = L("blockMesh + checkMesh…")
            try await adapter.mesh(casePath: path) { [weak self] message, progress in
                Task { @MainActor in
                    self?.computeProgress = progress
                    self?.cfdChannelStatus = message
                }
            }
            cfdChannelStatus = L("2D mesh ready (\(cfdChannelCaseSettings.map { "\($0.cellsX) × \($0.cellsY) × 1" } ?? "")).")
            persistChannelCaseBinding(status: .ready)
        } catch {
            cfdChannelStatus = error.localizedDescription
        }
    }

    func runChannelCase() async {
        guard !cfdChannelCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        let path = cfdChannelCasePath
        let settings = cfdChannelCaseSettings ?? cfdSettings.channel
        isSimulationRunning = true
        computeProgress = 0.05
        defer { isSimulationRunning = false }
        do {
            let adapter = try await prepareChannelCompute(path: path)
            if !cfdChannelHasMesh {
                cfdChannelStatus = L("blockMesh + checkMesh…")
                try await adapter.mesh(casePath: path) { _, _ in }
            }
            cfdChannelStatus = L("icoFoam running…")
            try await adapter.runSolver(
                casePath: path, solver: "icoFoam", endTime: settings.endTime, timeStepSeconds: settings.timeStep
            ) { [weak self] message, progress in
                self?.cfdChannelStatus = message
                self?.computeProgress = progress
            }
            loadChannelProfile(silently: false)
            var inputs = cfdSettings
            inputs.channel = settings
            inputs.solver = .icoFoam
            recordChannelRun(inputs, path: path, profileError: cfdChannelProfile?.maximumRelativeError)
            persistChannelCaseBinding(status: cfdChannelProfile == nil ? .failed : .completed)
        } catch {
            cfdChannelStatus = error.localizedDescription
            persistChannelCaseBinding(status: .failed)
        }
    }

    func loadChannelProfile(silently: Bool = false) {
        guard !cfdChannelCasePath.isEmpty else { return }
        let url = URL(fileURLWithPath: cfdChannelCasePath)
        let settings = cfdChannelCaseSettings ?? CouetteChannelCase.storedSettings(at: url) ?? cfdSettings.channel
        do {
            let profile = try CouetteProfileReader.read(caseURL: url, settings: settings)
            cfdChannelProfile = profile
            cfdChannelStatus = String(format: L("Profile at t = %.4g s loaded · max deviation %.2f %%."),
                                      profile.time, profile.maximumRelativeError * 100)
        } catch {
            if !silently { cfdChannelStatus = error.localizedDescription }
        }
    }
}
