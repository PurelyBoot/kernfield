import AppKit
import SwiftUI

struct FirstLaunchComputeSetupView: View {
    @Bindable var model: WorkbenchModel
    var finish: () -> Void
    @State private var report: ComputeEnvironmentReport?
    @State private var inspecting = true
    @State private var installationPlan: ToolchainHelpPresentation?
    @State private var showsManager = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Welcome to Kernfield", systemImage: "sparkles")
                .font(.title.weight(.semibold))
            Text("Kernfield can use a managed Linux environment for CFD and FEM. This one-time check only reads your Mac and any running compute environment; it changes nothing.")
                .foregroundStyle(.secondary)
            Picker("Compute provider", selection: Binding(
                get: { model.computeSettings.provider },
                set: { model.selectComputeProvider($0); Task { await inspect() } }
            )) {
                ForEach(ComputeProvider.allCases) { provider in Text(provider.title).tag(provider) }
            }
            HStack {
                Button("Install / remove compute tools…", systemImage: "shippingbox") { showsManager = true }
                if report?.architecture == "ARM64" && model.computeSettings.provider == .multipass {
                    Text("Colima is recommended on Apple silicon.").font(.caption).foregroundStyle(.secondary)
                }
            }

            if let report {
                GroupBox("This Mac") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow { Text("System").foregroundStyle(.secondary); Text(report.operatingSystem) }
                        GridRow { Text("Architecture").foregroundStyle(.secondary); Text(report.architecture) }
                        GridRow { Text("Resources").foregroundStyle(.secondary); Text(L("\(report.logicalCores) cores · \(String(format: "%.1f", report.memoryGiB)) GB RAM") + (report.freeDiskGiB.map { String(format: L(" · %.0f GB free"), $0) } ?? "")) }
                    }.font(.caption).padding(6)
                }
                GroupBox("Compute capability") {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(report.capabilities) { capability in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: symbol(for: capability.state)).foregroundStyle(color(for: capability.state))
                                Text(capability.title).fontWeight(.medium)
                                Spacer()
                                Text(capability.detail).foregroundStyle(.secondary).lineLimit(1)
                            }.font(.caption)
                        }
                    }.padding(6)
                }
                if !report.missingRequiredTools.isEmpty {
                    Text("Missing components are not installed automatically. Kernfield keeps existing environments unchanged and provides exact guided steps when a solver is needed.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open installation plan…", systemImage: "list.bullet.rectangle") {
                        installationPlan = ComputeToolchainGuide.help(for: report.missingRequiredTools)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                ProgressView("Checking hardware and compute environments…")
                    .frame(maxWidth: .infinity, minHeight: 150)
            }
            HStack {
                Button("Inspect again", systemImage: "arrow.clockwise") { Task { await inspect() } }.disabled(inspecting)
                Spacer()
                Button("Continue", systemImage: "chevron.right") { finish() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 660, height: 520)
        .task { await inspect() }
        .sheet(item: $installationPlan) { plan in
            GuidedComputeInstallationView(plan: plan)
        }
        .sheet(isPresented: $showsManager) { KernfieldToolchainManagerView(model: model) }
    }

    private func inspect() async {
        inspecting = true
        report = await ComputeEnvironmentDiscovery.inspect(settings: model.computeSettings, backend: model.computeBackend)
        inspecting = false
    }

    private func symbol(for state: ComputeCapabilityState) -> String {
        switch state { case .available: return "checkmark.circle.fill"; case .missing: return "xmark.circle.fill"; case .unavailable: return "minus.circle.fill" }
    }
    private func color(for state: ComputeCapabilityState) -> Color {
        switch state { case .available: return .green; case .missing: return .orange; case .unavailable: return .secondary }
    }
}

private struct GuidedComputeInstallationView: View {
    var plan: ToolchainHelpPresentation
    @Environment(\.dismiss) private var dismiss
    @Environment(WorkbenchModel.self) private var model
    @State private var showsManager = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Installation plan").font(.title2.weight(.semibold))
            Text("Installation starts when you press Set up. The selected provider creates a Kernfield compute environment with its solver tools.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView { Text(plan.message).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Button("Copy plan", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plan.message, forType: .string)
                }
                Spacer()
                Button("Set up Kernfield compute", systemImage: "server.rack") { showsManager = true }
                    .buttonStyle(.borderedProminent)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 650, height: 520)
        .sheet(isPresented: $showsManager) { KernfieldToolchainManagerView(model: model) }
    }
}
