//
//  UserModulesSettingsSection.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Settings → Modules: create, reload, allow and find user modules.
struct UserModulesSettingsSection: View {
    let model: WorkbenchModel
    @State private var newName = ""
    @State private var message: String?
    @State private var installRequest: ScriptModuleInstallRequest?
    @State private var shareFolder: URL?
    @State private var isShowingGallery = false

    var body: some View {
        Section("Modules") {
            Text("Add your own tools without rebuilding Kernfield: a module is a folder with module.json (inputs, command) and a script, e.g. Python. Kernfield builds the input form, runs the script and shows its figures, tables, charts and files. New modules appear in the sidebar after Reload.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Name of the new module", text: $newName)
                Button("New module from template", systemImage: "plus.square.on.square") {
                    do {
                        let folder = try ScriptModuleTemplate.create(named: newName.trimmingCharacters(in: .whitespaces))
                        model.reloadUserModules()
                        NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent("main.py")])
                        message = L("Created \(folder.lastPathComponent). Open it in the sidebar, allow it once and press Run.")
                        newName = ""
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
            HStack {
                Button("Reload", systemImage: "arrow.clockwise") { model.reloadUserModules() }
                Button("Open modules folder", systemImage: "folder") {
                    let folder = ScriptModuleLibrary.defaultDirectory
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
            HStack {
                Button("Install from file…", systemImage: "square.and.arrow.down") {
                    if let url = ScriptModuleImport.chooseSource() { installRequest = ScriptModuleImport.request(for: url) }
                }
                Button("Gallery…", systemImage: "square.grid.2x2") { isShowingGallery = true }
            }
            Text("Install accepts .kfmod / .zip archives and .kfmodule folders; you can also drop them onto the Kernfield window or double-click a .kfmod file. You review the command and files first; a new module stays blocked until you allow it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let message {
                Text(message).font(.caption)
            }
            ForEach(model.userModuleEntries, id: \.folder) { entry in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: entry.manifest == nil ? "exclamationmark.triangle" : (ScriptModuleLibrary.isTrusted(entry) ? "checkmark.shield" : "lock.shield"))
                        .foregroundStyle(entry.manifest == nil ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.manifest?.title ?? entry.folder.lastPathComponent)
                        Text(entry.error ?? entry.folder.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(entry.error == nil ? Color.secondary : Color.orange)
                    }
                    Spacer()
                    if entry.manifest != nil {
                        Button("Share…", systemImage: "square.and.arrow.up") { shareFolder = entry.folder }
                    }
                    if entry.manifest != nil, ScriptModuleLibrary.isTrusted(entry) {
                        Button("Revoke", systemImage: "hand.raised.slash") {
                            ScriptModuleLibrary.setTrusted(false, entry: entry)
                            model.reloadUserModules()
                        }
                    }
                }
            }
        }
        .onAppear {
            if model.userModuleEntries.isEmpty { model.reloadUserModules() }
        }
        .sheet(item: $installRequest) { request in
            ScriptModuleInstallReviewView(request: request, installed: model.userModuleEntries) { result in
                installRequest = nil
                if let result {
                    message = result
                    model.reloadUserModules()
                }
            }
        }
        .sheet(item: Binding(get: { shareFolder.map(ShareTarget.init) }, set: { shareFolder = $0?.folder })) { target in
            ScriptModuleShareView(folder: target.folder) { shareFolder = nil }
        }
        .sheet(isPresented: $isShowingGallery) {
            ScriptModuleGalleryView(model: model) { isShowingGallery = false }
        }
    }
}

private struct ShareTarget: Identifiable {
    var folder: URL
    var id: URL { folder }
}
