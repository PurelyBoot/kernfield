//
//  WorkbenchSidebar.swift
//  Kernfield - Open Engineering Workbench
//
//  Native source-list sidebar. Destinations follow the engineering flow
//  (project → model → simulate → optimize → applications → own modules);
//  compute state lives in one compact footer row with a detail popover.
//

import SwiftUI

// MARK: - Grouping

/// Sidebar sections for modules, in workflow order.
enum SidebarGroup: Int, CaseIterable, Identifiable {
    case simulate
    case optimize
    case applications
    case userModules

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .simulate: return L("Simulate")
        case .optimize: return L("Optimize")
        case .applications: return L("Applications")
        case .userModules: return L("My Modules")
        }
    }

    static func group(forModuleID id: String) -> SidebarGroup {
        if id.hasPrefix("user.") { return .userModules }
        if id.hasPrefix("cfd") || id.hasPrefix("fem") || id.hasPrefix("thermal") { return .simulate }
        if id == "optimization" || id.hasPrefix("design.") { return .optimize }
        return .applications
    }
}

struct SidebarModuleGroup: Identifiable {
    var group: SidebarGroup
    var rows: [SidebarRow]
    var id: Int { group.id }
}

extension WorkbenchModel {
    /// Module rows grouped by workflow stage; empty groups are left out.
    var sidebarModuleGroups: [SidebarModuleGroup] {
        let rows = sidebarModuleRows
        return SidebarGroup.allCases.compactMap { group in
            let members = rows.filter {
                guard case .module(let id) = $0.item else { return false }
                return SidebarGroup.group(forModuleID: id) == group
            }
            return members.isEmpty ? nil : SidebarModuleGroup(group: group, rows: members)
        }
    }

    /// Every destination in sidebar order (Go menu, ⌘1 … ⌘9).
    var navigationDestinations: [SidebarRow] {
        Array(sidebarRows.prefix(3)) + sidebarModuleGroups.flatMap(\.rows)
    }
}

// MARK: - Sidebar

struct WorkbenchSidebar: View {
    @Bindable var model: WorkbenchModel
    @State private var selectedTopic: ModuleTopic?

    private var filteredModuleGroups: [SidebarModuleGroup] {
        guard let selectedTopic else { return model.sidebarModuleGroups }
        let visibleIDs = Set(model.moduleRegistry.modules(in: selectedTopic).map(\.id))
        return model.sidebarModuleGroups.compactMap { section in
            let rows = section.rows.filter {
                guard case .module(let id) = $0.item else { return false }
                return visibleIDs.contains(id)
            }
            return rows.isEmpty ? nil : SidebarModuleGroup(group: section.group, rows: rows)
        }
    }

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: { model.selection },
            set: { if let item = $0 { model.selection = item } }
        )
    }

    var body: some View {
        List(selection: selection) {
            Section {
                Picker("Thema", selection: $selectedTopic) {
                    Text("Alle Themen").tag(Optional<ModuleTopic>.none)
                    ForEach(ModuleTopic.allCases) { topic in
                        Text(topic.title).tag(Optional(topic))
                    }
                }
                .accessibilityIdentifier("sidebar.topicFilter")
            }
            Section {
                Label(model.project.name, systemImage: "folder")
                    .tag(SidebarItem.project)
                    .help(model.projectBundleURL?.path ?? L("Not saved yet"))
            }

            Section("Model") {
                Label("Geometry", systemImage: "square.stack.3d.up")
                    .badge(model.project.geometryReferences.count)
                    .tag(SidebarItem.geometry)
                    .help(geometryHelp)
                Label("Materials", systemImage: "cylinder.split.1x2")
                    .tag(SidebarItem.materials)
                    .help(L("\(MaterialCatalog.all.count) catalog · \(model.project.customMaterials.count + model.materialLibrary.materials.count) custom"))
            }

            ForEach(filteredModuleGroups) { section in
                Section(section.group.title) {
                    ForEach(section.rows) { row in
                        moduleRow(row)
                    }
                }
            }
            if selectedTopic != nil && filteredModuleGroups.isEmpty {
                Text("Für dieses Thema sind noch keine Module installiert.")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComputeSidebarFooter(model: model)
                // Rows scrolled behind the rings must not show through.
                .background(.bar)
        }
    }

    private func moduleRow(_ row: SidebarRow) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(row.title)
                    .lineLimit(1)
                if let maturity = row.maturity {
                    ModuleMaturityBadge(maturity: maturity)
                }
            }
        } icon: {
            Image(systemName: row.systemImage)
        }
        .tag(row.item)
        .help(row.isEnabled ? row.subtitle : L("Coming later"))
        .selectionDisabled(!row.isEnabled)
        .foregroundStyle(row.isEnabled ? .primary : .tertiary)
        .accessibilityIdentifier(sidebarAccessibilityID(for: row.item))
    }

    private func sidebarAccessibilityID(for item: SidebarItem) -> String {
        switch item {
        case .project: return "sidebar.project"
        case .geometry: return "sidebar.geometry"
        case .materials: return "sidebar.materials"
        case .module(let id): return "sidebar.module.\(id)"
        }
    }

    private var geometryHelp: String {
        let count = model.project.geometryReferences.count
        guard count > 0 else { return L("No parts yet") }
        let active = model.importedGeometryPath.isEmpty
            ? L("none active")
            : URL(fileURLWithPath: model.importedGeometryPath).lastPathComponent
        return L("\(count) part(s) · \(active)")
    }
}

