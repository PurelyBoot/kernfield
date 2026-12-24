//
//  UndoHistory.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

/// The undoable inputs of a project: module settings, the parametric CAD
/// document, custom materials and assemblies. Results, solver cases, view
/// state and imported geometry files are deliberately not part of it, so
/// undo never starts a solve or rewrites a case.
struct WorkbenchInputSnapshot: Equatable {
    var cfd: CFDAnalysisSettings
    var fem: FEMAnalysisSettings
    var topology: TopologyOptimizationSettings
    var thermal: ThermalAnalysisSettings
    var rocket: RocketEngineSettings
    var rocketJet: RocketJetSimulationSettings
    var rocketCurves: RocketFlightCurvesSettings
    var formulaStudent: FormulaStudentSettings
    var gears: GearSizingSettings
    var suspension: SuspensionSettings
    var laminate: LaminateSettings
    var cad: CADPartDocument
    var materials: [EngineeringMaterial]
    var assemblies: [EngineeringAssembly]

    @MainActor init(model: WorkbenchModel) {
        cfd = model.cfdSettings
        fem = model.femSettings
        topology = model.topoSettings
        thermal = model.thermalSettings
        rocket = model.rocketSettings
        rocketJet = model.rocketJetSettings
        rocketCurves = model.rocketCurveSettings
        formulaStudent = model.formulaStudentSettings
        suspension = model.suspensionSettings
        laminate = model.laminateSettings
        gears = model.gearSizingSettings
        cad = model.cadDocument
        materials = model.project.customMaterials
        assemblies = model.project.assemblies
    }

    /// Writes the snapshot back, touching only values that differ so
    /// unrelated views are not invalidated.
    @MainActor func apply(to model: WorkbenchModel) {
        if model.cfdSettings != cfd { model.cfdSettings = cfd }
        if model.femSettings != fem { model.femSettings = fem }
        if model.topoSettings != topology { model.topoSettings = topology }
        if model.thermalSettings != thermal { model.thermalSettings = thermal }
        if model.rocketSettings != rocket { model.rocketSettings = rocket }
        if model.rocketJetSettings != rocketJet { model.rocketJetSettings = rocketJet }
        if model.rocketCurveSettings != rocketCurves { model.rocketCurveSettings = rocketCurves }
        if model.suspensionSettings != suspension { model.suspensionSettings = suspension }
        if model.laminateSettings != laminate { model.laminateSettings = laminate }
        if model.formulaStudentSettings != formulaStudent { model.formulaStudentSettings = formulaStudent }
        if model.gearSizingSettings != gears { model.gearSizingSettings = gears }
        if model.cadDocument != cad { model.cadDocument = cad }
        if model.project.customMaterials != materials || model.project.assemblies != assemblies {
            var next = model.project
            next.customMaterials = materials
            next.assemblies = assemblies
            next.modifiedAt = Date()
            model.project = next
            // The materials library saves on every edit; keep undo consistent with it.
            if model.projectBundleURL != nil { try? model.saveProject() }
        }
    }

    /// Readable name of the change from `self` to `other`, e.g. "Change inlet velocity".
    func changeTitle(to other: WorkbenchInputSnapshot) -> String {
        var parts: [(scope: String, keys: [String])] = []
        func compare<T: Encodable & Equatable>(_ scope: String, _ a: T, _ b: T) {
            if a != b { parts.append((scope, Self.changedKeys(a, b))) }
        }
        compare("cfd", cfd, other.cfd)
        compare("fem", fem, other.fem)
        compare("topology", topology, other.topology)
        compare("thermal", thermal, other.thermal)
        compare("rocket", rocket, other.rocket)
        compare("rocketJet", rocketJet, other.rocketJet)
        compare("rocketCurves", rocketCurves, other.rocketCurves)
        compare("formulaStudent", formulaStudent, other.formulaStudent)
        compare("gears", gears, other.gears)
        compare("suspension", suspension, other.suspension)
        compare("laminate", laminate, other.laminate)
        if cad != other.cad { parts.append(("cad", [])) }
        if materials != other.materials { parts.append(("materials", [])) }
        if assemblies != other.assemblies { parts.append(("assemblies", [])) }

        guard parts.count == 1, let part = parts.first else { return L("Change settings") }
        switch part.scope {
        case "cad": return L("Edit CAD model")
        case "materials": return L("Edit materials")
        case "assemblies": return L("Edit assemblies")
        default:
            // The active load case is saved along with every edit of its loads.
            let keys = part.keys.count > 1 ? part.keys.filter { $0 != "loadCases" } : part.keys
            if keys.count == 1, let field = UndoFieldNames.title(for: keys[0]) {
                return L("Change \(field)")
            }
            return L("Change \(UndoFieldNames.scopeTitle(part.scope)) settings")
        }
    }

