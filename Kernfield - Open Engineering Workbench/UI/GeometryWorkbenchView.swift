//
//  GeometryWorkbenchView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Project-level geometry hub shared by CFD, FEM, Thermal, Topo-Opt, and later modules.
struct GeometryWorkbenchView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var isPresentingCADStudio = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            if isPresentingCADStudio {
                // The studio is a workspace of its own: edge to edge, its
                // title bar carries the way back to Geometry.
                CADStudioView {
                    leaveCADStudio()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Geometry")
                        .font(.largeTitle.weight(.semibold))
                    Text("Multiple parts per project — activate one for solvers, assign others in Thermal / CFD")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)

                Divider()

                ScrollView {
                    content
                        .padding(28)
                        .frame(maxWidth: 960, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $model.isPresentingSTEPImportSheet, onDismiss: {
            if model.stepImportJob?.stage == .preview {
                model.cancelSTEPImportJob()
            } else if model.pendingSTEPImport != nil, !model.isSTEPTessellationBusy {
                model.cancelPendingSTEPImport()
            }
        }) {
            if let pending = model.pendingSTEPImport {
                STEPImportSheet(pending: pending)
                    .environment(model)
            } else if let job = model.stepImportJob {
                STEPImportPreviewProgressSheet(job: job)
                    .environment(model)
            }
        }
        .alert(
            "STEP import failed",
            isPresented: Binding(
                get: { model.stepImportFailure != nil },
                set: { if !$0 { model.stepImportFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.stepImportFailure = nil }
        } message: {
            Text(model.stepImportFailure ?? "")
        }
        .onAppear { openRequestedCADStudio() }
        .onChange(of: model.cadStudioRequested) { _, _ in openRequestedCADStudio() }
        .onChange(of: model.cadStudioCloseRequested) { _, requested in
            guard requested else { return }
            model.cadStudioCloseRequested = false
            if isPresentingCADStudio { leaveCADStudio() }
        }
        .onChange(of: isPresentingCADStudio) { _, isStudio in
            guard isStudio else { return }
            DispatchQueue.main.async { KernfieldMainWindowSizer.shared.enterCADStudio() }
        }
        .onDisappear {
            // Leaving Geometry via the sidebar also closes the studio.
            if isPresentingCADStudio { leaveCADStudio() }
        }
    }

    /// Topo-Opt "Open in CAD" asks for the studio from another module.
    private func openRequestedCADStudio() {
        guard model.cadStudioRequested else { return }
        model.cadStudioRequested = false
        isPresentingCADStudio = true
    }

    private func leaveCADStudio() {
        isPresentingCADStudio = false
        DispatchQueue.main.async { KernfieldMainWindowSizer.shared.leaveCADStudio() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            GeometryStartPanel(
                openCAD: { isPresentingCADStudio = true },
                importGeometry: { model.importGeometry() },
                isImportDisabled: model.projectBundleURL == nil
            )

            GroupBox("Printed part from .bgcode / .gcode") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Activate the part you sliced, then open its .bgcode or .gcode. Kernfield reads walls, infill and material from the print file, lays the print onto the active part and takes over loads, supports and preserved faces. Support, skirt and purge lines are left out.")
                        .foregroundStyle(.secondary)
                    Button("Open .bgcode / .gcode…", systemImage: "printer") {
                        model.importGeometry(allowedExtensions: ["bgcode", "gcode"])
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.projectBundleURL == nil || model.isComputeBusy)
                    Text("FEM then calculates with the real plastic content of every cell. The stiffness of infill is an estimate (density to the power of 1.5); test a printed part before relying on it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if !model.project.geometryReferences.isEmpty {
                GroupBox("Parts") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Activate a part for the shared workspace preview. FEM and CFD also remember their own selected part in each module.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(model.project.geometryReferences) { reference in
                                    let active = model.isActiveGeometryReference(reference)
                                    Button {
                                        model.activateGeometryReference(reference)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(reference.displayName)
                                                .font(.callout.monospaced())
                                                .lineLimit(1)
                                            if let hint = reference.formatHint {
                                                Text(reference.masterRelativePath == nil ? hint.uppercased() : L("STEP master · STL work mesh"))
                                                    .font(.caption2)
                                                    .foregroundStyle(active ? Color.primary.opacity(0.8) : .secondary)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(active ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(active ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .help(active ? "Active part" : "Activate part")
                                    .contextMenu {
                                        Button("Activate", systemImage: "checkmark.circle") {
                                            model.activateGeometryReference(reference)
                                        }
                                        if reference.masterRelativePath != nil {
                                            Button("Edit in CAD", systemImage: "cube.transparent") { model.editGeometryInCAD(reference) }
                                                .disabled(model.isSTEPImportRunning)
                                        }
                                        Button("Remove and move files to Trash", role: .destructive) {
                                            model.removeGeometryReference(reference)
                                        }
                                        if reference.formatHint == "step" || reference.formatHint == "stl" {
                                            Button("Separate disconnected objects", systemImage: "square.split.2x1") {
                                                model.separateGeometryObjects(reference)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if let active = model.project.geometryReferences.first(where: { model.isActiveGeometryReference($0) }) {
                            HStack {
                                if active.formatHint == "step" || active.formatHint == "stl" {
                                    Button("Separate objects", systemImage: "square.split.2x1") { model.separateGeometryObjects(active) }
                                        .disabled(model.isGeometrySplitBusy)
                                }
                                if active.masterRelativePath != nil {
                                    Button("Edit in CAD", systemImage: "cube.transparent") { model.editGeometryInCAD(active) }
                                        .disabled(model.isSTEPImportRunning)
                                        .help("Opens a copy of the STEP in the CAD studio. This part stays unchanged; the edited one is added as a new part.")
                                }
                                Button("Remove selected object", role: .destructive) {
                                    model.removeGeometryReference(active)
                                }
                                .help("Also moves its files in the project's geometry folder to the Trash, unless another part still uses them")
                                .disabled(model.isGeometrySplitBusy)
                                if model.isGeometrySplitBusy { ProgressView().controlSize(.small) }
                            }
                        }

                        if let box = model.geometryBoundingBox {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                GridRow {
                                    Text("Size").foregroundStyle(.secondary)
                                    Text(box.sizeDescriptionMillimetres)
                                }
                                GridRow {
                                    Text("Triangles").foregroundStyle(.secondary)
                                    Text("\(model.geometryTriangleCount.formatted())")
                                }
                                GridRow {
                                    Text("Path").foregroundStyle(.secondary)
                                    Text(model.importedGeometryPath)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                        } else if !model.geometryAnalysisText.isEmpty {
                            Text(model.geometryAnalysisText)
                                .foregroundStyle(.secondary)
                        }

                        if model.project.geometryReferences.contains(where: {
                            model.isActiveGeometryReference($0) && $0.masterRelativePath != nil
                        }) {
                            Divider().padding(.vertical, 4)
                            STEPRetessellatePanel()
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if !model.importedGeometryPath.isEmpty {
                GroupBox("Preview") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Active part preview. Orbit with trackpad/mouse.")
                            .foregroundStyle(.secondary)
                        GeometryPreviewView(
                            stlPath: model.importedGeometryPath,
                            domain: nil,
                            flowDirection: model.cfdSettings.flowDirection,
                            inletVelocity: model.cfdSettings.inletVelocity
                        )
                        .frame(height: 320)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

private struct GeometryStartPanel: View {
    let openCAD: () -> Void
    let importGeometry: () -> Void
    let isImportDisabled: Bool

    var body: some View {
        HStack(spacing: 14) {
            GeometryStartCard(
                title: L("Design in CAD"),
                detail: L("Open the parametric design studio with parts, levels and feature history."),
                icon: "cube.transparent",
                isPrimary: false,
                buttonTitle: L("Open CAD studio"),
                action: openCAD,
                maturity: .beta
            )
            GeometryStartCard(
                title: L("Import geometry"),
                detail: L("Add another STEP or STL part to the project. Imported parts remain available alongside CAD parts."),
                icon: "square.and.arrow.down",
                isPrimary: true,
                buttonTitle: L("Import STEP / STL…"),
                action: importGeometry,
                disabled: isImportDisabled
            )
        }
    }
}

private struct GeometryStartCard: View {
    let title: String
    let detail: String
    let icon: String
    /// One prominent button per screen: importing is the common path.
    let isPrimary: Bool
    let buttonTitle: String
    let action: () -> Void
    var disabled = false
    var maturity: ModuleMaturity? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            HStack(spacing: 6) {
                Text(title).font(.headline)
                if let maturity { ModuleMaturityBadge(maturity: maturity) }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 3)
            if isPrimary {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .disabled(disabled)
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .disabled(disabled)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
    }
}

// MARK: - STEP import sheet (preview → scale → tessellate)

private struct STEPImportSheet: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var unitScale: Double
    @State private var preset: STEPTessellationPreset
    @State private var clmaxMillimetres: Double
    @State private var scaleText: String
    @State private var selectedAssemblyPath: String?
    @State private var leaveOutOnClick = false

    init(pending: PendingSTEPImport) {
        _unitScale = State(initialValue: pending.unitScale)
        _preset = State(initialValue: pending.preset)
        _clmaxMillimetres = State(initialValue: pending.characteristicLengthMaxMillimetres)
        _scaleText = State(initialValue: String(format: "%.4g", pending.unitScale))
    }

    private var pending: PendingSTEPImport? { model.pendingSTEPImport }

    private var scaledSizeLabel: String {
        guard let pending else { return "—" }
        let box = pending.previewBoundingBox
        let s = unitScale
        return String(
            format: "%.1f × %.1f × %.1f mm",
            box.length * s,
            box.width * s,
            box.height * s
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("STEP import")
                        .font(.title2.weight(.semibold))
                    Text(pending.map { $0.sourceURL.lastPathComponent } ?? "STEP")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    model.cancelPendingSTEPImport()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isSTEPTessellationBusy)
            }
            .padding(20)

            Divider()

            HStack(alignment: .top, spacing: 20) {
                if let assembly = pending?.assembly, assembly.isAssembly {
                    STEPAssemblyTreePanel(structure: assembly, selectedPath: $selectedAssemblyPath)
                        .frame(width: 320)
                    VStack(alignment: .leading, spacing: 8) {
                        STEPAssemblyPreviewPane(
                            structure: assembly, selectedPath: $selectedAssemblyPath, leaveOutOnClick: $leaveOutOnClick
                        )
                        if pending?.isLargeAssembly == true {
                            Label("Large assembly: quality starts at Medium, and CAD-face selection is skipped to keep memory in bounds. Fine or Ultra on a whole vehicle can take very long.", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Draft preview (coarse — for scale only)")
                        .font(.headline)
                    if let path = pending?.previewSTLURL.path {
                        GeometryPreviewView(stlPath: path)
                            .frame(minWidth: 420, minHeight: 360)
                    }
                    Text("Preview mesh is intentionally coarse. The work mesh is generated only after you confirm scale and quality.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if pending?.isLargeAssembly == true {
                        Label("Large assembly: quality starts at Medium, and CAD-face selection is skipped to keep memory in bounds. Fine or Ultra on a whole vehicle can take very long.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                }

                ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if pending?.assembly?.isAssembly == true {
                        STEPMirrorPlaneBox(unitScale: unitScale)
                    }
                    GroupBox("Unit scale") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Kernfield work meshes are in millimetres. If the CAD file is in metres, set scale to 1000.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                TextField("Scale", text: $scaleText)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 100)
                                    .onSubmit { commitScaleText() }
                                Text("×")
                                    .foregroundStyle(.secondary)
                                Slider(value: $unitScale, in: 0.001...2000, onEditingChanged: { editing in
                                    if !editing {
                                        scaleText = String(format: "%.4g", unitScale)
                                        pushOptionsToModel()
                                    }
                                })
                                .onChange(of: unitScale) { _, newValue in
                                    scaleText = String(format: "%.4g", newValue)
                                    pushOptionsToModel()
                                }
                            }

                            HStack(spacing: 8) {
                                ForEach([1.0, 10.0, 100.0, 1000.0], id: \.self) { value in
                                    Button(String(format: "×%.0f", value)) {
                                        unitScale = value
                                        scaleText = String(format: "%.4g", value)
                                        pushOptionsToModel()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }

                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                                GridRow {
                                    Text("As imported").foregroundStyle(.secondary)
                                    if let box = pending?.previewBoundingBox {
                                        Text(box.sizeDescriptionMillimetres)
                                    }
                                }
                                GridRow {
                                    Text("After scale").foregroundStyle(.secondary)
                                    Text(scaledSizeLabel)
                                        .fontWeight(.medium)
                                }
                                GridRow {
                                    Text("Draft triangles").foregroundStyle(.secondary)
                                    Text("\(pending?.previewTriangleCount.formatted() ?? "—")")
                                }
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }

                    GroupBox("Work-mesh quality") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Preset", selection: $preset) {
                                ForEach(STEPTessellationPreset.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.radioGroup)
                            .onChange(of: preset) { _, newValue in
                                clmaxMillimetres = newValue.options.characteristicLengthMaxMillimetres
                                pushOptionsToModel()
                            }

                            HStack {
                                Text("Max edge length")
                                Spacer()
                                TextField(
                                    "mm",
                                    value: $clmaxMillimetres,
                                    format: .number.precision(.fractionLength(2))
                                )
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                                .onChange(of: clmaxMillimetres) { _, _ in
                                    pushOptionsToModel()
                                }
                                Text("mm")
                                    .foregroundStyle(.secondary)
                            }

                            Text("Smaller max edge → smoother curves, more triangles, longer tessellation.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    if !model.stepImportStatusText.isEmpty {
                        Text(model.stepImportStatusText)
                            .font(.caption)
                            .foregroundStyle(model.isSTEPTessellationBusy ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                    }

                    HStack {
                        Spacer()
                        Button("Generate work mesh", systemImage: "square.grid.3x3") {
                            commitScaleText()
                            pushOptionsToModel()
                            model.confirmPendingSTEPImport()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isSTEPTessellationBusy || unitScale <= 0 || clmaxMillimetres <= 0 || nothingIncluded)
                    }
                    if pending?.isFromCAD == false {
                        Divider()
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("Change the shape first? No mesh is built yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Edit in CAD first", systemImage: "cube.transparent") {
                                commitScaleText()
                                model.openPendingSTEPInCAD()
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.isSTEPTessellationBusy || unitScale <= 0 || nothingIncluded)
                            .help("Opens the STEP with this scale and part selection as exact CAD bodies: cut, extrude, round, combine. Then choose the mesh quality.")
                        }
                    }
                    if nothingIncluded {
                        Text("Include at least one part.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(width: 340, alignment: .topLeading)
                }
                .frame(width: 350)
            }
            .padding(20)
        }
        .frame(
            minWidth: pending?.assembly?.isAssembly == true ? 1240 : 900,
            minHeight: pending?.assembly?.isAssembly == true ? 720 : 560
        )
        .disabled(model.isSTEPTessellationBusy)
        .overlay {
            if let job = model.stepImportJob {
                ZStack {
                    Color.black.opacity(0.12)
                    STEPImportProgressPanel(job: job)
                        .frame(width: 420)
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var nothingIncluded: Bool {
        guard let pending, let assembly = pending.assembly, assembly.isAssembly else { return false }
        return !pending.selection.partStates(in: assembly).contains(where: \.included)
    }

    private func commitScaleText() {
        let parsed = Double(scaleText.replacingOccurrences(of: ",", with: "."))
        if let parsed, parsed > 0 {
            unitScale = parsed
        } else {
            scaleText = String(format: "%.4g", unitScale)
        }
        pushOptionsToModel()
    }

    private func pushOptionsToModel() {
        guard var pending = model.pendingSTEPImport else { return }
        pending.unitScale = max(unitScale, 1e-9)
        pending.preset = preset
        pending.characteristicLengthMaxMillimetres = max(clmaxMillimetres, 1e-6)
        model.pendingSTEPImport = pending
    }
}

// MARK: - STEP import progress

/// Sheet content while the coarse preview of a STEP is being built.
private struct STEPImportPreviewProgressSheet: View {
    let job: STEPImportJobState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("STEP import")
                .font(.title2.weight(.semibold))
            Text(job.fileName)
                .font(.callout)
                .foregroundStyle(.secondary)
            STEPImportProgressPanel(job: job)
        }
        .padding(24)
        .frame(width: 520)
    }
}

/// Phase, elapsed time, memory and a cancel button for a running Gmsh step.
struct STEPImportProgressPanel: View {
    @Environment(WorkbenchModel.self) private var model
    let job: STEPImportJobState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(job.title)
                .font(.headline)
            if let fraction = job.progress.fraction {
                ProgressView(value: fraction) { Text(job.progress.phase.title) }
            } else {
                ProgressView { Text(job.progress.phase.title) }
                    .progressViewStyle(.linear)
            }
            TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                Text(statusLine(now: context.date))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let note = job.sizeNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(job.isCancelling ? "Cancelling…" : "Cancel import", role: .cancel) {
                    model.cancelSTEPImportJob()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(job.isCancelling)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func statusLine(now: Date) -> String {
        let elapsed = Duration.seconds(max(0, now.timeIntervalSince(job.startedAt)))
            .formatted(.time(pattern: .minuteSecond))
        let detail = job.progress.detail
        return detail.isEmpty
            ? String(format: L("Elapsed %@"), elapsed)
            : String(format: L("Elapsed %@ · %@"), elapsed, detail)
    }
}

// MARK: - Re-tessellate existing STEP master

private struct STEPRetessellatePanel: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var unitScale: Double = 1
    @State private var preset: STEPTessellationPreset = .fine
    @State private var clmaxMillimetres: Double = STEPTessellationOptions.fine.characteristicLengthMaxMillimetres
    @State private var scaleText: String = "1"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Re-tessellate STEP master")
                .font(.headline)
            Text("Change unit scale or mesh density without re-importing the CAD file.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                TextField("Scale", text: $scaleText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onSubmit { applyScaleText() }
                Picker("Quality", selection: $preset) {
                    ForEach(STEPTessellationPreset.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .frame(maxWidth: 220)
                .onChange(of: preset) { _, newValue in
                    clmaxMillimetres = newValue.options.characteristicLengthMaxMillimetres
                }
                TextField(
                    "clmax",
                    value: $clmaxMillimetres,
                    format: .number.precision(.fractionLength(2))
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 72)
                Text("mm")
                    .foregroundStyle(.secondary)
                Button("Re-tessellate", systemImage: "arrow.triangle.2.circlepath") {
                    applyScaleText()
                    var options = preset.options
                    options.unitScale = max(unitScale, 1e-9)
                    options.characteristicLengthMaxMillimetres = max(clmaxMillimetres, 1e-6)
                    model.retessellateActiveSTEP(options: options)
                }
                .buttonStyle(.bordered)
                .disabled(model.isSTEPTessellationBusy)
            }

            if let job = model.stepImportJob, job.stage == .retessellation || job.stage == .cadBodies {
                STEPImportProgressPanel(job: job)
            } else if !model.stepImportStatusText.isEmpty, !model.isSTEPTessellationBusy {
                Text(model.stepImportStatusText)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func applyScaleText() {
        if let parsed = Double(scaleText.replacingOccurrences(of: ",", with: ".")), parsed > 0 {
            unitScale = parsed
        } else {
            scaleText = String(format: "%.4g", unitScale)
        }
    }
}

struct AnalysisGeometryPicker: View {
    @Environment(WorkbenchModel.self) private var model
    let moduleID: String

    var body: some View {
        if !model.project.geometryReferences.isEmpty {
            GroupBox("Analysis geometry") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Use geometry", selection: Binding<UUID?>(
                        get: { model.geometryReference(for: moduleID)?.id },
                        set: { id in
                            guard let reference = model.project.geometryReferences.first(where: { $0.id == id }) else { return }
                            model.selectGeometryReference(reference, for: moduleID)
                        }
                    )) {
                        ForEach(model.project.geometryReferences) { reference in
                            Text(reference.displayName).tag(reference.id as UUID?)
                        }
                    }
                    if let reference = model.geometryReference(for: moduleID) {
                        Text(reference.formatHint == "bgcode" || reference.formatHint == "gcode"
                             ? "Reconstructed print: STL surface for CFD, cached voxel solid for FEM."
                             : reference.masterRelativePath == nil ? "STL work mesh" : "STEP master with derived STL work mesh")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            .disabled(model.isComputeBusy || model.isSimulationRunning || model.isFEMSimulationRunning)
            .onAppear { model.restoreModuleGeometrySelection(moduleID) }
        }
    }
}