// MARK: - Compute footer

/// Load rings and compute status with start/stop; details open in a popover.
struct ComputeSidebarFooter: View {
    @Bindable var model: WorkbenchModel
    @State private var showsDetails = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button { showsDetails.toggle() } label: {
                ResourceRings(model: model).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Show compute details"))
            .padding(.horizontal, 10)
            .padding(.top, 10)
            HStack(spacing: 8) {
                Button {
                    showsDetails.toggle()
                } label: {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(ComputeStatusStyle.tint(model.computeBackend.status))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ComputeStatusStyle.shortTitle(model.computeBackend.status))
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ComputeStatusStyle.title(model.computeBackend.status) + " – " + L("Show compute details"))
                .popover(isPresented: $showsDetails, arrowEdge: .trailing) {
                    ComputeDetailsPopover(model: model)
                }

                if ComputeStatusStyle.canStop(model) {
                    Button {
                        Task { await model.stopCompute() }
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Stop the compute environment"))
                    .accessibilityLabel(L("Stop the compute environment"))
                } else {
                    Button {
                        Task { await model.startCompute() }
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!ComputeStatusStyle.canStart(model))
                    .help(L("Start the compute environment"))
                    .accessibilityLabel(L("Start the compute environment"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var summary: String {
        model.computeSettings.vmName.isEmpty ? model.computeSettings.provider.title : model.computeSettings.vmName
    }
}

/// Live load as coloured rings: CPU blue, memory of the VM orange, memory of
/// the Mac purple. Without a running VM (or with containers) the Mac's own load.
struct ResourceRings: View {
    let model: WorkbenchModel

    struct Ring: Identifiable, Equatable {
        let title: String
        let percent: Double?
        let tint: Color
        var id: String { title }
    }

    static func rings(host: HostRuntimeMetrics, vm: MultipassVMRuntimeMetrics?, showsVM: Bool) -> [Ring] {
        let macMemory = Ring(title: L("RAM · Mac"), percent: host.memoryUsedFraction * 100, tint: .purple)
        guard showsVM else { return [Ring(title: L("CPU · Mac"), percent: host.cpuPercent, tint: .blue), macMemory] }
        return [Ring(title: L("CPU · VM"), percent: vm?.cpuPercent, tint: .blue),
                Ring(title: L("RAM · VM"), percent: vm.map { $0.memoryFraction * 100 }, tint: .orange), macMemory]
    }

    var body: some View {
        let showsVM = !model.computeSettings.provider.usesDocker && model.computeBackend.status.isReady
        HStack(alignment: .top, spacing: 0) {
            ForEach(Self.rings(host: model.hostRuntimeMetrics, vm: model.vmRuntimeMetrics, showsVM: showsVM)) { ring in
                VStack(spacing: 5) {
                    ZStack {
                        Circle().stroke(ring.tint.opacity(0.18), lineWidth: 6)
                        Circle()
                            .trim(from: 0, to: min(1, max(0, (ring.percent ?? 0) / 100)))
                            .stroke(ring.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .opacity(ring.percent == nil ? 0 : 1)
                            .animation(.easeOut(duration: 0.25), value: ring.percent)
                        Text(ring.percent.map { String(format: "%.0f %%", $0) } ?? "—")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .frame(width: 48, height: 48)
                    Text(ring.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Load, environment and actions behind the sidebar compute row.
struct ComputeDetailsPopover: View {
    @Bindable var model: WorkbenchModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ComputeStatusStyle.tint(model.computeBackend.status))
                    .frame(width: 9, height: 9)
                Text(ComputeStatusStyle.title(model.computeBackend.status))
                    .font(.headline)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Environment").foregroundStyle(.secondary)
                    Text(model.computeSettings.vmName.isEmpty ? model.computeSettings.provider.title : model.computeSettings.vmName)
                }
                if model.computeSettings.provider.usesDocker {
                    let host = model.hostRuntimeMetrics
                    loadRow(L("CPU · Mac"), host.cpuPercent)
                    loadRow(L("RAM · Mac"), host.memoryUsedFraction * 100)
                } else {
                    loadRow("CPU", model.vmRuntimeMetrics?.cpuPercent)
                    loadRow(L("RAM · VM"), model.vmRuntimeMetrics.map { $0.memoryFraction * 100 })
                    loadRow(L("RAM · Mac"), model.hostRuntimeMetrics.memoryUsedFraction * 100)
                }
            }
            .font(.callout)

            Text(detailLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Button("Refresh Status", systemImage: "arrow.clockwise") {
                    Task {
                        await model.refreshCompute()
                        await model.refreshVMRuntimeMetrics()
                    }
                }
                .disabled(model.isComputeBusy)
                Spacer()
                Button("Settings…", systemImage: "gearshape") { openSettings() }
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func loadRow(_ title: String, _ value: Double?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ProgressView(value: min(1, max(0, (value ?? 0) / 100)))
                    .progressViewStyle(.linear)
                    .tint(loadTint(value))
                    .opacity(value == nil ? 0.3 : 1)
                Text(value.map { String(format: "%.0f %%", $0) } ?? "—")
                    .monospacedDigit()
                    .frame(width: 42, alignment: .trailing)
            }
        }
    }

    private func loadTint(_ value: Double?) -> Color {
        guard let value else { return .secondary }
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .accentColor
    }

    private var detailLine: String {
        if model.computeSettings.provider.usesDocker {
            let host = model.hostRuntimeMetrics
            let plan = model.computeSettings.effectiveResources()
            let mac = String(format: L("Mac %.1f / %.0f GB · %d cores"), host.memoryUsedGiB, host.memoryTotalGiB, host.logicalCores)
            let share = model.computeSettings.provider.sizesVirtualMachine
                ? String(format: L("%@ uses up to %d CPUs and %d GB of it"), model.computeSettings.provider.title, plan.cpus, plan.memoryGiB)
                : L("Docker Desktop sets its own VM size")
            return "\(mac)\n\(share)"
        }
        if let metrics = model.vmRuntimeMetrics {
            return String(format: L("VM %.1f / %.1f GB · %d cores"), metrics.memoryUsedMiB / 1024, metrics.memoryTotalMiB / 1024, metrics.coreCount)
        }
        if let error = model.vmRuntimeMetricsError { return error }
        switch model.computeBackend.status {
        case .running: return L("Reading VM load…")
        case .stopped: return L("VM stopped · no live CPU/RAM data")
        case .starting, .stopping: return L("VM changing state…")
        case .unavailable, .error: return L("VM unavailable · no live CPU/RAM data")
        case .unknown: return L("Checking VM status…")
        }
    }
}

// MARK: - Status vocabulary

/// One wording and one colour per compute state, used everywhere.
enum ComputeStatusStyle {
    static func title(_ status: ComputeBackendStatus) -> String {
        switch status {
        case .running: return L("Compute running")
        case .stopped: return L("Compute stopped")
        case .starting: return L("Compute starting…")
        case .stopping: return L("Compute stopping…")
        case .unavailable: return L("Compute unavailable")
        case .error: return L("Compute error")
        case .unknown: return L("Checking compute…")
        }
    }

    /// Compact form for the sidebar footer.
    static func shortTitle(_ status: ComputeBackendStatus) -> String {
        switch status {
        case .running: return L("Compute · running")
        case .stopped: return L("Compute · stopped")
        case .starting: return L("Compute · starting")
        case .stopping: return L("Compute · stopping")
        case .unavailable: return L("Compute · unavailable")
        case .error: return L("Compute · error")
        case .unknown: return L("Compute · checking")
        }
    }

    static func tint(_ status: ComputeBackendStatus) -> Color {
        switch status {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error, .unavailable: return .red
        case .stopped, .unknown: return .secondary
        }
    }

    @MainActor
    static func canStart(_ model: WorkbenchModel) -> Bool {
        guard !model.isComputeBusy, !model.computeSettings.vmName.isEmpty else { return false }
        switch model.computeBackend.status {
        case .stopped, .unknown, .unavailable, .error: return true
        case .running, .starting, .stopping: return false
        }
    }

    @MainActor
    static func canStop(_ model: WorkbenchModel) -> Bool {
        if case .running = model.computeBackend.status { return !model.isComputeBusy }
        return false
    }
}
