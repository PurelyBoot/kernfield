//
//  WorkbenchModel.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import Observation
import SwiftUI
import simd

/// CFD workflow: case kind → geometry/domain → setup → case → mesh → run → results.
/// Not persisted; raw values only order the step strip.
enum CFDWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case caseType = 0
    case domain = 1
    /// Setup: fluid/physics, boundaries, mesh, numerics, reference values.
    case problem = 2
    case caseFolder = 3
    case mesh = 4
    case run = 5
    case export = 6

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .caseType: return L("Case type")
        case .domain: return L("Geometry / domain")
        case .problem: return L("Setup")
        case .caseFolder: return L("Case")
        case .mesh: return L("Mesh")
        case .run: return L("Run")
        case .export: return L("Results")
        }
    }

    var next: CFDWorkbenchStep? { CFDWorkbenchStep(rawValue: rawValue + 1) }
    var previous: CFDWorkbenchStep? { CFDWorkbenchStep(rawValue: rawValue - 1) }
}

struct OpenFOAMCaseChoice: Identifiable, Hashable, Sendable {
    let path: String
    let name: String
    let modifiedAt: Date
    var id: String { path }
}

enum FEMWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case setup = 0
    case mesh = 1
    case solve = 2
    case results = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .setup: return L("Setup")
        case .mesh: return L("Mesh")
        case .solve: return L("Solve")
        case .results: return L("View")
        }
    }
}

enum SidebarItem: Hashable, Identifiable {
    case project
    case geometry
    case materials
    case module(String)

    var id: String {
        switch self {
        case .project:
            return "project"
        case .geometry:
            return "geometry"
        case .materials:
            return "materials"
        case .module(let moduleID):
            return "module:\(moduleID)"
        }
    }
}

private enum CaseWorkspaceTransitionError: LocalizedError {
    case archiveFailed(String)

    var errorDescription: String? {
        switch self {
        case .archiveFailed(let detail):
            return detail.isEmpty ? L("The active solver case could not be archived, so the project was not switched.") : detail
        }
    }
}

@MainActor @Observable
final class WorkbenchModel {
    var project: EngineeringProject
    var recoveryAvailable = false
    var historyWarning: String?
    var projectBackups: [ProjectBackup] = []
    var projectBundleURL: URL?
    var selection: SidebarItem = .project
    /// File → New Project… (also ⌘N).
    var isPresentingNewProjectSheet = false
    var statusMessage: String = L("Ready")
    var isComputeBusy = false
    var computeProgress: Double = 0
    var computeDetail: String = ""
    var vmRuntimeMetrics: MultipassVMRuntimeMetrics?
    var vmRuntimeMetricsError: String?
    private var lastVMStatusPoll = Date.distantPast
    var hostRuntimeMetrics = HostRuntimeMetrics.sample()
    var importedGeometryPath: String = "" {
        didSet { if importedGeometryPath != oldValue { prepareSTEPDisplaySurface() } }
    }
    @ObservationIgnored var stepDisplayJobs: Set<String> = []
    var activeGeometrySHA256: String?
    var geometrySourceChanged = false
    /// Parsed STL for face picking / highlights — avoids re-parsing huge aircraft meshes on every click.
    var cachedImportedSTLMesh: STLMesh? {
        didSet {
            femSolidVolume = nil
            guard let mesh = cachedImportedSTLMesh else { return }
            solidVolumeGeneration &+= 1
            let generation = solidVolumeGeneration
            Task { [weak self] in
                let volume = await Task.detached(priority: .utility) { OptimizationGeometry.volume(of: mesh) }.value
                if self?.solidVolumeGeneration == generation, self?.cachedImportedSTLMesh != nil { self?.femSolidVolume = volume }
            }
        }
    }
    /// Volume of the work mesh [mm³], for the tetrahedra estimate.
    var femSolidVolume: Double?
    @ObservationIgnored private var solidVolumeGeneration = 0
    /// Prebuilt solid from bgcode/gcode (or loaded sidecar) — preferred by FEM / Topo-Opt.
    var cachedImportedVoxelSolid: VoxelSolid?
    var geometryAnalysisText: String = L("No geometry imported yet.")
    var geometryBoundingBox: STLBoundingBox?
    var geometryTriangleCount: Int = 0
    var isGeometrySplitBusy = false
    var isCADEvaluating = false
    var cadEvaluationStatus = ""
    /// Exact B-rep of the CAD feature history, tessellated for the viewport.
    var cadPreview: CADBRepPreview?
    /// The document the current `cadPreview` was evaluated from.
    var cadPreviewDocument: CADPartDocument?
    var cadPreviewError: String?
    /// Set when another module (Topo-Opt) wants the CAD studio opened.
    var cadStudioRequested = false
    /// The work mesh of the edited CAD part is ready: show it in Geometry.
    var cadStudioCloseRequested = false
    /// True while `CADStudioView` is on screen (menu commands stay contextual).
    var cadStudioActive = false
    /// One-shot menu / palette action consumed by the open CAD studio.
    var cadMenuAction: CADMenuAction?
    enum CADMenuAction: Equatable {
        case startSketch, sketchXY, sketchXZ, sketchYZ, measure, cancelCommand
    }
    var isCADPreviewEvaluating = false
    /// Increments with every new preview so views can rebuild cheaply.
    var cadPreviewVersion = 0
    private var cadPreviewGeneration = 0
    private var cadPreviewTask: Task<Void, Never>?
    /// Kernel-independent parametric design intent for the optional in-app CAD workspace.
    /// Imported STEP/STL geometry remains the shared solver source until a future
    /// geometry backend evaluates this document into a B-rep or work mesh.
    var cadDocument: CADPartDocument = .standard
    /// STEP import sheet: draft preview awaiting unit scale + tessellation quality.
    var pendingSTEPImport: PendingSTEPImport?
    var isPresentingSTEPImportSheet = false
    var isSTEPTessellationBusy = false
    var stepImportStatusText = ""
    /// Running STEP preview / work-mesh / re-tessellation (progress + cancel).
    var stepImportJob: STEPImportJobState?
    /// Why the last STEP import failed; shown as an alert in Geometry.
    var stepImportFailure: String?
    var cfdSettings: CFDAnalysisSettings = .standard
    var cfdStep: CFDWorkbenchStep = .caseType
    /// Geometry-free channel case (separate from the external-flow case so
    /// results never mix). Path is stored in `project.analyses` (`cfd.channel`)
    /// and restored when the project is opened.
    var cfdChannelCasePath: String = ""
    var cfdChannelCaseSettings: CouetteChannelSettings?
    /// Absolute path from the project record when the case folder is missing on disk.
    var cfdChannelUnavailablePath: String = ""
    var cfdChannelStatus: String = ""
    var cfdChannelProfile: CouetteProfileResult?
    /// Faces selected in the box-channel preview / wall list (UI only, not persisted).
    var cfdBoxChannelSelectedFaces: Set<CFDBoxFace> = []
    /// The box-channel boundary editor sheet is open (from Setup or the preview).
    var cfdBoxChannelEditorPresented = false
    var femSettings: FEMAnalysisSettings = .standard {
        didSet {
            var saved = femSettings
            saved.saveEdit(after: oldValue)
            if saved.loadCases != femSettings.loadCases { femSettings = saved }
        }
    }
    var femStep: FEMWorkbenchStep = .setup
    var topoSettings: TopologyOptimizationSettings = .standard
    var gearSizingSettings: GearSizingSettings = .standard
    /// Mission plans, custom launch sites and engines (Modules/MissionPlanning).
    var missionPlanningSettings: MissionPlanningSettings = .standard
    /// Variants are tied to the active geometry fingerprint.
    var aeroVariantStudy: AeroVariantStudy?
    var topoStep: TopologyOptimizationWorkbenchStep = .setup
    var topoStatusText: String = L("Experimental geometry proposal. Solve FEM first; re-solve every modified geometry to validate it.")
    var topoCasePath: String = ""
    var topoDensityField: [Float]? = nil
    var topoOptimizationResult: TopologyOptimizationResult? = nil
    var topoSolvedSettings: TopologyOptimizationSettings? = nil
    /// Recent Topo-Opt runs of this session for comparison.
    var topoRunHistory: [TopologyRunRecord] = []
    /// Surface used for the Topo-Opt preview, STL/STEP export and Send to FEM.
    var topoSurfaceSmoothing: TopologySurfaceSmoothing = .strong
    var topoSelectedRunID: UUID?
    /// Set while a bionic run can be stopped.
    var topoCancelFlag: GenerativeCancelFlag?
    /// Latest intermediate shape while the load-path optimisation runs.
    var topoLiveShape: TopologyLiveShape?
    var topoLivePoints: [TopologyLivePoint] = []
    /// Load cases the shown proposal was computed with.
    var topoSolvedLoadCases: [FEMLoadCase]?
    /// Process-driven generative design (Modules/GenerativeDesign).
    let generativeDesign = GenerativeDesignState()

    var thermalSettings: ThermalAnalysisSettings = .standard
    var thermalStep: ThermalWorkbenchStep = .setup
    var thermalStatusText: String = L("Define bodies and UA couplings, then run the lumped network.")
    var thermalResult: ThermalNetworkResult? = nil
    var thermalResultsMesh: ResultsMeshData? = nil
    var thermalPreviewField: ThermalPreviewField = .temperature

    var rocketSettings: RocketEngineSettings = .standard
    var formulaStudentSettings: FormulaStudentSettings = .standard
    var suspensionSettings = SuspensionSettings()
    var laminateSettings = LaminateSettings()
    var rocketStep: PropulsionWorkbenchStep = .cycle
    var rocketStatusText: String = L("Pick cycle & propellant, then evaluate ideal thrust / Isp.")
    var rocketPerformance: RocketPerformanceResult? = nil
    var rocketPlumeSketch: RocketPlumeSketch2D? = nil
    var rocketNozzleContour: RocketNozzleContour? = nil
    var rocketJetSettings = RocketJetSimulationSettings()
    /// Burn profile, nozzle variants and altitudes of the thrust-curve box.
    var rocketCurveSettings = RocketFlightCurvesSettings()
    var rocketJetResult: RocketJetResult? = nil
    var rocketJetProgress: Double = 0
    var rocketJetStatusText: String = ""
    var isRocketJetRunning = false
    /// Latest windowed change of the axis Mach profile during a jet run (fraction).
    var rocketJetLiveChange: Double? = nil
    /// Moves a removed geometry file away; tests replace it to stay out of the Trash.
    @ObservationIgnored var disposeGeometryFile: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
    @ObservationIgnored var rocketJetTask: Task<Void, Never>?
    @ObservationIgnored var rocketJetCancel = RocketJetCancelFlag()

    /// Recently opened/created `.kernfield` bundles (sidebar + project overview).
    var recentProjects: [RecentProjectEntry] = RecentProjectsStore.load()
    var openFOAMCaseName: String = ""
    var openFOAMCasePath: String = ""
    var availableOpenFOAMCases: [OpenFOAMCaseChoice] = []
    var meshStatusText: String = L("No mesh yet.")
    var isSimulationRunning = false
    var forceCoefficients: ForceCoefficientsResult? {
        didSet { if forceCoefficients == nil { cfdShaftTorques = []; cfdWallResolution = []; cfdPorousResults = []; cfdInternalFlowResult = nil } }
    }
    /// Torque and drive power of rotating parts in the loaded case.
    var cfdShaftTorques: [CFDShaftTorqueResult] = []
    /// y⁺ of the first wall cell per patch.
    var cfdWallResolution: [CFDWallResolution] = []
    /// Air flow through radiators and filters.
    var cfdPorousResults: [CFDPorousZoneResult] = []
    /// Pressure loss and flow split of the loaded internal-flow case.
    var cfdInternalFlowResult: CFDInternalFlowResult?
    /// Heat calculation of the open case while it runs.
    var isCFDHeatRunning = false
    @ObservationIgnored var cfdHeatTask: Task<Void, Never>?
    /// Role of the opening the next click on the model picks; nil while not picking.
    var cfdOpeningPickRole: CFDOpeningRole?
    /// Result of the duct check for the current openings.
    var cfdOpeningCheck: CFDOpeningCheck?
    var forceStatusText: String = L("No force results loaded.")
    var exportStatusText: String = L("Ready to export.")
    private var solverRunTask: Task<Void, Never>?
    /// Separates CFD callbacks from a cancelled or superseded solver run.
    private var cfdSolverProgressGeneration: UInt64 = 0

    var calculiXCaseName: String = ""
    var calculiXCasePath: String = "" {
        didSet {
            guard calculiXCasePath != oldValue else { return }
            femMeshFailure = nil
            femSolverConvergence = nil
        }
    }
    /// Why the last meshing did not produce a solvable case.
    var femMeshFailure: String?
    /// Error history of the running (or last) iterative FEM solve.
    var femSolverConvergence: CCXConvergence?
    var femMeshStatusText: String = L("No FEM mesh yet.")
    var femMeshQualityReport: FEMMeshQualityReport?
    var femSolveStatusText: String = L("No FEM solve yet.")
    var femResultsSummary: CalculiXSolveSummary?
    var femNodalResults: FEMNodalResults? {
        didSet { femResultCache.reset(); if femNodalResults == nil { femCouplingResults = nil; femErrorEstimate = nil; femFatigueResult = nil; femLoadCaseResults = []; femShownLoadCaseID = nil } }
    }
    /// One entry per solved load case; empty when the run had a single one.
    var femLoadCaseResults: [FEMLoadCaseResult] = []
    /// Case on screen; nil shows the worst value of all cases.
    var femShownLoadCaseID: UUID?
    /// Values the result page needs on every redraw.
    @ObservationIgnored let femResultCache = FEMResultCache()
    @ObservationIgnored var femFatigueGeneration = 0
    @ObservationIgnored let configurationCache = ModuleConfigurationCache()
    /// Project as last read from or written to disk, and a counter that outdates running checkpoints.
    @ObservationIgnored var lastSavedProject: EngineeringProject?
    @ObservationIgnored var projectSaveCount = 0
    /// Parts and touching surfaces of the last tetrahedral mesh.
    var femMeshAssembly: FEMMeshAssembly?
    var femCouplingResults: FEMCouplingResults?
    var femErrorEstimate: FEMErrorEstimate?
    var femAdaptivePasses: [FEMAdaptivePass] = []
    var femConvergenceStudy: FEMConvergenceStudy?
    var isFEMStudyRunning = false
    var femStudyMessage = ""
    @ObservationIgnored var femStudyTask: Task<Void, Never>?
    /// Corners of the evaluation path [mm].
    var femPathPoints: [SIMD3<Double>] = []
    var femResultsMesh: ResultsMeshData? { didSet { refreshFEMDisplay(newResults: true) } }
    /// Drawn instead of `femResultsMesh`: on the real part and/or cut open.
    var femDisplayMesh: ResultsMeshData?
    var femSection = FEMSectionPlane() { didSet { if femSection != oldValue { refreshFEMDisplay(newResults: false) } } }
    var femShowsRealSurface = true { didSet { if femShowsRealSurface != oldValue { refreshFEMDisplay(newResults: true) } } }
    @ObservationIgnored var femDisplay: FEMResultDisplay?
    @ObservationIgnored var femDisplayGeneration = 0
    @ObservationIgnored var femDisplayIsBuilding = false
    @ObservationIgnored var femDisplayIsOutdated = false
    /// Eigenmodes of a modal solve; `femNodalResults` then holds the selected mode shape.
    var femModalResults: FEMModalResults?
    var femSelectedMode = 0
    var femFatigueResult: FEMFatigue.Result?
    var femFatigueError: String?
    /// 3D thermal field (CalculiX heat transfer).
    var thermalFieldResult: ThermalFieldResult?
    var thermalFieldFrame = 0
    var thermalFieldMesh: ResultsMeshData?
    var thermalStressMesh: ResultsMeshData?
    var isThermalFieldRunning = false
    var femColorQuantity: ResultsColorQuantity = .displacementMagnitude
    /// Discards results of an older background load when a newer one started.
    @ObservationIgnored private var femResultsLoadGeneration = 0
    @ObservationIgnored private var cfdSurfaceLoadGeneration = 0
    /// 0 = undeformed, 1 ≈ 8% of model size (uses robust |u|, not outliers).
    var femDeformationExaggeration: Double = 0.35
    var femModelExtentMetres: Double = 0.05
    var femDisplayUMetres: Double = 1e-6
    var isFEMSimulationRunning = false
    private var femSolverRunTask: Task<Void, Never>?
    /// Bumps on each FEM solve so stale heartbeats cannot keep the progress bar at 100%.
    private var solverProgressGeneration: UInt64 = 0
    private var rakeNudgeTask: Task<Void, Never>?

    /// SceneKit scale = exaggeration × (8% extent) / display |u|.
    var femDeformationScale: Double {
        get {
            let target = femModelExtentMetres * 0.08 * femDeformationExaggeration
            return target / max(femDisplayUMetres, 1e-15)
        }
        set {
            let denom = femModelExtentMetres * 0.08
            guard denom > 1e-15 else { return }
            femDeformationExaggeration = min(1, max(0, newValue * femDisplayUMetres / denom))
        }
    }

    var cfdSurfaceMesh: ResultsMeshData?
    /// Active preview tab (Surface / Streamlines / Midplane). Switching uses cache when possible.
    var cfdPreviewMode: CFDPreviewMode = .surface
    private var cfdCachedSurfaceMesh: ResultsMeshData? {
        didSet { persistCFDView(cfdCachedSurfaceMesh, mode: .surface) }
    }
    private var cfdCachedStreamlinesMesh: ResultsMeshData? {
        didSet { persistCFDView(cfdCachedStreamlinesMesh, mode: .streamlines) }
    }
    private var cfdCachedMidplaneMesh: ResultsMeshData? {
        didSet { persistCFDView(cfdCachedMidplaneMesh, mode: .midplane) }
    }
    private var cfdCachedVortexMesh: ResultsMeshData? {
        didSet { persistCFDView(cfdCachedVortexMesh, mode: .vortices) }
    }
    /// Pending debounced writes of computed views into the case folder.
    @ObservationIgnored private var cfdViewSaveTasks: [CFDPreviewMode: Task<Void, Never>] = [:]
    @ObservationIgnored private var isRestoringCFDViews = false
    /// Mesh page: cut through the snappyHexMesh result with the body.
    var cfdMeshView: ResultsMeshData?
    var cfdMeshViewSection: CFDMeshSection = .side
    var cfdMeshViewInfo: OpenFOAMMeshViewPipeline.Section?
    /// Problem cells of the current mesh (Mesh page), nil until checked.
    var cfdMeshQualityReport: OpenFOAMMeshQualityPipeline.Report?
    var cfdMeshQualityPreview: ResultsMeshData?
    var cfdPressureSectionMesh: ResultsMeshData?
    /// Optimization module: designs over CAD parameters with CFD/FEM objectives.
    var optimizationStudy: OptimizationStudy?
    var isOptimizationRunning = false
    @ObservationIgnored var optimizationTask: Task<Void, Never>?
    /// Solution-adaptive refinement (Run page): the last analysis of the solved case.
    var cfdRefinementPlan: OpenFOAMMeshAdaptation.Plan?
    var cfdRefinementSensitivity: CFDRefinementSensitivity = .medium
    var cfdRefinementCellLimit = 6_000_000
    /// Undo/redo of module inputs (see UndoHistory); created with the window.
    @ObservationIgnored private(set) lazy var undoHistory = UndoHistory(model: self)
    /// ⌘K command palette (see CommandPaletteView).
    @ObservationIgnored let commandPalette = CommandPaletteState()
    /// Guided tutorial shown as a floating panel (see TutorialCatalog).
    var activeTutorialID: String?
    var tutorialStepIndex = 0
    var isPresentingWelcome = false
    /// Results of the reference cases (Settings → Validation), by case id.
    var validationOutcomes: [String: ValidationOutcome] = [:]
    var isValidationRunning = false
    /// Progress of the running or last run of each reference case, by case id.
    var validationRuns: [String: ValidationRun] = [:]
    /// The case being computed right now; its code reports the stages here.
    var validationRun: ValidationRun?
    /// Cases still waiting in the current round, the running one first.
    var validationQueue: [String] = []
    @ObservationIgnored var validationTask: Task<Void, Never>?
    /// Case shown in the reference case window.
    var selectedValidationCaseID: String?
    /// Raised to open the reference case window (the view owns openWindow).
    var validationWindowRequests = 0
    /// Upstream OpenFOAM tutorial (CFD → Case type).
    let openFOAMTutorial = OpenFOAMTutorialSession()
    /// Bumped when user modules are reloaded, so the sidebar re-reads the registry.
    var userModulesRevision = 0
    /// Module folders found at the last reload, including ones with errors.
    var userModuleEntries: [ScriptModuleLibrary.Entry] = []
    /// A module archive / folder opened via Finder or drag and drop, waiting for review.
    var pendingUserModuleInstall: ScriptModuleInstallRequest? = nil
    /// Parameter / mesh study or overnight queue (Run page); runs one case after another.
    var cfdStudy: CFDStudy?
    var isCFDStudyRunning = false
    @ObservationIgnored var cfdStudyTask: Task<Void, Never>?
    /// Vortex surfaces written during a transient solve (time video).
    var cfdVortexFrames: [OpenFOAMVortexPipeline.Frame] = []
    /// Vortex view: how strong a swirl must be to be drawn.
    var cfdVortexThreshold: CFDVortexThreshold = .medium
    var cfdColorQuantity: ResultsColorQuantity = .pressure
    var cfdPreviewStatusText: String = L("Prepare a surface VTK after the solve for in-app flow coloring.")
    var cfdReportWhiteBackground: Bool = true
    var cfdShowStreamlines: Bool = false
    /// Seed layout: full-height rake vs small probe disk.
    var cfdStreamlineSeedMode: CFDStreamlineSeedMode = .rake
    /// Extra rake/probe offset sideways (−1…1 × half body width), perpendicular to flow.
    var cfdStreamlineRakeShift: Double = 0
    /// Probe vertical offset (−1…1 × half body height). Ignored for full rake.
    var cfdStreamlineVerticalShift: Double = 0
    /// Probe disk radius as a fraction of the largest body extent (0.03…0.45).
    var cfdProbeRadiusFraction: Double = 0.10
    /// Probe seed density 0…1 (maps to ring count / points per ring).
    var cfdProbeDensity: Double = 0.45
    var cfdStreamlineRakeBusy: Bool = false
    /// Ansys-style min/max callouts in results previews.
    var showFieldExtremaLabels: Bool = true
    /// Quantized seed pose → precomputed streamlines.
    /// Attitude for the next case a study creates.
    @ObservationIgnored var cfdPendingPose: CFDBodyPose?
    private var cfdRakeStreamlineCache: [String: StreamlineSet] = [:]
    private var rakePrefetchTask: Task<Void, Never>?
    private var rakeIntegrateTask: Task<Void, Never>?
    /// Bumps on each integrate start so cancelled tasks cannot clear a newer busy state.
    private var streamlineRefreshGeneration: UInt64 = 0
    var femDisplacementWarning: String? = nil
    /// Shown as an alert when Multipass / OpenFOAM / gmsh / ccx is missing.
    var toolchainHelp: ToolchainHelpPresentation?

