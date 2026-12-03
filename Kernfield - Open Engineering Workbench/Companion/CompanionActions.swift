//
//  CompanionActions.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// The only things the phone can trigger: the safe next steps of the CFD/FEM
/// workflow, each through the same WorkbenchModel method as the Mac button.
/// There is deliberately no shell, file or settings access.
enum CompanionActionID: String, CaseIterable, Codable {
    case createCFDCase = "cfd.createCase"
    case meshCFD = "cfd.mesh"
    case startCFDSolver = "cfd.solve"
    case cancelCFDSolver = "cfd.cancel"
    case prepareSurfaceView = "cfd.view.surface"
    case prepareStreamlinesView = "cfd.view.streamlines"
    case prepareVortexView = "cfd.view.vortices"
    case exportTimeVideo = "view.timeVideo"
    case startFEMSolver = "fem.solve"
    case cancelFEMSolver = "fem.cancel"
    case runRocketSizing = "rocket.sizing"
    case startRocketJet = "rocket.jet"
    case cancelRocketJet = "rocket.cancel"
    case exportRocketVideo = "rocket.video"
    case createReport = "report.create"
    case createPDFReport = "report.pdf"

    var module: String {
        switch self {
        case .createCFDCase, .meshCFD, .startCFDSolver, .cancelCFDSolver,
             .prepareSurfaceView, .prepareStreamlinesView, .prepareVortexView: return "cfd"
        case .startFEMSolver, .cancelFEMSolver: return "fem"
        case .runRocketSizing, .startRocketJet, .cancelRocketJet, .exportRocketVideo: return "rocket"
        case .exportTimeVideo, .createReport, .createPDFReport: return "general"
        }
    }

    var title: String {
        switch self {
        case .createCFDCase: return L("Create CFD case")
        case .meshCFD: return L("Mesh CFD case")
        case .startCFDSolver: return L("Start CFD solver")
        case .cancelCFDSolver: return L("Cancel CFD solver")
        case .prepareSurfaceView: return L("Prepare surface view")
        case .prepareStreamlinesView: return L("Prepare streamlines")
        case .prepareVortexView: return L("Prepare vortex view")
        case .exportTimeVideo: return L("Export time video")
        case .startFEMSolver: return L("Start FEM solve")
        case .cancelFEMSolver: return L("Cancel FEM solve")
        case .runRocketSizing: return L("Evaluate rocket sizing")
        case .startRocketJet: return L("Start jet simulation")
        case .cancelRocketJet: return L("Cancel jet simulation")
        case .exportRocketVideo: return L("Export all jet videos")
        case .createReport: return L("Create report")
        case .createPDFReport: return L("Create PDF report")
        }
    }

    var confirmation: String {
        switch self {
        case .createCFDCase: return L("Create a new OpenFOAM case from the current geometry and CFD settings? Results of the previous case stay in its folder.")
        case .meshCFD: return L("Run blockMesh, snappyHexMesh and checkMesh now? This starts the compute environment if needed.")
        case .startCFDSolver: return L("Start the CFD solver now? Cached views of this case are cleared. This starts the compute environment if needed.")
        case .cancelCFDSolver: return L("Cancel the running CFD solver? Time steps written so far are kept.")
        case .prepareSurfaceView: return L("Prepare the surface view on the Mac? The Mac switches to the CFD view.")
        case .prepareStreamlinesView: return L("Prepare streamlines on the Mac? The Mac switches to the CFD view.")
        case .prepareVortexView: return L("Prepare the vortex view on the Mac? The Mac switches to the CFD view.")
        case .exportTimeVideo: return L("Render the time video of the viewer shown on the Mac? This can take a few minutes.")
        case .startFEMSolver: return L("Start the CalculiX solve now?")
        case .cancelFEMSolver: return L("Cancel the running FEM solve?")
        case .runRocketSizing: return L("Evaluate ideal thrust, Isp and nozzle with the current rocket settings?")
        case .startRocketJet: return L("Start the transient jet simulation on the Mac with the current settings? It runs on the Mac's CPU, not in the compute environment.")
        case .cancelRocketJet: return L("Cancel the running jet simulation?")
        case .exportRocketVideo: return L("Render one MP4 per view (visual, temperature, velocity, pressure, schlieren) into the project's exports folder? This takes a moment per video.")
        case .createReport: return L("Create a process report (HTML) in the project's exports folder?")
        case .createPDFReport: return L("Create the PDF report (title page, contents, all modules, validation, timeline) with the sections chosen on the Mac?")
        }
    }

