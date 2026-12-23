//
//  FEMCaseWorkflow.swift
//  Kernfield - Open Engineering Workbench
//
//  FEM case workflow on the shared CaseWorkflow layout:
//  Geometry → Loads & supports → Analysis & material → Mesh → Solve → Results.
//  The first three steps refine the model-wide `FEMWorkbenchStep.setup`, so
//  tutorials, the command palette and saved projects keep working unchanged.
//

import Foundation

enum FEMCaseStep: Int, CaseIterable, CaseWorkflowStep {
    case geometry = 0
    case loads = 1
    case analysis = 2
    case mesh = 3
    case solve = 4
    case results = 5

    var id: Int { rawValue }
    var stepIndex: Int { rawValue }

    var stepTitle: String {
        switch self {
        case .geometry: return L("Geometry")
        case .loads: return L("Loads & supports")
        case .analysis: return L("Analysis & material")
        case .mesh: return L("Mesh")
        case .solve: return L("Solve")
        case .results: return L("Results")
        }
    }

    var stepSystemImage: String {
        switch self {
        case .geometry: return "cube"
        case .loads: return "arrow.down.to.line.compact"
        case .analysis: return "slider.horizontal.3"
        case .mesh: return "square.grid.3x3"
        case .solve: return "play.circle"
        case .results: return "chart.bar.xaxis"
        }
    }

    /// Model-wide step this case step belongs to.
    var workbenchStep: FEMWorkbenchStep {
        switch self {
        case .geometry, .loads, .analysis: return .setup
        case .mesh: return .mesh
        case .solve: return .solve
        case .results: return .results
        }
    }

    var isSetupStep: Bool { workbenchStep == .setup }

    /// Case step for a model-wide step; `.setup` resolves to the remembered setup sub-step.
    static func resolve(_ step: FEMWorkbenchStep, setupSubstep: Int) -> FEMCaseStep {
        switch step {
        case .setup:
            let sub = FEMCaseStep(rawValue: setupSubstep) ?? .geometry
            return sub.isSetupStep ? sub : .geometry
        case .mesh: return .mesh
        case .solve: return .solve
        case .results: return .results
        }
    }
}

/// Inputs the per-step checks are derived from; pure so it can be unit-tested.
struct FEMCaseWorkflowContext: Equatable {
    var readiness: [FEMValidationCheck]
    var analysisKind: FEMAnalysisKind
    var elementSizeMillimetres: Double
    var meshQuality: FEMMeshQualityReport.Level?
    var hasCase: Bool
    var hasResults: Bool
    var isSolving: Bool
    var solveFailed: Bool
    var meshFailed = false

    private func readinessCheck(_ id: String) -> CaseStepCheck? {
        readiness.first(where: { $0.id == id }).map { check in
            CaseStepCheck(id: check.id, title: check.title, detail: check.detail, state: check.state.caseState,
                          focus: Self.inputAnchor(forReadinessID: check.id))
        }
    }

    /// Input on the FEM pages that fixes a readiness item (see `caseInputAnchor`).
    static func inputAnchor(forReadinessID id: String) -> String {
        switch id {
        case "supports", "loads": return "loadsAndSupports"
        case "case": return "mesh"
        default: return id
        }
    }

    func checks(for step: FEMCaseStep) -> [CaseStepCheck] {
        switch step {
        case .geometry:
            return [readinessCheck("geometry")].compactMap { $0 }
        case .loads:
            return [readinessCheck("supports"), readinessCheck("loads")].compactMap { $0 }
        case .analysis:
            var items = [readinessCheck("material")].compactMap { $0 }
            if analysisKind == .dynamicTransient {
                items.append(CaseStepCheck(id: "analysis", title: L("Analysis type"),
                                           detail: L("Transient dynamics is not wired yet; choose static or modal to solve."),
                                           state: .fail))
            }
            return items
        case .mesh:
            var items: [CaseStepCheck] = []
            if !(elementSizeMillimetres > 0) {
                items.append(CaseStepCheck(id: "elementSize", title: L("Element size"),
                                           detail: L("The element size must be greater than 0 mm."), state: .fail,
                                           focus: "mesh"))
            }
            if let meshQuality {
                let state: CaseStepCheck.State = meshQuality == .pass ? .pass : meshQuality == .warning ? .warning : .fail
                items.append(CaseStepCheck(id: "meshQuality", title: L("Volume mesh"),
                                           detail: state == .pass ? L("Mesh quality is fine.") : L("Review the mesh-quality report below."),
                                           state: state))
            }
            if let caseCheck = readinessCheck("case") { items.append(caseCheck) }
            return items
        case .solve:
            if isSolving {
                return [CaseStepCheck(id: "solve", title: L("Solver"), detail: L("CalculiX is running."), state: .warning)]
            }
            if solveFailed {
                return [CaseStepCheck(id: "solve", title: L("Solver"), detail: L("The last solve did not produce a readable result."), state: .fail)]
            }
            return hasResults
                ? [CaseStepCheck(id: "solve", title: L("Solver"), detail: L("A result is available."), state: .pass)]
                : []
        case .results:
            return hasResults
                ? [CaseStepCheck(id: "results", title: L("Results"), detail: L("job.frd was read successfully."), state: .pass)]
                : []
        }
    }