    /// Top-level coding keys whose encoded values differ.
    static func changedKeys<T: Encodable>(_ a: T, _ b: T) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let da = try? encoder.encode(a), let db = try? encoder.encode(b),
              let ja = (try? JSONSerialization.jsonObject(with: da)) as? [String: Any],
              let jb = (try? JSONSerialization.jsonObject(with: db)) as? [String: Any] else { return [] }
        return Set(ja.keys).union(jb.keys).sorted().filter { key in
            (ja[key] as? NSObject) != (jb[key] as? NSObject)
        }
    }
}

/// Localized names of frequently edited inputs, by coding key.
enum UndoFieldNames {
    static func title(for key: String) -> String? {
        switch key {
        case "solver": return L("solver")
        case "inletVelocity": return L("inlet velocity")
        case "cellSizeMillimetres": return L("cell size")
        case "flowDirection": return L("flow direction")
        case "turbulenceModel": return L("turbulence model")
        case "fluid": return L("fluid")
        case "temperatureCelsius": return L("fluid temperature")
        case "characteristicLengthMetres": return L("characteristic length")
        case "groundMode": return L("ground")
        case "domainSizing": return L("domain size")
        case "endTimeOrIterations": return L("end time / iterations")
        case "writeInterval": return L("write interval")
        case "openings": return L("openings")
        case "bodyParts": return L("body parts")
        case "materialID": return L("material")
        case "elementSizeMillimetres": return L("element size")
        case "elementOrder": return L("element order")
        case "analysisKind": return L("analysis type")
        case "surfaceLoads": return L("loads")
        case "surfaceSupports": return L("supports")
        case "loadCases": return L("load cases")
        case "ambientCelsius": return L("ambient temperature")
        case "bodies": return L("bodies")
        case "couplings": return L("couplings")
        case "cycle": return L("cycle")
        case "propellant": return L("propellant")
        case "chamberPressureBar": return L("chamber pressure")
        case "expansionRatio": return L("expansion ratio")
        case "mixtureRatio": return L("mixture ratio")
        case "targetThrustNewtons": return L("target thrust")
        case "throatDiameterMillimetres": return L("throat diameter")
        case "massKg": return L("mass")
        case "gearRatio": return L("gear ratio")
        case "targetRatio": return L("target ratio")
        case "normalModuleMM": return L("gear module")
        case "faceWidthMM": return L("face width")
        case "pressureAngleDegrees": return L("pressure angle")
        case "helixAngleDegrees": return L("helix angle")
        case "safetyFactor": return L("safety factor")
        default: return nil
        }
    }

    static func scopeTitle(_ scope: String) -> String {
        switch scope {
        case "cfd": return "CFD"
        case "fem": return "FEM"
        case "topology": return L("Topo-Opt")
        case "thermal": return L("thermal")
        case "rocket": return L("rocket")
        case "rocketJet": return L("jet simulation")
        case "rocketCurves": return L("thrust curve")
        case "formulaStudent": return "Formula Student"
        case "gears": return L("gear")
        case "suspension": return L("suspension")
        case "laminate": return L("laminate")
        default: return scope
        }
    }
}

/// App-wide undo for module inputs.
///
/// The history observes the model instead of hooking every setter: each
/// change restarts a short debounce, and when the inputs have been quiet for
/// `debounce` the difference becomes one step ("Change inlet velocity").
/// Typing a number, dragging a slider or a burst of derived updates is
/// therefore one step. Steps are mirrored into the window's `UndoManager`, so
/// Edit → Undo/Redo, ⌘Z and ⇧⌘Z show their titles.
///
/// The history is cleared when the project or the active geometry changes:
/// those swap all settings at once, and undoing across them would mix inputs
/// of different documents. The CAD sketch editor keeps its own finer undo
/// while a sketch is open; finished sketch edits arrive here as
/// "Edit CAD model" steps.
@MainActor @Observable
final class UndoHistory {
    struct Step: Equatable {
        let title: String
        let before: WorkbenchInputSnapshot
        let after: WorkbenchInputSnapshot
    }

