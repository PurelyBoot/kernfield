//
//  CommandPaletteRegistry.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import Observation

/// One entry of the ⌘K command palette.
struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    /// Display form of the menu shortcut, e.g. "⇧⌘M"; nil without one.
    var shortcut: String? = nil
    var isEnabled: Bool = true
    let perform: @MainActor () -> Void
}

/// Presentation state of the palette, owned by the model so the menu command,
/// the toolbar button and the overlay share it.
@MainActor @Observable
final class CommandPaletteState {
    var isPresented = false
    var query = ""
    var selectedIndex = 0

    func present() {
        query = ""
        selectedIndex = 0
        isPresented = true
    }

    func toggle() {
        if isPresented { isPresented = false } else { present() }
    }
}

/// Settings sections the palette can scroll to.
enum SettingsSectionID: String {
    case companion = "settings.companion"
    case modules = "settings.modules"
    case validation = "settings.validation"
}

/// Hands a requested section to the Settings window, which scrolls to it.
@MainActor @Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var requestedSection: SettingsSectionID?
}

/// Views' environment actions the registry cannot reach through the model.
struct PaletteContext {
    var openSettings: @MainActor () -> Void = {}
    var undoManager: UndoManager?
}

/// Recently run palette commands, most recent first.
struct PaletteRecents {
    static let key = "Kernfield.commandPalette.recent"
    static let limit = 8
    var defaults: UserDefaults = .standard

    var ids: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func record(_ id: String) {
        var list = ids.filter { $0 != id }
        list.insert(id, at: 0)
        defaults.set(Array(list.prefix(Self.limit)), forKey: Self.key)
    }
}

/// Fuzzy matching: every query character must appear in order. Prefixes,
/// word starts and consecutive runs score higher, so "cfd me" finds
/// "CFD → Mesh" before "CFD → Export".
enum PaletteFuzzyMatcher {
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Score of one query token in `text`; nil when it does not match.
    static func score(_ token: String, in text: String) -> Int? {
        let needle = Array(normalized(token)), hay = Array(normalized(text))
        guard !needle.isEmpty else { return 0 }
        guard needle.count <= hay.count else { return nil }
        if hay.starts(with: needle) { return 1000 + needle.count * 10 - hay.count }
        if let range = normalized(text).range(of: String(needle)) {
            let offset = normalized(text).distance(from: normalized(text).startIndex, to: range.lowerBound)
            let wordStart = offset == 0 || !hay[offset - 1].isLetter && !hay[offset - 1].isNumber
            return (wordStart ? 800 : 500) + needle.count * 10 - offset
        }
        var score = 0, position = 0, previous = -2
        for character in needle {
            guard let index = hay[position...].firstIndex(of: character) else { return nil }
            let wordStart = index == 0 || !hay[index - 1].isLetter && !hay[index - 1].isNumber
            score += 10 + (wordStart ? 25 : 0) + (index == previous + 1 ? 15 : 0) - min(index - position, 10)
            previous = index
            position = index + 1
        }
        return score
    }

    /// Score of a whole query (whitespace-separated tokens) against a command;
    /// every token must match the title or the subtitle.
    static func score(_ query: String, title: String, subtitle: String) -> Int? {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return 0 }
        var total = 0
        for token in tokens {
            let inTitle = score(token, in: title)
            let inSubtitle = score(token, in: subtitle).map { $0 / 2 }
            guard let best = [inTitle, inSubtitle].compactMap({ $0 }).max() else { return nil }
            total += best
        }
        return total
    }

    /// Matching commands, best first. Without a query, recently used commands
    /// lead in recency order and the rest keep registry order. With a query,
    /// recency is a small bonus, and disabled commands sink below enabled ones.
    static func rank(_ commands: [PaletteCommand], query: String, recents: [String]) -> [PaletteCommand] {
        let recentRank = Dictionary(recents.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scored: [(command: PaletteCommand, score: Int, order: Int)] = commands.enumerated().compactMap { order, command in
            guard let base = score(trimmed, title: command.title, subtitle: command.subtitle) else { return nil }
            let recency = recentRank[command.id].map { (recents.count - $0) * (trimmed.isEmpty ? 10_000 : 20) } ?? 0
            return (command, base + recency, order)
        }
        return scored.sorted { a, b in
            if a.command.isEnabled != b.command.isEnabled, !trimmed.isEmpty { return a.command.isEnabled }
            if a.score != b.score { return a.score > b.score }
            return a.order < b.order
        }.map(\.command)
    }
}