    func status(for step: FEMCaseStep) -> CaseStepStatus {
        switch step {
        case .mesh:
            // Missing case is the expected state before meshing, not a hard error of the step.
            let checks = checks(for: step)
            if !hasCase, !meshFailed, !checks.contains(where: { $0.state == .fail && $0.id != "case" }) { return .pending }
            return CaseStepCheck.status(of: checks)
        default:
            return CaseStepCheck.status(of: checks(for: step))
        }
    }

    func footer(for step: FEMCaseStep) -> CaseStepFooterState {
        let blocking = checks(for: step).first(where: { $0.state == .fail })
        switch step {
        case .geometry, .loads, .analysis:
            return CaseStepFooterState(canContinue: blocking == nil, hint: blocking.map { $0.detail })
        case .mesh:
            return CaseStepFooterState(canContinue: hasCase, hint: hasCase ? nil : L("Create the case and mesh first."))
        case .solve:
            return CaseStepFooterState(canContinue: hasCase, hint: hasResults || isSolving ? nil : L("Start the solver to get results."))
        case .results:
            return CaseStepFooterState()
        }
    }
}

extension FEMValidationCheck.State {
    var caseState: CaseStepCheck.State {
        switch self {
        case .pass: return .pass
        case .warning: return .warning
        case .fail: return .fail
        }
    }
}

extension WorkbenchModel {
    var femCaseWorkflowContext: FEMCaseWorkflowContext {
        FEMCaseWorkflowContext(
            readiness: femReadinessChecks,
            analysisKind: femSettings.analysisKind,
            elementSizeMillimetres: femSettings.elementSizeMillimetres,
            meshQuality: femMeshQualityReport?.level,
            hasCase: femCaseIsMeshed || femResultsSummary?.frdPresent == true || femModalResults != nil,
            hasResults: femResultsSummary?.frdPresent == true || femModalResults != nil,
            isSolving: isFEMSimulationRunning,
            solveFailed: femResultsSummary.map { $0.logPresent && !$0.frdPresent } ?? false,
            meshFailed: femMeshFailure != nil
        )
    }
}

// MARK: - Simple mode choices

/// The few materials offered as large buttons in basic mode. Each maps to a
/// catalog entry; any other stored material is kept untouched.
enum FEMSimpleMaterialChoice: String, CaseIterable, Identifiable {
    case aluminium, steel, plastic, printed

    var id: String { rawValue }

    var catalogID: String {
        switch self {
        case .aluminium: return "metal.aluminium.6061-t6"
        case .steel: return "metal.steel.s235"
        case .plastic: return "plastic.abs"
        case .printed: return "fff.pla"
        }
    }

    var title: String {
        switch self {
        case .aluminium: return L("Aluminium")
        case .steel: return L("Steel")
        case .plastic: return L("Plastic")
        case .printed: return L("3D print (PLA)")
        }
    }

    var detail: String {
        switch self {
        case .aluminium: return L("Light and stiff – brackets, frames, machined parts.")
        case .steel: return L("Heavy and very strong – structural steel S235.")
        case .plastic: return L("Moulded plastic parts (ABS).")
        case .printed: return L("FFF-printed parts in PLA.")
        }
    }

    var systemImage: String {
        switch self {
        case .aluminium: return "cube"
        case .steel: return "cube.fill"
        case .plastic: return "drop"
        case .printed: return "printer"
        }
    }

    static func matching(catalogID: String?) -> FEMSimpleMaterialChoice? {
        allCases.first { $0.catalogID == catalogID }
    }
}

/// Coarse / medium / fine mesh. The size follows the thinnest overall
/// dimension of the part (a Ø20 mm shaft gets 8, 16 or 40 elements across its
/// diameter, whatever its length) and is bounded by an element budget so flat
/// plates and large assemblies stay solvable. Writes the regular
/// `elementSizeMillimetres`, so advanced mode shows the exact value.
enum FEMMeshFineness: String, CaseIterable, Identifiable {
    case coarse, medium, fine

    var id: String { rawValue }

    /// Elements across the thinnest overall dimension of the part.
    var divisionsAcrossThinnest: Double {
        switch self {
        case .coarse: return 8
        case .medium: return 16
        case .fine: return 40
        }
    }

