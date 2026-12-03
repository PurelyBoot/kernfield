//
//  ScriptModuleSharingViews.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A module waiting for the user's review (or the reason it cannot be installed).
struct ScriptModuleInstallRequest: Identifiable {
    let id = UUID()
    var contents: ScriptModulePackageContents?
    var error: String?
    /// Where it came from, for the sheet title ("Gallery", file name …).
    var origin: String
}

enum ScriptModuleImport {
    static let archiveType = UTType(filenameExtension: ScriptModulePackage.archiveExtension, conformingTo: .zip) ?? .zip

    /// True for files and folders Kernfield can install as a module.
    static func accepts(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix("." + ScriptModulePackage.archiveExtension) || name.hasSuffix(".zip")
            || url.pathExtension == ScriptModuleManifest.folderExtension
    }

    static func request(for url: URL) -> ScriptModuleInstallRequest {
        do {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            let contents = isDirectory.boolValue
                ? try ScriptModulePackage.inspect(folder: url)
                : try ScriptModulePackage.inspect(archive: url)
            return .init(contents: contents, origin: url.lastPathComponent)
        } catch {
            return .init(error: error.localizedDescription, origin: url.lastPathComponent)
        }
    }

    @MainActor
    static func chooseSource() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L("Install module from file")
        panel.message = L("Choose a .kfmod / .zip archive or a .kfmodule folder.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [archiveType, .zip, .folder]
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension WorkbenchModel {
    /// Double-click / drop of a module archive or folder: review before installing.
    func openUserModulePackage(_ url: URL) {
        pendingUserModuleInstall = ScriptModuleImport.request(for: url)
    }
}

/// Shows what would be installed: command, files, warnings. Installs untrusted.
struct ScriptModuleInstallReviewView: View {
    let request: ScriptModuleInstallRequest
    let installed: [ScriptModuleLibrary.Entry]
    let onFinish: (String?) -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: L("Install module · %@"), request.origin))
                .font(.title3.weight(.semibold))
            if let message = request.error ?? error {
                Label(message, systemImage: "xmark.octagon")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let contents = request.contents {
                details(contents)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                if let contents = request.contents {
                    let existing = installed.first { $0.manifest?.id == contents.manifest.id }
                    Button(existing == nil ? L("Install") : L("Replace installed version"), systemImage: "square.and.arrow.down") {
                        do {
                            try ScriptModulePackage.install(contents, replacing: existing != nil)
                            onFinish(String(format: L("Installed “%@”. It is not allowed yet: open it in the sidebar and allow it before the first run."),
                                            contents.manifest.title))
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 600, maxWidth: 720)
    }

    @ViewBuilder
    private func details(_ contents: ScriptModulePackageContents) -> some View {
        let m = contents.manifest
        let existing = installed.first { $0.manifest?.id == m.id }?.manifest
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow { Text("Title").foregroundStyle(.secondary); Text(verbatim: m.title) }
            GridRow { Text("Id").foregroundStyle(.secondary); Text(verbatim: m.id).monospaced() }
            GridRow { Text("Version").foregroundStyle(.secondary); Text(verbatim: versionText(m.version, existing: existing)) }
            GridRow { Text("Author").foregroundStyle(.secondary); Text(verbatim: m.author ?? "–") }
            GridRow { Text("Runs").foregroundStyle(.secondary); Text(m.runtime == .mac ? L("on this Mac with your user rights") : L("in the compute container")) }
        }
        .font(.callout)
        VStack(alignment: .leading, spacing: 4) {
            Text("Command").font(.callout.weight(.semibold))
            Text(verbatim: m.command.joined(separator: " "))
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(String(format: L("Files (%d, %@)"), contents.files.count,
                        ByteCountFormatter.string(fromByteCount: Int64(contents.totalBytes), countStyle: .file)))
                .font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(contents.files, id: \.path) { file in
                        HStack {
                            Text(verbatim: file.path).monospaced()
                            if file.isExecutable { Text("executable").foregroundStyle(.orange) }
                            Spacer()
                            Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
            .frame(maxHeight: 160)
        }
        ForEach(contents.warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("The module runs this command with your user rights. It is installed as not allowed; Kernfield asks before its first run. Only install modules from people you trust.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func versionText(_ version: String?, existing: ScriptModuleManifest?) -> String {
        let new = version ?? "–"
        guard let existing else { return new }
        return String(format: L("%@ (installed: %@)"), new, existing.version ?? "–")
    }
}

/// Exports a module as `.kfmod` and offers the share sheet and "Save as…".
struct ScriptModuleShareView: View {
    let folder: URL
    let onDone: () -> Void
    @State private var report: ScriptModuleExportReport?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: L("Share module · %@"), folder.lastPathComponent))
                .font(.title3.weight(.semibold))
            if let error {
                Label(error, systemImage: "xmark.octagon").foregroundStyle(.red)
            }
            if let report {
                Text(String(format: L("%d files in %@"), report.included.count, report.archive.lastPathComponent))
                    .font(.callout)
                Text(verbatim: report.included.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !report.excluded.isEmpty {
                    Text(String(format: L("Left out (logs, caches, hidden files, symbolic links): %@"), report.excluded.joined(separator: ", ")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !report.personalPathFiles.isEmpty {
                    Label(String(format: L("These files still contain a personal path such as /Users/<name>: %@. Check them before sharing."),
                                 report.personalPathFiles.joined(separator: ", ")), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Done", role: .cancel) { onDone() }
                    .keyboardShortcut(.cancelAction)
                if let report {
                    Button("Save as…", systemImage: "square.and.arrow.down") { save(report.archive) }
                    ShareLink(item: report.archive) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 560, maxWidth: 680)
        .onAppear(perform: build)
    }

    private func build() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("KernfieldModuleShare-\(UUID().uuidString)", isDirectory: true)
            report = try ScriptModulePackage.export(folder: folder, to: directory)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(_ archive: URL) {
        let panel = NSSavePanel()
        panel.title = L("Save module archive")
        panel.nameFieldStringValue = archive.lastPathComponent
        panel.allowedContentTypes = [ScriptModuleImport.archiveType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: archive, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Browse the shared-module index. Nothing is loaded until the user asks.
struct ScriptModuleGalleryView: View {
    let model: WorkbenchModel
    let onDone: () -> Void
    @AppStorage(ScriptModuleGallery.indexURLKey) private var indexURLText = ScriptModuleGallery.defaultIndexURL.absoluteString
    @State private var index: ScriptModuleGalleryIndex?
    @State private var isLoading = false
    @State private var busyID: String?
    @State private var error: String?
    @State private var request: ScriptModuleInstallRequest?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Module gallery").font(.title3.weight(.semibold))
            Text("Shared script modules from a public index. Kernfield contacts the address below only when you press Load or Install. Downloads must be HTTPS and match the SHA-256 in the index; installed modules still need your OK before they run.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Index address", text: $indexURLText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                Button("Default", systemImage: "arrow.uturn.backward") {
                    indexURLText = ScriptModuleGallery.defaultIndexURL.absoluteString
                }
                .help(L("Reset to the default index address"))
                Button(index == nil ? L("Load") : L("Reload"), systemImage: "arrow.down.circle") { load() }
                    .disabled(isLoading)
            }
            if isLoading { ProgressView().controlSize(.small) }
            if let error {
                Label(error, systemImage: "xmark.octagon").foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let index {
                ForEach(index.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if index.modules.isEmpty {
                    Text("The index lists no modules.").foregroundStyle(.secondary)
                }
                List(index.modules) { entry in
                    row(entry)
                }
                .frame(minHeight: 240)
            }
            HStack {
                Spacer()
                Button("Done", role: .cancel) { onDone() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 720, minHeight: 360)
        .sheet(item: $request) { request in
            ScriptModuleInstallReviewView(request: request, installed: model.userModuleEntries) { result in
                self.request = nil
                if let result {
                    message = result
                    model.reloadUserModules()
                }
            }
        }
    }

    private func row(_ entry: ScriptModuleGalleryIndex.Entry) -> some View {
        let status = ScriptModuleGallery.status(of: entry, installed: model.userModuleEntries)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title).font(.callout.weight(.semibold))
                Text(verbatim: entry.description).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(String(format: L("%@ · version %@ · %@"), entry.id, entry.version, entry.author.isEmpty ? "–" : entry.author))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .notInstalled:
                Button("Install…", systemImage: "square.and.arrow.down") { fetch(entry) }
                    .disabled(busyID != nil)
            case .updateAvailable(let installed, let available):
                Button(String(format: L("Update %@ → %@…"), installed, available), systemImage: "arrow.up.circle") { fetch(entry) }
                    .disabled(busyID != nil)
            case .installed(let version):
                Label(String(format: L("Installed (%@)"), version), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            case .needsNewerKernfield(let schema):
                Text(String(format: L("Needs a newer Kernfield (schema %d)"), schema))
                    .font(.caption).foregroundStyle(.orange)
            }
            if busyID == entry.id { ProgressView().controlSize(.small) }
        }
    }

    private func load() {
        guard let url = URL(string: indexURLText.trimmingCharacters(in: .whitespaces)) else {
            error = String(format: L("Only HTTPS addresses are allowed: %@"), indexURLText); return
        }
        isLoading = true
        error = nil
        Task {
            do {
                index = try await ScriptModuleGallery.loadIndex(from: url)
            } catch {
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func fetch(_ entry: ScriptModuleGalleryIndex.Entry) {
        busyID = entry.id
        error = nil
        Task {
            do {
                let contents = try await ScriptModuleGallery.download(entry)
                request = .init(contents: contents, origin: L("Gallery"))
            } catch {
                self.error = error.localizedDescription
            }
            busyID = nil
        }
    }
}
