//
//  ProjectOverviewView.swift
//  Kernfield - Open Engineering Workbench
//
//  The project home: name and location, the engineering flow with what
//  each stage holds, the recorded cases, the report and the timeline.
//  Compute state and the module list live in the sidebar, not here.
//

import AppKit
import SwiftUI

struct ProjectOverviewView: View {
    @Bindable var model: WorkbenchModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                header
                RunHistoryCard(model: model).id(model.project.id)
                flowStrip
                casesSection
                ProjectReportCard(model: model)
                ProjectTimelineCard(model: model)
                ProjectBackupsCard(model: model)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 1040, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            KernfieldBrandMark()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.project.name)
                    .font(.largeTitle.weight(.semibold))
                    .lineLimit(1)
                Text(locationLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.projectBundleURL?.path ?? "")
            }
            Spacer(minLength: 12)
            if model.projectBundleURL != nil {
                Button("Show in Finder", systemImage: "folder") {
                    model.revealProjectInFinder()
                }
            } else {
                Button("Save Project…", systemImage: "square.and.arrow.down") {
                    model.isPresentingNewProjectSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var locationLine: String {
        guard let url = model.projectBundleURL else { return L("Not saved yet") }
        return url.deletingLastPathComponent().lastPathComponent + " › " + url.lastPathComponent
    }

    // MARK: Flow

    private var flowStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Workflow")
                .font(.headline)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 0) { flowStages(arrows: true) }
                VStack(alignment: .leading, spacing: 10) { flowStages(arrows: false) }
            }
        }
    }

    @ViewBuilder
    private func flowStages(arrows: Bool) -> some View {
        let stages = flowStageModels
        ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
            FlowStageButton(stage: stage) { model.selection = stage.destination }
                .frame(minWidth: 200, maxWidth: .infinity)
            if arrows, index < stages.count - 1 {
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 28)
                    .padding(.top, 30)
                    .accessibilityHidden(true)
            }
        }
    }

    private var flowStageModels: [FlowStage] {
        let parts = model.project.geometryReferences.count
        let simulate = cases(in: .simulate)
        let optimize = cases(in: .optimize)
        let firstSimulate = model.sidebarModuleGroups.first { $0.group == .simulate }?.rows.first?.item ?? .project
        let firstOptimize = model.sidebarModuleGroups.first { $0.group == .optimize }?.rows.first?.item ?? .project
        return [
            FlowStage(
                id: "model", title: L("Model"), systemImage: "square.stack.3d.up",
                fact: parts == 0 ? L("No parts yet") : L("\(parts) part(s)"),
                action: parts == 0 ? L("Import geometry") : L("Open geometry"),
                isDone: parts > 0, destination: .geometry
            ),
            FlowStage(
                id: "simulate", title: L("Simulate"), systemImage: "wind",
                fact: simulate.isEmpty ? L("No cases yet") : caseFact(simulate),
                action: simulate.isEmpty ? L("Set up a case") : L("Continue"),
                isDone: simulate.contains { $0.status == .completed }, destination: lastModule(of: simulate) ?? firstSimulate
            ),
            FlowStage(
                id: "optimize", title: L("Optimize"), systemImage: "arrow.triangle.branch",
                fact: optimize.isEmpty ? L("Nothing optimized yet") : caseFact(optimize),
                action: optimize.isEmpty ? L("Improve the design") : L("Continue"),
                isDone: optimize.contains { $0.status == .completed }, destination: lastModule(of: optimize) ?? firstOptimize
            ),
        ]
    }

    private func cases(in group: SidebarGroup) -> [AnalysisRecord] {
        model.project.analyses.filter { SidebarGroup.group(forModuleID: $0.moduleID) == group }
    }

    private func caseFact(_ records: [AnalysisRecord]) -> String {
        let completed = records.filter { $0.status == .completed }.count
        return L("\(records.count) case(s) · \(completed) completed")
    }

    private func lastModule(of records: [AnalysisRecord]) -> SidebarItem? {
        records.last.map { .module($0.moduleID) }
    }

    // MARK: Cases

    private var casesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cases")
                .font(.headline)
            if model.project.analyses.isEmpty {
                Text("Cases you set up in CFD, FEM or another module appear here with their geometry and state.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    let records = Array(model.project.analyses.reversed())
                    ForEach(records) { record in
                        CaseRow(model: model, record: record)
                        if record.id != records.last?.id {
                            Divider().padding(.leading, 48)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.background.secondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.separator)
                )
            }
        }
    }
}

// MARK: - Section

/// Titled block of the project overview (headline + content, no box).
struct OverviewSection<Content: View>: View {
    var title: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Flow stage

private struct FlowStage: Identifiable {
    var id: String
    var title: String
    var systemImage: String
    var fact: String
    var action: String
    var isDone: Bool
    var destination: SidebarItem
}

private struct FlowStageButton: View {
    let stage: FlowStage
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: stage.systemImage)
                        .font(.title3)
                        .foregroundStyle(stage.isDone ? Color.accentColor : .secondary)
                        .frame(width: 24)
                    Text(stage.title)
                        .font(.headline)
                    Spacer(minLength: 0)
                    if stage.isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel(L("complete"))
                    }
                }
                Text(stage.fact)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 3) {
                    Text(stage.action)
                    Image(systemName: "arrow.right")
                        .offset(x: isHovered ? 2 : 0)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.accentColor)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered ? AnyShapeStyle(.background.tertiary) : AnyShapeStyle(.background.secondary))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.separator)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering }
        }
        .accessibilityLabel(Text(verbatim: "\(stage.title): \(stage.fact). \(stage.action)"))
    }
}

// MARK: - Case row

private struct CaseRow: View {
    @Bindable var model: WorkbenchModel
    let record: AnalysisRecord
    @State private var isHovered = false

    var body: some View {
        Button {
            model.selection = .module(record.moduleID)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                CaseStatusLabel(status: record.status)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(isHovered ? Color.primary.opacity(0.04) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L("Open in \(moduleTitle)"))
        .contextMenu {
            Button("Open in \(moduleTitle)", systemImage: "arrow.right.circle") {
                model.selection = .module(record.moduleID)
            }
            if let path = record.resolvedCasePath {
                Button("Show Case Folder in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                Button("Copy Case Path", systemImage: "doc.on.doc") { copy(path) }
            }
            if let hash = record.geometrySHA256 {
                Button("Copy Geometry SHA-256", systemImage: "number") { copy(hash) }
            }
        }
    }

    private var moduleTitle: String {
        model.moduleRegistry.module(id: record.moduleID)?.title ?? record.moduleID
    }

    private var symbol: String {
        model.sidebarModuleRows.first { $0.item == .module(record.moduleID) }?.systemImage ?? "doc"
    }

    private var subtitle: String {
        var parts = [moduleTitle]
        if let geometry = model.project.geometryReferences.first(where: { $0.id == record.geometryID }) {
            parts.append(geometry.displayName)
        }
        if let date = record.lastRunAt {
            parts.append(date.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Small coloured state label for a recorded case.
struct CaseStatusLabel: View {
    let status: AnalysisStatus

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(title)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private var title: String {
        switch status {
        case .draft: return L("Draft")
        case .ready: return L("Ready to run")
        case .running: return L("Running")
        case .completed: return L("Completed")
        case .failed: return L("Failed")
        }
    }

    private var tint: Color {
        switch status {
        case .draft: return .secondary
        case .ready: return .blue
        case .running: return .orange
        case .completed: return .green
        case .failed: return .red
        }
    }
}