    let moduleRegistry: ModuleRegistry
    let computeSettings: ComputeSettings
    let experienceSettings: WorkbenchExperienceSettings
    /// The workbench works against this capability boundary. Multipass remains
    /// the current managed-Linux implementation, rather than an app-wide type
    /// dependency; native, remote and HPC implementations can be injected here.
    var computeBackend: any ComputeBackend
    /// Open results stay loaded while other modules are shown.
    @ObservationIgnored lazy var resultsWorkspace = ResultsWorkspace()
    let projectStore: ProjectStore
    private let workingRootOverride: URL?
    var caseWorkspace: ManagedCaseWorkspace {
        ManagedCaseWorkspace(archivePath: computeSettings.archivePath, workingRoot: workingRootOverride)
    }

    init(
        moduleRegistry: ModuleRegistry = .makeDefault(),
        computeSettings: ComputeSettings = ComputeSettings(),
        experienceSettings: WorkbenchExperienceSettings = WorkbenchExperienceSettings(),
        projectStore: ProjectStore = ProjectStore(),
        workingRootOverride: URL? = nil,
        computeBackend: (any ComputeBackend)? = nil
    ) {
        self.moduleRegistry = moduleRegistry
        self.computeSettings = computeSettings
        self.experienceSettings = experienceSettings
        self.projectStore = projectStore
        self.workingRootOverride = workingRootOverride
        let formerMountPath = computeSettings.macPath
        if computeSettings.archivePath.isEmpty, !formerMountPath.isEmpty {
            computeSettings.archivePath = formerMountPath
        }
        let workspace = ManagedCaseWorkspace(archivePath: computeSettings.archivePath, workingRoot: workingRootOverride)
        try? workspace.prepare()
        computeSettings.macPath = workspace.workingRoot.path
        // Persist the archive that is really used (an unsafe stored path, e.g.
        // a temporary folder or the working folder itself, is replaced).
        if computeSettings.archivePath != workspace.archiveRoot.path {
            computeSettings.archivePath = workspace.archiveRoot.path
        }
        self.computeBackend = computeBackend ?? Self.makeComputeBackend(settings: computeSettings)
        self.project = EngineeringProject.blank(named: L("Untitled Project"))
    }

    private static func makeComputeBackend(settings: ComputeSettings) -> any ComputeBackend {
        settings.provider.usesDocker ? DockerComputeBackend(settings: settings) : MultipassComputeBackend(settings: settings)
    }

    func selectComputeProvider(_ provider: ComputeProvider) {
        guard !isComputeBusy else { return }
        computeSettings.provider = provider
        computeBackend = Self.makeComputeBackend(settings: computeSettings)
        statusMessage = L("Compute backend: \(computeBackend.displayName)")
        Task { await refreshCompute() }
    }

    var selectedModule: (any WorkbenchModule)? {
        guard case .module(let id) = selection else { return nil }
        return moduleRegistry.module(id: id)
    }

    var sidebarRows: [SidebarRow] {
        [
            SidebarRow(item: .project, title: project.name, subtitle: L("Engineering project"), systemImage: "folder", isEnabled: true),
            SidebarRow(item: .geometry, title: L("Geometry"), subtitle: L("Shared STL / CAD"), systemImage: "square.stack.3d.up", isEnabled: true),
            SidebarRow(
                item: .materials,
                title: L("Materials"),
                subtitle: L("\(MaterialCatalog.all.count) catalog · \(project.customMaterials.count) custom"),
                systemImage: "cylinder.split.1x2",
                isEnabled: true
            )
        ] + sidebarModuleRows
    }

    var sidebarModuleRows: [SidebarRow] {
        _ = userModulesRevision
        return moduleRegistry.modules.map { module in
            let image: String
            if module.id.hasPrefix("cfd") {
                image = "wind"
            } else if module.id.hasPrefix("fem") {
                image = "cube"
            } else if module.id.hasPrefix("thermal") {
                image = "thermometer.medium"
            } else if module.id.hasPrefix("propulsion") {
                image = "flame"
            } else if module.id.hasPrefix("vehicle.formulaStudent") {
                image = "car.fill"
            } else if module.id == SuspensionModule.moduleID {
                image = "car.side"
            } else if module.id == LaminateModule.moduleID {
                image = "square.stack.3d.up"
            } else if module.id == "optimization" {
                image = "arrow.triangle.branch"
            } else if module.id == "transmission.gears" {
                image = "gearshape.2"
            } else if module.id == MissionPlanningModule.moduleID {
                image = "globe.europe.africa"
            } else if module.id == "design.optimization" {
                image = "chart.dots.scatter"
            } else if module.id == AeroVariantsModule.moduleID {
                image = "wind.snow"
            } else if module.id == GenerativeDesignModule.moduleID {
                image = "wand.and.stars"
            } else if module.id == ResultsModule.moduleID {
                image = "rectangle.split.2x1"
            } else if let script = module as? ScriptModule {
                image = script.manifest.systemImage ?? "puzzlepiece.extension"
            } else {
                image = "puzzlepiece"
            }
            return SidebarRow(
                item: .module(module.id),
                title: module.title,
                subtitle: module.subtitle,
                systemImage: image,
                isEnabled: module.isAvailable,
                maturity: module.maturity
            )
        }
    }


