//
//  WorkbenchRootView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

struct WorkbenchRootView: View {
    @Bindable var model: WorkbenchModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager

    @State private var newProjectName = L("Untitled Project")
    @FocusState private var windowFocus: Bool
    @AppStorage("Kernfield.didCompleteFirstLaunchComputeSetup") private var didCompleteFirstLaunchComputeSetup = false
    @AppStorage(KernfieldLanguage.defaultsKey) private var language = KernfieldLanguage.german
    @State private var showFirstLaunchComputeSetup = false

    var body: some View {
        NavigationSplitView {
            WorkbenchSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 320)
        } detail: {
            detailContent
                .groupBoxStyle(KernfieldGroupBoxStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Clicking empty space ends text editing. A background tap
                // target only receives clicks no control consumed — a
                // simultaneous gesture on the whole content also fired on
                // clicks into text fields and dropped their focus at once.
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { clearKeyboardFocus() }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    statusBar
                }
        }
        // Strings produced with L() are plain Strings; rebuilding the
        // window content on a language switch refreshes all of them.
        .id(language)
        .navigationTitle(model.project.name)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    clearKeyboardFocus()
                    Task { await model.performPrimaryRunOrRefresh() }
                } label: {
                    Label("Run Module", systemImage: "play.fill")
                }
                .help("Run or refresh the current module (⌘R)")
                .disabled(model.isComputeBusy || model.isFEMSimulationRunning || model.isSimulationRunning)

                Button {
                    clearKeyboardFocus()
                    ProjectReportPresenter.shared.isPresentingOptions = true
                } label: {
                    Label("Report", systemImage: "doc.richtext")
                }
                .help("Create the project report as PDF (⌥⌘E)")
                .disabled(model.projectBundleURL == nil || ProjectReportPresenter.shared.isExporting)
            }

            ToolbarItem(placement: .primaryAction) {
                ExperienceLevelToolbarButton(settings: model.experienceSettings)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.commandPalette.toggle()
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .help("Search modules and commands (⌘K)")
            }
        }
        .sheet(isPresented: $model.isPresentingNewProjectSheet) {
            newProjectSheet
        }
        .onChange(of: model.isPresentingNewProjectSheet) { _, open in
            if open { newProjectName = L("Untitled Project") }
        }
        .sheet(item: $model.toolchainHelp) { help in
            toolchainHelpSheet(help)
        }
        .sheet(isPresented: $showFirstLaunchComputeSetup) {
            FirstLaunchComputeSetupView(model: model) {
                didCompleteFirstLaunchComputeSetup = true
                showFirstLaunchComputeSetup = false
                // The introduction follows the compute setup on a first launch.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.presentWelcomeIfFirstLaunch() }
            }
            .interactiveDismissDisabled()
        }
        // Window level, so the File menu and the toolbar open it from any module.
        .sheet(isPresented: Bindable(ProjectReportPresenter.shared).isPresentingOptions) {
            ProjectReportOptionsSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingWelcome) {
            WelcomeView(model: model)
        }
        .overlay(alignment: .bottomTrailing) {
            if let tutorial = model.activeTutorial {
                TutorialPanel(model: model, tutorial: tutorial)
                    .padding(.trailing, 18)
                    .padding(.bottom, 44)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.activeTutorialID)
        .overlay {
            if model.commandPalette.isPresented {
                CommandPaletteView(
                    model: model, state: model.commandPalette,
                    context: PaletteContext(openSettings: { openSettings() }, undoManager: undoManager)
                )
            }
        }
        .onAppear {
            model.undoHistory.attach(undoManager)
            model.loadValidationOutcomes()
        }
        .onChange(of: model.validationWindowRequests) { _, _ in openWindow(id: ValidationWindow.windowID) }
        .onChange(of: undoManager) { _, manager in model.undoHistory.attach(manager) }
        .background {
            // Invisible focus sink so toolbar buttons are not the default key view.
            Color.clear
                .frame(width: 0, height: 0)
                .focusable()
                .focused($windowFocus)
        }
        .onAppear {
            if KernfieldUITesting.isEnabled {
                didCompleteFirstLaunchComputeSetup = true
                UserDefaults.standard.set(true, forKey: WorkbenchModel.welcomeShownKey)
                model.isPresentingWelcome = false
                model.experienceSettings.level = .basic
                showFirstLaunchComputeSetup = false
            }
            DispatchQueue.main.async {
                windowFocus = true
                clearKeyboardFocus()
            }
            if !didCompleteFirstLaunchComputeSetup {
                showFirstLaunchComputeSetup = true
            } else {
                model.presentWelcomeIfFirstLaunch()
            }
        }
        .task {
            await model.prepareManagedCaseWorkspace()
            while !Task.isCancelled {
                model.hostRuntimeMetrics = HostRuntimeMetrics.sample(previous: model.hostRuntimeMetrics)
                await model.refreshVMRuntimeMetrics()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .environment(model)
        .environment(\.printPathSource, model.activePrintPathSource)
        .environment(\.locale, Locale(identifier: language.localeIdentifier))
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.selection {
        case .project:
            ProjectOverviewView(model: model)
        case .geometry:
            GeometryWorkbenchView()
        case .materials:
            MaterialsWorkbenchView()
        case .module(let id):
            if let module = model.moduleRegistry.module(id: id) {
                module.makeRootView()
            } else {
                PlaceholderModuleView(title: L("Unknown module"), message: L("No module registered for id \(id)."))
            }
        }
    }

    /// One line: the latest message, plus a progress bar while compute is busy.
    /// Compute state itself lives in the sidebar footer.
    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if model.isComputeBusy {
                    Group {
                        if model.computeProgress > 0 {
                            ProgressView(value: model.computeProgress)
                        } else {
                            ProgressView()
                        }
                    }
                    .progressViewStyle(.linear)
                    .frame(width: 120)
                }
                Text(model.isComputeBusy && !model.computeDetail.isEmpty ? model.computeDetail : model.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.isComputeBusy && !model.computeDetail.isEmpty ? model.computeDetail : model.statusMessage)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 28)
        }
        .background(.bar)
    }

    private var newProjectSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Project")
                .font(.title2.weight(.semibold))
            TextField("Name", text: $newProjectName)
            HStack {
                Spacer()
                Button("Cancel") { model.isPresentingNewProjectSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create", systemImage: "plus") { createProject() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    private func toolchainHelpSheet(_ help: ToolchainHelpPresentation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(help.title)
                .font(.title2.weight(.semibold))
            ScrollView {
                Text(help.message)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            HStack {
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(help.message, forType: .string)
                }
                Button("Open Settings…", systemImage: "gearshape") {
                    model.toolchainHelp = nil
                    openSettings()
                }
                Spacer()
                Button("OK") {
                    model.toolchainHelp = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560, height: 520)
    }

    private func clearKeyboardFocus() {
        windowFocus = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func createProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L("Choose Folder")
        panel.message = L("Select a folder for the new .kernfield project bundle.")

        guard panel.runModal() == .OK, let directory = panel.url else {
            model.isPresentingNewProjectSheet = false
            return
        }

        do {
            try model.createProject(named: newProjectName, in: directory)
            model.isPresentingNewProjectSheet = false
        } catch {
            model.statusMessage = error.localizedDescription
        }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Open")
        panel.message = L("Select a .kernfield project bundle.")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try model.openProject(at: url)
        } catch {
            model.statusMessage = error.localizedDescription
        }
    }

    private func saveProject() {
        do {
            try model.saveProject()
        } catch {
            model.statusMessage = error.localizedDescription
        }
    }
}
