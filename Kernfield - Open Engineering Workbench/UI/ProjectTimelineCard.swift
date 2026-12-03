//
//  ProjectTimelineCard.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Project overview: every geometry version, mesh, run, study job and export
/// in chronological order, with key figures. Same data as the phone and the report.
struct ProjectTimelineCard: View {
    @Bindable var model: WorkbenchModel
    @State private var entries: [TimelineEntry] = []
    @State private var filter = "all"
    @State private var showsAll = false

    private static let filters: [(id: String, title: String)] = [
        ("all", L("All")), ("geometry", L("Geometry")), ("cfd", "CFD"), ("fem", "FEM"),
        ("topo", L("Topology")), ("rocket", L("Rocket")), ("general", L("Other")),
    ]

    var body: some View {
        OverviewSection("Project timeline") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Show", selection: $filter) {
                    ForEach(Self.filters, id: \.id) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if model.projectBundleURL == nil {
                    Text("Save the project to record its timeline.")
                        .foregroundStyle(.secondary)
                } else if visible.isEmpty {
                    Text("No runs or exports yet. Meshes, solver runs, studies and exports appear here automatically.")
                        .foregroundStyle(.secondary)
                }
                ForEach(showsAll ? visible : Array(visible.prefix(25))) { entry in
                    row(entry)
                    Divider()
                }
                HStack {
                    if visible.count > 25 {
                        Button(showsAll ? L("Show fewer") : L("Show all \(visible.count)")) { showsAll.toggle() }
                    }
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { reload() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .task(id: model.projectBundleURL) {
            // Files change while runs finish; a light periodic reload is enough.
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var visible: [TimelineEntry] {
        filter == "all" ? entries : entries.filter { $0.module == filter }
    }

    private func reload() {
        entries = CompanionController.shared.timeline(limit: 1_000)
    }

    @ViewBuilder
    private func row(_ entry: TimelineEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(entry))
                .foregroundStyle(color(entry))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(entry.kindTitle).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if entry.title != entry.kindTitle {
                        Text(entry.title).font(.callout.weight(.medium))
                    }
                    Spacer()
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !entry.figures.isEmpty {
                    Text(entry.figures.map { "\($0.label) \($0.value)" }.joined(separator: " · "))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                if !entry.detail.isEmpty, entry.detail != entry.title {
                    Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func symbol(_ entry: TimelineEntry) -> String {
        switch entry.kind {
        case .geometry: return "cube"
        case .caseCreated: return "folder.badge.plus"
        case .mesh: return "square.grid.3x3"
        case .cfdRun: return "wind"
        case .femRun: return "arrow.down.to.line.compact"
        case .topoRun: return "scissors"
        case .rocketSizing: return "function"
        case .rocketRun: return "flame"
        case .queueJob: return "tray.full"
        case .export: return "film"
        case .report: return "doc.richtext"
        }
    }

    private func color(_ entry: TimelineEntry) -> Color {
        switch entry.outcome {
        case .success: return .green
        case .failed, .diverged: return .red
        case .cancelled: return .orange
        case .info: return .accentColor
        }
    }
}