    func importGeometry(allowedExtensions: [String]? = nil) {
        do { try ensureProjectCanChange() }
        catch { statusMessage = error.localizedDescription; return }
        guard let projectBundleURL else {
            statusMessage = L("Create or open a .kernfield project before importing geometry.")
            geometryAnalysisText = statusMessage
            return
        }

        let importer = GeometryImportService()
        let url: URL
        do {
            guard let selected = try importer.pickGeometryFile(allowedExtensions: allowedExtensions) else { return }
            url = selected
        } catch {
            statusMessage = error.localizedDescription
            geometryAnalysisText = error.localizedDescription
            return
        }
        if let allowedExtensions, !allowedExtensions.contains(url.pathExtension.lowercased()) {
            statusMessage = L("Choose a .bgcode or .gcode file for toolpath reconstruction.")
            return
        }

        let ext = url.pathExtension.lowercased()
        if ext == "step" || ext == "stp" {
            // Minutes for a vehicle assembly: runs in the background with
            // progress and cancel (WorkbenchModel+STEPImport).
            startSTEPImport(from: url, projectBundleURL: projectBundleURL)
            return
        }

        if ext == "bgcode" || ext == "gcode" {
            Task { await importPrintedPart(from: url, projectBundleURL: projectBundleURL) }
            return
        }

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let imported = try importer.importGeometry(from: url, intoProjectBundle: projectBundleURL)
            applyImportedGeometry(imported, projectBundleURL: projectBundleURL)
            try saveProject()
            statusMessage = imported.detailSummary
                ?? L("Imported \(imported.storedURL.lastPathComponent) into project.")
            selection = .geometry
            cfdStep = .domain
        } catch {
            statusMessage = error.localizedDescription
            geometryAnalysisText = error.localizedDescription
        }
    }

    /// Keeps project document + CFD session fields in sync. Always reassign `project`
    /// so `@Observable` notices nested struct mutations.
    @discardableResult
    func applyImportedGeometry(_ imported: ImportedGeometry, projectBundleURL: URL) -> Bool {
        do {
            try ensureProjectCanChange()
            guard archiveCFDCaseForView(), archiveFEMCaseForView() else { return false }
            syncSolverCasesIntoProject()
            try captureModuleConfigurations()
        } catch { statusMessage = error.localizedDescription; return false }
        resetGeometryDependentState()
        importedGeometryPath = imported.storedURL.path
        activeGeometrySHA256 = try? GeometryFingerprint.sha256(at: imported.storedURL)
        geometrySourceChanged = false
        cachedImportedSTLMesh = nil
        cachedImportedVoxelSolid = imported.voxelSolid
        geometryBoundingBox = imported.boundingBox
        geometryTriangleCount = imported.triangleCount
        var analysis = """
        \(imported.storedURL.lastPathComponent)
        \(imported.boundingBox.sizeDescriptionMillimetres)
        Triangles: \(imported.triangleCount)
        """
        if let detail = imported.detailSummary {
            analysis += "\n\(detail)"
        }
        if let solid = imported.voxelSolid {
            analysis += L("\nVoxel solid: \(solid.solidCellCount) cells (direct)")
        }
        geometryAnalysisText = analysis

        var reference = GeometryReference(
            displayName: imported.storedURL.lastPathComponent,
            relativePath: imported.relativePath,
            formatHint: imported.formatHint,
            masterRelativePath: imported.masterRelativePath,
            voxelRelativePath: imported.voxelRelativePath
        )
        reference.stepAssemblySelection = imported.stepAssemblySelection
        reference.toolpathRelativePath = imported.toolpathRelativePath

        var updated = project
        // Keep prior geometries; only replace an entry that maps to the same path/name.
        updated.geometryReferences.removeAll {
            $0.relativePath == reference.relativePath || $0.displayName == reference.displayName
        }
        var configuredReference = reference
        configuredReference.moduleConfigurations = [:]
        updated.geometryReferences.append(configuredReference)
        updated.activeGeometryID = reference.id
        updated.modifiedAt = Date()
        project = updated

        useAutomaticCharacteristicLength(for: imported.boundingBox)
        adoptCellSizeForImportedBody()
        return true
    }

    /// Evaluates the parametric feature document with the local OCC bridge and
    /// registers its B-rep STEP master plus STL work mesh like any other part.
    func buildCADBRep(then completion: (() -> Void)? = nil, onFailure: ((String) -> Void)? = nil) {
        guard let projectBundleURL else {
            statusMessage = L("Create or open a project before building a CAD solid.")
            onFailure?(statusMessage)
            return
        }
        guard !isCADEvaluating else { onFailure?(L("A CAD build is already running.")); return }
        let document = cadDocument
        isCADEvaluating = true
        cadEvaluationStatus = L("Building OpenCASCADE solid…")
        Task.detached(priority: .userInitiated) {
            do {
                let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: projectBundleURL)
                await MainActor.run {
                    let relativeSTL = output.stlURL.path.replacingOccurrences(of: projectBundleURL.path + "/", with: "")
                    let relativeSTEP = output.stepURL.path.replacingOccurrences(of: projectBundleURL.path + "/", with: "")
                    let imported = ImportedGeometry(
                        sourceURL: output.stepURL,
                        storedURL: output.stlURL,
                        relativePath: relativeSTL,
                        formatHint: "CAD B-rep",
                        boundingBox: output.boundingBox,
                        triangleCount: output.triangleCount,
                        detailSummary: L("OpenCASCADE B-rep generated from the parametric feature history."),
                        masterRelativePath: relativeSTEP
                    )
                    self.applyImportedGeometry(imported, projectBundleURL: projectBundleURL)
                    do { try self.saveProject() } catch { self.statusMessage = error.localizedDescription }
                    self.isCADEvaluating = false
                    self.cadEvaluationStatus = L("B-rep built: \(output.triangleCount.formatted()) triangles")
                    self.statusMessage = self.cadEvaluationStatus
                    completion?()
                }
            } catch {
                await MainActor.run {
                    self.isCADEvaluating = false
                    self.cadEvaluationStatus = error.localizedDescription
                    self.statusMessage = error.localizedDescription
                    onFailure?(error.localizedDescription)
                }
            }
        }
    }

    /// Re-evaluates the viewport B-rep shortly after the last change, so edits
    /// and live previews of a dialog (fillet radius, extrude distance) appear
    /// as the exact solid. A newer request cancels an older one.
    func scheduleCADPreview(for document: CADPartDocument, delay: Duration = .milliseconds(250)) {
        guard document != cadPreviewDocument || cadPreviewError != nil else { return }
        cadPreviewGeneration &+= 1
        let generation = cadPreviewGeneration
        cadPreviewTask?.cancel()
        guard OpenCASCADEBRepService.hasSolidFeature(document) else {
            cadPreview = nil
            cadPreviewVersion &+= 1
            cadPreviewDocument = document
            cadPreviewError = nil
            isCADPreviewEvaluating = false
            return
        }
        isCADPreviewEvaluating = true
        let bundle = projectBundleURL
        cadPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try OpenCASCADEBRepService.evaluatePreview(document: document, projectBundleURL: bundle) }
            }.value
            guard let self, generation == self.cadPreviewGeneration else { return }
            self.isCADPreviewEvaluating = false
            self.cadPreviewDocument = document
            switch result {
            case .success(let preview):
                self.cadPreview = preview
                self.cadPreviewVersion &+= 1
                self.cadPreviewError = nil
            case .failure(let error):
                // Keep the last valid solid on screen and explain the failure.
                self.cadPreviewError = error.localizedDescription
            }
        }
    }

    var currentComputationalDomain: ComputationalDomain? {
        guard let geometryBoundingBox else { return nil }
        if cfdSettings.caseKind == .internalFlow {
            return CFDInternalFlowBuilder.backgroundBox(geometryBoundingBox, cellSize: cfdSettings.cellSizeMillimetres)
        }
        guard cfdSettings.domainSizing.validationMessage(for: geometryBoundingBox) == nil else { return nil }
        let full: ComputationalDomain?
        if cfdSettings.domainSizing.mode == .manualBounds {
            full = cfdSettings.domainSizing.manualBounds
        } else {
            full = DomainCalculator.calculate(
                for: geometryBoundingBox,
                flowDirection: cfdSettings.flowDirection,
                upDirection: cfdSettings.effectiveUpDirection,
                groundMode: cfdSettings.groundMode,
                sizing: cfdSettings.domainSizing
            )
        }
        return full.map { cfdSettings.solvedDomain($0, body: geometryBoundingBox) }
    }

    func selectCFDDomainSizingMode(_ mode: CFDDomainSizingMode) {
        if mode == .manualBounds, cfdSettings.domainSizing.manualBounds == nil,
           let geometryBoundingBox {
            cfdSettings.domainSizing.manualBounds = DomainCalculator.calculate(
                for: geometryBoundingBox,
                flowDirection: cfdSettings.flowDirection,
                upDirection: cfdSettings.effectiveUpDirection,
                groundMode: cfdSettings.groundMode,
                sizing: cfdSettings.domainSizing
            )
        }
        cfdSettings.domainSizing.mode = mode
    }


    var meshCellEstimate: MeshCellEstimate? {
        guard let domain = currentComputationalDomain else { return nil }
        return MeshCellEstimate.estimate(
            domain: domain,
            cellSizeMillimetres: cfdSettings.cellSizeMillimetres,
            characteristicLengthMetres: cfdSettings.characteristicLengthMetres,
            backgroundLayout: cfdSettings.meshTopology == .cartesian ? nil : cfdMeshTopologyLayout
        )
    }

    var femElementEstimate: FEMElementEstimate? {
        guard let box = geometryBoundingBox else { return nil }
        if femSettings.usesConformingMesh {
            return FEMElementEstimate.tetrahedra(volumeCubicMillimetres: femSolidVolume, boundingBox: box, elementSizeMillimetres: femSettings.elementSizeMillimetres)
        }
        if femResolvesPrintLines, let layers = femSettings.printDetail.layersPerCell, let fill = cachedImportedVoxelSolid?.validPrintData {
            return FEMElementEstimate.printLines(fill, layersPerCell: layers)
        }
        return FEMElementEstimate.estimate(
            boundingBox: box,
            elementSizeMillimetres: femSettings.elementSizeMillimetres
        )
    }

    var estimatedReferenceArea: Double {
        guard let geometryBoundingBox else {
            return cfdSettings.referenceAreaMode == .custom ? cfdSettings.customReferenceAreaSquareMetres : 0.01
        }
        return ReferenceAreaCalculator.area(
            mode: cfdSettings.referenceAreaMode,
            customSquareMetres: cfdSettings.customReferenceAreaSquareMetres,
            boundingBox: geometryBoundingBox,
            flowDirection: cfdSettings.flowDirection,
            upDirection: cfdSettings.effectiveUpDirection
        )
    }

    func clearGeometrySessionState() {
        importedGeometryPath = ""
        activeGeometrySHA256 = nil
        geometrySourceChanged = false
        cachedImportedSTLMesh = nil
        cachedImportedVoxelSolid = nil
        geometryAnalysisText = L("No geometry imported yet.")
        geometryBoundingBox = nil
        geometryTriangleCount = 0
    }

    func clearSolverSessionState() {
        solverProgressGeneration &+= 1
        streamlineRefreshGeneration &+= 1
        openFOAMCaseName = ""
        openFOAMCasePath = ""
        cfdChannelCasePath = ""
        cfdChannelCaseSettings = nil
        cfdChannelUnavailablePath = ""
        cfdChannelStatus = ""
        cfdChannelProfile = nil
        meshStatusText = L("No mesh yet.")
        forceCoefficients = nil
        forceStatusText = L("No force results loaded.")
        exportStatusText = L("Ready to export.")
        cfdSurfaceMesh = nil
        cfdCachedSurfaceMesh = nil
        cfdPressureSectionMesh = nil
        cfdCachedStreamlinesMesh = nil
        cfdCachedMidplaneMesh = nil
        cfdCachedVortexMesh = nil
        cfdVortexFrames = []
        cfdPreviewMode = .surface
        cfdPreviewStatusText = L("Prepare a surface VTK after the solve for in-app flow coloring.")
        cfdShowStreamlines = false
        cfdStreamlineSeedMode = .rake
        cfdStreamlineRakeShift = 0
        cfdStreamlineVerticalShift = 0
        cfdProbeRadiusFraction = 0.10
        cfdProbeDensity = 0.45
        cfdRakeStreamlineCache = [:]
        rakePrefetchTask?.cancel()
        rakePrefetchTask = nil
        rakeIntegrateTask?.cancel()
        rakeIntegrateTask = nil
        rakeNudgeTask?.cancel()
        rakeNudgeTask = nil
        cfdStreamlineRakeBusy = false
        femDisplacementWarning = nil
        femMeshAssembly = nil
        femAdaptivePasses = []
        femConvergenceStudy = nil
        femStudyMessage = ""
        femPathPoints = []

        calculiXCaseName = ""
        calculiXCasePath = ""
        femMeshStatusText = L("No FEM mesh yet.")
        femMeshQualityReport = nil
        femSolveStatusText = L("No FEM solve yet.")
        femResultsSummary = nil
        femNodalResults = nil
        femResultsMesh = nil
        femSettings = .standard
    }

    /// True when `reference` is the currently loaded session geometry.
    func isActiveGeometryReference(_ reference: GeometryReference) -> Bool {
        guard let bundle = projectBundleURL, !importedGeometryPath.isEmpty else { return false }
        let url: URL
        if reference.relativePath.hasPrefix("/") {
            url = URL(fileURLWithPath: reference.relativePath)
        } else {
            url = bundle.appendingPathComponent(reference.relativePath)
        }
        return url.standardizedFileURL.path
            == URL(fileURLWithPath: importedGeometryPath).standardizedFileURL.path
    }

    func geometryReference(for moduleID: String) -> GeometryReference? {
        let preferredID = moduleID == "cfd.openfoam" ? project.cfdGeometryID : project.femGeometryID
        return project.geometryReferences.first(where: { $0.id == preferredID })
            ?? project.geometryReferences.first(where: { $0.id == project.activeGeometryID })
            ?? project.geometryReferences.first
    }

    func selectGeometryReference(_ reference: GeometryReference, for moduleID: String) {
        guard moduleID == "cfd.openfoam" || moduleID == "fem.calculix" else { return }
        if !isActiveGeometryReference(reference) { activateGeometryReference(reference) }
        guard isActiveGeometryReference(reference) else { return }
        if moduleID == "cfd.openfoam" { project.cfdGeometryID = reference.id }
        else { project.femGeometryID = reference.id }
        do { try saveProject() }
        catch { statusMessage = error.localizedDescription }
        selection = .module(moduleID)
    }

    func restoreModuleGeometrySelection(_ moduleID: String) {
        guard let reference = geometryReference(for: moduleID), !isActiveGeometryReference(reference) else { return }
        selectGeometryReference(reference, for: moduleID)
    }

    /// Project `exports/` folder for PNG/video/STEP (created on demand).
    var projectExportsDirectoryURL: URL? {
        guard let bundle = projectBundleURL else { return nil }
        return try? ProjectExportNaming.exportsDirectory(projectBundleURL: bundle)
    }

    /// `exports/<Module>/<run>/` (created on demand); nil without a saved project.
    func exportsDirectoryURL(for category: ExportCategory, run: String? = nil) -> URL? {
        guard let bundle = projectBundleURL else { return nil }
        return try? ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: category, run: run)
    }

    /// The CFD run's export folder: one subfolder per OpenFOAM case.
    var cfdExportsDirectoryURL: URL? {
        let run = openFOAMCasePath.isEmpty ? nil : URL(fileURLWithPath: openFOAMCasePath).lastPathComponent
        return exportsDirectoryURL(for: .cfd, run: run)
    }

    /// The FEM run's export folder: one subfolder per CalculiX case.
    var femExportsDirectoryURL: URL? {
        let run = calculiXCasePath.isEmpty ? nil : URL(fileURLWithPath: calculiXCasePath).lastPathComponent
        return exportsDirectoryURL(for: .fem, run: run)
    }

    func restoreGeometrySessionState(from bundleURL: URL) {
        clearGeometrySessionState()
        // Restore the selected geometry; legacy documents fall back to their first import.
        guard let reference = project.geometryReferences.first(where: { $0.id == project.activeGeometryID })
            ?? project.geometryReferences.first else { return }
        loadGeometryReference(reference, from: bundleURL)
    }

    /// Makes an existing project geometry file the active session geometry (does not delete others).
    func activateGeometryReference(_ reference: GeometryReference) {
        guard let bundle = projectBundleURL,
              project.geometryReferences.contains(where: { $0.id == reference.id }) else { return }
        if isActiveGeometryReference(reference) { return }
        do {
            try ensureProjectCanChange()
            guard archiveCFDCaseForView(), archiveFEMCaseForView() else { return }
            try saveProject()
            var target = project
            target.activeGeometryID = reference.id
            // New geometry has independent drafts; legacy cases may restore their own metadata.
            for key in ["cfd.openfoam", "fem.calculix", "optimization"] {
                target.moduleConfigurations[key] = nil
            }
            let settings = try WorkbenchProjectSettings(project: target)
            guard loadGeometryReference(reference, from: bundle) else {
                statusMessage = geometryAnalysisText
                return
            }
            resetGeometryDependentState()
            project.activeGeometryID = reference.id
            restoreSolverSessionState()
            settings.apply(to: self)
            ensureFEMMaterialSelection()
            if let box = geometryBoundingBox, settings.cfd == nil {
                useAutomaticCharacteristicLength(for: box)
            }
            try saveProject()
            statusMessage = L("Active geometry: \(reference.displayName)")
            selection = .geometry
        } catch { statusMessage = error.localizedDescription }
    }

    @discardableResult
    private func loadGeometryReference(_ reference: GeometryReference, from bundleURL: URL) -> Bool {
        let url: URL
        if reference.relativePath.hasPrefix("/") {
            url = URL(fileURLWithPath: reference.relativePath)
        } else {
            url = bundleURL.appendingPathComponent(reference.relativePath)
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            geometryAnalysisText = L("Missing file for \(reference.displayName).")
            return false
        }

        do {
            let mesh = try STLAnalyzer().parseSTL(at: url.path)
            let fingerprint = try GeometryFingerprint.sha256(at: url)
            importedGeometryPath = url.path
            activeGeometrySHA256 = fingerprint
            geometrySourceChanged = false
            project.activeGeometryID = reference.id
            cachedImportedSTLMesh = mesh
            geometryBoundingBox = mesh.boundingBox
            geometryTriangleCount = mesh.triangleCount
            if let voxelRel = reference.voxelRelativePath {
                let voxelURL = voxelRel.hasPrefix("/")
                    ? URL(fileURLWithPath: voxelRel)
                    : bundleURL.appendingPathComponent(voxelRel)
                cachedImportedVoxelSolid = try? VoxelSolidStore.load(from: voxelURL)
            } else {
                cachedImportedVoxelSolid = VoxelSolidStore.loadIfPresent(nextToSTL: url)
            }
            var analysis = """
            \(reference.displayName)
            \(mesh.boundingBox.sizeDescriptionMillimetres)
            Triangles: \(mesh.triangleCount)
            """
            if let solid = cachedImportedVoxelSolid {
                analysis += L("\nVoxel solid: \(solid.solidCellCount) cells")
            }
            geometryAnalysisText = analysis

            if cfdSettings.characteristicLengthSource == .automaticStreamwise {
                updateAutomaticCharacteristicLength()
            }
        } catch {
            geometryAnalysisText = error.localizedDescription
            return false
        }
        return true
    }

    /// Uses the geometry extent parallel to the current freestream as the CFD
    /// reference length. A direct field edit switches this setting to manual.
    func useAutomaticCharacteristicLength(for boundingBox: STLBoundingBox? = nil) {
        guard let boundingBox = boundingBox ?? geometryBoundingBox else { return }
        cfdSettings.characteristicLengthMetres = CharacteristicLengthCalculator.streamwiseLength(
            for: boundingBox,
            flowDirection: cfdSettings.flowDirection
        )
        cfdSettings.characteristicLengthSource = .automaticStreamwise
    }

    /// Recommended background cell size when the set one is too coarse for the
    /// shape of the body (external flow only).
    var cfdFinerCellSizeNeeded: Double? {
        guard cfdSettings.caseKind == .externalFlow, let box = geometryBoundingBox else { return nil }
        return CFDBodyResolution.finerSizeNeeded(
            cellSize: cfdSettings.cellSizeMillimetres, box: box, flowDirection: cfdSettings.flowDirection)
    }

    /// After an import: replaces an untouched preset that is too coarse for the
    /// new body. A cell size typed by the user stays and only gets a warning.
    func adoptCellSizeForImportedBody() {
        guard [50, 100].contains(cfdSettings.cellSizeMillimetres), let size = cfdFinerCellSizeNeeded else { return }
        cfdSettings.cellSizeMillimetres = size
    }

    func updateAutomaticCharacteristicLength() {
        guard cfdSettings.characteristicLengthSource == .automaticStreamwise else { return }
        useAutomaticCharacteristicLength()
    }

    func setCharacteristicLengthManually(_ value: Double) {
        cfdSettings.characteristicLengthMetres = max(value, 1e-4)
        cfdSettings.characteristicLengthSource = .manual
    }

    /// Restores explicitly recorded cases belonging to the active geometry.
    func restoreSolverSessionState() {
        clearSolverSessionState()

        if let path = resolvedCaseDirectory(
            recorded: activeAnalysis(moduleID: "cfd.openfoam")?.resolvedCasePath,
            markerRelativePaths: ["system/controlDict", "constant/polyMesh"]
        ) {
            openFOAMCasePath = path
            openFOAMCaseName = URL(fileURLWithPath: path).lastPathComponent
            meshStatusText = L("Restored case \(openFOAMCaseName)")
            exportStatusText = L("Ready to export.")
            if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: path) {
                cfdSettings.applyCaseMetadata(meta)
            }

            if OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: path) != nil {
                loadCFDSurfacePreview()
            } else {
                cfdPreviewStatusText = L("Case restored — prepare or reload surface preview.")
            }
            restoreCFDViews(casePath: path)
            loadForceResultsQuietly()
        }

        restoreChannelCaseBinding()

        if let path = resolvedCaseDirectory(
            recorded: activeAnalysis(moduleID: "fem.calculix")?.resolvedCasePath,
            markerRelativePaths: ["job.inp", "mesh.msh"]
        ) {
            calculiXCasePath = path
            calculiXCaseName = URL(fileURLWithPath: path).lastPathComponent
            femMeshStatusText = L("Restored FEM case \(calculiXCaseName)")
            if let manifest = Self.loadFEMManifest(casePath: path) {
                femSettings.applyCaseManifest(manifest)
            }

            loadCalculiXResults()
        } else {
            // Ensure we do not keep another project's loads after a failed rediscovery.
            if !femSettings.loadCases.contains(where: { $0.id == femSettings.activeLoadCaseID }) {
                femSettings.surfaceLoads = []
                femSettings.surfaceSupports = []
            }
            if project.analysisCasePath(moduleID: "fem.calculix") != nil {
                femSolveStatusText = L("Recorded FEM case is unavailable. Reconnect its storage to load results.")
            }
        }
    }

    /// Rebinds the VM to the private local work folder before any new solve starts.
    func prepareManagedCaseWorkspace() async {
        do {
            try caseWorkspace.prepare()
            await computeBackend.refreshStatus()
            guard computeBackend.status.isReady else { return }
            let desired = ComputePathMapping(macRoot: caseWorkspace.workingRoot.path, remoteRoot: computeSettings.remotePath)
            guard !computeSettings.remotePath.isEmpty else { return }
            guard let multipass = computeBackend as? MultipassComputeBackend else { return }
            let expectedSource = MultipassComputeBackend.sanitizedPath(desired.macRoot)
            let expectedTarget = MultipassComputeBackend.sanitizedPath(desired.remoteRoot)
            let liveMount = multipass.lastInfo?.mounts.first(where: {
                MultipassComputeBackend.sanitizedPath($0.remotePath) == expectedTarget
            })
            guard liveMount.map({ MultipassComputeBackend.sanitizedPath($0.macPath) == expectedSource }) != true else { return }
            try await computeBackend.applyMount(macPath: desired.macRoot, remotePath: desired.remoteRoot)
            syncComputePresentation()
        } catch {
            statusMessage = L("Local case workspace is ready, but the VM mount could not be updated: \(error.localizedDescription)")
        }
    }

    /// Archives the visible case when its View page is opened. The copy is verified
    /// before local working data is removed, and the project record follows the archive.
    @discardableResult
    func archiveCFDCaseForView() -> Bool {
        archiveActiveCase(path: openFOAMCasePath, moduleID: "cfd.openfoam", name: openFOAMCaseName)
    }

    @discardableResult
    func archiveFEMCaseForView() -> Bool {
        archiveActiveCase(path: calculiXCasePath, moduleID: "fem.calculix", name: calculiXCaseName)
    }

    /// Called on app termination. A running calculation is left intact in the local
    /// folder so it can be recovered on the next launch.
    func archiveCasesForShutdown() {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        let cfdOK = archiveCFDCaseForView()
        let femOK = archiveFEMCaseForView()
        if cfdOK && femOK, projectBundleURL != nil { try? saveProject() }
    }

    /// Stop work owned by this app before its process exits. The remote solvers
    /// keep PID files per case, so their established cancellation paths can end
    /// the exact VM child instead of broad process-name matching.
    func shutdownForApplicationTermination() async {
        rakeNudgeTask?.cancel()
        rakePrefetchTask?.cancel()
        rakeIntegrateTask?.cancel()

        await cancelValidation(limitSeconds: 8)
        await stopOpenFOAMTutorial()

        let cfdWasRunning = isSimulationRunning
        let femWasRunning = isFEMSimulationRunning
        if cfdWasRunning, !openFOAMCasePath.isEmpty {
            await cancelOpenFOAMSolver()
        } else {
            solverRunTask?.cancel()
            solverRunTask = nil
        }
        if femWasRunning, !calculiXCasePath.isEmpty {
            await cancelCalculiXSolver()
        } else {
            femSolverRunTask?.cancel()
            femSolverRunTask = nil
        }
        guard computeSettings.stopEnvironmentOnQuit else { return }
        if let multipass = computeBackend as? MultipassComputeBackend {
            await multipass.stopOnApplicationTerminationIfOwned()
        }
        if let docker = computeBackend as? DockerComputeBackend {
            await docker.stopOnApplicationTermination()
        }
    }

    @discardableResult
    private func archiveActiveCase(path: String, moduleID: String, name: String) -> Bool {
        guard !path.isEmpty else { return true }
        guard caseWorkspace.containsWorkingCase(path) else { return true }
        do {
            let archived = try caseWorkspace.archiveCase(at: path)
            if moduleID == "cfd.openfoam" { openFOAMCasePath = archived.path }
            else { calculiXCasePath = archived.path }
            var updated = project
            updated.recordAnalysisCase(
                moduleID: moduleID,
                name: name.isEmpty ? archived.lastPathComponent : name,
                caseDirectoryPath: archived.path,
                status: activeAnalysis(moduleID: moduleID)?.status ?? .ready,
                geometryID: activeAnalysis(moduleID: moduleID)?.geometryID
            )
            project = updated
            if projectBundleURL != nil { try saveProject() }
            return true
        } catch {
            statusMessage = L("Could not archive \(name.isEmpty ? "solver case" : name): \(error.localizedDescription)")
            return false
        }
    }

    /// Finds result cases directly below the configured shared mount. This keeps
    /// historical solves viewable without rebinding them to the current project.
    func refreshAvailableOpenFOAMCases() {
        let rootPaths = [caseWorkspace.workingRoot.path, caseWorkspace.archiveRoot.path]
            .filter { !$0.isEmpty }
        guard !rootPaths.isEmpty else {
            availableOpenFOAMCases = []
            return
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        let entries = rootPaths.flatMap { rootPath in
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: rootPath, isDirectory: true),
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )) ?? []
        }

        var choices = entries.compactMap { url -> OpenFOAMCaseChoice? in
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isDirectory == true,
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("system/controlDict").path) else {
                return nil
            }
            return OpenFOAMCaseChoice(
                path: url.path,
                name: url.lastPathComponent,
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }

        if !openFOAMCasePath.isEmpty, !choices.contains(where: { $0.path == openFOAMCasePath }) {
            let current = URL(fileURLWithPath: openFOAMCasePath)
            choices.append(OpenFOAMCaseChoice(
                path: openFOAMCasePath,
                name: current.lastPathComponent,
                modifiedAt: (try? current.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            ))
        }
        availableOpenFOAMCases = choices.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Saves a newly computed view next to the results (debounced: scrubbing the
    /// streamline rake updates the cache many times per second).
    private func persistCFDView(_ mesh: ResultsMeshData?, mode: CFDPreviewMode) {
        guard !isRestoringCFDViews, let mesh, !openFOAMCasePath.isEmpty else { return }
        let casePath = openFOAMCasePath
        cfdViewSaveTasks[mode]?.cancel()
        cfdViewSaveTasks[mode] = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            try? CFDViewCacheStore.save(mesh, mode: mode, casePath: casePath)
        }
    }

    /// Loads the views saved with a case so its tabs are ready without recomputing.
    private func restoreCFDViews(casePath: String) {
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> [CFDPreviewMode: ResultsMeshData] in
                var views: [CFDPreviewMode: ResultsMeshData] = [:]
                for mode in CFDPreviewMode.allCases {
                    if let mesh = CFDViewCacheStore.load(mode: mode, casePath: casePath) { views[mode] = mesh }
                }
                return views
            }.value
            guard casePath == openFOAMCasePath, !loaded.isEmpty else { return }
            isRestoringCFDViews = true
            defer { isRestoringCFDViews = false }
            // A fresh surface load from the case's VTK wins over the saved one.
            if cfdCachedSurfaceMesh == nil { cfdCachedSurfaceMesh = loaded[.surface] }
            if cfdCachedStreamlinesMesh == nil { cfdCachedStreamlinesMesh = loaded[.streamlines] }
            if cfdCachedMidplaneMesh == nil { cfdCachedMidplaneMesh = loaded[.midplane] }
            if cfdCachedVortexMesh == nil {
                cfdCachedVortexMesh = loaded[.vortices]
                if loaded[.vortices] != nil { cfdVortexFrames = OpenFOAMVortexPipeline.frames(casePath: casePath) }
            }
            if cfdSurfaceMesh == nil, cachedMesh(for: cfdPreviewMode) != nil {
                applyCFDPreviewCache(mode: cfdPreviewMode)
            }
            let names = CFDPreviewMode.allCases.filter { loaded[$0] != nil }.map(\.title).joined(separator: ", ")
            statusMessage = L("Restored saved views: \(names)")
        }
    }

    func selectOpenFOAMResultsCase(_ path: String) {
        guard !path.isEmpty, path != openFOAMCasePath, !isComputeBusy, !isSimulationRunning else { return }
        guard archiveCFDCaseForView() else { return }
        // View in place; `stageCaseForCompute` copies the case only if a
        // compute step is started on it.
        let selectedPath = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        guard hasCaseMarkers(URL(fileURLWithPath: selectedPath, isDirectory: true), markers: ["system/controlDict", "constant/polyMesh"]) else {
            statusMessage = L("No recognized CFD/FEM case files were found in \(selectedPath).")
            return
        }
        streamlineRefreshGeneration &+= 1
        rakeNudgeTask?.cancel()
        rakePrefetchTask?.cancel()
        rakeIntegrateTask?.cancel()
        cfdSurfaceMesh = nil
        cfdCachedSurfaceMesh = nil
        cfdPressureSectionMesh = nil
        cfdCachedStreamlinesMesh = nil
        cfdCachedMidplaneMesh = nil
        cfdCachedVortexMesh = nil
        cfdVortexFrames = []
        cfdRakeStreamlineCache = [:]
        cfdPreviewMode = .surface
        cfdShowStreamlines = false

        openFOAMCasePath = selectedPath
        openFOAMCaseName = URL(fileURLWithPath: selectedPath).lastPathComponent
        if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: selectedPath) {
            cfdSettings.applyCaseMetadata(meta)
        }
        exportStatusText = L("Viewing \(openFOAMCaseName).")
        cfdPreviewStatusText = L("Loading results from \(openFOAMCaseName)…")
        loadForceResultsQuietly()
        loadCFDSurfacePreview()
        restoreCFDViews(casePath: selectedPath)
        statusMessage = L("Viewing CFD case \(openFOAMCaseName).")
    }

    private static func loadFEMManifest(casePath: String) -> CalculiXCaseManifest? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CalculiXCaseManifest.self, from: data)
    }

    func createProject(named name: String, in directory: URL) throws {
        try ensureProjectCanChange()
        guard archiveCFDCaseForView(), archiveFEMCaseForView() else {
            throw CaseWorkspaceTransitionError.archiveFailed(statusMessage)
        }
        let result = try projectStore.createNew(named: name, at: directory)
        project = result.project
        projectBundleURL = result.bundleURL
        lastSavedProject = result.project
        projectSaveCount += 1
        recoveryAvailable = false
        historyWarning = nil
        projectBackups = []
        resetProjectModuleState()
        clearGeometrySessionState()
        clearSolverSessionState()
        ensureFEMMaterialSelection()
        rememberOpenProject()
        statusMessage = L("Created project at \(result.bundleURL.lastPathComponent)")
        selection = .project
    }

    func openProject(at bundleURL: URL, recover: Bool = false) throws {
        try ensureProjectCanChange()
        guard archiveCFDCaseForView(), archiveFEMCaseForView() else {
            throw CaseWorkspaceTransitionError.archiveFailed(statusMessage)
        }
        let saved = try projectStore.load(from: bundleURL)
        let candidate = projectStore.recovery(in: bundleURL, for: saved.id)
        var loaded = recover ? (candidate ?? saved) : saved
        // Decode before changing the current document, so unsupported module versions
        // cannot silently discard settings or partially replace the active project.
        let settings = try WorkbenchProjectSettings(project: loaded)
        let migrates = projectStore.needsMigration(in: bundleURL)
        if migrates { try projectStore.createBackup(in: bundleURL, reason: .migration) }
        if recover || migrates {
            try projectStore.save(loaded, to: bundleURL)
        }
        loaded.markInterruptedRuns()
        recoveryAvailable = !recover && candidate != nil
        historyWarning = nil
        project = loaded
        projectBundleURL = bundleURL
        lastSavedProject = saved
        projectSaveCount += 1
        refreshProjectBackups()
        resetProjectModuleState()
        clearSolverSessionState()
        restoreGeometrySessionState(from: bundleURL)
        restoreSolverSessionState()
        settings.apply(to: self)
        if settings.cfd == nil {
            useAutomaticCharacteristicLength()
        }
        ensureFEMMaterialSelection()
        rememberOpenProject()
        statusMessage = L("Opened \(project.name)")
        selection = .project
    }

    func saveProject() throws {
        guard let projectBundleURL else {
            statusMessage = L("Save a new project first (File → New Project…).")
            return
        }
        syncSolverCasesIntoProject()
        try captureModuleConfigurations()
        try projectStore.save(project, to: projectBundleURL)
        lastSavedProject = project
        projectSaveCount += 1
        if !recoveryAvailable { projectStore.discardRecovery(in: projectBundleURL) }
        rememberOpenProject()
        statusMessage = L("Saved \(project.name)")
    }

    func refreshRecentProjects() {
        recentProjects = RecentProjectsStore.load()
    }

    private func rememberOpenProject() {
        guard let url = projectBundleURL else { return }
        RecentProjectsStore.record(name: project.name, bundleURL: url)
        refreshRecentProjects()
    }

    func openRecentProject(_ entry: RecentProjectEntry) {
        guard entry.exists else {
            RecentProjectsStore.remove(path: entry.bundlePath)
            refreshRecentProjects()
            statusMessage = L("Project no longer exists: \(entry.name)")
            return
        }
        do {
            try openProject(at: entry.bundleURL)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// Removes a geometry from the project and moves its files in `geometry/`
    /// to the Trash, unless another geometry or a CAD body still uses them.
    func removeGeometryReference(_ reference: GeometryReference) {
        do {
            try ensureProjectCanChange()
            if projectBundleURL != nil {
                try saveProject()
                try backUpProject(.geometryRemoval)
            }
            let wasActive = isActiveGeometryReference(reference)
            if wasActive {
                guard archiveCFDCaseForView(), archiveFEMCaseForView() else {
                    throw CaseWorkspaceTransitionError.archiveFailed(statusMessage)
                }
                try saveProject()
                resetGeometryDependentState()
                clearGeometrySessionState()
                project.activeGeometryID = nil
            }
            project.geometryReferences.removeAll { $0.id == reference.id }
            if project.cfdGeometryID == reference.id { project.cfdGeometryID = nil }
            if project.femGeometryID == reference.id { project.femGeometryID = nil }
            project.modifiedAt = Date()
            // Keep historical analysis records, including their geometry ID, for provenance.
            if wasActive, let next = project.geometryReferences.first {
                activateGeometryReference(next)
            }
            try saveProject()
            // Files go last: a failed save must not leave a project that
            // points at missing geometry.
            statusMessage = removeGeometryFiles(of: reference)
        } catch { statusMessage = error.localizedDescription }
    }

    /// Returns the status message for the finished removal.
    private func removeGeometryFiles(of reference: GeometryReference) -> String {
        guard let projectBundleURL else { return L("Removed \(reference.displayName) from the project.") }
        let files = GeometryFileCleanup.removableFiles(
            of: reference,
            remaining: project.geometryReferences,
            cadSourcePaths: cadDocument.features.compactMap(\.sourcePath),
            bundleURL: projectBundleURL
        )
        var failed: [String] = []
        var trashed = 0
        for url in files {
            do {
                try disposeGeometryFile(url)
                trashed += 1
            } catch { failed.append(url.lastPathComponent) }
        }
        if !failed.isEmpty {
            return L("Removed \(reference.displayName), but these files could not be moved to the Trash: \(failed.joined(separator: ", "))")
        }
        return trashed == 0
            ? L("Removed \(reference.displayName) from the project.")
            : L("Removed \(reference.displayName); its files are in the Trash.")
    }

    func separateGeometryObjects(_ reference: GeometryReference) {
        guard !isGeometrySplitBusy, !isComputeBusy, let bundle = projectBundleURL else { return }
        do { try ensureProjectCanChange() }
        catch { statusMessage = error.localizedDescription; return }
        guard project.geometryReferences.contains(where: { $0.id == reference.id }) else { return }
        isGeometrySplitBusy = true
        statusMessage = L("Separating disconnected objects…")
        Task.detached(priority: .userInitiated) {
            do {
                let parts = try GeometryImportService().separateObjects(in: reference, bundleURL: bundle)
                await MainActor.run {
                    self.isGeometrySplitBusy = false
                    guard self.projectBundleURL == bundle,
                          let index = self.project.geometryReferences.firstIndex(where: { $0.id == reference.id }) else { return }
                    guard !parts.isEmpty else {
                        self.statusMessage = L("This mesh contains one connected object.")
                        return
                    }
                    do {
                        try self.saveProject()
                        try self.backUpProject(.geometrySplit)
                        let wasActive = self.isActiveGeometryReference(reference)
                        if wasActive {
                            guard self.archiveCFDCaseForView(), self.archiveFEMCaseForView() else {
                                throw CaseWorkspaceTransitionError.archiveFailed(self.statusMessage)
                            }
                            self.resetGeometryDependentState()
                            self.clearGeometrySessionState()
                        }
                        self.project.geometryReferences.remove(at: index)
                        self.project.geometryReferences.insert(contentsOf: parts, at: index)
                        if self.project.cfdGeometryID == reference.id { self.project.cfdGeometryID = nil }
                        if self.project.femGeometryID == reference.id { self.project.femGeometryID = nil }
                        if self.project.activeGeometryID == reference.id {
                            self.project.activeGeometryID = parts[0].id
                        }
                        if wasActive {
                            guard self.loadGeometryReference(parts[0], from: bundle) else {
                                throw GeometryImportError.copyFailed(L("Could not load the first separated object."))
                            }
                        }
                        self.project.modifiedAt = Date()
                        try self.saveProject()
                        self.statusMessage = L("Separated \(parts.count) objects. Select or remove each object in the list.")
                    } catch { self.statusMessage = error.localizedDescription }
                }
            } catch {
                await MainActor.run {
                    self.isGeometrySplitBusy = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    /// Reveal the `.kernfield` project bundle in Finder.
    func revealProjectInFinder() {
        guard let projectBundleURL else {
            statusMessage = L("No project folder yet — create or open a project first.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([projectBundleURL])
        statusMessage = L("Revealed \(projectBundleURL.lastPathComponent) in Finder.")
    }

    /// ⌘O — open a `.kernfield` project bundle via open panel.
    func presentOpenProjectPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Open")
        panel.message = L("Select a .kernfield project bundle.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try openProject(at: url)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// ⌘R: start the active module solver when possible; otherwise refresh Multipass status.
    func performPrimaryRunOrRefresh() async {
        if isComputeBusy || isFEMSimulationRunning || isSimulationRunning { return }

        switch selection {
        case .module(let id) where id.hasPrefix("fem"):
            if !calculiXCasePath.isEmpty {
                femStep = .solve
                await runCalculiXSolver()
                return
            }
        case .module(let id) where id.hasPrefix("cfd") && cfdSettings.caseKind == .channel:
            if !cfdChannelCasePath.isEmpty {
                cfdStep = .run
                await runChannelCase()
                return
            }
        case .module(let id) where id.hasPrefix("cfd") && cfdSettings.caseKind == .boxChannel:
            if !cfdChannelCasePath.isEmpty {
                cfdStep = .run
                await runBoxChannelCase()
                return
            }
        case .module(let id) where id.hasPrefix("cfd"):
            if !openFOAMCasePath.isEmpty {
                cfdStep = .run
                await runOpenFOAMSolver()
                return
            }
        default:
            break
        }
        await refreshCompute()
    }

    /// Writes current in-memory case paths into `project.analyses` before disk save.
    func syncSolverCasesIntoProject() {
        var updated = project
        if !openFOAMCasePath.isEmpty {
            updated.recordAnalysisCase(
                moduleID: "cfd.openfoam",
                name: openFOAMCaseName.isEmpty
                    ? URL(fileURLWithPath: openFOAMCasePath).lastPathComponent
                    : openFOAMCaseName,
                caseDirectoryPath: openFOAMCasePath,
                status: activeAnalysis(moduleID: "cfd.openfoam")?.status ?? .ready,
                geometryID: activeGeometryReference?.id
            )
        }
        if !cfdChannelCasePath.isEmpty {
            let channelModuleID = cfdSettings.caseKind == .boxChannel
                ? Self.boxChannelAnalysisModuleID
                : Self.channelAnalysisModuleID
            updated.recordAnalysisCase(
                moduleID: channelModuleID,
                name: URL(fileURLWithPath: cfdChannelCasePath).lastPathComponent,
                caseDirectoryPath: cfdChannelCasePath,
                status: project.analyses.last(where: {
                    $0.moduleID == channelModuleID && $0.resolvedCasePath == cfdChannelCasePath
                })?.status ?? .ready
            )
        }
        if !calculiXCasePath.isEmpty {
            updated.recordAnalysisCase(
                moduleID: "fem.calculix",
                name: calculiXCaseName.isEmpty
                    ? URL(fileURLWithPath: calculiXCasePath).lastPathComponent
                    : calculiXCaseName,
                caseDirectoryPath: calculiXCasePath,
                status: activeAnalysis(moduleID: "fem.calculix")?.status ?? .ready,
                geometryID: activeGeometryReference?.id
            )
        }
        project = updated
    }

    private func persistCaseBinding(moduleID: String, name: String, caseDirectoryPath: String) {
        var updated = project
        updated.recordAnalysisCase(
            moduleID: moduleID,
            name: name,
            caseDirectoryPath: caseDirectoryPath,
            status: .ready,
            geometryID: activeGeometryReference?.id
        )
        project = updated
        if let index = project.analyses.indices.last {
            project.analyses[index].geometrySHA256 = activeGeometrySHA256
        }
        do {
            try recordPreparedInputs(moduleID: moduleID)
            try saveProject()
        } catch { statusMessage = L("Case created, but its metadata could not be saved: \(error.localizedDescription)") }
    }

    private func resolvedCaseDirectory(recorded: String?, markerRelativePaths: [String]) -> String? {
        guard let recorded, !recorded.isEmpty else { return nil }
        let url = URL(fileURLWithPath: recorded)
        let localCandidate = caseWorkspace.workingRoot.appendingPathComponent(url.lastPathComponent, isDirectory: true)
        if hasCaseMarkers(localCandidate, markers: markerRelativePaths) { return localCandidate.path }
        // Archived cases are viewed where they are stored. They are copied into
        // the local work folder only when a compute step needs them
        // (`stageCaseForCompute`), so opening a project no longer copies cases.
        if hasCaseMarkers(url, markers: markerRelativePaths) { return url.path }
        return nil
    }

    /// Results are viewed directly where they are stored. Only a solver or
    /// preview step that runs in the compute environment needs the case inside
    /// the mounted local work folder; it is copied there on demand, off the
    /// main thread.
    func stageCaseForCompute(moduleID: String) async -> Bool {
        let isCFD = moduleID == "cfd.openfoam"
        let path = isCFD ? openFOAMCasePath : calculiXCasePath
        guard !path.isEmpty, !caseWorkspace.containsWorkingCase(path) else { return true }
        let markers = isCFD ? ["system/controlDict", "constant/polyMesh"] : ["job.inp", "mesh.msh"]
        let workspace = caseWorkspace
        let name = URL(fileURLWithPath: path).lastPathComponent
        statusMessage = L("Copying \(name) into the local work folder…")
        computeDetail = statusMessage
        do {
            let staged = try await Task.detached(priority: .userInitiated) {
                try workspace.stageCase(from: path, markers: markers).path
            }.value
            if isCFD, openFOAMCasePath == path { openFOAMCasePath = staged }
            if !isCFD, calculiXCasePath == path { calculiXCasePath = staged }
            statusMessage = L("\(name) is ready in the local work folder.")
            return (isCFD ? openFOAMCasePath : calculiXCasePath) == staged
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
    }

    private func hasCaseMarkers(_ url: URL, markers: [String]) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && markers.contains(where: {
                  FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path)
            })
    }

    private func loadForceResultsQuietly() {
        guard !openFOAMCasePath.isEmpty else { return }
        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            let result = try adapter.loadForceCoefficients(
                casePath: openFOAMCasePath,
                settings: cfdSettings,
                boundingBox: geometryBoundingBox
            )
            forceCoefficients = result
            cfdShaftTorques = CFDShaftTorqueResult.readAll(casePath: openFOAMCasePath, transient: result.isTimeAveraged)
            cfdWallResolution = CFDWallResolution.readLatest(casePath: openFOAMCasePath)
            cfdPorousResults = CFDPorousZoneResult.readAll(casePath: openFOAMCasePath)
            cfdInternalFlowResult = CFDInternalFlowResult.read(casePath: openFOAMCasePath)
            forceStatusText = "Cd \(String(format: "%.4f", result.cd)) · Cl \(String(format: "%.4f", result.cl))"
        } catch {
            // Case may exist before a finished solve — keep UI usable.
            forceStatusText = L("No force results loaded.")
        }
    }

    /// Built-in catalog plus project-specific customs.
    var availableMaterials: [EngineeringMaterial] {
        project.materials
    }

    var selectedFEMMaterial: EngineeringMaterial? {
        guard let materialID = femSettings.materialID else { return nil }
        return availableMaterials.first { $0.id == materialID }
    }

    func ensureFEMMaterialSelection() {
        if let materialID = femSettings.materialID,
           availableMaterials.contains(where: { $0.id == materialID }) {
            return
        }
        femSettings.materialID = MaterialCatalog.material(catalogID: "metal.aluminium.6061-t6")?.id
            ?? availableMaterials.first?.id
    }

    func upsertCustomMaterial(_ material: EngineeringMaterial) {
        var custom = material
        custom.catalogID = nil
        var next = project
        if let index = next.customMaterials.firstIndex(where: { $0.id == custom.id }) {
            next.customMaterials[index] = custom
        } else {
            next.customMaterials.append(custom)
        }
        next.modifiedAt = Date()
        project = next
        ensureFEMMaterialSelection()
        try? persistProjectIfPossible()
    }

    func removeCustomMaterial(id: UUID) {
        var next = project
        next.customMaterials.removeAll { $0.id == id }
        next.modifiedAt = Date()
        project = next
        if femSettings.materialID == id {
            ensureFEMMaterialSelection()
        }
        try? persistProjectIfPossible()
    }

    private func persistProjectIfPossible() throws {
        guard projectBundleURL != nil else { return }
        try saveProject()
    }

    /// Surfaces missing Multipass / OpenFOAM / gmsh / ccx / mounts with an alert + status text.
    func presentToolchainFailure(_ error: Error, alsoUpdate extra: ((String) -> Void)? = nil) {
        let diagnosis = RunDiagnosis(message: error.localizedDescription)
        let text = diagnosis.cause == .unknown ? error.localizedDescription
            : error.localizedDescription + "\n" + diagnosis.text
        statusMessage = text
        computeDetail = text
        extra?(text)

        let liveMounts = liveMultipassMounts

        if let backendError = error as? ComputeBackendError {
            if let help = ComputeToolchainGuide.presentation(
                for: backendError,
                settings: computeSettings,
                liveMounts: liveMounts
            ) {
                toolchainHelp = help
            }
        } else if text.localizedCaseInsensitiveContains("multipass was not found") || text.localizedCaseInsensitiveContains("multipass wurde nicht gefunden") {
            toolchainHelp = ComputeToolchainGuide.help(for: [.multipass], detail: text)
        }
    }

    var liveMultipassMounts: [MultipassMount] {
        (computeBackend as? MultipassComputeBackend)?.lastInfo?.mounts ?? []
    }

    /// Keeps the managed local folder as the host path while adopting a live VM target.
    func applyLiveMountPaths() async {
        await computeBackend.refreshStatus()
        guard let mount = liveMultipassMounts.first else {
            statusMessage = L("No Multipass mounts found. Mount a folder first, then Refresh status.")
            toolchainHelp = ComputeToolchainGuide.mountHelp(
                detail: statusMessage,
                vmName: computeSettings.vmName,
                macPath: computeSettings.macPath,
                remotePath: computeSettings.remotePath,
                liveMounts: []
            )
            return
        }
        computeSettings.remotePath = mount.remotePath
        syncComputePresentation()
        statusMessage = L("Using local work folder \(computeSettings.macPath) at VM path \(mount.remotePath). Apply mount to VM to replace that target.")
        computeDetail = statusMessage
    }

    /// Applies the mount paths currently typed in Settings to the running VM.
    func applyConfiguredMountPaths() async {
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Applying \(computeBackend.displayName) mount…")
        statusMessage = computeDetail
        do {
            if computeSettings.provider == .multipass {
                try ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings).ensureMultipassOnMac()
            }
            try await computeBackend.applyMount(
                macPath: computeSettings.macPath,
                remotePath: computeSettings.remotePath
            )
            syncComputePresentation()
            statusMessage = L("Compute mount updated: \(computeSettings.macPath) → \(computeSettings.remotePath)")
            computeDetail = statusMessage
            refreshAvailableOpenFOAMCases()
        } catch {
            presentToolchainFailure(error)
            computeProgress = 0
        }
        isComputeBusy = false
    }

    func refreshCompute() async {
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.2
        computeDetail = L("Refreshing \(computeBackend.displayName) status…")
        statusMessage = computeDetail
        do {
            if computeSettings.provider == .multipass {
                try ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings).ensureMultipassOnMac()
            }
            await computeBackend.refreshStatus()
            syncComputePresentation()
        } catch {
            presentToolchainFailure(error)
        }
        isComputeBusy = false
    }

    func startCompute() async {
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Starting \(computeBackend.displayName)…")
        statusMessage = computeDetail
        do {
            if computeSettings.provider == .multipass {
                try ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings).ensureMultipassOnMac()
            }
            try await runComputeOperation { [computeBackend] in
                try await computeBackend.start()
            }
            syncComputePresentation()
        } catch {
            presentToolchainFailure(error)
            computeProgress = 0
        }
        isComputeBusy = false
    }

    func stopCompute() async {
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Stopping \(computeBackend.displayName)…")
        statusMessage = computeDetail
        do {
            try await runComputeOperation { [computeBackend] in
                try await computeBackend.stop()
            }
            syncComputePresentation()
        } catch {
            statusMessage = error.localizedDescription
            computeDetail = error.localizedDescription
            computeProgress = 0
        }
        isComputeBusy = false
    }

    /// Polling loops publish the same value many times. @Observable notifies
    /// on every assignment, so skip unchanged values to avoid re-rendering the
    /// views that read them.
    private func assignIfChanged<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<WorkbenchModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    private func runComputeOperation(_ operation: @escaping () async throws -> Void) async throws {
        let worker = Task {
            try await operation()
        }
        let progressMirror = Task { @MainActor in
            while !Task.isCancelled {
                switch self.computeBackend.status {
                case .starting, .stopping:
                    self.assignIfChanged(\.computeProgress, max(self.computeProgress, self.computeBackend.operationProgress))
                    if !self.computeBackend.operationDetail.isEmpty {
                        self.assignIfChanged(\.computeDetail, self.computeBackend.operationDetail)
                        self.assignIfChanged(\.statusMessage, self.computeBackend.operationDetail)
                    }
                default:
                    break
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        do {
            try await worker.value
            progressMirror.cancel()
        } catch {
            progressMirror.cancel()
            throw error
        }
    }


    func suggestedOpenFOAMCaseName() -> String {
        let projectPart = CaseNameUtility.sanitizedCaseName(project.name)
        let geoPart = activeGeometryReference.map {
            CaseNameUtility.sanitizedCaseName(URL(fileURLWithPath: $0.displayName).deletingPathExtension().lastPathComponent)
        } ?? "geometry"
        return "\(projectPart)_\(geoPart)"
    }

    func createOpenFOAMCase() async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard !cfdSetupHasErrors else {
            statusMessage = cfdSetupIssues.first { $0.severity == .error }?.message
                ?? L("Fix the setup errors before creating a case.")
            return
        }
        guard let stl = importedGeometryPath.isEmpty ? nil : importedGeometryPath else {
            statusMessage = L("Import geometry before creating a case.")
            return
        }
        guard let domain = currentComputationalDomain, let box = geometryBoundingBox else {
            statusMessage = geometryBoundingBox.flatMap { cfdSettings.domainSizing.validationMessage(for: $0) }
                ?? L("Import geometry before defining the computational domain.")
            return
        }
        guard !computeSettings.macPath.isEmpty else {
            statusMessage = L("Set Mac mount path in Settings (must match multipass mount).")
            return
        }

        if openFOAMCaseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openFOAMCaseName = suggestedOpenFOAMCaseName()
        }

        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Checking shared mount…")
        statusMessage = computeDetail
        defer { isComputeBusy = false }

        do {
            let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
            try await preflight.ensureSharedMount { [weak self] message in
                self?.computeDetail = message
                self?.statusMessage = message
                self?.meshStatusText = message
            }

            computeDetail = L("Creating OpenFOAM case…")
            statusMessage = computeDetail
            let preparationStartedAt = Date()
            let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
            try refreshGeometryFingerprint()
            // With a STEP master the case can fuse touching bodies exactly
            // when the work mesh is not closed (see CaseBuilder).
            let masterSTEP = project.geometryReferences.first(where: { isActiveGeometryReference($0) })?
                .masterRelativePath.map { projectBundleURL?.appendingPathComponent($0).path ?? $0 }
            computeDetail = L("Creating OpenFOAM case and checking the body…")
            statusMessage = computeDetail
            let caseNameForBuild = openFOAMCaseName
            let settingsForBuild = cfdSettings, pose = cfdPendingPose
            let url = try await Task.detached(priority: .userInitiated) {
                try adapter.prepareCase(
                    caseName: caseNameForBuild,
                    stlPath: stl,
                    settings: settingsForBuild,
                    domain: domain,
                    boundingBox: box,
                    masterSTEPPath: masterSTEP,
                    pose: pose
                )
            }.value
            // Clear CFD output only; the independent FEM session remains intact.
            forceCoefficients = nil
            cfdSurfaceMesh = nil
            cfdCachedSurfaceMesh = nil
            cfdPressureSectionMesh = nil
            cfdCachedStreamlinesMesh = nil
            cfdCachedMidplaneMesh = nil
            cfdCachedVortexMesh = nil
            cfdVortexFrames = []
            cfdRakeStreamlineCache = [:]
            openFOAMCasePath = url.path
            openFOAMCaseName = url.lastPathComponent
            ComputeTimingStore.record(casePath: url.path, stage: "Case preparation", startedAt: preparationStartedAt, succeeded: true)
            if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: url.path) {
                cfdSettings.applyCaseMetadata(meta)
            }
            meshStatusText = L("Case ready at \(url.path)")
            if let geometryCheck = try? String(
                contentsOf: url.appendingPathComponent(CaseBuilder.geometryCheckFileName), encoding: .utf8
            ) {
                meshStatusText += "\n" + geometryCheck
            }
            statusMessage = L("Created case \(url.lastPathComponent)")
            computeProgress = 1
            persistCaseBinding(
                moduleID: "cfd.openfoam",
                name: url.lastPathComponent,
                caseDirectoryPath: url.path
            )
        } catch {
            presentToolchainFailure(error) { [weak self] text in
                self?.meshStatusText = text
            }
            computeProgress = 0
        }
    }

    func runOpenFOAMMesh() async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard verifyCaseGeometry(moduleID: "cfd.openfoam") else { return }
        guard !openFOAMCasePath.isEmpty else {
            statusMessage = L("Create a case first.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        cfdMeshQualityReport = nil
        cfdMeshQualityPreview = nil
        cfdMeshView = nil
        cfdMeshViewInfo = nil
        if let prepared = activeAnalysis(moduleID: "cfd.openfoam")?.preparedConfiguration,
           let previous = try? prepared.decode(CFDAnalysisSettings.self),
           previous.domainSizing != cfdSettings.domainSizing
            || previous.flowDirection != cfdSettings.flowDirection
            || previous.effectiveUpDirection != cfdSettings.effectiveUpDirection
            || previous.groundMode != cfdSettings.groundMode
            || previous.cellSizeMillimetres != cfdSettings.cellSizeMillimetres {
            meshStatusText = L("Domain or cell size changed. Create a new CFD case before meshing.")
            statusMessage = meshStatusText
            return
        }

        ComputeTimingStore.remove(casePath: openFOAMCasePath, stages: ["blockMesh", "surfaceFeatures", "snappyHexMesh", "checkMesh", "OpenFOAM solver"])

        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Checking compute toolchain…")
        statusMessage = computeDetail
        computeBackend.clearOperationPresentation()
        do {
            let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
            try await preflight.ensureRemoteTools([.multipass, .openFOAM], casePath: openFOAMCasePath) { [weak self] message in
                self?.computeDetail = message
                self?.statusMessage = message
                self?.meshStatusText = message
            }
        } catch {
            presentToolchainFailure(error) { [weak self] text in
                self?.meshStatusText = text
            }
            computeProgress = 0
            isComputeBusy = false
            return
        }

        if !computeBackend.status.isReady {
            do {
                try await computeBackend.start()
                computeBackend.clearOperationPresentation()
            } catch {
                presentToolchainFailure(error) { [weak self] text in
                    self?.meshStatusText = text
                }
                isComputeBusy = false
                return
            }
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        let progressBus = ComputeProgressBus()
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                let snap = progressBus.snapshot()
                guard !Task.isCancelled else { return }
                if !snap.message.isEmpty {
                    self.assignIfChanged(\.computeDetail, snap.message)
                    self.assignIfChanged(\.computeProgress, max(0.01, snap.fraction))
                    self.assignIfChanged(\.statusMessage, snap.message)
                    self.assignIfChanged(\.meshStatusText, snap.message)
                }
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
        }
        do {
            progressBus.publish(L("Updating snappyHexMeshDict (layers + finer surface)…"), fraction: 0.02)
            try CaseBuilder().refreshSnappyHexMeshDict(
                casePath: openFOAMCasePath,
                settings: cfdSettings.asSimulationSettings(),
                domain: currentComputationalDomain
            )
            try await adapter.mesh(casePath: openFOAMCasePath) { message, progress in
                progressBus.publish(message, fraction: progress)
            }
            poller.cancel()
            await poller.value
            meshStatusText = L("Mesh finished for \(URL(fileURLWithPath: openFOAMCasePath).lastPathComponent)")
            // Symmetry faces must reach OpenFOAM as symmetryPlane in the
            // mesh and in every field; set back what a mesh tool changed.
            do {
                if let summary = try CFDSymmetryBoundarySync.sync(caseURL: URL(fileURLWithPath: openFOAMCasePath)).summary {
                    meshStatusText += " · " + summary
                }
            } catch {
                meshStatusText += " · " + L("Symmetry planes could not be checked: \(error.localizedDescription)")
            }
            statusMessage = meshStatusText
            computeDetail = meshStatusText
            computeProgress = 1
        } catch {
            poller.cancel()
            await poller.value
            presentToolchainFailure(error) { [weak self] text in
                self?.meshStatusText = text
            }
            computeProgress = 0
        }
        isComputeBusy = false
    }

    func refreshVMRuntimeMetrics() async {
        // The sidebar is shared by every module and by the project view. Discover
        // VM state here, independently of whether the Compute settings were opened.
        if !isComputeBusy && Date().timeIntervalSince(lastVMStatusPoll) >= 15 {
            lastVMStatusPoll = Date()
            await computeBackend.refreshStatus()
        }
        guard let multipass = computeBackend as? MultipassComputeBackend else {
            // Container providers show the Mac's load instead (see the sidebar).
            vmRuntimeMetrics = nil
            vmRuntimeMetricsError = nil
            return
        }
        await multipass.refreshRuntimeMetrics()
        vmRuntimeMetrics = multipass.runtimeMetrics
        vmRuntimeMetricsError = multipass.runtimeMetricsError
    }

    /// `continuing` resumes from the newest written time and runs the
    /// configured number of steps on top of it.
    func runOpenFOAMSolver(continuing: Bool = false) async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard verifyCaseGeometry(moduleID: "cfd.openfoam") else { return }
        guard !openFOAMCasePath.isEmpty else {
            statusMessage = L("Create a case first.")
            return
        }
        guard !isSimulationRunning else { return }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        guard let prepared = activeAnalysis(moduleID: "cfd.openfoam")?.preparedConfiguration,
              var preparedSettings = try? prepared.decode(CFDAnalysisSettings.self) else {
            statusMessage = L("CFD case inputs are unverified. Create a new case before solving.")
            return
        }
        preparedSettings.endTimeOrIterations = cfdSettings.endTimeOrIterations
        preparedSettings.writeInterval = cfdSettings.writeInterval
        // Adjustable after case creation: forces are re-normalised to the chosen
        // area when read, and the frame interval is patched at run start.
        preparedSettings.referenceAreaMode = cfdSettings.referenceAreaMode
        preparedSettings.customReferenceAreaSquareMetres = cfdSettings.customReferenceAreaSquareMetres
        preparedSettings.animationFrameCount = cfdSettings.animationFrameCount
        // Blending only combines read results for display.
        preparedSettings.evaluationBlend = cfdSettings.evaluationBlend
        preparedSettings.forceBreakdown = cfdSettings.forceBreakdown
        preparedSettings.fanCurve = cfdSettings.fanCurve
        preparedSettings.heat = cfdSettings.heat
        if let built = CFDAnalysisSettings.flowStartMode(ofCaseAt: openFOAMCasePath) {
            preparedSettings.flowStartMode = built
        }
        guard preparedSettings == cfdSettings else {
            let changed = CFDAnalysisSettings.changedFields(from: preparedSettings, to: cfdSettings)
            statusMessage = L("CFD settings changed since case creation. Create a new case with the current inputs.")
                + (changed.isEmpty ? "" : " " + L("Changed: \(changed.joined(separator: ", "))."))
            return
        }

        let resumeTime = continuing ? OpenFOAMSolverPipeline.latestResultTime(casePath: openFOAMCasePath) : nil
        if continuing, resumeTime == nil {
            statusMessage = L("This case has no written time step to continue from. Start the solver instead.")
            return
        }

        // Saved and cached views belong to the previous fields of this case.
        cfdViewSaveTasks.values.forEach { $0.cancel() }
        cfdViewSaveTasks = [:]
        CFDViewCacheStore.clear(casePath: openFOAMCasePath)
        cfdCachedSurfaceMesh = nil
        cfdPressureSectionMesh = nil
        cfdCachedStreamlinesMesh = nil
        cfdCachedMidplaneMesh = nil
        cfdCachedVortexMesh = nil
        cfdVortexFrames = []
        cfdRakeStreamlineCache = [:]
        isComputeBusy = true
        isSimulationRunning = true
        computeProgress = 0.05
        computeDetail = L("Checking compute toolchain…")
        statusMessage = computeDetail
        computeBackend.clearOperationPresentation()

        do {
            let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
            try await preflight.ensureRemoteTools([.multipass, .openFOAM], casePath: openFOAMCasePath) { [weak self] message in
                self?.computeDetail = message
                self?.statusMessage = message
            }
        } catch {
            presentToolchainFailure(error)
            computeProgress = 0
            isComputeBusy = false
            isSimulationRunning = false
            return
        }

        if !computeBackend.status.isReady {
            do {
                try await computeBackend.start()
                computeBackend.clearOperationPresentation()
                computeDetail = L("Starting \(cfdSettings.solver.rawValue)…")
                statusMessage = computeDetail
            } catch {
                presentToolchainFailure(error)
                isComputeBusy = false
                isSimulationRunning = false
                return
            }
        }

        let solver = cfdSettings.solver.rawValue
        let endTime = max(1, cfdSettings.endTimeOrIterations)
        cfdSettings.endTimeOrIterations = endTime
        if cfdSettings.writeInterval > endTime {
            cfdSettings.writeInterval = endTime
        }
        let writeInterval = max(1, cfdSettings.writeInterval)
        cfdSettings.writeInterval = writeInterval
        let casePath = openFOAMCasePath
        let stepSeconds = cfdSettings.asSimulationSettings().timeStepSeconds
        let startSteps = resumeTime.map { ($0 / max(stepSeconds, 1e-12)).rounded() } ?? 0
        // Fresh steady runs with "run until converged": the set count is the
        // minimum, the watcher stops on settled forces, the cap is the end.
        let limits = cfdSettings.iterationLimits
        let untilConverged = resumeTime == nil && cfdSettings.continuesUntilConverged
        let totalSteps = startSteps + (untilConverged ? limits.maximum : endTime)
        let physicalEndTime = totalSteps * stepSeconds
        let transientTimeStep: Double? = cfdSettings.solver.isTransient
            ? cfdSettings.asSimulationSettings().timeStepSeconds
            : nil

        do {
            try ControlDictPatcher.updateTiming(
                casePath: casePath,
                endTime: totalSteps,
                writeInterval: writeInterval,
                timeStepSeconds: stepSeconds
            )
            try ControlDictPatcher.setStartFrom(casePath: casePath, continuing: resumeTime != nil)
            try CaseBuilder.updateForceConvergenceMinimum(casePath: casePath, minIterations: Int(limits.minimum))
            try CaseMetadata.updateTiming(
                casePath: casePath,
                endTime: totalSteps,
                writeInterval: writeInterval
            )
            try ControlDictPatcher.updateVortexFrameInterval(
                casePath: casePath,
                interval: SimulationSettings.animationFrameInterval(
                    steps: endTime, frames: cfdSettings.animationFrameCount
                ),
                timeStepSeconds: stepSeconds
            )
        } catch {
            presentToolchainFailure(error)
            isComputeBusy = false
            isSimulationRunning = false
            return
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)

        let runConfiguration = try? currentInputConfiguration(moduleID: "cfd.openfoam")
        ComputeTimingStore.remove(casePath: casePath, stages: ["OpenFOAM solver"])
        recordSolverOutcome(moduleID: "cfd.openfoam", status: .running, configuration: runConfiguration)
        let runProjectID = project.id
        let solverStartedAt = Date()
        solverRunTask?.cancel()
        cfdSolverProgressGeneration &+= 1
        let progressGeneration = cfdSolverProgressGeneration

        // Do not await this task here — that freezes the MainActor / Start-button Task
        // for the whole solver runtime and makes Cancel unreachable.
        solverRunTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await adapter.runSolver(
                    casePath: casePath,
                    solver: solver,
                    endTime: physicalEndTime,
                    timeStepSeconds: transientTimeStep,
                    continuingFrom: resumeTime
                ) { [weak self] message, progress in
                    guard let self, !Task.isCancelled, self.cfdSolverProgressGeneration == progressGeneration,
                          self.project.id == runProjectID,
                          self.openFOAMCasePath == casePath else { return }
                    self.computeDetail = message
                    self.computeProgress = progress
                    self.statusMessage = message
                }
                await MainActor.run {
                    guard !Task.isCancelled, self.cfdSolverProgressGeneration == progressGeneration,
                          self.project.id == runProjectID, self.openFOAMCasePath == casePath else { return }
                    ComputeTimingStore.record(casePath: casePath, stage: "OpenFOAM solver", startedAt: solverStartedAt, succeeded: true)
                    self.loadForceResults()
                    self.recordSolverOutcome(moduleID: "cfd.openfoam", status: .completed, configuration: runConfiguration)
                    if untilConverged {
                        if let settled = OpenFOAMSolverPipeline.settledIteration(casePath: casePath) {
                            self.statusMessage = L("\(solver) converged: forces settled at iteration \(settled).")
                        } else {
                            self.statusMessage = L("\(solver) reached the maximum of \(Int(limits.maximum)) iterations without the forces settling. Check the Cd/Cl history or continue the run.")
                        }
                    } else {
                        self.statusMessage = "\(solver) finished."
                    }
                    self.computeProgress = 1
                    self.isSimulationRunning = false
                    self.isComputeBusy = false
                    self.solverRunTask = nil
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, self.cfdSolverProgressGeneration == progressGeneration,
                          self.project.id == runProjectID, self.openFOAMCasePath == casePath else { return }
                    self.recordSolverOutcome(moduleID: "cfd.openfoam", status: .failed, failure: error.localizedDescription)
                    ComputeTimingStore.record(casePath: casePath, stage: "OpenFOAM solver", startedAt: solverStartedAt, succeeded: false)
                    if Task.isCancelled {
                        self.statusMessage = "\(solver) cancelled."
                    } else {
                        self.presentToolchainFailure(error)
                        self.computeProgress = 0
                    }
                    self.isSimulationRunning = false
                    self.isComputeBusy = false
                    self.solverRunTask = nil
                }
            }
        }
    }

    /// Re-reads ~/Library/Application Support/Kernfield/Modules.
    func reloadUserModules() {
        userModuleEntries = moduleRegistry.reloadUserModules()
        userModulesRevision &+= 1
        if case .module(let id) = selection, moduleRegistry.module(id: id) == nil {
            selection = .project
        }
    }

    /// Drops saved and cached CFD views, e.g. after the mesh changed.
    func clearCFDViewCaches() {
        cfdViewSaveTasks.values.forEach { $0.cancel() }
        cfdViewSaveTasks = [:]
        CFDViewCacheStore.clear(casePath: openFOAMCasePath)
        cfdCachedSurfaceMesh = nil
        cfdPressureSectionMesh = nil
        cfdCachedStreamlinesMesh = nil
        cfdCachedMidplaneMesh = nil
        cfdCachedVortexMesh = nil
        cfdVortexFrames = []
        cfdRakeStreamlineCache = [:]
    }

    /// Waits until the solver started by `runCalculiXSolver` has ended.
    func awaitCalculiXSolverRun() async {
        await femSolverRunTask?.value
    }

    /// Waits until the solver started by `runOpenFOAMSolver` has ended.
    func awaitOpenFOAMSolverRun() async {
        await solverRunTask?.value
    }

    func cancelOpenFOAMSolver() async {
        guard !openFOAMCasePath.isEmpty else { return }
        let solver = cfdSettings.solver.rawValue
        statusMessage = L("Cancelling \(solver)…")

        cfdSolverProgressGeneration &+= 1

        isComputeBusy = true
        defer { isSimulationRunning = false; isComputeBusy = false }
        recordSolverOutcome(moduleID: "cfd.openfoam", status: .failed)
        solverRunTask?.cancel()
        solverRunTask = nil

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            try await adapter.cancelSolver(casePath: openFOAMCasePath, solver: solver)
            computeDetail = L("\(solver) cancel requested.")
            statusMessage = computeDetail
        } catch {
            statusMessage = error.localizedDescription
            computeDetail = statusMessage
        }
    }

    func suggestedCalculiXCaseName() -> String {
        let projectPart = CaseNameUtility.sanitizedCaseName(project.name)
        let geoPart = activeGeometryReference.map {
            CaseNameUtility.sanitizedCaseName(URL(fileURLWithPath: $0.displayName).deletingPathExtension().lastPathComponent)
        } ?? "geometry"
        return "\(projectPart)_\(geoPart)_fem"
    }

    func createCalculiXCase() async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard let stl = importedGeometryPath.isEmpty ? nil : importedGeometryPath else {
            statusMessage = L("Import geometry before creating a FEM case.")
            return
        }
        guard let material = selectedFEMMaterial else {
            statusMessage = L("Select a material before creating a FEM case.")
            return
        }
        guard femSettings.backend == .calculix else {
            statusMessage = L("Only the CalculiX backend is wired for mesh/solve.")
            return
        }
        guard !computeSettings.macPath.isEmpty else {
            statusMessage = L("Set Mac mount path in Settings (must match multipass mount).")
            return
        }

        if calculiXCaseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            calculiXCaseName = suggestedCalculiXCaseName()
        }

        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Creating CalculiX case…")
        statusMessage = computeDetail
        defer { isComputeBusy = false }

        do {
            // Case create + voxel mesh are local writes to macPath; Multipass is only needed for gmsh/ccx.
            let macRoot = computeSettings.macPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: macRoot, isDirectory: &isDir), isDir.boolValue else {
                throw CalculiXCaseBuilderError.macPathMissing
            }

            computeProgress = 0.35
            let preparationStartedAt = Date()
            let adapter = CalculiXSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
            try refreshGeometryFingerprint()
            // Only the source geometry's own voxel sidecar is a reusable input.
            // A cached solid from an earlier FEM case has the old cell size and
            // must not silently override a newly requested refinement.
            let lines = try await printLineSolid()
            let url = try adapter.prepareCase(
                caseName: calculiXCaseName,
                stlPath: stl,
                settings: femSettings,
                material: material,
                boundingBox: geometryBoundingBox,
                prebuiltSolid: lines ?? VoxelSolidStore.loadIfPresent(nextToSTL: URL(fileURLWithPath: stl)),
                deferVoxelMesh: true
            )
            calculiXCasePath = url.path
            calculiXCaseName = url.lastPathComponent
            ComputeTimingStore.record(casePath: url.path, stage: "FEM case preparation", startedAt: preparationStartedAt, succeeded: true)
            femMeshQualityReport = try? FEMMeshQuality.inspectMSH2(at: url.appendingPathComponent("mesh.msh"))
            if let manifest = Self.loadFEMManifest(casePath: url.path) {
                femSettings.applyCaseManifest(manifest)
            }
            // Case create may have just voxelized a CAD STL — feed Topo-Opt / re-mesh from that solid.
            let caseGeometry = url.appendingPathComponent(CalculiXCaseBuilder.geometryFileName)
            if let lines {
                // The part itself keeps its averaged cells for Topo-Opt and the previews.
                femMeshStatusText = String(format: L("Case ready: %@ elements of %.2f × %.2f × %.2f mm, one per print line. %@"),
                                           lines.solidCellCount.formatted(), lines.dx, lines.dy, lines.dz, url.path)
            } else if let solid = VoxelSolidStore.loadIfPresent(nextToSTL: caseGeometry) {
                cachedImportedVoxelSolid = solid
                let components = solid.connectedComponentCount()
                if components > 1 {
                    femMeshStatusText =
                        L("Case ready (voxel mesh, \(components) disconnected regions — floating parts will go singular under gravity; weld the STL or pick supports on each part). \(url.path)")
                } else {
                    femMeshStatusText =
                        L("Case ready (local voxel mesh — \(solid.solidCellCount.formatted()) cells, pitch \(String(format: "%.2f", solid.effectiveCellMillimetres)) mm) at \(url.path)")
                }
            } else if cachedImportedVoxelSolid != nil {
                femMeshStatusText = L("Case ready (local voxel mesh — gmsh skipped) at \(url.path)")
            } else {
                femMeshStatusText = L("Case ready at \(url.path)")
            }
            femResultsSummary = nil
            femNodalResults = nil
            femResultsMesh = nil
            statusMessage = L("Created FEM case \(url.lastPathComponent)")
            computeProgress = 1
            persistCaseBinding(
                moduleID: "fem.calculix",
                name: url.lastPathComponent,
                caseDirectoryPath: url.path
            )
        } catch {
            presentToolchainFailure(error) { [weak self] text in
                self?.femMeshStatusText = text
            }
            computeProgress = 0
        }
    }

    func runCalculiXMesh(usesSizeField: Bool = false) async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard verifyCaseGeometry(moduleID: "fem.calculix") else { return }
        guard !calculiXCasePath.isEmpty else {
            statusMessage = L("Create a FEM case first.")
            return
        }
        guard await stageCaseForCompute(moduleID: "fem.calculix") else { return }
        guard let material = selectedFEMMaterial else {
            statusMessage = L("Select a material before meshing.")
            return
        }
        // An old deck must not be solved with inputs it was not written for.
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("job.inp"))
        // Known problems stop here, not after minutes of meshing.
        femMeshFailure = femSettings.assemblyProblem(material: material)?.text
        if femMeshFailure == nil, !femSettings.usesConformingMesh, let manifest = Self.loadFEMManifest(casePath: calculiXCasePath),
           (manifest.printDetail ?? .averaged) != (activePrintPathSource == nil ? .averaged : femSettings.printDetail) {
            femMeshFailure = L("The detail of the print was changed. Create the case again to apply it.")
        }
        if let femMeshFailure {
            femMeshStatusText = L("Meshing failed: \(femMeshFailure)")
            statusMessage = femMeshStatusText
            return
        }

        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Preparing FEM mesh…")
        statusMessage = computeDetail
        femMeshStatusText = computeDetail
        computeBackend.clearOperationPresentation()

        let needsGmsh = femSettings.usesConformingMesh || !CalculiXMeshPipeline.prefersPrebuiltVoxelMesh(casePath: calculiXCasePath)
            && !CalculiXMeshPipeline.isPendingVoxelMesh(casePath: calculiXCasePath)

        // Voxel path is fully local (mesh.msh already on disk) — skip Multipass mount checks.
        if needsGmsh {
            do {
                let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
                try await preflight.ensureRemoteTools([.multipass, .gmsh], casePath: calculiXCasePath) { [weak self] message in
                    self?.computeDetail = message
                    self?.statusMessage = message
                    self?.femMeshStatusText = message
                    self?.computeProgress = 0.1
                }
            } catch {
                presentToolchainFailure(error) { [weak self] text in
                    self?.femMeshStatusText = text
                }
                computeProgress = 0
                isComputeBusy = false
                return
            }

            if !computeBackend.status.isReady {
                do {
                    try await computeBackend.start()
                    computeBackend.clearOperationPresentation()
                } catch {
                    presentToolchainFailure(error) { [weak self] text in
                        self?.femMeshStatusText = text
                    }
                    isComputeBusy = false
                    return
                }
            }
        } else {
            computeProgress = 0.25
            computeDetail = L("Using local voxel mesh…")
            femMeshStatusText = computeDetail
            statusMessage = computeDetail
        }

        let adapter = CalculiXSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        let tetSource = await femTetGeometrySource()
        ComputeTimingStore.remove(casePath: calculiXCasePath, stages: ["gmsh volume mesh", "Voxel mesh reuse", "job.inp generation", "CalculiX solver", "Result loading"])
        do {
            try await adapter.mesh(
                casePath: calculiXCasePath,
                material: material,
                settings: femSettings,
                sourceSTLPath: importedGeometryPath.isEmpty ? nil : importedGeometryPath,
                tetSource: tetSource,
                bodyMaterials: femBodyMaterials,
                usesSizeField: usesSizeField
            ) { [weak self] message, progress in
                guard let self else { return }
                self.computeDetail = message
                self.computeProgress = progress
                self.statusMessage = message
                self.femMeshStatusText = message
            }
            femMeshQualityReport = try? FEMMeshQuality.inspectMSH2(
                at: URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("mesh.msh")
            )
            Self.rewriteFEMManifestUISettings(
                casePath: calculiXCasePath,
                settings: femSettings,
                material: material
            )
            femMeshAssembly = femSettings.usesConformingMesh ? FEMMeshAssembly.load(casePath: calculiXCasePath) : nil
            femResultsSummary = nil
            femNodalResults = nil
            femResultsMesh = nil
            try recordPreparedInputs(moduleID: "fem.calculix")
            try saveProject()
            femMeshStatusText = L("Mesh + job.inp ready for \(URL(fileURLWithPath: calculiXCasePath).lastPathComponent)")
            statusMessage = femMeshStatusText
            computeProgress = 1
        } catch {
            presentToolchainFailure(error) { [weak self] text in
                self?.femMeshStatusText = text
                self?.femMeshFailure = text
            }
            computeProgress = 0
        }
        isComputeBusy = false
    }

    /// Updates UI-facing fields on an existing `kernfield-fem.json` without recreating the case.
    func persistFEMSettingsToManifest() {
        guard let material = selectedFEMMaterial, !calculiXCasePath.isEmpty else { return }
        Self.rewriteFEMManifestUISettings(
            casePath: calculiXCasePath,
            settings: femSettings,
            material: material
        )
    }

    func saveCurrentFEMLoadCase(named name: String? = nil) {
        var settings = femSettings
        var number = settings.loadCases.count + 1
        while settings.loadCases.contains(where: { $0.name == L("Load case \(number)") }) { number += 1 }
        let label = name ?? L("Load case \(number)")
        let snapshot = settings.currentLoadCase(named: label)
        settings.loadCases.append(snapshot)
        settings.activeLoadCaseID = snapshot.id
        femSettings = settings
    }

    func deleteFEMLoadCase(_ id: UUID) {
        var settings = femSettings
        guard let index = settings.loadCases.firstIndex(where: { $0.id == id }) else { return }
        settings.loadCases = settings.currentLoadCases
        settings.loadCases.remove(at: index)
        settings.loadCombinations.removeAll { $0.terms.contains { $0.loadCaseID == id } }
        if !settings.loadCases.isEmpty, !settings.loadCases.contains(where: \.isIncluded) { settings.loadCases[0].isIncluded = true }
        if settings.activeLoadCaseID == id {
            // The loads of the last case stay on screen as an unsaved setup.
            if settings.loadCases.isEmpty { settings.activeLoadCaseID = nil } else { settings.apply(settings.loadCases[min(index, settings.loadCases.count - 1)]) }
        }
        femSettings = settings
        persistFEMSettingsToManifest()
    }

    func activateFEMLoadCase(_ id: UUID) {
        var settings = femSettings
        if let activeID = settings.activeLoadCaseID,
           let index = settings.loadCases.firstIndex(where: { $0.id == activeID }) {
            settings.loadCases[index] = settings.currentLoadCases[index]
        }
        guard let selected = settings.loadCases.first(where: { $0.id == id }) else { return }
        settings.apply(selected)
        femSettings = settings
        persistFEMSettingsToManifest()
    }

    func createFEMLoadCombinationFromFirstTwoCases() {
        guard femSettings.loadCases.count >= 2 else { return }
        let cases = femSettings.loadCases
        femSettings.loadCombinations.append(FEMLoadCombination(name: L("Combination \(femSettings.loadCombinations.count + 1)"), terms: [
            FEMLoadCombinationTerm(loadCaseID: cases[0].id, factor: 1), FEMLoadCombinationTerm(loadCaseID: cases[1].id, factor: 1)
        ]))
    }

    func addFEMParameterStudy() {
        femSettings.parameterStudies.append(FEMParameterStudy(name: L("Study \(femSettings.parameterStudies.count + 1)"), parameter: .loadScale, start: 0.5, end: 1.5, sampleCount: 5))
    }

    func activateFEMLoadCombination(_ id: UUID) {
        guard let combination = femSettings.loadCombinations.first(where: { $0.id == id }), let result = femSettings.resolvedCombination(combination) else {
            statusMessage = L("Load combination needs existing cases with identical supports.")
            return
        }
        femSettings.apply(result)
        persistFEMSettingsToManifest()
    }

    private static func rewriteFEMManifestUISettings(
        casePath: String,
        settings: FEMAnalysisSettings,
        material: EngineeringMaterial
    ) {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        guard var manifest = loadFEMManifest(casePath: casePath) else { return }
        manifest.materialID = settings.materialID
        manifest.materialCatalogID = material.catalogID
        manifest.materialName = material.name
        manifest.materialYoungsModulusPa = material.youngsModulusPa
        manifest.materialPoissonsRatio = material.poissonsRatio
        manifest.materialDensityKgM3 = material.densityKgM3
        manifest.autoFixMinZ = settings.autoFixMinZ
        manifest.surfaceLoads = settings.surfaceLoads
        manifest.surfaceSupports = settings.surfaceSupports
        manifest.elementSizeMillimetres = settings.elementSizeMillimetres
        manifest.elementOrder = settings.elementOrder == .second ? 2 : 1
        manifest.gravityMagnitude = settings.gravityMagnitude
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(manifest) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func runCalculiXSolver() async {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning else { return }
        guard verifyCaseGeometry(moduleID: "fem.calculix") else { return }
        guard !calculiXCasePath.isEmpty else {
            statusMessage = L("Create a FEM case first.")
            return
        }
        guard !isFEMSimulationRunning else { return }
        guard await stageCaseForCompute(moduleID: "fem.calculix") else { return }

        do {
            femMeshQualityReport = try FEMMeshQuality.inspectMSH2(
                at: URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("mesh.msh")
            )
        } catch {
            femSolveStatusText = L("Mesh check failed: \(error.localizedDescription)")
            statusMessage = femSolveStatusText
            return
        }
        guard femMeshQualityReport?.level != .critical else {
            femSolveStatusText = femMeshQualityReport?.summary ?? L("Mesh check failed.")
            statusMessage = femSolveStatusText
            return
        }

        guard let prepared = activeAnalysis(moduleID: "fem.calculix")?.preparedConfiguration,
              prepared == (try? currentInputConfiguration(moduleID: "fem.calculix")) else {
            statusMessage = L("FEM inputs changed or are unverified. Generate mesh + job.inp with the current settings before solving.")
            femSolveStatusText = statusMessage
            return
        }
        let runConfiguration = prepared
        let jobURL = URL(fileURLWithPath: calculiXCasePath).appendingPathComponent("job.inp")
        guard FileManager.default.fileExists(atPath: jobURL.path) else {
            statusMessage = femMeshFailure.map { L("Meshing failed: \($0)") } ?? L("job.inp missing — generate the mesh first.")
            femSolveStatusText = statusMessage
            return
        }

        isComputeBusy = true
        isFEMSimulationRunning = true
        computeProgress = 0.02
        computeDetail = L("Checking FEM toolchain…")
        statusMessage = computeDetail
        femSolveStatusText = computeDetail
        computeBackend.clearOperationPresentation()

        // Cancel any previous solver UI task so stale heartbeats cannot pin progress at 100%.
        femSolverRunTask?.cancel()
        femSolverRunTask = nil
        solverProgressGeneration &+= 1
        let progressGeneration = solverProgressGeneration

        do {
            let preflight = ComputeToolchainPreflight(compute: computeBackend, settings: computeSettings)
            try await preflight.ensureRemoteTools([.multipass, .calculiX], casePath: calculiXCasePath) { [weak self] message in
                guard let self, self.solverProgressGeneration == progressGeneration else { return }
                self.computeDetail = message
                self.statusMessage = message
                self.femSolveStatusText = message
                self.computeProgress = min(0.08, max(self.computeProgress, 0.04))
            }
        } catch {
            presentToolchainFailure(error) { [weak self] text in
                self?.femSolveStatusText = text
            }
            computeProgress = 0
            isComputeBusy = false
            isFEMSimulationRunning = false
            return
        }

        if !computeBackend.status.isReady {
            do {
                try await computeBackend.start()
                computeBackend.clearOperationPresentation()
            } catch {
                presentToolchainFailure(error) { [weak self] text in
                    self?.femSolveStatusText = text
                }
                isComputeBusy = false
                isFEMSimulationRunning = false
                computeProgress = 0
                return
            }
        }

        let casePath = calculiXCasePath
        let adapter = CalculiXSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        computeProgress = 0.08
        computeDetail = L("Starting ccx…")
        femSolveStatusText = computeDetail
        femSolverConvergence = nil

        ComputeTimingStore.remove(casePath: casePath, stages: ["CalculiX solver", "Result loading"])
        recordSolverOutcome(moduleID: "fem.calculix", status: .running, configuration: runConfiguration)
        let solverStartedAt = Date()
        // Keep the long solve off the MainActor so heartbeats / Multipass wait cannot freeze the UI.
        femSolverRunTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await adapter.runSolver(casePath: casePath, solverThreads: self.femSettings.solverThreads, onConvergence: { [weak self] convergence in
                    guard let self, self.solverProgressGeneration == progressGeneration else { return }
                    self.femSolverConvergence = convergence
                }) { [weak self] message, progress in
                    guard let self else { return }
                    guard self.solverProgressGeneration == progressGeneration else { return }
                    self.computeDetail = message
                    // Assign directly — never max() against a previous run's 1.0.
                    self.computeProgress = min(0.98, max(0.08, progress))
                    self.statusMessage = message
                    self.femSolveStatusText = message
                    self.isFEMSimulationRunning = true
                    self.isComputeBusy = true
                }
                ComputeTimingStore.record(casePath: casePath, stage: "CalculiX solver", startedAt: solverStartedAt, succeeded: true)
                guard !Task.isCancelled, self.solverProgressGeneration == progressGeneration else { return }
                // Parse FRD off the MainActor; only hop back to publish UI state.
                let resultsStartedAt = Date()
                let payload = await Task.detached(priority: .userInitiated) { CalculiXResultsReader().loadAll(casePath: casePath) }.value
                guard payload.summary.frdPresent, payload.nodal != nil else {
                    ComputeTimingStore.record(casePath: casePath, stage: "Result loading", startedAt: resultsStartedAt, succeeded: false)
                    await MainActor.run { [weak self] in
                        guard let self, self.solverProgressGeneration == progressGeneration else { return }
                        self.recordSolverOutcome(moduleID: "fem.calculix", status: .failed, configuration: runConfiguration, failure: L("Missing or unreadable job.frd"))
                        self.applyLoadedCalculiXResults(summary: payload.summary, nodal: payload.nodal, cases: payload.cases)
                        self.statusMessage = L("CalculiX exited, but no readable job.frd result was produced. Check the VM mount and log.ccx.")
                        self.femSolveStatusText = self.statusMessage
                        self.computeProgress = 0
                        self.isFEMSimulationRunning = false
                        self.isComputeBusy = false
                        self.femSolverRunTask = nil
                    }
                    return
                }
                ComputeTimingStore.record(casePath: casePath, stage: "Result loading", startedAt: resultsStartedAt, succeeded: true)
                await MainActor.run { [weak self] in
                    guard let self, self.solverProgressGeneration == progressGeneration else { return }
                    self.recordSolverOutcome(moduleID: "fem.calculix", status: .completed, configuration: runConfiguration) {
                        self.applyLoadedCalculiXResults(summary: payload.summary, nodal: payload.nodal, cases: payload.cases)
                    }
                    self.statusMessage = L("ccx finished.")
                    self.femSolveStatusText = self.statusMessage
                    self.computeProgress = 1
                    self.isFEMSimulationRunning = false
                    self.isComputeBusy = false
                    self.femSolverRunTask = nil
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if self.solverProgressGeneration == progressGeneration, !self.isFEMSimulationRunning {
                        self.computeProgress = 0
                    }
                }
            } catch {
                ComputeTimingStore.record(casePath: casePath, stage: "CalculiX solver", startedAt: solverStartedAt, succeeded: false)
                await MainActor.run { [weak self] in
                    guard let self, self.solverProgressGeneration == progressGeneration else { return }
                    self.recordSolverOutcome(moduleID: "fem.calculix", status: .failed, failure: error.localizedDescription)
                    if Task.isCancelled {
                        self.statusMessage = L("ccx cancelled.")
                        self.femSolveStatusText = self.statusMessage
                    } else {
                        self.presentToolchainFailure(error) { [weak self] text in
                            self?.femSolveStatusText = text
                        }
                    }
                    self.computeProgress = 0
                    self.isFEMSimulationRunning = false
                    self.isComputeBusy = false
                    self.femSolverRunTask = nil
                }
            }
        }
    }

    func cancelCalculiXSolver() async {
        guard !calculiXCasePath.isEmpty else { return }
        statusMessage = L("Cancelling ccx…")

        solverProgressGeneration &+= 1
        isComputeBusy = true
        defer { isFEMSimulationRunning = false; isComputeBusy = false }
        recordSolverOutcome(moduleID: "fem.calculix", status: .failed)
        femSolverRunTask?.cancel()
        femSolverRunTask = nil

        let adapter = CalculiXSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            try await adapter.cancelSolver(casePath: calculiXCasePath)
            computeDetail = L("ccx cancel requested.")
            femSolveStatusText = computeDetail
            statusMessage = computeDetail
        } catch {
            statusMessage = error.localizedDescription
            femSolveStatusText = statusMessage
            computeDetail = statusMessage
        }
    }

    func runTopologyOptimization() async {
        if topoSettings.geometryStyle == .bionic {
            await runBionicTopologyOptimization()
            return
        }
        guard verifyCaseGeometry(moduleID: "fem.calculix") else {
            topoStatusText = statusMessage
            return
        }
        if let warning = resultInputWarning(moduleID: "fem.calculix") {
            topoStatusText = warning
            statusMessage = warning
            return
        }
        guard let solid = cachedImportedVoxelSolid?.withoutPrintData else {
            let text = TopologyOptimizationError.noDesignSpace.errorDescription
                ?? L("No design-space voxels.")
            topoStatusText = text
            statusMessage = text
            return
        }
        guard let yield = selectedFEMMaterial?.yieldStrengthPa, yield > 0 else {
            let text = TopologyOptimizationError.missingYieldStrength.errorDescription
                ?? L("Missing yield strength.")
            topoStatusText = text
            statusMessage = text
            return
        }
        guard let nodal = femNodalResults, nodal.maxVonMises != nil else {
            let text = TopologyOptimizationError.missingFEMStress.errorDescription
                ?? L("Missing FEM stress.")
            topoStatusText = text
            statusMessage = text
            return
        }
        guard !isComputeBusy, !isFEMSimulationRunning, !isSimulationRunning else { return }

        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Running topology optimization…")
        statusMessage = computeDetail
        topoStatusText = computeDetail
        topoDensityField = nil
        topoOptimizationResult = nil
        topoSolvedSettings = nil
        defer { isComputeBusy = false }

        do {
            let settings = topoSettings
            let nodes = nodal.nodes
            // The FEM stress is the worst of all solved cases, so all their faces stay.
            let cases = femSettings.solvedLoadCases
            let regions = cases.flatMap { $0.surfaceLoads.map(\.region) + $0.surfaceSupports.map(\.region) + $0.surfaceMoments.map(\.region) }
                + femSettings.bearings.map(\.region)
                + femSettings.bolts.flatMap { [$0.headRegion, $0.threadRegion] }
                + settings.preserveRegions
            let loads = cases.flatMap(\.surfaceLoads)
            let systems = femSettings.coordinateSystems
            let firstForce = loads.first?.forceVectorNewtons(coordinateSystems: systems)
            let equalLoads = firstForce.map { reference in
                loads.allSatisfy { load in
                    let force = load.forceVectorNewtons(coordinateSystems: systems)
                    return abs(force.0 - reference.0) < 1e-6
                        && abs(force.1 - reference.1) < 1e-6
                        && abs(force.2 - reference.2) < 1e-6
                        && load.applicationRadiusMillimetres == loads.first?.applicationRadiusMillimetres
                }
            } ?? false
            let mirrorEqualLoads = equalLoads && cases.count == 1 && cases[0].surfaceMoments.isEmpty
            let freezeMinZ = cases.contains(where: \.autoFixMinZ)
            let freezeGravityTop = cases.contains { $0.gravityMagnitude > 0 } && loads.isEmpty
            var stlMesh = cachedImportedSTLMesh
            if stlMesh == nil, !importedGeometryPath.isEmpty {
                stlMesh = try? STLAnalyzer().parseSTL(at: importedGeometryPath)
                cachedImportedSTLMesh = stlMesh
            }
            let result = try await Task.detached(priority: .userInitiated) {
                try TopologyOptimizationPipeline.run(
                    designSpace: solid,
                    settings: settings,
                    yieldStrengthPa: yield,
                    femNodes: nodes,
                    loadRegions: loads.map(\.region),
                    mirrorEqualLoads: mirrorEqualLoads,
                    frozenRegions: regions,
                    stlMesh: stlMesh,
                    freezeMinZ: freezeMinZ,
                    freezeGravityTop: freezeGravityTop,
                    freezeDilateCells: 2,
                    onProgress: { message, fraction in
                        Task { @MainActor in
                            self.computeProgress = fraction
                            self.computeDetail = message
                            self.topoStatusText = message
                        }
                    }
                )
            }.value
            computeProgress = 0.9
            storeTopologyResult(result, settings: settings, loadCases: cases)
            let text = String(
                format: L("Unvalidated proposal · SF=%.1f · reference σ=%@ · kept volume≈%.0f%% · original-field peak on kept voxels≈%@ · %@"),
                result.safetyFactor,
                formatTopoStress(result.allowableStressPa),
                result.volumeFractionAchieved * 100,
                formatTopoStress(result.peakStressKeptPa),
                result.notes
            )
            topoStatusText = text
            statusMessage = text
            computeDetail = text
            computeProgress = 1
            topoStep = .results
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = error.localizedDescription
            computeDetail = error.localizedDescription
            computeProgress = 0
        }
    }

    /// Shows a finished run and adds it to the comparison table.
    func storeTopologyResult(_ result: TopologyOptimizationResult, settings: TopologyOptimizationSettings, loadCases: [FEMLoadCase], variants: [TopologyOptimizationResult] = []) {
        topoDensityField = result.densities
        topoOptimizationResult = result
        topoSolvedSettings = settings
        topoSolvedLoadCases = loadCases
        topoCasePath = importedGeometryPath
        let density = selectedFEMMaterial?.densityKgM3
        let cellVolume = result.solid.dx * result.solid.dy * result.solid.dz * 1e-9
        let originalCells = Double(result.solid.solidCellCount)
        let group = variants.isEmpty ? nil : UUID()
        // The chosen part comes last, as the newest run.
        for part in variants.filter({ $0.id != result.id }) + [result] {
            let record = TopologyRunRecord(
                number: (topoRunHistory.last?.number ?? 0) + 1,
                settings: settings,
                loadCases: loadCases,
                result: part,
                groupID: group,
                keptMassKilograms: part.bionic?.massKilograms ?? density.map { $0 * cellVolume * originalCells * part.volumeFractionAchieved },
                originalMassKilograms: density.map { $0 * cellVolume * originalCells }
            )
            TopologyRunHistory.append(record, to: &topoRunHistory)
            topoSelectedRunID = record.id
        }
        recordLocalRun("optimization", settings: settings, metrics: ["V/V₀": result.volumeFractionAchieved], note: L("Verify the proposed geometry with a new FEM analysis.") + " " + L("Load cases used: \(loadCases.map(\.name).joined(separator: ", "))."))
    }

    /// Grid the current proposal lives on. A bionic run may use a coarser grid
    /// than the FEM case, so exports must not combine it with the case's voxels.
    var topoProposalDesignSpace: VoxelSolid? { topoOptimizationResult?.solid ?? cachedImportedVoxelSolid?.withoutPrintData }

    func formatTopoStress(_ pa: Double) -> String {
        if pa >= 1e6 { return String(format: "%.1f MPa", pa / 1e6) }
        if pa >= 1e3 { return String(format: "%.1f kPa", pa / 1e3) }
        return String(format: "%.3g Pa", pa)
    }

    /// Residual safety vs yield, using the same actual peak as the Topo-Opt guard.
    var femResidualSafetyFactor: Double? {
        if let nodal = femNodalResults, let part = femGoverningPart(nodal) { return part.yield / part.peak }
        guard let yield = femEffectiveMaterial?.yieldStrengthPa, yield > 0,
              let peak = femNodalResults?.maxVonMises,
              peak > 0 else { return nil }
        return yield / peak
    }

    /// Peak / allowable(design SF). >1 means over design allowable.
    var femStressUtilization: Double? {
        guard resultInputWarning(moduleID: "fem.calculix") == nil else { return nil }
        let part = femNodalResults.flatMap(femGoverningPart)
        guard let yield = part?.yield ?? femEffectiveMaterial?.yieldStrengthPa, yield > 0,
              let peak = part?.peak ?? femNodalResults?.maxVonMises,
              peak > 0 else { return nil }
        let allowable = topoSettings.allowableStressPa(yieldStrengthPa: yield)
        guard allowable > 0 else { return nil }
        return peak / allowable
    }

    /// All parts of the search the shown part belongs to.
    var topoShownVariants: [TopologyRunRecord] {
        guard let group = topoRunHistory.first(where: { $0.id == topoSelectedRunID })?.groupID else { return [] }
        return topoRunHistory.filter { $0.groupID == group }
    }

    /// Shows an earlier run of the comparison table as the current proposal.
    func showTopologyRun(_ id: UUID) {
        guard let record = topoRunHistory.first(where: { $0.id == id }) else { return }
        topoSelectedRunID = id
        topoOptimizationResult = record.result
        topoSolvedSettings = record.settings
        topoSolvedLoadCases = record.loadCases
        topoDensityField = record.result.densities
    }

    @MainActor
    func exportTopologyReportCSV() {
        guard let result = topoOptimizationResult, let settings = topoSolvedSettings else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            statusMessage = topoStatusText
            return
        }
        do {
            let url = try TopologyResultExport.exportReportCSV(
                result: result,
                settings: settings,
                projectBundleURL: projectBundleURL,
                projectName: project.name
            )
            topoStatusText = L("Exported Topo-Opt report: \(url.lastPathComponent)")
            statusMessage = topoStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
        }
    }

    @MainActor
    func exportTopologySTL() {
        guard let solid = topoProposalDesignSpace, let densities = topoDensityField else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            statusMessage = topoStatusText
            return
        }
        do {
            let url = try TopologyResultExport.exportSTL(
                designSpace: solid,
                densities: densities,
                projectBundleURL: projectBundleURL,
                projectName: project.name,
                smoothing: topoSurfaceSmoothing,
                field: topoOptimizationResult?.surfaceField,
                preserved: topoOptimizationResult?.preservedFaces
            )
            topoStatusText = L("Exported STL in millimetres: \(url.lastPathComponent). STL stores no unit, so choose millimetres when importing it.")
            statusMessage = topoStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
        }
    }

    @MainActor
    func exportTopology3MF() {
        guard let solid = topoProposalDesignSpace, let densities = topoDensityField else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            statusMessage = topoStatusText
            return
        }
        do {
            let url = try TopologyResultExport.export3MF(
                designSpace: solid,
                densities: densities,
                projectBundleURL: projectBundleURL,
                projectName: project.name,
                smoothing: topoSurfaceSmoothing,
                field: topoOptimizationResult?.surfaceField,
                preserved: topoOptimizationResult?.preservedFaces
            )
            topoStatusText = L("Exported 3MF in millimetres: \(url.lastPathComponent)")
            statusMessage = topoStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
        }
    }

    /// Fitting the curved faces takes some seconds and runs beside the interface.
    @MainActor
    func exportTopologySTEP() async {
        guard let solid = topoProposalDesignSpace, let densities = topoDensityField else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            statusMessage = topoStatusText
            return
        }
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.3
        computeDetail = L("Building a STEP solid with curved faces…")
        topoStatusText = computeDetail
        statusMessage = computeDetail
        defer { isComputeBusy = false }
        do {
            let (url, summary) = try await TopologyResultExport.exportSTEP(
                designSpace: solid,
                densities: densities,
                projectBundleURL: projectBundleURL,
                projectName: project.name,
                smoothing: topoSurfaceSmoothing,
                field: topoOptimizationResult?.surfaceField,
                preserved: topoOptimizationResult?.preservedFaces
            )
            computeProgress = 1
            topoStatusText = topoSurfaceSmoothing == .off
                ? L("Exported STEP solid: \(url.lastPathComponent).")
                : L("Exported STEP solid: \(url.lastPathComponent) – \(summary.text).")
            statusMessage = topoStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            computeProgress = 0
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
        }
    }

    /// Appends optimized geometry as an extra project file (original stays) and opens FEM.
    func sendTopologyResultToFEM() async {
        do { try ensureProjectCanChange() }
        catch { statusMessage = error.localizedDescription; return }
        guard let bundle = projectBundleURL else {
            topoStatusText = L("Create or open a .kernfield project first.")
            statusMessage = topoStatusText
            return
        }
        guard let solid = topoProposalDesignSpace, let densities = topoDensityField else {
            topoStatusText = TopologyResultExportError.noResult.errorDescription ?? L("No result.")
            statusMessage = topoStatusText
            return
        }
        guard !isComputeBusy else { return }
        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Smoothing topology surface for FEM…")
        topoStatusText = computeDetail
        defer { isComputeBusy = false }
        do {
            let projectName = project.name
            let smoothing = topoSurfaceSmoothing
            let field = topoOptimizationResult?.surfaceField
            let preserved = topoOptimizationResult?.preservedFaces
            let written = try await Task.detached(priority: .userInitiated) {
                try TopologyResultExport.writeIntoProject(
                    designSpace: solid,
                    densities: densities,
                    projectBundleURL: bundle,
                    projectName: projectName,
                    smoothing: smoothing,
                    field: field,
                    preserved: preserved
                )
            }.value
            computeProgress = 0.9
            // The geometry switch checks that no operation is active. The mesh
            // write has finished; release that guard before activating it.
            isComputeBusy = false
            let imported = ImportedGeometry(
                sourceURL: written.stlURL,
                storedURL: written.stlURL,
                relativePath: written.relativeSTL,
                formatHint: "stl",
                boundingBox: written.mesh.boundingBox,
                triangleCount: written.mesh.triangleCount,
                detailSummary: L("Topo-Opt result (smoothed shell, versioned) — original geometry kept. FEM will remesh this STL; check material, loads and supports on the new surface before solving.")
            )
            guard applyImportedGeometry(imported, projectBundleURL: bundle) else {
                throw TopologyResultExportError.writeFailed(L("The smoothed STL was saved, but could not be activated in the project: \(statusMessage)"))
            }
            try saveProject()
            if let index = topoRunHistory.firstIndex(where: { $0.id == topoSelectedRunID }) ?? topoRunHistory.indices.last {
                topoRunHistory[index].sentGeometryRelativePath = written.relativeSTL
            }
            calculiXCasePath = ""
            femResultsSummary = nil
            femNodalResults = nil
            femResultsMesh = nil
            femStep = .setup
            selection = .module("fem.calculix")
            topoStatusText = L("Added smoothed \(written.displayName). Check material, loads and supports on this surface, then recreate the FEM case and solve.")
            statusMessage = topoStatusText
            computeDetail = topoStatusText
            computeProgress = 1
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
            computeDetail = topoStatusText
            computeProgress = 0
        }
    }

    func loadCalculiXResults() {
        guard !calculiXCasePath.isEmpty else {
            femSolveStatusText = L("No FEM case path.")
            femResultsSummary = nil
            femNodalResults = nil
            femResultsMesh = nil
            return
        }
        // Large .frd files take seconds to parse; read them off the main actor
        // so the window stays responsive while a case loads.
        femResultsLoadGeneration &+= 1
        let generation = femResultsLoadGeneration
        let casePath = calculiXCasePath
        let preferredQuantity = femColorQuantity
        let yield = femEffectiveMaterial?.yieldStrengthPa
        let hasPartMaterials = !femBodyMaterials.isEmpty
        let designSF = topoSettings.safetyFactor
        let isConforming = femSettings.usesConformingMesh
        femSolveStatusText = L("Loading FEM results…")
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> (CalculiXResultsReader.Loaded, (ResultsColorQuantity, ResultsMeshData)?, FEMMeshAssembly?) in
                let loaded = CalculiXResultsReader().loadAll(casePath: casePath)
                let mesh = loaded.nodal.map { nodal -> (ResultsColorQuantity, ResultsMeshData) in
                    let quantity = Self.femDisplayQuantity(preferred: preferredQuantity, nodal: nodal, hasYield: yield != nil)
                    return (quantity, nodal.meshData(quantity: quantity, yieldStrengthPa: yield, designSafetyFactor: designSF))
                }
                return (loaded, mesh, isConforming ? FEMMeshAssembly.load(casePath: casePath) : nil)
            }.value
            guard generation == femResultsLoadGeneration, casePath == calculiXCasePath else { return }
            applyLoadedCalculiXResults(summary: loaded.0.summary, nodal: loaded.0.nodal, cases: loaded.0.cases,
                                       prebuiltMesh: hasPartMaterials ? nil : loaded.1, assembly: loaded.2)
        }
    }

    nonisolated private static func femDisplayQuantity(preferred: ResultsColorQuantity, nodal: FEMNodalResults, hasYield: Bool) -> ResultsColorQuantity {
        guard nodal.maxVonMises != nil else { return .displacementMagnitude }
        switch preferred {
        case .vonMises: return .vonMises
        case .safetyFactor: return hasYield ? .safetyFactor : .vonMises
        default: return .displacementMagnitude
        }
    }

    private func applyLoadedCalculiXResults(
        summary: CalculiXSolveSummary,
        nodal: FEMNodalResults?,
        cases: [FEMLoadCaseResult] = [],
        prebuiltMesh: (ResultsColorQuantity, ResultsMeshData)? = nil,
        assembly: FEMMeshAssembly? = nil
    ) {
        femResultsSummary = summary
        femSolveStatusText = summary.statusLine
        statusMessage = summary.statusLine
        if let peak = summary.maxVonMises, resultInputWarning(moduleID: "fem.calculix") == nil,
           let path = activeGeometryReference?.relativePath {
            TopologyRunHistory.recordVerification(geometryRelativePath: path, peakVonMisesPa: peak,
                                                  yieldStrengthPa: selectedFEMMaterial?.yieldStrengthPa, in: &topoRunHistory)
        }

        var nodal = nodal
        femModalResults = nil
        femSelectedMode = 0
        if [.modal, .buckling].contains(femSettings.analysisKind), !calculiXCasePath.isEmpty {
            do {
                let modal = try femSettings.analysisKind == .buckling ? FEMModalResults.readBuckling(casePath: calculiXCasePath) : FEMModalResults.read(
                    casePath: calculiXCasePath,
                    rigidBodyCutoffHz: femSettings.modalExcludeRigidBodyModes ? CalculiXInpWriter.rigidBodyCutoffHz : nil
                )
                femModalResults = modal
                nodal = modal.nodalResults(mode: 0)
            } catch {
                femSolveStatusText = error.localizedDescription
            }
        }
        femMeshAssembly = assembly
        guard let nodal else {
            femNodalResults = nil
            femResultsMesh = nil
            refreshFEMFatigue()
            return
        }
        femNodalResults = nodal
        femLoadCaseResults = cases
        femShownLoadCaseID = nil
        refreshFEMDerivedResults()
        refreshFEMFatigue()
        updateFEMDisplayScale(nodal)
        if let prebuiltMesh, prebuiltMesh.0 == Self.femDisplayQuantity(preferred: femColorQuantity, nodal: nodal, hasYield: selectedFEMMaterial?.yieldStrengthPa != nil) {
            femColorQuantity = prebuiltMesh.0
            femResultsMesh = prebuiltMesh.1
        } else {
            refreshFEMResultsMesh()
        }
    }

    /// Shows one solved load case, or the worst value of all with nil.
    func showFEMLoadCaseResult(_ id: UUID?) {
        let shown = id.flatMap { id in femLoadCaseResults.first { $0.id == id }?.results }
        guard let results = id == nil ? FEMNodalResults.envelope(femLoadCaseResults.map(\.results)) : shown, !results.nodes.isEmpty else { return }
        femNodalResults = results
        femShownLoadCaseID = id
        femResultsSummary = CalculiXResultsReader().readSummary(casePath: calculiXCasePath, results: results)
        refreshFEMDerivedResults()
        refreshFEMFatigue()
        updateFEMDisplayScale(results)
        refreshFEMResultsMesh()
    }

    private func updateFEMDisplayScale(_ nodal: FEMNodalResults) {
        // Set scale references BEFORE building the preview mesh — otherwise the first
        // paint uses the default tiny displayU and turns the Benchy into a "football".
        femDisplacementWarning = nil
        let displayU = max(nodal.displayDisplacementMagnitude, 1e-15)
        if !nodal.nodes.isEmpty {
            var low = nodal.nodes[0].position, high = low
            for node in nodal.nodes {
                low = simd_min(low, node.position)
                high = simd_max(high, node.position)
            }
            let extent = max((high - low).max(), 1e-6)
            femModelExtentMetres = extent
            if nodal.isDisplacementPathological {
                // Keep preview scale sane if the user nudges the slider; mesh itself stays undeformed.
                femDisplayUMetres = extent
                femDeformationExaggeration = 0
                femDisplacementWarning =
                    L("Solve looks unconstrained or singular — typical |u| is \(String(format: "%.3g", displayU)) m vs model ~\(String(format: "%.3g", extent)) m. Showing the undeformed mesh. Check supports / recreate the FEM case, then re-solve.")
            } else {
                femDisplayUMetres = max(displayU, extent * 1e-9)
                femDeformationExaggeration = 0.25
                if nodal.maxDisplacementMagnitude > displayU * 50 {
                    femDisplacementWarning =
                        L("A few nodes have runaway |u| (max \(String(format: "%.3g", nodal.maxDisplacementMagnitude)) m) while typical motion is ~\(String(format: "%.3g", displayU)) m — often weakly connected voxels. Color uses the 95th percentile; the deformation slider is normalized (0–1).")
                }
                if let maxVM = nodal.maxVonMises, let displayVM = nodal.displayVonMises, maxVM > displayVM * 50 {
                    let extra = L(" von Mises outliers up to \(String(format: "%.3g", maxVM)) Pa (legend uses ~\(String(format: "%.3g", displayVM)) Pa).")
                    femDisplacementWarning = (femDisplacementWarning ?? "") + extra
                }
            }
        }
    }

    func refreshFEMResultsMesh() {
        guard let nodal = femNodalResults else {
            femResultsMesh = nil
            return
        }
        let yield = femEffectiveMaterial?.yieldStrengthPa
        let quantity = Self.femDisplayQuantity(preferred: femColorQuantity, nodal: nodal, hasYield: yield != nil)
        femColorQuantity = quantity
        femResultsMesh = nodal.meshData(quantity: quantity, yieldStrengthPa: yield, designSafetyFactor: topoSettings.safetyFactor,
                                       nodeYields: quantity == .safetyFactor ? femNodeYields(nodal) : nil)
    }

    func loadCFDSurfacePreview() {
        guard !openFOAMCasePath.isEmpty else {
            cfdPreviewStatusText = L("No case path.")
            cfdSurfaceMesh = nil
            return
        }
        // Surface VTK parsing runs off the main actor; a newer request wins.
        cfdSurfaceLoadGeneration &+= 1
        let generation = cfdSurfaceLoadGeneration
        let casePath = openFOAMCasePath
        let quantity = cfdColorQuantity
        let inletVelocity = cfdSettings.inletVelocity
        cfdPreviewStatusText = L("Loading surface results…")
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> Result<ResultsMeshData, Error> in
                Result {
                    try OpenFOAMSurfacePreviewPipeline.readSurfaceMesh(
                        casePath: casePath,
                        quantity: quantity,
                        inletVelocity: inletVelocity
                    )
                }
            }.value
            guard generation == cfdSurfaceLoadGeneration, casePath == openFOAMCasePath else { return }
            switch loaded {
            case .success(let mesh):
                cfdCachedSurfaceMesh = mesh
                // Keep streamlines cache intact; only refresh the surface pane.
                if cfdPreviewMode == .surface || cfdSurfaceMesh == nil {
                    applyCFDPreviewCache(mode: .surface)
                } else {
                    cfdPreviewStatusText = L("Surface cache updated · \(mesh.scalarLabel)")
                }
                statusMessage = cfdPreviewStatusText
            case .failure(let error):
                cfdCachedSurfaceMesh = nil
                cfdPressureSectionMesh = nil
                if cfdPreviewMode == .surface {
                    cfdSurfaceMesh = nil
                }
                cfdPreviewStatusText = error.localizedDescription
                statusMessage = cfdPreviewStatusText
            }
        }
    }

    /// Switch preview tab. Uses cache when available; otherwise prepares that pane.
    func selectCFDPreviewMode(_ mode: CFDPreviewMode, rebuild: Bool = false) {
        if !rebuild, cachedMesh(for: mode) != nil {
            applyCFDPreviewCache(mode: mode)
            return
        }
        Task {
            switch mode {
            case .surface:
                await prepareCFDSurfacePreview()
            case .streamlines:
                await prepareCFDStreamlines()
            case .midplane:
                await prepareCFDMidplaneContour()
            case .vortices:
                await prepareCFDVortices()
            }
        }
    }

    func hasCFDPreviewCache(_ mode: CFDPreviewMode) -> Bool {
        cachedMesh(for: mode) != nil
    }

    private func cachedMesh(for mode: CFDPreviewMode) -> ResultsMeshData? {
        switch mode {
        case .surface: return cfdCachedSurfaceMesh
        case .streamlines: return cfdCachedStreamlinesMesh
        case .midplane: return cfdCachedMidplaneMesh
        case .vortices: return cfdCachedVortexMesh
        }
    }

    private func applyCFDPreviewCache(mode: CFDPreviewMode) {
        cfdPreviewMode = mode
        cfdShowStreamlines = (mode == .streamlines)
        guard let mesh = cachedMesh(for: mode) else {
            cfdSurfaceMesh = nil
            cfdPreviewStatusText = L("\(mode.title) not prepared yet.")
            return
        }
        cfdSurfaceMesh = mesh
        switch mode {
        case .surface:
            cfdPreviewStatusText = L("Surface · \(mesh.scalarLabel) (cached)")
        case .streamlines:
            let n = mesh.streamlines?.lines.count ?? 0
            cfdPreviewStatusText = L("Streamlines · \(n) threads (cached)")
        case .midplane:
            cfdPreviewStatusText = L("Midplane · \(mesh.scalarLabel) (cached)")
        case .vortices:
            cfdPreviewStatusText = L("Vortices · \(cfdVortexThreshold.title) (cached)")
        }
    }

    func prepareCFDSurfacePreview() async {
        guard !openFOAMCasePath.isEmpty else {
            cfdPreviewStatusText = L("No case path.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Preparing surface preview…")
        cfdPreviewStatusText = computeDetail
        defer {
            isComputeBusy = false
            computeProgress = 0
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            _ = try await adapter.prepareSurfacePreview(casePath: openFOAMCasePath) { message, progress in
                self.computeDetail = message
                self.computeProgress = progress
                self.cfdPreviewStatusText = message
            }
            let mesh = try adapter.loadSurfaceMesh(
                casePath: openFOAMCasePath,
                quantity: cfdColorQuantity,
                inletVelocity: cfdSettings.inletVelocity
            )
            cfdCachedSurfaceMesh = mesh
            applyCFDPreviewCache(mode: .surface)
            cfdPreviewStatusText = L("Surface ready · \(mesh.scalarLabel)")
            statusMessage = cfdPreviewStatusText
        } catch {
            cfdPreviewStatusText = error.localizedDescription
            statusMessage = cfdPreviewStatusText
            presentToolchainFailure(error)
        }
    }

    func prepareCFDStreamlines() async {
        guard !openFOAMCasePath.isEmpty else {
            cfdPreviewStatusText = L("No case path.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Preparing volume streamlines…")
        cfdPreviewStatusText = computeDetail
        defer {
            isComputeBusy = false
            computeProgress = 0
        }

        // Surface VTK is needed for the clay body under the ribbons.
        if OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: openFOAMCasePath) == nil {
            let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
            do {
                _ = try await adapter.prepareSurfacePreview(casePath: openFOAMCasePath) { message, progress in
                    self.computeDetail = message
                    self.computeProgress = min(progress * 0.45, 0.45)
                    self.cfdPreviewStatusText = message
                }
            } catch {
                cfdPreviewStatusText = error.localizedDescription
                presentToolchainFailure(error)
                return
            }
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            var previewSettings = cfdSettings
            if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: openFOAMCasePath) {
                previewSettings.applyCaseMetadata(meta)
            }
            let lines = try await adapter.prepareStreamlines(
                casePath: openFOAMCasePath,
                settings: previewSettings,
                domain: currentComputationalDomain,
                bodyBoundsMetres: cfdBodyBoundsMetres(),
                rakeShiftBodyLengths: cfdStreamlineRakeShift,
                verticalShift: cfdStreamlineVerticalShift,
                seedMode: cfdStreamlineSeedMode,
                probeRadiusFraction: cfdProbeRadiusFraction,
                probeDensity: cfdProbeDensity
            ) { message, progress in
                self.computeDetail = message
                self.computeProgress = 0.45 + progress * 0.55
                self.cfdPreviewStatusText = message
            }
            cfdShowStreamlines = true
            cfdRakeStreamlineCache = [Self.streamlineCacheKey(
                mode: cfdStreamlineSeedMode,
                lateral: cfdStreamlineRakeShift,
                vertical: cfdStreamlineVerticalShift,
                probeRadius: cfdProbeRadiusFraction,
                probeDensity: cfdProbeDensity
            ): lines]
            var mesh = try adapter.loadSurfaceMesh(
                casePath: openFOAMCasePath,
                quantity: .pressure,
                inletVelocity: OpenFOAMStreamlinesPipeline.inletVelocityFromCaseMetadata(casePath: openFOAMCasePath)
                    ?? cfdSettings.inletVelocity
            )
            mesh.streamlines = lines
            mesh.claySurface = true
            cfdCachedStreamlinesMesh = mesh
            // Keep a clay-free surface cache if we don't have one yet.
            if cfdCachedSurfaceMesh == nil {
                var surfaceOnly = mesh
                surfaceOnly.streamlines = nil
                surfaceOnly.claySurface = false
                cfdCachedSurfaceMesh = surfaceOnly
            }
            applyCFDPreviewCache(mode: .streamlines)
            cfdPreviewStatusText = L("Streamlines ready · \(lines.lines.count) seeds · colored by \(lines.scalarLabel)")
            statusMessage = cfdPreviewStatusText
            prefetchNeighborRakeStreamlines()
        } catch {
            cfdPreviewStatusText = error.localizedDescription
            statusMessage = cfdPreviewStatusText
            presentToolchainFailure(error)
        }
    }

    /// Midplane through the body centre cut by foamPostProcess at the latest
    /// time; nil (with the old raster as fallback) when the cut fails.
    private func cutCFDMidplane() async -> ResultsMeshData? {
        let casePath = openFOAMCasePath
        guard let body = OpenFOAMMidplanePipeline.bodyBoundsMetres(casePath: casePath) else { return nil }
        var flow = cfdSettings.flowDirection
        var up = cfdSettings.effectiveUpDirection
        var inlet = cfdSettings.inletVelocity
        if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath) {
            var settings = cfdSettings
            settings.applyCaseMetadata(meta)
            flow = settings.flowDirection
            up = settings.effectiveUpDirection
            inlet = settings.inletVelocity
        }
        let axes = CFDPressureSection.Axes(flowDirection: flow, upDirection: up)
        var centre = (body.min + body.max) / 2
        // A half model's mid-plane is the symmetry boundary itself; cut a
        // hair inside the fluid so the plane meets cells, not boundary faces.
        if CFDSymmetryPlane.patch(ofCaseAt: URL(fileURLWithPath: casePath)) != nil {
            centre[axes.span] += 1e-3 * max(body.max[axes.span] - body.min[axes.span], 1e-6)
        }
        computeDetail = L("Cutting the midplane (foamPostProcess)…")
        cfdPreviewStatusText = computeDetail
        computeProgress = 0.3
        do {
            try await runCaseCommand { bootstrap, remote in
                OpenFOAMMidplanePipeline.remoteCommand(bootstrap: bootstrap, remoteCase: remote, centre: centre, axes: axes)
            }
        } catch {
            return nil
        }
        computeProgress = 0.8
        let url = OpenFOAMMidplanePipeline.outputURL(casePath: casePath)
        return await Task.detached(priority: .userInitiated) {
            guard let poly = try? VTKLegacyPolyDataReader(keepsPolygons: true).read(from: url) else { return nil }
            return OpenFOAMMidplanePipeline.contour(from: poly, body: body, axes: axes, inletVelocity: inlet)
        }.value
    }

    func prepareCFDMidplaneContour() async {
        guard !openFOAMCasePath.isEmpty else {
            cfdPreviewStatusText = L("No case path.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Building midplane contour…")
        cfdPreviewStatusText = computeDetail
        defer {
            isComputeBusy = false
            computeProgress = 0
        }

        // Preferred: OpenFOAM cuts the real cells (exact body, solver fields).
        if let mesh = await cutCFDMidplane() {
            cfdCachedMidplaneMesh = mesh
            applyCFDPreviewCache(mode: .midplane)
            cfdPreviewStatusText = String(
                format: L("Midplane cut · %@ %.3g…%.3g"),
                mesh.scalarLabel, mesh.minScalar, mesh.maxScalar
            )
            statusMessage = cfdPreviewStatusText
            computeProgress = 1
            return
        }

        if OpenFOAMStreamlinesPipeline.findVolumeVTK(in: openFOAMCasePath) == nil {
            let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
            do {
                _ = try await adapter.prepareSurfacePreview(casePath: openFOAMCasePath) { message, progress in
                    self.computeDetail = message
                    self.computeProgress = min(progress * 0.5, 0.5)
                    self.cfdPreviewStatusText = message
                }
            } catch {
                cfdPreviewStatusText = error.localizedDescription
                presentToolchainFailure(error)
                return
            }
        }

        do {
            var previewSettings = cfdSettings
            if let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: openFOAMCasePath) {
                previewSettings.applyCaseMetadata(meta)
            }
            computeProgress = 0.65
            computeDetail = L("Sampling Cpt on midplane…")
            let casePath = openFOAMCasePath
            let settings = previewSettings
            let body = cfdBodyBoundsMetres()
            let mesh = try await Task.detached(priority: .userInitiated) {
                try OpenFOAMStreamlinesPipeline.buildMidplaneContour(
                    casePath: casePath,
                    analysis: settings,
                    bodyBoundsMetres: body
                )
            }.value
            cfdCachedMidplaneMesh = mesh
            applyCFDPreviewCache(mode: .midplane)
            cfdPreviewStatusText = String(
                format: L("Midplane contour · %@ %.3g…%.3g · solid body cut"),
                mesh.scalarLabel,
                mesh.minScalar,
                mesh.maxScalar
            )
            statusMessage = cfdPreviewStatusText
            computeProgress = 1
        } catch {
            cfdPreviewStatusText = error.localizedDescription
            statusMessage = cfdPreviewStatusText
            presentToolchainFailure(error)
        }
    }

    func setVortexThreshold(_ threshold: CFDVortexThreshold) {
        guard threshold != cfdVortexThreshold else { return }
        cfdVortexThreshold = threshold
        cfdCachedVortexMesh = nil
        cfdVortexFrames = []
        selectCFDPreviewMode(.vortices, rebuild: true)
    }

    /// Body surface colored by Cp for the pressure section plot (Run page).
    func loadCFDPressureSection() async {
        let casePath = openFOAMCasePath
        let inlet = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath)
            .map(\.inletVelocity).flatMap { $0 > 0 ? $0 : nil } ?? cfdSettings.inletVelocity
        do {
            cfdPressureSectionMesh = try await Task.detached(priority: .userInitiated) {
                try OpenFOAMSurfacePreviewPipeline.readSurfaceMesh(casePath: casePath, quantity: .pressure, inletVelocity: inlet)
            }.value
        } catch {
            cfdPressureSectionMesh = nil
            statusMessage = L("Prepare the surface view first (Results → Surface); the section is cut from it.") + " " + error.localizedDescription
        }
    }

    /// Marks the cells most likely to make the solve diverge (see
    /// OpenFOAMMeshQualityPipeline) on the body, before the solver runs.
    func checkCFDMeshQuality() async {
        guard !openFOAMCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Checking cell quality (checkMesh, topoSet)…")
        defer {
            isComputeBusy = false
            computeProgress = 0
        }
        let casePath = openFOAMCasePath
        do {
            let pipeline = OpenFOAMMeshQualityPipeline(compute: computeBackend, settings: computeSettings)
            let report = try await pipeline.run(casePath: casePath) { message, progress in
                self.computeDetail = message
                self.computeProgress = progress
            }
            cfdMeshQualityReport = report
            cfdMeshQualityPreview = await Task.detached(priority: .userInitiated) {
                OpenFOAMMeshQualityPipeline.readPreview(casePath: casePath)
            }.value
            statusMessage = report?.summary ?? L("Mesh quality checked; topoSet reported no cell counts (see \(OpenFOAMMeshQualityPipeline.logFileName)).")
        } catch {
            statusMessage = error.localizedDescription
            presentToolchainFailure(error)
        }
    }

    func prepareCFDVortices() async {
        guard !openFOAMCasePath.isEmpty else {
            cfdPreviewStatusText = L("No case path.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.05
        computeDetail = L("Preparing vortex view…")
        cfdPreviewStatusText = computeDetail
        defer {
            isComputeBusy = false
            computeProgress = 0
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        // The body surface is drawn in clay under the colored vortex tubes.
        if OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: openFOAMCasePath) == nil {
            do {
                _ = try await adapter.prepareSurfacePreview(casePath: openFOAMCasePath) { message, progress in
                    self.computeDetail = message
                    self.computeProgress = min(progress * 0.4, 0.4)
                    self.cfdPreviewStatusText = message
                }
            } catch {
                cfdPreviewStatusText = error.localizedDescription
                presentToolchainFailure(error)
                return
            }
        }

        let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: openFOAMCasePath)
        let inletVelocity = meta.map(\.inletVelocity).flatMap { $0 > 0 ? $0 : nil } ?? cfdSettings.inletVelocity
        let length = meta.map(\.characteristicLength).flatMap { $0 > 0 ? $0 : nil } ?? cfdSettings.characteristicLengthMetres
        let isoValue = OpenFOAMVortexPipeline.isoValue(
            threshold: cfdVortexThreshold,
            inletVelocity: inletVelocity,
            characteristicLengthMetres: length
        )

        do {
            let pipeline = OpenFOAMVortexPipeline(compute: computeBackend, settings: computeSettings)
            _ = try await pipeline.prepareVortexSurface(
                casePath: openFOAMCasePath,
                isoValue: isoValue,
                wallMaskDistance: OpenFOAMVortexPipeline.wallMaskDistance(characteristicLengthMetres: length)
            ) { message, progress in
                self.computeDetail = message
                self.computeProgress = 0.4 + progress * 0.5
                self.cfdPreviewStatusText = message
            }
            let casePath = openFOAMCasePath
            let vortices = try await Task.detached(priority: .userInitiated) {
                try OpenFOAMVortexPipeline.readVortexMesh(casePath: casePath)
            }.value
            var mesh = try adapter.loadSurfaceMesh(
                casePath: casePath,
                quantity: .pressure,
                inletVelocity: inletVelocity
            )
            mesh.claySurface = true
            mesh.overlayMeshes = [vortices]
            cfdCachedVortexMesh = mesh
            cfdVortexFrames = OpenFOAMVortexPipeline.frames(casePath: casePath)
            applyCFDPreviewCache(mode: .vortices)
            cfdPreviewStatusText = L("Vortices ready · \(vortices.triangleCount) triangles · colored by \(vortices.scalarLabel)")
            statusMessage = cfdPreviewStatusText
            computeProgress = 1
        } catch {
            cfdPreviewStatusText = error.localizedDescription
            statusMessage = cfdPreviewStatusText
            presentToolchainFailure(error)
        }
    }

    nonisolated private static func streamlineCacheKey(
        mode: CFDStreamlineSeedMode,
        lateral: Double,
        vertical: Double,
        probeRadius: Double = 0.10,
        probeDensity: Double = 0.45
    ) -> String {
        let lat = Int((lateral * 20.0).rounded())
        let vert = Int((vertical * 20.0).rounded())
        let rad = Int((probeRadius * 100.0).rounded())
        let dens = Int((probeDensity * 20.0).rounded())
        return "\(mode.rawValue)_\(lat)_\(vert)_r\(rad)_d\(dens)"
    }

    /// Continuous seed scrub: debounce SceneKit updates so the viewer stays fluid.
    func setStreamlineRakeShift(_ shift: Double) {
        cfdStreamlineRakeShift = min(1, max(-1, shift))
        scheduleStreamlineRefresh()
    }

    func setStreamlineVerticalShift(_ shift: Double) {
        cfdStreamlineVerticalShift = min(1, max(-1, shift))
        scheduleStreamlineRefresh()
    }

    func setProbeRadiusFraction(_ value: Double) {
        cfdProbeRadiusFraction = min(0.45, max(0.03, value))
        scheduleStreamlineRefresh()
    }

    func setProbeDensity(_ value: Double) {
        cfdProbeDensity = min(1, max(0, value))
        scheduleStreamlineRefresh()
    }

    func setStreamlineSeedMode(_ mode: CFDStreamlineSeedMode) {
        guard cfdStreamlineSeedMode != mode else { return }
        cfdStreamlineSeedMode = mode
        cfdRakeStreamlineCache.removeAll()
        scheduleStreamlineRefresh()
    }

    func nudgeStreamlineRake(by deltaBodyLengths: Double) {
        setStreamlineRakeShift(cfdStreamlineRakeShift + deltaBodyLengths)
    }

    func nudgeStreamlineVertical(by delta: Double) {
        setStreamlineVerticalShift(cfdStreamlineVerticalShift + delta)
    }

    private func scheduleStreamlineRefresh() {
        rakeNudgeTask?.cancel()
        rakeNudgeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            refreshStreamlinesForRakeShift()
        }
    }

    private func refreshStreamlinesForRakeShift() {
        guard cfdShowStreamlines, !openFOAMCasePath.isEmpty else { return }
        let key = Self.streamlineCacheKey(
            mode: cfdStreamlineSeedMode,
            lateral: cfdStreamlineRakeShift,
            vertical: cfdStreamlineVerticalShift,
            probeRadius: cfdProbeRadiusFraction,
            probeDensity: cfdProbeDensity
        )
        if let cached = cfdRakeStreamlineCache[key], var mesh = cfdCachedStreamlinesMesh ?? cfdSurfaceMesh {
            mesh.streamlines = cached
            mesh.claySurface = true
            cfdCachedStreamlinesMesh = mesh
            if cfdPreviewMode == .streamlines {
                cfdSurfaceMesh = mesh
            }
            cfdPreviewStatusText = String(
                format: L("%@ · lat %+.2f · vert %+.2f · %d threads (cached)"),
                cfdStreamlineSeedMode.title,
                cfdStreamlineRakeShift,
                cfdStreamlineVerticalShift,
                cached.lines.count
            )
            return
        }
        let casePath = openFOAMCasePath
        let settings = cfdSettings
        let body = cfdBodyBoundsMetres()
        let lateral = cfdStreamlineRakeShift
        let vertical = cfdStreamlineVerticalShift
        let mode = cfdStreamlineSeedMode
        let probeR = cfdProbeRadiusFraction
        let probeD = cfdProbeDensity
        streamlineRefreshGeneration &+= 1
        let generation = streamlineRefreshGeneration
        cfdStreamlineRakeBusy = true
        rakeIntegrateTask?.cancel()
        rakePrefetchTask?.cancel()
        let model = self
        rakeIntegrateTask = Task.detached(priority: .userInitiated) { [weak model] in
            defer {
                Task { @MainActor [weak model] in
                    guard let model else { return }
                    if model.streamlineRefreshGeneration == generation {
                        model.cfdStreamlineRakeBusy = false
                    }
                }
            }
            do {
                let lines = try OpenFOAMStreamlinesPipeline.reintegrateStreamlines(
                    casePath: casePath,
                    analysis: settings,
                    bodyBoundsMetres: body,
                    rakeShiftBodyLengths: lateral,
                    verticalShift: vertical,
                    seedMode: mode,
                    probeRadiusFraction: probeR,
                    probeDensity: probeD
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak model] in
                    guard let model else { return }
                    guard model.streamlineRefreshGeneration == generation else { return }
                    model.cfdRakeStreamlineCache[key] = lines
                    if model.cfdRakeStreamlineCache.count > 10 {
                        let keepKey = Self.streamlineCacheKey(
                            mode: model.cfdStreamlineSeedMode,
                            lateral: model.cfdStreamlineRakeShift,
                            vertical: model.cfdStreamlineVerticalShift,
                            probeRadius: model.cfdProbeRadiusFraction,
                            probeDensity: model.cfdProbeDensity
                        )
                        model.cfdRakeStreamlineCache = model.cfdRakeStreamlineCache.filter { $0.key == keepKey || $0.key == key }
                    }
                    let stillCurrent = Self.streamlineCacheKey(
                        mode: model.cfdStreamlineSeedMode,
                        lateral: model.cfdStreamlineRakeShift,
                        vertical: model.cfdStreamlineVerticalShift,
                        probeRadius: model.cfdProbeRadiusFraction,
                        probeDensity: model.cfdProbeDensity
                    ) == key
                    if stillCurrent, var mesh = model.cfdCachedStreamlinesMesh ?? model.cfdSurfaceMesh {
                        mesh.streamlines = lines
                        mesh.claySurface = true
                        model.cfdCachedStreamlinesMesh = mesh
                        if model.cfdPreviewMode == .streamlines {
                            model.cfdSurfaceMesh = mesh
                        }
                    }
                    model.cfdPreviewStatusText = String(
                        format: L("%@ · lat %+.2f · vert %+.2f · %d threads"),
                        mode.title,
                        lateral,
                        vertical,
                        lines.lines.count
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak model] in
                    guard let model else { return }
                    guard model.streamlineRefreshGeneration == generation else { return }
                    model.cfdPreviewStatusText = error.localizedDescription
                }
            }
        }
    }

    /// Warm nearby seed poses after prepare — background only, never while scrubbing.
    private func prefetchNeighborRakeStreamlines() {
        guard cfdShowStreamlines, !openFOAMCasePath.isEmpty, !cfdStreamlineRakeBusy else { return }
        let casePath = openFOAMCasePath
        let settings = cfdSettings
        let body = cfdBodyBoundsMetres()
        let centerLat = cfdStreamlineRakeShift
        let centerVert = cfdStreamlineVerticalShift
        let mode = cfdStreamlineSeedMode
        let probeR = cfdProbeRadiusFraction
        let probeD = cfdProbeDensity
        let offsets: [(Double, Double)] = mode == .probe
            ? [(-0.15, 0), (0.15, 0), (0, -0.15), (0, 0.15)]
            : [(-0.15, 0), (0.15, 0)]
        rakePrefetchTask?.cancel()
        let model = self
        rakePrefetchTask = Task.detached(priority: .utility) { [weak model] in
            for (dLat, dVert) in offsets {
                guard !Task.isCancelled else { return }
                let lateral = min(1, max(-1, centerLat + dLat))
                let vertical = min(1, max(-1, centerVert + dVert))
                let key = Self.streamlineCacheKey(
                    mode: mode,
                    lateral: lateral,
                    vertical: vertical,
                    probeRadius: probeR,
                    probeDensity: probeD
                )
                let hit = await MainActor.run { [weak model] in model?.cfdRakeStreamlineCache[key] != nil }
                if hit == true { continue }
                do {
                    let lines = try OpenFOAMStreamlinesPipeline.reintegrateStreamlines(
                        casePath: casePath,
                        analysis: settings,
                        bodyBoundsMetres: body,
                        rakeShiftBodyLengths: lateral,
                        verticalShift: vertical,
                        seedMode: mode,
                        probeRadiusFraction: probeR,
                        probeDensity: probeD
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak model] in
                        model?.cfdRakeStreamlineCache[key] = lines
                    }
                } catch {
                    continue
                }
            }
        }
    }

    func refreshCFDSurfaceMeshQuantity() {
        guard !openFOAMCasePath.isEmpty else { return }
        loadCFDSurfacePreview()
    }

    /// Body AABB in metres for streamline seeding (STL bbox is millimetres).
    func cfdBodyBoundsMetres() -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        guard let box = geometryBoundingBox else { return nil }
        return (
            SIMD3(box.minX / 1000, box.minY / 1000, box.minZ / 1000),
            SIMD3(box.maxX / 1000, box.maxY / 1000, box.maxZ / 1000)
        )
    }

    func openCalculiXCaseInFinder() {
        guard !calculiXCasePath.isEmpty else {
            statusMessage = L("No FEM case path.")
            return
        }
        let url = URL(fileURLWithPath: calculiXCasePath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        statusMessage = L("Revealed FEM case in Finder.")
    }

    func loadForceResults() {
        guard !openFOAMCasePath.isEmpty else {
            forceStatusText = L("No case path.")
            return
        }

        let adapter = OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
        do {
            let result = try adapter.loadForceCoefficients(
                casePath: openFOAMCasePath,
                settings: cfdSettings,
                boundingBox: geometryBoundingBox
            )
            forceCoefficients = result
            cfdShaftTorques = CFDShaftTorqueResult.readAll(casePath: openFOAMCasePath, transient: result.isTimeAveraged)
            cfdWallResolution = CFDWallResolution.readLatest(casePath: openFOAMCasePath)
            cfdPorousResults = CFDPorousZoneResult.readAll(casePath: openFOAMCasePath)
            cfdInternalFlowResult = CFDInternalFlowResult.read(casePath: openFOAMCasePath)
            forceStatusText = L("Loaded \(result.sourceFile) @ time \(result.timeDirectory)")
            statusMessage = forceStatusText
        } catch {
            forceCoefficients = nil
            forceStatusText = error.localizedDescription
            statusMessage = forceStatusText
        }
    }

    func openCaseInFinder() {
        guard !openFOAMCasePath.isEmpty else {
            statusMessage = L("No case path.")
            return
        }
        let url = URL(fileURLWithPath: openFOAMCasePath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        exportStatusText = L("Revealed case in Finder.")
        statusMessage = exportStatusText
    }

    func openCaseInParaView() {
        guard !openFOAMCasePath.isEmpty else {
            statusMessage = L("No case path.")
            return
        }
        let name = openFOAMCaseName.isEmpty
            ? URL(fileURLWithPath: openFOAMCasePath).lastPathComponent
            : openFOAMCaseName
        ParaViewHelper.openCase(atPath: openFOAMCasePath, caseName: name)
        exportStatusText = L("Opened \(CaseNameUtility.sanitizedCaseName(name)).foam")
        statusMessage = exportStatusText
    }

    func exportForceCSV() {
        guard !openFOAMCasePath.isEmpty else {
            exportStatusText = L("No case path.")
            statusMessage = exportStatusText
            return
        }
        let name = openFOAMCaseName.isEmpty
            ? URL(fileURLWithPath: openFOAMCasePath).lastPathComponent
            : openFOAMCaseName
        let message = CaseCSVExporter.exportForceCSV(
            casePath: openFOAMCasePath,
            caseName: name,
            settings: cfdSettings.asSimulationSettings(),
            boundingBox: geometryBoundingBox,
            defaultDirectory: cfdExportsDirectoryURL?.path ?? openFOAMCasePath,
            openAfterSave: true
        )
        exportStatusText = message
        statusMessage = message
    }

    func exportFEMHotspotsCSV() {
        let stress = femStressHotspots
        let displacement = femDisplacementHotspots
        guard !stress.isEmpty || !displacement.isEmpty else {
            statusMessage = L("No FEM hotspots are available to export.")
            return
        }
        var lines = ["quantity,rank,node_id,value,unit,x_mm,y_mm,z_mm"]
        for (index, item) in stress.enumerated() {
            lines.append(String(format: "von_mises,%d,%d,%.12g,Pa,%.12g,%.12g,%.12g", index + 1, item.nodeID, item.value, item.positionMetres.x * 1e3, item.positionMetres.y * 1e3, item.positionMetres.z * 1e3))
        }
        for (index, item) in displacement.enumerated() {
            lines.append(String(format: "displacement,%d,%d,%.12g,m,%.12g,%.12g,%.12g", index + 1, item.nodeID, item.value, item.positionMetres.x * 1e3, item.positionMetres.y * 1e3, item.positionMetres.z * 1e3))
        }
        let panel = NSSavePanel()
        panel.title = L("Export FEM hotspots CSV")
        panel.nameFieldStringValue = "\(CaseNameUtility.sanitizedCaseName(calculiXCaseName.isEmpty ? "fem" : calculiXCaseName))_hotspots.csv"
        panel.directoryURL = femExportsDirectoryURL ?? URL(fileURLWithPath: calculiXCasePath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            statusMessage = L("Exported FEM hotspots: \(url.lastPathComponent)")
            NSWorkspace.shared.open(url)
        } catch { statusMessage = L("FEM hotspot export failed: \(error.localizedDescription)") }
    }

    func exportThermalResultCSV() {
        guard let result = thermalResult else {
            thermalStatusText = L("No thermal result is available to export.")
            return
        }
        var lines = ["body,medium,temperature_C,heat_input_W,ambient_UA_W_per_K"]
        for body in thermalSettings.bodies {
            guard let temperature = result.temperaturesCelsius[body.id] else { continue }
            let name = body.name.replacingOccurrences(of: "\"", with: "\"\"")
            lines.append(String(format: "\"%@\",%@,%.12g,%.12g,%.12g", name, body.medium.rawValue, temperature, body.heatInputWatts, body.ambientConductanceWK))
        }
        if !result.history.isEmpty {
            // Transient: time history below the summary, one column per body.
            let bodies = thermalSettings.bodies
            lines.append("")
            lines.append((["time_s"] + bodies.map { "\"\($0.name.replacingOccurrences(of: "\"", with: "\"\""))_C\"" }).joined(separator: ","))
            for sample in result.history {
                lines.append(([String(format: "%.12g", sample.timeSeconds)]
                    + bodies.map { String(format: "%.12g", sample.temperaturesCelsius[$0.id] ?? .nan) }).joined(separator: ","))
            }
        }
        let panel = NSSavePanel()
        panel.title = L("Export thermal results CSV")
        panel.nameFieldStringValue = "thermal_results.csv"
        panel.directoryURL = exportsDirectoryURL(for: .thermal)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            thermalStatusText = L("Exported thermal results: \(url.lastPathComponent)")
            NSWorkspace.shared.open(url)
        } catch { thermalStatusText = L("Thermal result export failed: \(error.localizedDescription)") }
    }

    private func syncComputePresentation() {
        computeProgress = computeBackend.operationProgress
        computeDetail = computeBackend.operationDetail.isEmpty ? computeStatusLabel : computeBackend.operationDetail
        statusMessage = computeStatusLabel
    }

    private var computeStatusLabel: String {
        switch computeBackend.status {
        case .unknown:
            return L("Compute: unknown")
        case .unavailable(let reason):
            return L("Compute unavailable: \(reason)")
        case .stopped:
            return L("Compute: stopped")
        case .starting:
            return L("Compute: starting")
        case .running:
            return L("Compute: running")
        case .stopping:
            return L("Compute: stopping")
        case .error(let message):
            return L("Compute error: \(message)")
        }
    }
}

struct SidebarRow: Identifiable, Hashable {
    var item: SidebarItem
    var title: String
    var subtitle: String
    var systemImage: String
    var isEnabled: Bool
    var maturity: ModuleMaturity? = nil

    var id: String { item.id }
}
