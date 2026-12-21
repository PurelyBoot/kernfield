//
//  STEPAssemblySelectionPanel.swift
//  Kernfield - Open Engineering Workbench
//
//  STEP import, step "choose parts": the assembly tree with a check box per
//  node, a 3D preview that shows only the included parts (plus mirrored
//  copies) and selects a part on click, and the mirror plane.
//

import SwiftUI

/// The STEP in 3D: every part as its own node, hidden when left out,
/// mirrored copies included; a click selects (or leaves out) a part.
struct STEPAssemblyPreviewPane: View {
    @Environment(WorkbenchModel.self) private var model
    let structure: STEPAssemblyStructure
    @Binding var selectedPath: String?
    @Binding var leaveOutOnClick: Bool
    @State private var fitRequest = 0

    private var selection: STEPAssemblySelection { model.pendingSTEPImport?.selection ?? STEPAssemblySelection() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("STEP model")
                    .font(.headline)
                Spacer()
                Button("Fit view", systemImage: "arrow.up.left.and.arrow.down.right") { fitRequest += 1 }
                    .controlSize(.small)
                    .help("Fit the camera to the parts that are shown")
            }
            STEPAssemblySceneView(
                structure: structure,
                selection: selection,
                selectedPath: selectedPath,
                fitRequest: fitRequest,
                onPickPart: { part in picked(part) }
            )
            .frame(minWidth: 380, minHeight: 360)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .accessibilityLabel(Text("3D view of the STEP parts"))
            Picker("Click in the view", selection: $leaveOutOnClick) {
                Text("Selects the part").tag(false)
                Text("Leaves the part out").tag(true)
            }
            .pickerStyle(.segmented)
            Text("Each part is shown on its own and coloured by main assembly; leaving one out hides it at once. The work mesh is generated only afterwards. Drag to rotate, click to pick.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func picked(_ part: Int) {
        guard part < structure.parts.count else { return }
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

    private var hiddenHelpers: [STEPAssemblyNode] {
        STEPAssemblySelection.suggestedHelperNodes(in: structure).filter { selection.isExcluded($0.path) }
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

            if !hiddenHelpers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: L("%d helper bodies left out by name (jigs, envelopes, rule templates)."), hiddenHelpers.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Show them again", systemImage: "eye") {
                        for node in hiddenHelpers {
                            model.pendingSTEPImport?.selection.setIncluded(true, path: node.path, in: structure)
                        }
                    }
                    .controlSize(.small)
                }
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
