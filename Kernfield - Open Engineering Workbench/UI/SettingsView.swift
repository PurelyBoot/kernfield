//
//  SettingsView.swift
//  Kernfield - Open Engineering Workbench
//

import Combine
import SwiftUI

struct SettingsView: View {
    @State private var showsToolchainManager = false
    @AppStorage("spaceMouse.speed") private var spaceMouseSpeed = 1.0
    @AppStorage(KernfieldLanguage.defaultsKey) private var language = KernfieldLanguage.german
    @Bindable var model: WorkbenchModel
    @Bindable var computeSettings: ComputeSettings
    @Bindable var experienceSettings: WorkbenchExperienceSettings

    init(model: WorkbenchModel) {
        self.model = model
        self.computeSettings = model.computeSettings
        self.experienceSettings = model.experienceSettings
    }

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onAppear { scrollToRequestedSection(proxy) }
                .onChange(of: SettingsNavigation.shared.requestedSection) { _, _ in scrollToRequestedSection(proxy) }
        }
    }

    /// Scrolls to a section the command palette asked for.
    private func scrollToRequestedSection(_ proxy: ScrollViewProxy) {
        guard let section = SettingsNavigation.shared.requestedSection else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation { proxy.scrollTo(section.rawValue, anchor: .top) }
            SettingsNavigation.shared.requestedSection = nil
        }
    }

    private var form: some View {
        Form {
            Section("Interface") {
                Picker("Language", selection: $language) {
                    ForEach(KernfieldLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                Text("Changes the application language immediately. Engineering symbols and saved project data are unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Workspace") {
                Picker("Interface depth", selection: $experienceSettings.level) {
                    ForEach(WorkbenchExperienceLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                Text(model.experienceSettings.level.detail)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("SpaceMouse · 3D navigation") {
                Slider(value: $spaceMouseSpeed, in: 0.2...3) { Text("Navigation speed") }
                Text("3DxWare driver required. Point at or click a 3D viewer to control it. All six axes pan, zoom and rotate around the orbit center. Navigation pauses during face selection and when Kernfield is inactive.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            CompanionSettingsSection().id(SettingsSectionID.companion.rawValue)
            UserModulesSettingsSection(model: model).id(SettingsSectionID.modules.rawValue)
            ValidationSettingsSection(model: model).id(SettingsSectionID.validation.rawValue)
            StealthModeSettingsSection()
            Section("Compute backend") {
                Picker("Provider", selection: Binding(get: { computeSettings.provider }, set: { model.selectComputeProvider($0) })) {
                    ForEach(ComputeProvider.allCases) { provider in Text(provider.title).tag(provider) }
                }
                Text(providerDescription(computeSettings.provider))
                    .font(.caption).foregroundStyle(.secondary)
                ComputeResourceSettingsView(settings: computeSettings)
                Button("Install / remove compute tools…", systemImage: "shippingbox") { showsToolchainManager = true }
                if model.experienceSettings.level == .basic {
                    LabeledContent("Compute", value: model.computeBackend.status.isReady ? L("Ready") : L("Preparing"))
                    Text("Kernfield manages the active compute environment in the background. Advanced settings remain available when needed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.experienceSettings.level != .basic {
                LabeledContent {
                    TextField("VM name", text: $computeSettings.vmName)
                        .labelsHidden()
                } label: {
                    FieldInfoLabel(title: L("VM name"), info: L("Multipass instance name (e.g. kernfield). Must match `multipass list`."))
                }
                LabeledContent {
                    Text(computeSettings.macPath.isEmpty ? "—" : computeSettings.macPath)
                        .textSelection(.enabled)
                } label: {
                    FieldInfoLabel(title: L("Local work folder"), info: L("Active FEM/CFD cases are computed here, then archived after viewing when you switch cases or close the app."))
                }
                LabeledContent {
                    TextField("Archive folder", text: $computeSettings.archivePath)
                        .labelsHidden()
                } label: {
                    FieldInfoLabel(title: L("Archive folder"), info: L("Persistent destination on the external drive for completed cases. The VM does not write directly to this location."))
                }
                LabeledContent {
                    TextField("Remote mount path", text: $computeSettings.remotePath)
                        .labelsHidden()
                } label: {
                    FieldInfoLabel(title: L("Remote mount path"), info: L("Path of that same folder inside the VM (sshfs/multipass mount target)."))
                }
                LabeledContent {
                    TextField("Environment bootstrap (optional)", text: $computeSettings.environmentBootstrapPath)
                        .labelsHidden()
                } label: {
                    FieldInfoLabel(title: L("Environment bootstrap"), info: L("Optional shell snippet sourced before remote commands (OpenFOAM/CalculiX env). Leave empty if tools are already on PATH in the VM."))
                }
                Text("Kernfield mounts its local work folder into the VM. After viewing, switching cases, or closing the app, completed cases are copied to the archive folder and checked before local data is removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Last known state", value: computeSettings.lastKnownState.isEmpty ? "—" : computeSettings.lastKnownState)

                if computeSettings.provider.usesDocker {
                    LabeledContent("Mac CPU", value: model.hostRuntimeMetrics.cpuPercent.map { String(format: "%.0f %%", $0) } ?? "—")
                    LabeledContent("Mac memory", value: String(format: "%.1f / %.0f GB", model.hostRuntimeMetrics.memoryUsedGiB, model.hostRuntimeMetrics.memoryTotalGiB))
                } else if let metrics = model.vmRuntimeMetrics {
                    LabeledContent("VM CPU", value: String(format: L("%.0f%% of %d cores"), metrics.cpuPercent, metrics.coreCount))
                    LabeledContent("VM memory", value: String(format: "%.1f / %.1f GB", metrics.memoryUsedMiB / 1024, metrics.memoryTotalMiB / 1024))
                    LabeledContent("Busiest process", value: "\(metrics.busiestProcess) · \(String(format: "%.0f%%", metrics.busiestProcessCPUPercent))")
                } else {
                    Button("Read VM load", systemImage: "gauge.with.dots.needle.33percent") {
                        Task { await model.refreshVMRuntimeMetrics() }
                    }
                    .disabled(!model.computeBackend.status.isReady)
                }

                if !model.liveMultipassMounts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Live Multipass mounts")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(model.liveMultipassMounts) { mount in
                            Text("\(mount.macPath) → \(mount.remotePath)")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
                }
            }

            Section("Actions") {
                HStack {
                    Button("Refresh status", systemImage: "arrow.clockwise") {
                        Task { await model.refreshCompute() }
                    }
                    .fieldInfo(L("Queries the compute environment for its state and mounts."))
                    .disabled(model.isComputeBusy)

                    if model.experienceSettings.level != .basic { Button("Apply mount to VM", systemImage: "externaldrive.badge.checkmark") {
                        Task { await model.applyConfiguredMountPaths() }
                    }
                    .fieldInfo(L("Updates the actual mount to the Mac/remote path fields above."))
                    .disabled(model.isComputeBusy || (computeSettings.provider == .multipass && !model.computeBackend.status.isReady) || (computeSettings.provider.usesDocker && model.computeBackend.status.isReady)) }

                    if model.experienceSettings.level == .expert { Button("Adopt live mount") {
                        Task { await model.applyLiveMountPaths() }
                    }
                    .fieldInfo(L("Uses the live VM mount target while keeping Kernfield's local working folder as the host path."))
                    .disabled(model.isComputeBusy) }

                    Button("Start", systemImage: "play.fill") {
                        Task { await model.startCompute() }
                    }
                    .fieldInfo(L("Starts the compute environment. For Multipass, the system service is restored first if necessary (macOS may ask for an administrator password)."))
                    .disabled(model.isComputeBusy)

                    Button("Stop", systemImage: "stop.fill") {
                        Task { await model.stopCompute() }
                    }
                    .fieldInfo(L("Stops the compute environment."))
                    .disabled(model.isComputeBusy)
                }

                if model.isComputeBusy {
                    Group {
                        if model.computeProgress > 0 {
                            ProgressView(value: model.computeProgress)
                                .progressViewStyle(.linear)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }
                    }
                    Text(model.computeDetail.isEmpty ? model.statusMessage : model.computeDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.statusMessage)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }

            Section("Note") {
                Text("Compute settings belong to the workbench compute layer. OpenFOAM-specific tooling lives in the CFD module adapter.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsToolchainManager) { KernfieldToolchainManagerView(model: model) }
        .padding()
        .frame(minWidth: 520, minHeight: 420)
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in
            // Only mirror Multipass start/stop progress. Otherwise a stale
            // "VM start finished." overwrites mesh/solver status while isComputeBusy.
            switch model.computeBackend.status {
            case .starting, .stopping:
                break
            default:
                return
            }
            guard model.isComputeBusy else { return }
            model.computeProgress = model.computeBackend.operationProgress
            if !model.computeBackend.operationDetail.isEmpty {
                model.computeDetail = model.computeBackend.operationDetail
            }
        }
    }
}

private func providerDescription(_ provider: ComputeProvider) -> String {
    switch provider {
    case .multipass:
        return L("Multipass runs a managed Ubuntu VM. Recommended on Intel Macs.")
    case .docker:
        return L("Docker Desktop runs the dedicated kernfield-compute container. Its VM size is set in Docker Desktop; Kernfield limits only the container's CPUs.")
    case .colima:
        return L("Colima is a free Docker engine. Kernfield creates its own Colima VM sized to this Mac; OpenFOAM runs natively on Apple silicon. Recommended on Apple silicon.")
    }
}

/// CPU / memory / disk of the managed environment: automatic from the Mac's
/// hardware, or fixed manual values.
struct ComputeResourceSettingsView: View {
    @Bindable var settings: ComputeSettings
    private let host = HostHardware.current()

    var body: some View {
        Picker("Resources", selection: $settings.resourceMode) {
            ForEach(ComputeResourceMode.allCases) { mode in Text(verbatim: mode.title).tag(mode) }
        }
        let plan = settings.effectiveResources(for: host)
        if settings.resourceMode == .manual {
            Stepper(value: $settings.manualCPUs, in: 1...max(1, host.logicalCores)) {
                LabeledContent("CPUs", value: "\(settings.manualCPUs)")
            }
            Stepper(value: $settings.manualMemoryGiB, in: 2...max(2, Int(host.memoryGiB) - 2)) {
                LabeledContent("Memory", value: "\(settings.manualMemoryGiB) GB")
            }
            Stepper(value: $settings.manualDiskGiB, in: 10...500, step: 10) {
                LabeledContent("Disk", value: "\(settings.manualDiskGiB) GB")
            }
        } else {
            LabeledContent("Planned", value: plan.summary)
        }
        Text("This Mac: \(host.logicalCores) cores (\(host.performanceCores) performance) · \(Int(host.memoryGiB.rounded())) GB RAM. Changes apply on the next Install / repair; solvers then use all CPUs of the environment.")
            .font(.caption).foregroundStyle(.secondary)
        if settings.provider == .docker {
            Text("Docker Desktop: set the VM size under Docker Desktop → Settings → Resources. Kernfield only limits the container to the planned CPUs.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Toggle("Stop the compute environment when Kernfield quits", isOn: $settings.stopEnvironmentOnQuit)
        Text("Frees the CPU cores and memory reserved for OpenFOAM/CalculiX. Kernfield only stops its own container and, with Colima, its own “kernfield” VM; Docker Desktop keeps running. The next solve starts it again automatically.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Mesh and solve on the VM disk", isOn: $settings.usesVMLocalWorkingCopy)
        Text("snappyHexMesh and the CFD solver work in a copy of the case on the VM's own disk. Logs stay live in the case folder; results are copied back when the step ends. Much faster than writing every time step through the shared mount.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct KernfieldToolchainManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: WorkbenchModel
    @State private var busy = false
    @State private var confirmRemoval = false
    @State private var output = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Compute installation").font(.title2.bold())
            Text("Provider: \(model.computeSettings.provider.title)")
            Text(verbatim: installDescription)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: L("Resources: \(model.computeSettings.effectiveResources().summary)"))
                .font(.caption).foregroundStyle(.secondary)
            Text("Removal deletes only Kernfield's marked VM or container and image. Project files, case folders and host applications stay on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(output.isEmpty ? L("No operation run yet.") : output)
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("logEnd")
                }
                .onChange(of: output) { _, _ in proxy.scrollTo("logEnd", anchor: .bottom) }
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Button(busy ? "Working…" : "Install / repair") {
                    if model.computeSettings.provider == .docker { runDockerDesktopInstall() }
                    else { run(install: true) }
                }
                    .buttonStyle(.borderedProminent).disabled(busy)
                Button("Remove Kernfield compute", role: .destructive) { confirmRemoval = true }
                    .disabled(busy)
                Spacer()
                Button("Done") { dismiss() }.disabled(busy)
            }
        }
        .padding(24)
        .frame(minWidth: 680, idealWidth: 720, minHeight: 560, idealHeight: 620)
        .confirmationDialog("Remove Kernfield compute?", isPresented: $confirmRemoval) {
            Button("Remove Kernfield compute", role: .destructive) { run(install: false) }
        } message: {
            Text("This removes the marked compute environment. Project and case files are preserved.")
        }
    }

    private var installDescription: String {
        switch model.computeSettings.provider {
        case .docker:
            return L("Kernfield installs Docker Desktop in Terminal when needed, waits for its engine, then builds its own image with OpenFOAM 13, Gmsh and CalculiX.")
        case .colima:
            return L("Kernfield installs Colima and the Docker CLI through Homebrew if needed, starts its own Colima VM, then builds its own image with OpenFOAM 13, Gmsh and CalculiX.")
        case .multipass:
            return L("Kernfield installs Multipass through Homebrew if needed, then creates a marked VM with OpenFOAM 13, Gmsh and CalculiX.")
        }
    }

    private func run(install: Bool) {
        busy = true
        output = install ? L("Installing…") : L("Removing…")
        Task {
            do {
                if !install && model.computeSettings.provider == .docker {
                    try await InteractiveDockerDesktopInstaller.openAndWaitForEngine { output = $0 }
                }
                let script = install
                    ? KernfieldToolchainManager.installationScript(settings: model.computeSettings)
                    : KernfieldToolchainManager.uninstallScript(settings: model.computeSettings)
                output = try await KernfieldToolchainManager.run(script: script) { text in
                    Task { @MainActor in output = text }
                }
                await model.refreshCompute()
            } catch { output = error.localizedDescription }
            busy = false
        }
    }

    private func runDockerDesktopInstall() {
        busy = true
        output = L("Checking Docker Desktop…")
        Task {
            do {
                if !FileManager.default.fileExists(atPath: "/Applications/Docker.app") {
                    output = L("Terminal will open. Enter your Mac password there if Homebrew asks for it.")
                    let session = try InteractiveDockerDesktopInstaller.launch()
                    try await InteractiveDockerDesktopInstaller.waitForInstallation(session) { output = $0 }
                    session.cleanup()
                }
                output = L("Starting Docker Desktop…")
                try await InteractiveDockerDesktopInstaller.openAndWaitForEngine { output = $0 }
                output = L("Docker is ready. Installing Kernfield solvers…")
                output = try await KernfieldToolchainManager.run(
                    script: KernfieldToolchainManager.installationScript(settings: model.computeSettings)
                ) { text in
                    Task { @MainActor in output = text }
                }
                await model.refreshCompute()
            } catch { output = error.localizedDescription }
            busy = false
        }
    }
}