    var isDestructive: Bool {
        self == .cancelCFDSolver || self == .cancelFEMSolver || self == .cancelRocketJet
    }
}

/// Plain facts the availability rules depend on (testable without a model).
struct CompanionActionContext: Equatable {
    var hasGeometry = false
    var hasSavedProject = false
    var hasCFDCase = false
    var hasCFDMesh = false
    var isCFDSolved = false
    var hasFEMCase = false
    var isBusy = false
    var isCFDSolverRunning = false
    var isFEMSolverRunning = false
    var viewerHasTimeSeries = false
    var isExportingVideo = false
    var isCreatingReport = false
    var hasRocketSizing = false
    var hasRocketJetResult = false
    var isRocketJetRunning = false
    var isExportingRocketVideo = false

    func availability(_ action: CompanionActionID) -> (enabled: Bool, reason: String?) {
        let anyRun = isCFDSolverRunning || isFEMSolverRunning
        func idle() -> String? {
            if anyRun { return L("A solver is running.") }
            if isBusy { return L("Kernfield is busy.") }
            return nil
        }
        let reason: String?
        switch action {
        case .createCFDCase:
            reason = hasGeometry ? idle() : L("Import geometry first.")
        case .meshCFD:
            reason = hasCFDCase ? idle() : L("Create a case first.")
        case .startCFDSolver:
            if !hasCFDCase { reason = L("Create a case first.") }
            else if !hasCFDMesh { reason = L("Mesh the case first.") }
            else { reason = idle() }
        case .cancelCFDSolver:
            reason = isCFDSolverRunning ? nil : L("No CFD solver is running.")
        case .prepareSurfaceView, .prepareStreamlinesView, .prepareVortexView:
            reason = isCFDSolved ? idle() : L("Solve the case first.")
        case .exportTimeVideo:
            if isExportingVideo { reason = L("A video is being exported.") }
            else if !viewerHasTimeSeries { reason = L("Open a view with time steps (e.g. vortices of a transient run) on the Mac.") }
            else if !hasSavedProject { reason = L("Save the project first.") }
            else { reason = nil }
        case .startFEMSolver:
            reason = hasFEMCase ? idle() : L("Create and mesh an FEM case on the Mac first.")
        case .cancelFEMSolver:
            reason = isFEMSolverRunning ? nil : L("No FEM solve is running.")
        case .runRocketSizing, .startRocketJet:
            reason = isRocketJetRunning ? L("The jet simulation is running.") : nil
        case .cancelRocketJet:
            reason = isRocketJetRunning ? nil : L("No jet simulation is running.")
        case .exportRocketVideo:
            if isRocketJetRunning { reason = L("The jet simulation is running.") }
            else if !hasRocketJetResult { reason = L("Run the jet simulation first.") }
            else if isExportingRocketVideo { reason = L("A video is being exported.") }
            else if !hasSavedProject { reason = L("Save the project first.") }
            else { reason = nil }
        case .createPDFReport:
            if !hasSavedProject { reason = L("Save the project first.") }
            else if isCreatingReport { reason = L("A report is being created.") }
            else { reason = nil }
        case .createReport:
            if !hasSavedProject { reason = L("Save the project first.") }
            else if isCreatingReport { reason = L("A report is being created.") }
            else if !hasCFDCase && !hasFEMCase && !hasRocketSizing { reason = L("No CFD or FEM case or rocket result yet.") }
            else { reason = nil }
        }
        return (reason == nil, reason)
    }

    func infos() -> [CompanionActionInfo] {
        CompanionActionID.allCases.map { action in
            let state = availability(action)
            return CompanionActionInfo(
                id: action.rawValue,
                module: action.module,
                title: action.title,
                confirmation: action.confirmation,
                isEnabled: state.enabled,
                reason: state.reason,
                isDestructive: action.isDestructive
            )
        }
    }
}

extension CompanionActionContext {
    static func caseHasMesh(_ casePath: String) -> Bool {
        guard !casePath.isEmpty else { return false }
        let polyMesh = URL(fileURLWithPath: casePath).appendingPathComponent("constant/polyMesh")
        let fm = FileManager.default
        let parallel = URL(fileURLWithPath: casePath).appendingPathComponent("processor0/constant/polyMesh")
        return [polyMesh, parallel].contains { directory in
            ["owner", "owner.gz"].contains { fm.fileExists(atPath: directory.appendingPathComponent($0).path) }
        }
    }
}