/// Builds the palette's commands from the current model state.
@MainActor
enum CommandPaletteRegistry {
    static func commands(for model: WorkbenchModel, context: PaletteContext = PaletteContext()) -> [PaletteCommand] {
        var list: [PaletteCommand] = []
        list += editCommands(context)
        list += navigationCommands(model)
        list += stepCommands(model)
        list += projectCommands(model)
        list += computeCommands(model)
        list += exportCommands(model)
        list += settingsCommands(context)
        list += tutorialCommands(model)
        list += validationCommands(model)
        return list
    }

    private static func editCommands(_ context: PaletteContext) -> [PaletteCommand] {
        guard let undoManager = context.undoManager else { return [] }
        return [
            PaletteCommand(
                id: "edit.undo", title: undoManager.canUndo ? undoManager.undoMenuItemTitle : L("Undo"),
                subtitle: L("Edit"), systemImage: "arrow.uturn.backward", shortcut: "⌘Z",
                isEnabled: undoManager.canUndo, perform: { undoManager.undo() }
            ),
            PaletteCommand(
                id: "edit.redo", title: undoManager.canRedo ? undoManager.redoMenuItemTitle : L("Redo"),
                subtitle: L("Edit"), systemImage: "arrow.uturn.forward", shortcut: "⇧⌘Z",
                isEnabled: undoManager.canRedo, perform: { undoManager.redo() }
            ),
        ]
    }