    /// Changes after an undo/redo within this window are reactions of views
    /// (e.g. a fluid picker re-deriving density); they are reverted instead
    /// of becoming a new step.
    nonisolated static let settleInterval: Duration = .milliseconds(250)
    static let maximumSteps = 200

    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }
    var undoTitle: String? { undoSteps.last?.title }
    var redoTitle: String? { redoSteps.last?.title }

    @ObservationIgnored private weak var model: WorkbenchModel?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var committed: WorkbenchInputSnapshot
    @ObservationIgnored private var boundary: Boundary
    @ObservationIgnored private var commitTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var settlingTarget: WorkbenchInputSnapshot?
    @ObservationIgnored private weak var undoManager: UndoManager?

    /// Identity of the document the inputs belong to.
    private struct Boundary: Equatable {
        var bundlePath: String?
        var projectID: UUID
        var geometryPath: String
        var activeGeometryID: UUID?
        var geometryIDs: [UUID]

        @MainActor init(model: WorkbenchModel) {
            bundlePath = model.projectBundleURL?.standardizedFileURL.path
            projectID = model.project.id
            geometryPath = model.importedGeometryPath
            activeGeometryID = model.project.activeGeometryID
            geometryIDs = model.project.geometryReferences.map(\.id)
        }
    }

    init(model: WorkbenchModel, debounce: Duration = .milliseconds(700), settle: Duration = UndoHistory.settleInterval) {
        self.model = model
        self.debounce = debounce
        self.settle = settle
        committed = WorkbenchInputSnapshot(model: model)
        boundary = Boundary(model: model)
        observe()
    }

    /// Mirrors steps into the window's undo manager (Edit menu, ⌘Z / ⇧⌘Z).
    func attach(_ manager: UndoManager?) {
        guard manager !== undoManager else { return }
        undoManager?.removeAllActions(withTarget: self)
        undoManager = manager
        // Steps recorded before the window existed stay reachable.
        for step in undoSteps { register(step, redo: false) }
    }

    func clear() {
        commitTask?.cancel()
        commitTask = nil
        settleTask?.cancel()
        settleTask = nil
        settlingTarget = nil
        undoSteps = []
        redoSteps = []
        undoManager?.removeAllActions(withTarget: self)
        if let model {
            committed = WorkbenchInputSnapshot(model: model)
            boundary = Boundary(model: model)
        }
    }

    /// Turns a pending (debouncing) change into a step now.
    func commitPendingChange() {
        commitTask?.cancel()
        commitTask = nil
        guard let model, settlingTarget == nil else { return }
        let current = WorkbenchInputSnapshot(model: model)
        guard current != committed else { return }
        let step = Step(title: committed.changeTitle(to: current), before: committed, after: current)
        committed = current
        undoSteps.append(step)
        if undoSteps.count > Self.maximumSteps { undoSteps.removeFirst(undoSteps.count - Self.maximumSteps) }
        redoSteps = []
        register(step, redo: false)
    }

    /// Undoes the latest step. A change still debouncing becomes its own step
    /// first, except when the undo manager calls (it must not gain entries
    /// while undoing); then restoring the older state also discards it.
    @discardableResult
    func undo(committingPendingChange: Bool = true) -> Step? {
        if committingPendingChange { commitPendingChange() }
        guard let step = undoSteps.popLast() else { return nil }
        redoSteps.append(step)
        restore(step.before)
        return step
    }

    @discardableResult
    func redo() -> Step? {
        guard let step = redoSteps.popLast() else { return nil }
        undoSteps.append(step)
        restore(step.after)
        return step
    }

    // MARK: - Observation

    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = WorkbenchInputSnapshot(model: model)
            _ = Boundary(model: model)
        } onChange: { [weak self] in
            // onChange fires before the new value is stored; read it on the next turn.
            Task { @MainActor [weak self] in
                self?.inputsDidChange()
                self?.observe()
            }
        }
    }

    private func inputsDidChange() {
        guard let model else { return }
        let currentBoundary = Boundary(model: model)
        if currentBoundary != boundary {
            clear()
            return
        }
        guard settlingTarget == nil else { return }
        guard WorkbenchInputSnapshot(model: model) != committed else {
            commitTask?.cancel()
            commitTask = nil
            return
        }
        commitTask?.cancel()
        let delay = debounce
        commitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commitPendingChange()
        }
    }

    private func restore(_ snapshot: WorkbenchInputSnapshot) {
        guard let model else { return }
        commitTask?.cancel()
        commitTask = nil
        settlingTarget = snapshot
        snapshot.apply(to: model)
        committed = snapshot
        settleTask?.cancel()
        let delay = settle
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let model = self.model, let target = self.settlingTarget else { return }
            // Revert view reactions (onChange handlers) to the restored values.
            if WorkbenchInputSnapshot(model: model) != target { target.apply(to: model) }
            self.committed = WorkbenchInputSnapshot(model: model)
            self.settlingTarget = nil
            self.settleTask = nil
        }
    }

    private func register(_ step: Step, redo: Bool) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { history in
            if redo {
                guard let done = history.redo() else { return }
                history.register(done, redo: false)
            } else {
                guard let undone = history.undo(committingPendingChange: false) else { return }
                history.register(undone, redo: true)
            }
        }
        undoManager.setActionName(step.title)
    }
}
