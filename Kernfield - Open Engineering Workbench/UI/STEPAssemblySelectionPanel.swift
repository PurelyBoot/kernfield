//
//  STEPAssemblySelectionPanel.swift
//  Kernfield - Open Engineering Workbench
//
//  STEP import, step "choose parts": the assembly tree with a check box per
//  node, a 3D preview that shows only the included parts (plus mirrored
//  copies) and selects a part on click, and the mirror plane.
//

import SwiftUI

/// Keeps the visible preview STL in step with the selection: included parts
/// and mirrored copies, rewritten in the background after every change.
@MainActor
@Observable
final class STEPAssemblyPreviewController {
    private(set) var visibleSTLPath = ""
    private(set) var owners: [Int32] = []
    private(set) var isUpdating = false
    private var mesh: STEPAssemblyPreviewMesh?
    private var highlightCache: (path: String, generation: Int, triangles: [Int])?
    private var generation = 0
    private var lastKey: STEPAssemblySelection?
    private var files: [URL] = []

    func update(structure: STEPAssemblyStructure, selection: STEPAssemblySelection) {
        guard lastKey != selection else { return }
        lastKey = selection
        generation += 1
        let current = generation
        isUpdating = true
        let states = selection.partStates(in: structure)
        let plane = selection.mirrorPlane
        let loaded = mesh
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-step-visible-\(UUID().uuidString).stl")
        Task.detached(priority: .userInitiated) {
            let result: (STEPAssemblyPreviewMesh, [Int32])? = {
                guard let source = loaded ?? (try? STEPAssemblyPreviewMesh(structure: structure)) else { return nil }
                guard let owners = try? source.writeVisible(to: url, states: states, plane: plane) else { return nil }
                return (source, owners)
            }()
            await MainActor.run {
                guard self.generation == current else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.isUpdating = false
                guard let result else { return }
                self.mesh = result.0
                self.owners = result.1
                self.files.forEach { try? FileManager.default.removeItem(at: $0) }
                self.files = [url]
                self.visibleSTLPath = url.path
            }
        }
    }

    /// Triangles of the visible mesh that belong to `node` (capped: a
    /// highlight of the whole vehicle tells nothing and costs memory).
    func triangles(of node: STEPAssemblyNode?, limit: Int = 600_000) -> [Int] {
        guard let node, !node.partRange.isEmpty else { return [] }
        if let cache = highlightCache, cache.path == node.path, cache.generation == generation {
            return cache.triangles
        }
        let range = node.partRange
        var result: [Int] = []
        for (index, owner) in owners.enumerated() where range.contains(Int(owner)) {
            result.append(index)
            if result.count >= limit {
                result = []
                break
            }
        }
        highlightCache = (node.path, generation, result)
        return result
    }

    func part(ofVisibleTriangle triangle: Int) -> Int? {
        triangle >= 0 && triangle < owners.count ? Int(owners[triangle]) : nil
    }

    func cleanUp() {
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        files = []
    }
}

/// 3D preview of the included parts; a click selects (or leaves out) a part.
struct STEPAssemblyPreviewPane: View {
    @Environment(WorkbenchModel.self) private var model
    let structure: STEPAssemblyStructure
    @Binding var selectedPath: String?
    @Binding var leaveOutOnClick: Bool
    @State private var controller = STEPAssemblyPreviewController()

    private var selection: STEPAssemblySelection { model.pendingSTEPImport?.selection ?? STEPAssemblySelection() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview of the included parts")
                    .font(.headline)
                Spacer()
                if controller.isUpdating { ProgressView().controlSize(.small) }
            }
            Group {
                if controller.visibleSTLPath.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryPreviewView(
                        stlPath: controller.visibleSTLPath,
                        facePickEnabled: true,
                        highlightedTriangleIndices: controller.triangles(of: selectedPath.flatMap(structure.node(at:))),
                        onTrianglePicked: { triangle in picked(triangle) }
                    )
                }
            }
            .frame(minWidth: 380, minHeight: 360)
            Picker("Click in the view", selection: $leaveOutOnClick) {
                Text("Selects the part").tag(false)
                Text("Leaves the part out").tag(true)
            }
            .pickerStyle(.segmented)
            Text("The preview is coarse and in the file's own units. Mirrored copies are shown already.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { controller.update(structure: structure, selection: selection) }
        .onChange(of: selection) { _, newValue in controller.update(structure: structure, selection: newValue) }
        .onDisappear { controller.cleanUp() }
    }

    private func picked(_ triangle: Int) {
        guard let part = controller.part(ofVisibleTriangle: triangle), part < structure.parts.count else { return }
        let path = structure.parts[part].path
        if leaveOutOnClick {
            model.pendingSTEPImport?.selection.setIncluded(false, path: path, in: structure)
            selectedPath = nil
        } else {
            selectedPath = path
        }
    }
}

/// Assembly tree with include and mirror toggles, a search and the
/// suggestion to leave out construction helpers.
struct STEPAssemblyTreePanel: View {
    @Environment(WorkbenchModel.self) private var model
    let structure: STEPAssemblyStructure
    @Binding var selectedPath: String?
    @State private var search = ""

