//
//  KernfieldApp.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

@main
struct KernfieldApp: App {
    @NSApplicationDelegateAdaptor(KernfieldApplicationDelegate.self) private var appDelegate
    @State private var model = WorkbenchModel()
    @AppStorage(KernfieldLanguage.defaultsKey) private var language = KernfieldLanguage.german

    var body: some Scene {
        WindowGroup {
            WorkbenchRootView(model: model)
                .frame(minWidth: 900, minHeight: 560)
                .task {
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(30)) } catch { break }
                        model.checkpointProject()
                    }
                }
                .onAppear {
                    appDelegate.model = model
                    CompanionController.shared.attach(model)
                    StealthModeController.shared.attach(model)
                }
                .background(KernfieldMainWindowAccessor())
                // Module archives (.kfmod / .zip) and .kfmodule folders: double-click or drop.
                .onOpenURL { url in
                    if url.isFileURL, ScriptModuleImport.accepts(url) { model.openUserModulePackage(url) }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first(where: { $0.isFileURL && ScriptModuleImport.accepts($0) }) else { return false }
                    model.openUserModulePackage(url)
                    return true
                }
                .sheet(item: Binding(get: { model.pendingUserModuleInstall }, set: { model.pendingUserModuleInstall = $0 })) { request in
                    ScriptModuleInstallReviewView(request: request, installed: model.userModuleEntries) { message in
                        model.pendingUserModuleInstall = nil
                        if let message {
                            model.reloadUserModules()
                            model.statusMessage = message
                        }
                    }
                }
        }
        // Fresh installs open large enough for the overview; afterwards
        // macOS restores whatever frame the user chose.
        .defaultWindowPlacement { _, context in
            let visible = context.defaultDisplay.visibleRect
            return WindowPlacement(size: KernfieldWindowFrames.defaultFrame(visible: visible).size)
        }
        .commands {
            SidebarCommands()

            // App binary updates (signed feed). Separate from .kfmod module updates.
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    AppUpdateController.shared.checkForUpdates(interactive: true)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("New Project…", systemImage: "doc.badge.plus") {
                    model.isPresentingNewProjectSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Open Project…", systemImage: "folder") {
                    model.presentOpenProjectPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Menu("Open Recent") {
                    ForEach(model.recentProjects) { entry in
                        Button(entry.name) { model.openRecentProject(entry) }
                            .disabled(!entry.exists || model.projectBundleURL?.path == entry.bundlePath)
                    }
                }
                .disabled(model.recentProjects.isEmpty)
            }

            CommandGroup(replacing: .saveItem) {
                // macOS convention: saving an untitled document asks where to
                // create it instead of failing; errors reach the status bar.
                Button("Save", systemImage: "square.and.arrow.down") {
                    guard model.projectBundleURL != nil else {
                        model.isPresentingNewProjectSheet = true
                        return
                    }
                    do { try model.saveProject() } catch { model.statusMessage = error.localizedDescription }
                }
                .keyboardShortcut("s", modifiers: .command)

                // ⌥⌘R "Reveal in Finder" as in Xcode/VS Code; ⇧⌘O is "Open Quickly".
                Button("Show Project in Finder", systemImage: "folder") {
                    model.revealProjectInFinder()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.projectBundleURL == nil)

                Divider()
                Button("Import Geometry…", systemImage: "square.and.arrow.down.on.square") {
                    model.importGeometry()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model.projectBundleURL == nil || model.isComputeBusy)
                Button("Export Report…", systemImage: "doc.richtext") {
                    ProjectReportPresenter.shared.isPresentingOptions = true
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.projectBundleURL == nil)
            }

            CommandGroup(replacing: .help) {
                Button("Introduction & Tutorials", systemImage: "graduationcap") {
                    model.isPresentingWelcome = true
                }
                .keyboardShortcut("?", modifiers: .command)
                Menu("Tutorials") {
                    ForEach(TutorialCatalog.all) { tutorial in
                        Button(tutorial.title) { model.startTutorial(tutorial.id) }
                    }
                }
                Button("Reference Cases", systemImage: "checkmark.seal") { model.showValidation() }
                Divider()
                Link("Kernfield on GitHub", destination: URL(string: "https://github.com/PurelyBoot/kernfield")!)
            }

            // Every sidebar destination, in sidebar order, on ⌘1 … ⌘9.
            CommandMenu("Go") {
                ForEach(Array(model.navigationDestinations.enumerated()), id: \.element.id) { index, row in
                    let button = Button(row.title, systemImage: row.systemImage) {
                        model.selection = row.item
                    }
                    .disabled(!row.isEnabled)
                    if index < 9 {
                        button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    } else {
                        button
                    }
                }
                Divider()
                Button("Search Modules & Commands…", systemImage: "magnifyingglass") {
                    model.commandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandMenu("Compute") {
                Button("Run Current Module", systemImage: "play.fill") {
                    Task { await model.performPrimaryRunOrRefresh() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isComputeBusy || model.isFEMSimulationRunning || model.isSimulationRunning)

                Divider()

                Button("Start Compute Environment", systemImage: "play.circle") {
                    Task { await model.startCompute() }
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!ComputeStatusStyle.canStart(model))

                Button("Stop Compute Environment", systemImage: "stop.circle") {
                    Task { await model.stopCompute() }
                }
                .disabled(!ComputeStatusStyle.canStop(model))

                Button("Refresh Compute Status", systemImage: "arrow.clockwise") {
                    Task { await model.refreshCompute() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.isComputeBusy)
            }

            // CAD: open studio from anywhere; sketch / measure / cancel when studio is active.
            CommandMenu("CAD") {
                Button("Open CAD Studio", systemImage: "cube.transparent") {
                    model.selection = .geometry
                    model.cadStudioRequested = true
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Divider()

                Button("Create Sketch…", systemImage: "pencil.and.outline") {
                    model.cadMenuAction = .startSketch
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(!model.cadStudioActive)

                Button("Sketch on XY Plane") { model.cadMenuAction = .sketchXY }
                    .disabled(!model.cadStudioActive)
                Button("Sketch on XZ Plane") { model.cadMenuAction = .sketchXZ }
                    .disabled(!model.cadStudioActive)
                Button("Sketch on YZ Plane") { model.cadMenuAction = .sketchYZ }
                    .disabled(!model.cadStudioActive)

                Divider()

                Button("Measure", systemImage: "ruler") {
                    model.cadMenuAction = .measure
                }
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(!model.cadStudioActive)

                Button("Cancel CAD Command", systemImage: "xmark") {
                    model.cadMenuAction = .cancelCommand
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.cadStudioActive)
            }
        }

        Window("Reference cases", id: ValidationWindow.windowID) {
            ValidationWindow(model: model)
                .environment(\.locale, Locale(identifier: language.localeIdentifier))
                .id(language)
        }
        .defaultSize(width: 1040, height: 720)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView(model: model)
                .environment(\.locale, Locale(identifier: language.localeIdentifier))
        }
    }
}

@MainActor
final class KernfieldApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var model: WorkbenchModel?
    private var terminationInFlight = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A prior force-quit cannot run the registry cleanup. Remove only our
        // unmistakably named temporary STEP tessellation commands on next launch.
        KernfieldOrphanProcessCleanup.terminateOrphanedSTEPJobs()
        // Window placement belongs to macOS restoration. KernfieldMainWindowSizer
        // only sizes a first-launch window once and enlarges it while the CAD
        // studio is open, restoring the prior frame on exit.
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        KernfieldMainWindowSizer.shared.prepareForTermination()
        guard !terminationInFlight else { return .terminateLater }
        terminationInFlight = true
        let model = model
        Task { @MainActor in
            // Lift any stealth-mode CPU limit first, so no solver is left
            // paused or capped while the remaining shutdown runs.
            await StealthModeController.shared.restoreForTermination()
            await model?.shutdownForApplicationTermination()
            KernfieldManagedProcessRegistry.shared.terminateAll()
            KernfieldOrphanProcessCleanup.terminateOrphanedSTEPJobs()
            model?.archiveCasesForShutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
