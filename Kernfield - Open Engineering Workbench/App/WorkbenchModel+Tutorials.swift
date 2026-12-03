//
//  WorkbenchModel+Tutorials.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    static let welcomeShownKey = "Kernfield.welcome.shown"

    var activeTutorial: KernfieldTutorial? {
        activeTutorialID.flatMap(TutorialCatalog.tutorial(id:))
    }

    /// Shows the introduction once, on the first launch.
    func presentWelcomeIfFirstLaunch(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: Self.welcomeShownKey) else { return }
        defaults.set(true, forKey: Self.welcomeShownKey)
        isPresentingWelcome = true
    }

    func startTutorial(_ id: String) {
        activeTutorialID = id
        tutorialStepIndex = 0
        isPresentingWelcome = false
        skipFinishedTutorialSteps()
    }

    func endTutorial(completed: Bool) {
        if completed, let id = activeTutorialID { TutorialCatalog.markCompleted(id) }
        activeTutorialID = nil
        tutorialStepIndex = 0
    }

    func moveTutorial(by offset: Int) {
        guard let tutorial = activeTutorial else { return }
        let next = tutorialStepIndex + offset
        if next >= tutorial.steps.count {
            endTutorial(completed: true)
        } else {
            tutorialStepIndex = max(0, next)
        }
    }

    /// Steps already satisfied (e.g. a project is open) are skipped forward.
    func skipFinishedTutorialSteps() {
        guard let tutorial = activeTutorial else { return }
        while tutorialStepIndex < tutorial.steps.count - 1,
              tutorial.steps[tutorialStepIndex].isDone?(self) == true {
            tutorialStepIndex += 1
        }
    }

    /// Runs a step's "Show me" action. Settings are opened by the view, which
    /// owns the openSettings environment action.
    func performTutorialAction(_ action: TutorialAction) {
        switch action {
        case .newProject:
            isPresentingNewProjectSheet = true
        case .importSample(let sample):
            importTutorialSample(sample)
        case .open(let item):
            selection = item
        case .cfdStep(let step):
            selection = .module("cfd.openfoam")
            // The CFD tutorial uses the sample geometry in a wind tunnel.
            cfdSettings.caseKind = .externalFlow
            cfdStep = step
        case .femStep(let step):
            selection = .module("fem.calculix")
            femStep = step
        case .startCompute:
            Task { await startCompute() }
        case .openSettings:
            break
        }
    }

    func importTutorialSample(_ sample: TutorialSample) {
        guard let projectBundleURL else {
            statusMessage = L("Create or open a .kernfield project before importing geometry.")
            return
        }
        do { try ensureProjectCanChange() } catch { statusMessage = error.localizedDescription; return }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSample-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = try sample.write(to: folder)
            let imported = try GeometryImportService().importGeometry(from: url, intoProjectBundle: projectBundleURL)
            _ = applyImportedGeometry(imported, projectBundleURL: projectBundleURL)
            try saveProject()
            statusMessage = L("Loaded \(sample.title).")
            selection = .geometry
            cfdSettings.caseKind = .externalFlow
            cfdStep = .domain
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