    private var selection: STEPAssemblySelection { model.pendingSTEPImport?.selection ?? STEPAssemblySelection() }

    private var includedPartCount: Int {
        selection.partStates(in: structure).filter(\.included).count
    }

    private var helperSuggestions: [STEPAssemblyNode] {
        STEPAssemblySelection.suggestedHelperNodes(in: structure).filter { !selection.isExcluded($0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Assembly")
                .font(.headline)
            Text(String(format: L("%d of %d parts included"), includedPartCount, structure.partCount))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Search parts", text: $search)
                .textFieldStyle(.roundedBorder)

            Group {
                if search.trimmingCharacters(in: .whitespaces).isEmpty {
                    List(structure.roots, children: \.children, selection: $selectedPath) { node in
                        row(node).tag(node.path)
                    }
                } else {
                    List(searchResults, selection: $selectedPath) { node in
                        row(node, showPath: true).tag(node.path)
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 260)

            if let node = selectedPath.flatMap(structure.node(at:)) {
                selectedNodeActions(node)
            }

            if !helperSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button(String(format: L("Leave out %d likely helper bodies"), helperSuggestions.count), systemImage: "eye.slash") {
                        for node in helperSuggestions {
                            model.pendingSTEPImport?.selection.setIncluded(false, path: node.path, in: structure)
                        }
                    }
                    Text(helperSuggestions.prefix(4).map(\.displayName).joined(separator: ", ")
                         + (helperSuggestions.count > 4 ? " …" : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text("Rule templates, clearance envelopes, view cones and similar construction bodies, found by name. Check the list.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var searchResults: [STEPAssemblyNode] {
        let needle = search.trimmingCharacters(in: .whitespaces).uppercased()
        var result: [STEPAssemblyNode] = []
        func visit(_ node: STEPAssemblyNode) {
            if result.count >= 500 { return }
            if node.name.uppercased().contains(needle) {
                var flat = node
                flat.children = nil
                result.append(flat)
            }
            node.children?.forEach(visit)
        }
        structure.roots.forEach(visit)
        return result
    }

    private func row(_ node: STEPAssemblyNode, showPath: Bool = false) -> some View {
        let excluded = selection.isExcluded(node.path)
        let mirrored = !excluded && selection.isMirrored(node.path)
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(
                get: { !excluded },
                set: { model.pendingSTEPImport?.selection.setIncluded($0, path: node.path, in: structure) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(systemName: node.isPart ? "cube" : "shippingbox")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(node.displayName)
                    .strikethrough(excluded)
                    .foregroundStyle(excluded ? .secondary : .primary)
                    .lineLimit(1)
                if showPath {
                    Text(node.path).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if mirrored {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .foregroundStyle(.tint)
                    .help("Mirrored across the mirror plane")
            }
        }
    }

    private func selectedNodeActions(_ node: STEPAssemblyNode) -> some View {
        let excluded = selection.isExcluded(node.path)
        let mirrored = selection.isMirrored(node.path)
        return VStack(alignment: .leading, spacing: 6) {
            Text(node.displayName)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            HStack(spacing: 8) {
                Button(excluded ? "Include" : "Leave out", systemImage: excluded ? "eye" : "eye.slash") {
                    model.pendingSTEPImport?.selection.setIncluded(excluded, path: node.path, in: structure)
                }
                Button(mirrored ? "Don't mirror" : "Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                    model.pendingSTEPImport?.selection.setMirrored(!mirrored, path: node.path, in: structure)
                }
                .disabled(excluded)
                if let dot = node.path.lastIndex(of: ".") {
                    Button("Parent", systemImage: "arrow.up") {
                        selectedPath = String(node.path[..<dot])
                    }
                    .help("Select the assembly this part belongs to")
                }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }
}

/// Mirror plane: orientation and position (in mm after the unit scale).
struct STEPMirrorPlaneBox: View {
    @Environment(WorkbenchModel.self) private var model
    let unitScale: Double

    private var plane: STEPMirrorPlane { model.pendingSTEPImport?.selection.mirrorPlane ?? STEPMirrorPlane() }
    private var mirroredCount: Int { model.pendingSTEPImport?.selection.mirroredPaths.count ?? 0 }

    var body: some View {
        GroupBox("Mirror plane") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Parts marked “Mirror” are added a second time on the other side of this plane, e.g. a half-modelled car.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Plane", selection: Binding(
                    get: { plane.axis },
                    set: { model.pendingSTEPImport?.selection.mirrorPlane.axis = $0 }
                )) {
                    ForEach(STEPMirrorPlane.Axis.allCases) { axis in
                        Text(verbatim: axis.planeTitle).tag(axis)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Position")
                    Spacer()
                    TextField("mm", value: Binding(
                        get: { plane.offset * unitScale },
                        set: { model.pendingSTEPImport?.selection.mirrorPlane.offset = $0 / max(unitScale, 1e-12) }
                    ), format: .number.precision(.fractionLength(0...3)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    Text(verbatim: "mm").foregroundStyle(.secondary)
                }
                Text(mirroredCount == 0
                     ? L("No part is mirrored yet: select one in the list and choose “Mirror”.")
                     : String(format: L("%d nodes mirrored."), mirroredCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}
