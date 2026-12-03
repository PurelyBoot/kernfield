//
//  ProjectReportCard.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Opens the report options from anywhere (File → Export Report…).
@MainActor @Observable
final class ProjectReportPresenter {
    static let shared = ProjectReportPresenter()
    var isPresentingOptions = false
    var isExporting = false
    var lastResult: String = ""
    /// The PDF written last, for Open / Show in Finder / Save copy.
    var lastURL: URL?

    /// Save panel for a copy outside the project (e.g. for the team drive).
    func saveCopy() {
        guard let source = lastURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = source.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: source, to: target)
            lastResult = L("Copy saved: \(target.path)")
        } catch {
            lastResult = error.localizedDescription
        }
    }
}

/// Project overview card: create the PDF report with the chosen sections.
struct ProjectReportCard: View {
    @Bindable var model: WorkbenchModel
    @Bindable var presenter = ProjectReportPresenter.shared

    var body: some View {
        OverviewSection("Report") {
            VStack(alignment: .leading, spacing: 8) {
                Text("A PDF with title page, contents, geometry, every module's settings, key figures, views and charts, studies with GCI, validation and the project timeline — e.g. for a design presentation.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Export report…", systemImage: "doc.richtext") { presenter.isPresentingOptions = true }
                        .disabled(model.projectBundleURL == nil || presenter.isExporting)
                        .accessibilityLabel(Text("Export the project report as PDF"))
                    if presenter.isExporting { ProgressView().controlSize(.small) }
                    if let url = presenter.lastURL, !presenter.isExporting {
                        Button("Open", systemImage: "doc.viewfinder") { NSWorkspace.shared.open(url) }
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Button("Save copy…", systemImage: "square.and.arrow.down") { presenter.saveCopy() }
                    }
                }
                if !presenter.lastResult.isEmpty {
                    Text(presenter.lastResult).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                if model.projectBundleURL == nil {
                    Text("Save the project first.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

struct ProjectReportOptionsSheet: View {
    @Bindable var model: WorkbenchModel
    @Bindable var settings = ReportSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Sections") {
                    ForEach(ReportOptions.Section.allCases) { section in
                        Toggle(section.title, isOn: Binding(
                            get: { settings.options.sections.contains(section) },
                            set: { on in
                                if on { settings.options.sections.insert(section) } else { settings.options.sections.remove(section) }
                            }
                        ))
                    }
                }
                Section("Runs in the report") {
                    Picker("Runs in the report", selection: $settings.options.runs) {
                        ForEach(ReportOptions.Runs.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
                Section("Title page") {
                    TextField("Author", text: $settings.options.author)
                    TextField("Team (e.g. Formula Student team name)", text: $settings.options.team)
                    HStack {
                        Text(settings.options.logoPath.isEmpty ? L("No logo") : URL(fileURLWithPath: settings.options.logoPath).lastPathComponent)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("Choose logo…", systemImage: "photo") { chooseLogo() }
                            .accessibilityLabel(Text("Choose a logo image for the title page"))
                        if !settings.options.logoPath.isEmpty {
                            Button("Remove", systemImage: "xmark.circle") { settings.options.logoPath = "" }
                                .labelStyle(.iconOnly)
                                .accessibilityLabel(Text("Remove the logo"))
                        }
                    }
                    Text("The report follows the app language (Settings → Interface).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create PDF", systemImage: "doc.richtext") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(settings.options.sections.isEmpty || model.projectBundleURL == nil)
                    .accessibilityLabel(Text("Create the PDF report"))
            }
            .padding(16)
        }
        .frame(width: 480, height: 720)
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.options.logoPath = url.path
        }
    }

    private func create() {
        let presenter = ProjectReportPresenter.shared
        let options = settings.options
        dismiss()
        presenter.isExporting = true
        presenter.lastResult = L("Creating report…")
        Task {
            do {
                let url = try await ProjectReportExporter.export(model: model, options: options)
                presenter.lastURL = url
                presenter.lastResult = L("Report saved in the project: exports/Report/\(url.lastPathComponent)")
                model.statusMessage = presenter.lastResult
                NSWorkspace.shared.open(url)
            } catch {
                presenter.lastResult = error.localizedDescription
            }
            presenter.isExporting = false
        }
    }
}