    private static func navigationCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        model.sidebarRows.map { row in
            let isUser: Bool = { if case .module(let id) = row.item { return id.hasPrefix("user.") } else { return false } }()
            return PaletteCommand(
                id: "open.\(row.item.id)", title: row.title,
                subtitle: isUser ? L("User module") : L("Open"),
                systemImage: row.systemImage, isEnabled: row.isEnabled,
                perform: { [weak model] in model?.selection = row.item }
            )
        }
    }

    private static func stepCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        func steps<Step>(_ moduleID: String, _ all: [Step], title: (Step) -> String, key: (Step) -> Int,
                         select: @escaping @MainActor (WorkbenchModel, Step) -> Void) -> [PaletteCommand] {
            guard let module = model.moduleRegistry.module(id: moduleID) else { return [] }
            return all.map { step in
                PaletteCommand(
                    id: "step.\(moduleID).\(key(step))", title: "\(module.title) → \(title(step))",
                    subtitle: L("Workflow step"), systemImage: "arrow.right.circle", isEnabled: module.isAvailable,
                    perform: { [weak model] in
                        guard let model else { return }
                        model.selection = .module(moduleID)
                        select(model, step)
                    }
                )
            }
        }
        return steps("cfd.openfoam", CFDWorkbenchStep.allCases, title: \.title, key: \.rawValue) { $0.cfdStep = $1 }
            + steps("fem.calculix", FEMWorkbenchStep.allCases, title: \.title, key: \.rawValue) { $0.femStep = $1 }
            + steps("thermal.lumped", ThermalWorkbenchStep.allCases, title: \.title, key: \.rawValue) { $0.thermalStep = $1 }
            + steps("optimization", TopologyOptimizationWorkbenchStep.allCases, title: \.title, key: \.rawValue) { $0.topoStep = $1 }
            + steps("propulsion.liquidRocket", PropulsionWorkbenchStep.allCases, title: \.title, key: \.rawValue) { $0.rocketStep = $1 }
    }

    private static func projectCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        let hasBundle = model.projectBundleURL != nil
        var list = [
            PaletteCommand(id: "project.new", title: L("New Project…"), subtitle: L("Project"), systemImage: "doc.badge.plus", shortcut: "⌘N",
                           perform: { [weak model] in model?.isPresentingNewProjectSheet = true }),
            PaletteCommand(id: "project.open", title: L("Open Project…"), subtitle: L("Project"), systemImage: "folder", shortcut: "⌘O",
                           perform: { [weak model] in model?.presentOpenProjectPanel() }),
            PaletteCommand(id: "project.save", title: L("Save Project"), subtitle: L("Project"), systemImage: "square.and.arrow.down", shortcut: "⌘S",
                           isEnabled: hasBundle, perform: { [weak model] in
                               guard let model else { return }
                               do { try model.saveProject() } catch { model.statusMessage = error.localizedDescription }
                           }),
            PaletteCommand(id: "project.reveal", title: L("Show Project in Finder"), subtitle: L("Project"), systemImage: "folder.badge.gearshape", shortcut: "⌥⌘R",
                           isEnabled: hasBundle, perform: { [weak model] in model?.revealProjectInFinder() }),
            PaletteCommand(id: "geometry.import", title: L("Import Geometry…"), subtitle: L("Geometry"), systemImage: "square.and.arrow.down.on.square", shortcut: "⇧⌘I",
                           isEnabled: hasBundle && !model.isComputeBusy, perform: { [weak model] in model?.importGeometry() }),
        ]
        for entry in model.recentProjects.prefix(5) where entry.bundleURL != model.projectBundleURL {
            list.append(PaletteCommand(
                id: "project.recent.\(entry.bundlePath)", title: L("Open \(entry.name)"), subtitle: L("Recent project"),
                systemImage: "clock.arrow.circlepath", isEnabled: entry.exists,
                perform: { [weak model] in model?.openRecentProject(entry) }
            ))
        }
        return list
    }

    private static func computeCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        let status = model.computeBackend.status
        let busy = model.isComputeBusy
        return [
            PaletteCommand(id: "compute.run", title: L("Run / Refresh"), subtitle: L("Compute"), systemImage: "play.fill", shortcut: "⌘R",
                           isEnabled: !busy && !model.isFEMSimulationRunning && !model.isSimulationRunning,
                           perform: { [weak model] in Task { await model?.performPrimaryRunOrRefresh() } }),
            PaletteCommand(id: "cfd.solver.start", title: L("Start CFD solver"), subtitle: "CFD", systemImage: "play.circle",
                           isEnabled: !model.openFOAMCasePath.isEmpty && !model.isSimulationRunning && !busy,
                           perform: { [weak model] in Task { await model?.runOpenFOAMSolver() } }),
            PaletteCommand(id: "cfd.solver.stop", title: L("Stop CFD solver"), subtitle: "CFD", systemImage: "stop.circle",
                           isEnabled: model.isSimulationRunning,
                           perform: { [weak model] in Task { await model?.cancelOpenFOAMSolver() } }),
            PaletteCommand(id: "cfd.refinement.analyze", title: L("Analyze CFD mesh refinement"), subtitle: "CFD", systemImage: "square.grid.3x3.topleft.filled",
                           isEnabled: !model.openFOAMCasePath.isEmpty && !model.isSimulationRunning && !busy,
                           perform: { [weak model] in Task { await model?.analyzeCFDRefinement() } }),
            PaletteCommand(id: "cfd.refinement.refine", title: L("Refine CFD mesh"), subtitle: "CFD", systemImage: "square.grid.4x3.fill",
                           isEnabled: model.cfdRefinementPlan != nil && !model.isSimulationRunning && !busy,
                           perform: { [weak model] in Task { await model?.refineCFDMesh() } }),
            PaletteCommand(id: "optimization.start", title: L("Start optimization"), subtitle: L("Optimization"), systemImage: "play.circle",
                           isEnabled: !model.isOptimizationRunning && !busy && !model.isSimulationRunning && !model.isFEMSimulationRunning
                               && model.optimizationStudy?.designs.contains(where: { $0.status == .queued }) == true,
                           perform: { [weak model] in model?.startOptimization() }),
            PaletteCommand(id: "optimization.stop", title: L("Stop optimization"), subtitle: L("Optimization"), systemImage: "stop.circle",
                           isEnabled: model.isOptimizationRunning,
                           perform: { [weak model] in Task { await model?.cancelOptimization() } }),
            PaletteCommand(id: "fem.solver.start", title: L("Start FEM solver"), subtitle: "FEM", systemImage: "play.circle",
                           isEnabled: !model.calculiXCasePath.isEmpty && !model.isFEMSimulationRunning && !busy,
                           perform: { [weak model] in Task { await model?.runCalculiXSolver() } }),
            PaletteCommand(id: "fem.solver.stop", title: L("Stop FEM solver"), subtitle: "FEM", systemImage: "stop.circle",
                           isEnabled: model.isFEMSimulationRunning,
                           perform: { [weak model] in Task { await model?.cancelCalculiXSolver() } }),
            PaletteCommand(id: "compute.start", title: L("Start Compute Environment"), subtitle: L("Compute"), systemImage: "bolt.horizontal.circle", shortcut: "⇧⌘M",
                           isEnabled: !busy && status != .running && status != .starting,
                           perform: { [weak model] in Task { await model?.startCompute() } }),
            PaletteCommand(id: "compute.stop", title: L("Stop Compute Environment"), subtitle: L("Compute"), systemImage: "stop.circle",
                           isEnabled: !busy && status == .running,
                           perform: { [weak model] in Task { await model?.stopCompute() } }),
            PaletteCommand(id: "compute.refresh", title: L("Refresh Compute Status"), subtitle: L("Compute"), systemImage: "arrow.clockwise", shortcut: "⇧⌘R",
                           isEnabled: !busy, perform: { [weak model] in Task { await model?.refreshCompute() } }),
        ]
    }

    private static func exportCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        let export = L("Export")
        let report = CompanionController.shared
        return [
            // The PDF report with its options sheet, as File → Export Report… (⌥⌘E).
            PaletteCommand(id: "export.report", title: L("Create Project Report"), subtitle: export, systemImage: "doc.richtext",
                           shortcut: "⌥⌘E",
                           isEnabled: model.projectBundleURL != nil && !ProjectReportPresenter.shared.isExporting,
                           perform: { ProjectReportPresenter.shared.isPresentingOptions = true }),
            PaletteCommand(id: "export.report.html", title: L("Create quick HTML summary"), subtitle: export, systemImage: "doc.text",
                           isEnabled: model.projectBundleURL != nil && !report.isCreatingReport,
                           perform: {
                               Task {
                                   if let url = await report.createReport() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                               }
                           }),
            PaletteCommand(id: "export.cfd.forces", title: L("Export CFD forces (CSV)"), subtitle: export, systemImage: "tablecells",
                           isEnabled: model.forceCoefficients != nil, perform: { [weak model] in model?.exportForceCSV() }),
            PaletteCommand(id: "export.fem.hotspots", title: L("Export FEM hotspots (CSV)"), subtitle: export, systemImage: "tablecells",
                           isEnabled: model.femNodalResults != nil, perform: { [weak model] in model?.exportFEMHotspotsCSV() }),
            PaletteCommand(id: "export.thermal", title: L("Export thermal results (CSV)"), subtitle: export, systemImage: "tablecells",
                           isEnabled: model.thermalResult != nil, perform: { [weak model] in model?.exportThermalResultCSV() }),
            PaletteCommand(id: "export.rocket", title: L("Export rocket results (CSV)"), subtitle: export, systemImage: "tablecells",
                           isEnabled: model.rocketPerformance != nil, perform: { [weak model] in model?.exportRocketResultsCSV() }),
            PaletteCommand(id: "export.topology", title: L("Export Topo-Opt report (CSV)"), subtitle: export, systemImage: "tablecells",
                           isEnabled: model.topoOptimizationResult != nil && model.topoSolvedSettings != nil,
                           perform: { [weak model] in model?.exportTopologyReportCSV() }),
        ]
    }

    private static func settingsCommands(_ context: PaletteContext) -> [PaletteCommand] {
        let settings = L("Settings")
        func section(_ id: SettingsSectionID, _ title: String, _ image: String) -> PaletteCommand {
            PaletteCommand(id: "settings.section.\(id.rawValue)", title: title, subtitle: settings, systemImage: image) {
                SettingsNavigation.shared.requestedSection = id
                context.openSettings()
            }
        }
        return [
            PaletteCommand(id: "settings.open", title: L("Settings…"), subtitle: settings, systemImage: "gearshape", shortcut: "⌘,",
                           perform: { context.openSettings() }),
            section(.validation, L("Settings → Validation"), "checkmark.seal"),
            section(.modules, L("Settings → Modules"), "puzzlepiece.extension"),
            section(.companion, L("Settings → Phone companion"), "iphone"),
        ]
    }

    private static func tutorialCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        [PaletteCommand(id: "help.introduction", title: L("Introduction & Tutorials"), subtitle: L("Help"), systemImage: "graduationcap", shortcut: "⌘?",
                        perform: { [weak model] in model?.isPresentingWelcome = true })]
            + TutorialCatalog.all.map { tutorial in
                PaletteCommand(id: "tutorial.\(tutorial.id)", title: L("Tutorial: \(tutorial.title)"), subtitle: tutorial.summary,
                               systemImage: tutorial.systemImage, perform: { [weak model] in model?.startTutorial(tutorial.id) })
            }
    }

    private static func validationCommands(_ model: WorkbenchModel) -> [PaletteCommand] {
        let canRun = !model.isValidationRunning && !model.isComputeBusy
        return [PaletteCommand(id: "referenceCases.window", title: L("Reference cases"), subtitle: L("Validation"), systemImage: "checkmark.seal",
                               perform: { [weak model] in model?.showValidation() })]
            + ValidationCatalog.all.map { item in
            PaletteCommand(
                id: "validation.\(item.id)", title: L("Run reference case: \(item.title)"),
                subtitle: item.needsCompute ? L("Validation · needs the compute environment") : L("Validation"),
                systemImage: "checkmark.seal", isEnabled: canRun,
                perform: { [weak model] in
                    model?.runValidation([item.id])
                    model?.showValidation(item.id)
                }
            )
        }
    }
}