    /// Upper bound on the estimated number of solid voxel elements.
    var elementBudget: Double {
        switch self {
        case .coarse: return 40_000
        case .medium: return 150_000
        case .fine: return 500_000
        }
    }

    /// Element size used when no geometry size is known.
    var fallbackMillimetres: Double {
        switch self {
        case .coarse: return 4
        case .medium: return 2
        case .fine: return 1
        }
    }

    var title: String {
        switch self {
        case .coarse: return L("Coarse")
        case .medium: return L("Medium")
        case .fine: return L("Fine")
        }
    }

    var detail: String {
        switch self {
        case .coarse: return L("Quick first look in seconds to minutes.")
        case .medium: return L("Good balance of accuracy and run time.")
        case .fine: return L("Most accurate, needs noticeably longer.")
        }
    }

    var systemImage: String {
        switch self {
        case .coarse: return "square.grid.2x2"
        case .medium: return "square.grid.3x3"
        case .fine: return "square.grid.4x3.fill"
        }
    }

    /// Element size [mm] for a part: `divisionsAcrossThinnest` across its
    /// thinnest dimension, coarsened only when that would exceed the budget.
    func elementSizeMillimetres(for box: STLBoundingBox?) -> Double {
        guard let box else { return fallbackMillimetres }
        let extents = [box.length, box.width, box.height].filter { $0 > 0 }
        guard let thinnest = extents.min() else { return fallbackMillimetres }
        let filledVolume = extents.reduce(1, *) * FEMElementEstimate.organicFillFraction
        let budgetSize = extents.count == 3 ? cbrt(filledVolume / elementBudget) : 0
        let size = max(thinnest / divisionsAcrossThinnest, budgetSize)
        // Steps of 0.01 mm below 1 mm, 0.05 mm below 10 mm, 0.5 mm above.
        let perMillimetre = size < 1 ? 100.0 : (size < 10 ? 20.0 : 2.0)
        let rounded = (size * perMillimetre).rounded() / perMillimetre
        return max(STLMeshPrep.minCellMillimetres, rounded)
    }

    /// Preset matching a stored element size (±1 %), or `nil` for a custom value.
    static func matching(elementSizeMillimetres size: Double, box: STLBoundingBox?) -> FEMMeshFineness? {
        allCases.first { fineness in
            let preset = fineness.elementSizeMillimetres(for: box)
            return abs(preset - size) <= max(0.01, preset * 0.01)
        }
    }
}

extension FEMAnalysisKind {
    var simpleDetail: String {
        switch self {
        case .staticLinear: return L("Does my part hold? Stresses, deformation and safety under load.")
        case .modal: return L("At which frequencies does it vibrate? Loads are not needed.")
        case .buckling: return L("Does a slender or thin part buckle before it yields?")
        case .dynamicTransient: return L("Time-dependent loads such as impacts.")
        }
    }

    var simpleSystemImage: String {
        switch self {
        case .staticLinear: return "scalemass"
        case .modal: return "waveform.path"
        case .buckling: return "arrow.down.and.line.horizontal.and.arrow.up"
        case .dynamicTransient: return "timer"
        }
    }

    static var simpleChoices: [CaseChoiceOption<FEMAnalysisKind>] {
        allCases.map { kind in
            CaseChoiceOption(value: kind, title: kind.title, detail: kind.simpleDetail, systemImage: kind.simpleSystemImage,
                             isAvailable: kind.isImplemented,
                             badge: kind == .staticLinear ? L("Recommended") : (kind.isImplemented ? nil : L("In preparation")))
        }
    }
}

/// Self-weight on or off, as offered in basic mode.
enum FEMGravityChoice: String, CaseIterable, Identifiable {
    case withSelfWeight, withoutSelfWeight

    var id: String { rawValue }
    static let standardGravity = 9.81

    var gravityMagnitude: Double { self == .withSelfWeight ? Self.standardGravity : 0 }

    static func matching(gravityMagnitude: Double) -> FEMGravityChoice {
        gravityMagnitude > 0 ? .withSelfWeight : .withoutSelfWeight
    }

    /// Switching on keeps a custom stored g (e.g. 3·g); only 0 is replaced by 9.81.
    func apply(to current: Double) -> Double {
        switch self {
        case .withSelfWeight: return current > 0 ? current : Self.standardGravity
        case .withoutSelfWeight: return 0
        }
    }

    var title: String {
        self == .withSelfWeight ? L("Include self-weight") : L("Ignore self-weight")
    }

    var detail: String {
        self == .withSelfWeight
            ? L("The part's own weight acts downwards (−Z).")
            : L("Only the loads you place below act on the part.")
    }

    var systemImage: String { self == .withSelfWeight ? "arrow.down.circle" : "circle.slash" }
}
