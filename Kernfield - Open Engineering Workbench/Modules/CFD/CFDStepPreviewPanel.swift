//
//  CFDStepPreviewPanel.swift
//  Kernfield - Open Engineering Workbench
//
//  Preview pinned above every CFD workflow step: the 3D model with the
//  wind-tunnel domain (external flow) or a channel sketch (no geometry), a
//  progress row for geometry → setup → case → mesh → results, and on the
//  Mesh step the selected cut through the generated mesh with the section
//  picker attached directly to the view.
//

import SwiftUI

struct CFDStepPreviewPanel: View {
    @Environment(WorkbenchModel.self) private var model
    /// Height available to the whole CFD module; the panel takes a share of it.
    var availableHeight: CGFloat
    @AppStorage("cfd.stepPreview.expanded") private var isExpanded = true
    @AppStorage("cfd.boxChannel.showsGrid") private var showsBoxGrid = false

    private var isChannel: Bool { model.cfdSettings.caseKind == .channel }
    private var isBoxChannel: Bool { model.cfdSettings.caseKind == .boxChannel }
    private var isGeometryFree: Bool { isChannel || isBoxChannel }

    /// Viewport height: about a third of the module, 150…320 pt.
    private var viewportHeight: CGFloat {
        min(320, max(150, availableHeight * 0.34))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Progress is shown once, as status marks in the step bar.
            HStack(spacing: 12) {
                titleLabel
                Spacer(minLength: 8)
                collapseButton
            }
            if isExpanded {
                content
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: boxEditorBinding) {
            BoxChannelBoundaryEditorSheet(
                faces: model.cfdBoxChannelSelectedFaces,
                settings: model.cfdSettings.boxChannel
            ) { draft in
                model.applyBoxChannelDraft(draft, to: model.cfdBoxChannelSelectedFaces)
            } onCancel: {
                model.cfdBoxChannelEditorPresented = false
            }
        }
    }

    /// One editor for the Setup page and the preview; only for the box channel.
    private var boxEditorBinding: Binding<Bool> {
        Binding(
            get: { isBoxChannel && model.cfdBoxChannelEditorPresented && !model.cfdBoxChannelSelectedFaces.isEmpty },
            set: { model.cfdBoxChannelEditorPresented = $0 }
        )
    }

    private var titleLabel: some View {
        Label(
            previewTitle,
            systemImage: isBoxChannel ? "cube" : (isChannel ? "rectangle.split.3x1" : "cube.transparent")
        )
            .font(.headline)
            .lineLimit(1)
    }

    private var collapseButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(.borderless)
        .help(isExpanded ? L("Hide preview") : L("Show preview"))
        .accessibilityLabel(isExpanded ? L("Hide preview") : L("Show preview"))
    }

    private var previewTitle: String {
        if model.cfdStep == .mesh, showsMeshSection {
            return L("Mesh view")
        }
        if isBoxChannel { return L("Box channel preview") }
        return isChannel ? L("Channel domain") : L("Model preview")
    }

    // MARK: Content

    /// External flow: a mesh exists and the Mesh step is active.
    private var showsMeshSection: Bool {
        !isGeometryFree && model.cfdStep == .mesh && model.cfdExternalHasMesh
    }

    @ViewBuilder
    private var content: some View {
        if isBoxChannel {
            boxChannelPreview
        } else if isChannel {
            CFDChannelDomainSketch(
                settings: model.cfdChannelCaseSettings ?? model.cfdSettings.channel,
                showsCells: model.cfdStep.rawValue >= CFDWorkbenchStep.mesh.rawValue || model.cfdChannelHasMesh,
                cellsAreMeshed: model.cfdChannelHasMesh
            )
            .frame(height: viewportHeight)
        } else if showsMeshSection {
            meshSectionView
        } else if model.importedGeometryPath.isEmpty {
            placeholder(
                L("No geometry loaded. Import or choose a geometry to see the model and the wind-tunnel domain here."),
                action: (L("Open Geometry"), { model.selection = .geometry })
            )
        } else {
            GeometryPreviewView(
                stlPath: model.importedGeometryPath,
                domain: model.cfdStep == .caseType || picksOpenings ? nil : model.currentComputationalDomain,
                flowDirection: model.cfdSettings.flowDirection,
                inletVelocity: model.cfdSettings.inletVelocity,
                symmetryPatches: model.cfdSettings.symmetryPatchNames,
                upDirection: model.cfdSettings.effectiveUpDirection,
                groundPatch: model.cfdSettings.groundPatchName,
                facePickEnabled: picksOpenings && model.cfdOpeningPickRole != nil,
                highlightedTriangleIndices: picksOpenings ? model.cfdOpeningTriangles : [],
                onTrianglePicked: { model.pickCFDOpening(triangle: $0, extendsLast: PreviewSCNView.lastPickModifiers.contains(.shift)) },
                minimumViewportSize: CGSize(width: 240, height: 150)
            )
            .frame(height: viewportHeight)
            .help(L("Arcball orbit (trackpad/mouse). Pivot is the domain center. With the 3Dconnexion driver installed, point at or click this viewer to use a SpaceMouse."))
        }
    }

    /// The duct has no wind tunnel around it; its openings are picked here.
    private var picksOpenings: Bool { model.cfdSettings.caseKind == .internalFlow }

    private var boxChannelPreview: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            BoxChannel3DPreview(
                settings: model.cfdSettings.boxChannel,
                selectedFaces: $model.cfdBoxChannelSelectedFaces,
                showsGrid: $showsBoxGrid,
                cellsAreMeshed: model.cfdChannelHasMesh,
                onEdit: { model.openBoxChannelEditor() }
            )
            .frame(height: viewportHeight)
            Text(L("Drag to rotate, pinch or scroll to zoom. Click faces — also the inlet and outlet at the ends — to select them; Option-click picks the face behind."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var meshSectionView: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    sectionPicker(model: model)
                    Spacer(minLength: 8)
                    cutButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    sectionPicker(model: model)
                    cutButton
                }
            }
            if let view = model.cfdMeshView {
                ResultsPreviewView(
                    mesh: view,
                    deformationScale: .constant(0),
                    showDeformationSlider: false,
                    exportBaseName: "cfd-mesh-\(model.cfdMeshViewSection.rawValue)-\(URL(fileURLWithPath: model.openFOAMCasePath).lastPathComponent)",
                    exportDirectoryURL: model.cfdExportsDirectoryURL,
                    backgroundStyle: .adaptive,
                    showExtremaLabels: false,
                    flowDirection: model.cfdSettings.flowDirection,
                    upDirection: model.cfdSettings.effectiveUpDirection,
                    minimumViewportSize: CGSize(width: 240, height: 150)
                )
                .frame(height: viewportHeight + 34)
                if let info = model.cfdMeshViewInfo {
                    Text(L("\(info.cellCount) cells in this section · cell size \(String(format: "%.2g", info.smallestCellMillimetres)) … \(String(format: "%.3g", info.largestCellMillimetres)) mm. Colour = refinement level (each step halves the cell size); the thin cells at the wall are the prism layers."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !model.importedGeometryPath.isEmpty {
                // Mesh exists but no section is cut yet: keep the model visible.
                GeometryPreviewView(
                    stlPath: model.importedGeometryPath,
                    domain: model.currentComputationalDomain,
                    flowDirection: model.cfdSettings.flowDirection,
                    inletVelocity: model.cfdSettings.inletVelocity,
                    symmetryPatches: model.cfdSettings.symmetryPatchNames,
                    upDirection: model.cfdSettings.effectiveUpDirection,
                    groundPatch: model.cfdSettings.groundPatchName,
                    minimumViewportSize: CGSize(width: 240, height: 150)
                )
                .frame(height: viewportHeight)
                .overlay(alignment: .bottom) { cutHint }
            } else {
                placeholder(L("The mesh has no section yet. Use “Show mesh” to cut it through the body centre."), action: nil)
            }
        }
        .task(id: model.openFOAMCasePath) {
            if model.cfdMeshView == nil { await model.loadCFDMeshView() }
        }
    }

    private func sectionPicker(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return Picker("Section", selection: $model.cfdMeshViewSection) {
            ForEach(CFDMeshSection.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .onChange(of: model.cfdMeshViewSection) { _, _ in Task { await model.loadCFDMeshView() } }
    }

    private var cutButton: some View {
        Button(model.cfdMeshView == nil ? L("Show mesh") : L("Cut again"), systemImage: "square.grid.3x3.square") {
            Task { await model.prepareCFDMeshView() }
        }
        .disabled(model.isComputeBusy || model.isSimulationRunning)
        .help(L("Cuts the volume mesh through the body centre and shows every cell with its edges, coloured by refinement level."))
    }

    private var cutHint: some View {
        Text("Mesh generated. Use “Show mesh” to see the selected section.")
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 10)
    }

    private func placeholder(_ text: String, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 8) {
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let action {
                Button(action.0, action: action.1)
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .frame(height: min(viewportHeight, 140))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }
}

// MARK: - Progress

/// Compact checklist of how far the case has progressed.
struct CFDPreviewProgressRow: View {
    @Environment(WorkbenchModel.self) private var model

    struct Item: Identifiable {
        let id: String
        let title: String
        let state: CFDPreviewProgressState
        let step: CFDWorkbenchStep
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.cfdPreviewProgress) { item in
                Button { model.cfdStep = item.step } label: {
                    Label(item.title, systemImage: item.state.systemImage)
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(item.state.tint)
                        .background(Capsule().fill(item.state.tint.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help(L("\(item.title): \(item.state.description)"))
                .accessibilityLabel(L("\(item.title): \(item.state.description)"))
            }
        }
        .fixedSize()
    }
}

enum CFDPreviewProgressState: Equatable {
    case done, pending, problem, running

    var systemImage: String {
        switch self {
        case .done: return "checkmark.circle.fill"
        case .pending: return "circle"
        case .problem: return "exclamationmark.triangle.fill"
        case .running: return "clock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .done: return .green
        case .pending: return .secondary
        case .problem: return .orange
        case .running: return .accentColor
        }
    }

    var description: String {
        switch self {
        case .done: return L("done")
        case .pending: return L("open")
        case .problem: return L("needs attention")
        case .running: return L("running")
        }
    }
}

extension WorkbenchModel {
    /// Status mark of a CFD step in the step bar, from the same progress
    /// data the preview used to show as chips.
    func cfdStepStatus(_ step: CFDWorkbenchStep) -> CaseStepStatus {
        if step == .caseType { return cfdSettings.caseKind.isAvailable ? .done : .blocked }
        let progress = cfdPreviewProgress
        let target: CFDWorkbenchStep = step == .run ? .export : step
        guard let item = progress.first(where: { $0.step == target }) else { return .pending }
        switch item.state {
        case .done: return .done
        case .problem: return .warning
        case .pending, .running: return .pending
        }
    }

    /// External flow: `checkMesh` ran in the current case.
    var cfdExternalHasMesh: Bool {
        !openFOAMCasePath.isEmpty && FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: openFOAMCasePath).appendingPathComponent("log.checkMesh").path)
    }

    var cfdPreviewProgress: [CFDPreviewProgressRow.Item] {
        let kind = cfdSettings.caseKind
        let isChannel = kind == .channel
        let isBox = kind == .boxChannel
        let geometryReady: Bool
        let caseReady: Bool
        let meshReady: Bool
        let resultsReady: Bool
        if isChannel {
            geometryReady = cfdSettings.channel.validationMessage == nil
            caseReady = !cfdChannelCasePath.isEmpty
            meshReady = cfdChannelHasMesh
            resultsReady = cfdChannelProfile != nil
        } else if isBox {
            geometryReady = cfdSettings.boxChannel.sizeValidationError(axis: 0) == nil
                && cfdSettings.boxChannel.sizeValidationError(axis: 1) == nil
                && cfdSettings.boxChannel.sizeValidationError(axis: 2) == nil
            caseReady = !cfdChannelCasePath.isEmpty
            meshReady = cfdChannelHasMesh
            resultsReady = caseReady && !isSimulationRunning && cfdChannelStatus.contains("finished")
        } else {
            geometryReady = !importedGeometryPath.isEmpty && currentComputationalDomain != nil
            caseReady = !openFOAMCasePath.isEmpty
            meshReady = cfdExternalHasMesh
            resultsReady = cfdSurfaceMesh != nil
        }
        func state(_ done: Bool) -> CFDPreviewProgressState { done ? .done : .pending }
        let busy = isComputeBusy || isSimulationRunning
        return [
            .init(id: "domain", title: (isChannel || isBox) ? L("Domain") : L("Geometry"),
                  state: geometryReady ? .done : ((isChannel || isBox) ? .problem : .pending), step: .domain),
            .init(id: "setup", title: L("Setup"), state: cfdSetupHasErrors ? .problem : .done, step: .problem),
            .init(id: "case", title: L("Case"), state: state(caseReady), step: .caseFolder),
            .init(id: "mesh", title: L("Mesh"),
                  state: meshReady ? .done : (busy && cfdStep == .mesh ? .running : .pending), step: .mesh),
            .init(id: "results", title: L("Results"),
                  state: resultsReady ? .done : (isSimulationRunning ? .running : .pending), step: .export),
        ]
    }
}

// MARK: - Channel sketch

/// 2D sketch of the Couette–Poiseuille channel: walls with their speeds,
/// inlet/outlet, the analytic u(y) profile and – from the Mesh step on – the
/// X × Y cell grid (depth is one cell with empty faces).
struct CFDChannelDomainSketch: View {
    let settings: CouetteChannelSettings
    var showsCells: Bool
    var cellsAreMeshed: Bool

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isImage)
    }

    private var accessibilityText: String {
        L("Channel sketch: length \(format(settings.lengthMillimetres)) mm, height \(format(settings.heightMillimetres)) mm, \(settings.cellsX) × \(settings.cellsY) × 1 cells, upper wall \(format(settings.wallSpeed)) m/s, lower wall \(format(settings.lowerWallSpeed)) m/s.")
    }

    private func format(_ value: Double) -> String { String(format: "%.3g", value) }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let margin = EdgeInsets(top: 30, leading: 54, bottom: 30, trailing: 70)
        let maxW = max(size.width - margin.leading - margin.trailing, 40)
        let maxH = max(size.height - margin.top - margin.bottom, 30)
        let aspect = settings.lengthMillimetres / max(settings.heightMillimetres, 1e-9)
        // Long channels are drawn shortened; the sketch keeps at least 1:2.
        let drawnAspect = min(max(aspect, 0.5), Double(maxW / max(maxH * 0.35, 1)))
        var height = maxH
        var width = height * CGFloat(drawnAspect)
        if width > maxW { width = maxW; height = width / CGFloat(drawnAspect) }
        let rect = CGRect(
            x: margin.leading + (maxW - width) / 2,
            y: margin.top + (maxH - height) / 2,
            width: width, height: height
        )
        let secondary = GraphicsContext.Shading.color(.secondary)

        context.fill(Path(rect), with: .color(Color.accentColor.opacity(0.06)))

        // Cell grid (subsampled when it would be denser than 4 pt).
        if showsCells, settings.cellsX > 0, settings.cellsY > 0 {
            let stepX = max(1, Int(ceil(Double(settings.cellsX) / Double(max(width / 4, 1)))))
            let stepY = max(1, Int(ceil(Double(settings.cellsY) / Double(max(height / 4, 1)))))
            var grid = Path()
            for i in stride(from: stepX, to: settings.cellsX, by: stepX) {
                let x = rect.minX + rect.width * CGFloat(i) / CGFloat(settings.cellsX)
                grid.move(to: CGPoint(x: x, y: rect.minY)); grid.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
            for j in stride(from: stepY, to: settings.cellsY, by: stepY) {
                let y = rect.minY + rect.height * CGFloat(j) / CGFloat(settings.cellsY)
                grid.move(to: CGPoint(x: rect.minX, y: y)); grid.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(grid, with: .color(Color.accentColor.opacity(cellsAreMeshed ? 0.45 : 0.22)),
                           style: StrokeStyle(lineWidth: 0.5, dash: cellsAreMeshed ? [] : [2, 2]))
            var note = L("\(settings.cellsX) × \(settings.cellsY) × 1 cells")
            if stepX > 1 || stepY > 1 { note += " · " + L("every \(max(stepX, stepY)). line drawn") }
            if !cellsAreMeshed { note += " · " + L("not meshed yet") }
            context.draw(Text(note).font(.caption2).foregroundStyle(.secondary),
                         at: CGPoint(x: rect.midX, y: rect.maxY + 18), anchor: .center)
        } else {
            context.draw(Text(L("Z: one cell, empty faces (2D)")).font(.caption2).foregroundStyle(.secondary),
                         at: CGPoint(x: rect.midX, y: rect.maxY + 18), anchor: .center)
        }

        // Inlet / outlet.
        context.stroke(Path(CGRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)),
                       with: .color(.blue), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        context.stroke(Path(CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height)),
                       with: .color(.green), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        context.draw(Text(L("Inlet")).font(.caption2).foregroundStyle(.blue),
                     at: CGPoint(x: rect.minX - 6, y: rect.midY), anchor: .trailing)
        context.draw(Text(L("Outlet")).font(.caption2).foregroundStyle(.green),
                     at: CGPoint(x: rect.maxX + 6, y: rect.midY), anchor: .leading)

        // Walls with hatching.
        for (y, speed, above) in [(rect.minY, settings.wallSpeed, true), (rect.maxY, settings.lowerWallSpeed, false)] {
            var wall = Path(); wall.move(to: CGPoint(x: rect.minX, y: y)); wall.addLine(to: CGPoint(x: rect.maxX, y: y))
            context.stroke(wall, with: .color(.primary), lineWidth: 2)
            var hatch = Path()
            let dy: CGFloat = above ? -6 : 6
            for x in stride(from: rect.minX, to: rect.maxX, by: 8) {
                hatch.move(to: CGPoint(x: x, y: y)); hatch.addLine(to: CGPoint(x: x + 6, y: y + dy))
            }
            context.stroke(hatch, with: secondary, lineWidth: 0.7)
            let label = speed == 0
                ? L("wall at rest")
                : L("wall \(format(speed)) m/s")
            let labelY = y + (above ? -16 : 16)
            if speed != 0 {
                let arrowY = y + (above ? -12 : 12)
                let start = CGPoint(x: rect.midX - 40, y: arrowY)
                let end = CGPoint(x: rect.midX + 40, y: arrowY)
                let (from, to) = speed > 0 ? (start, end) : (end, start)
                var arrow = Path(); arrow.move(to: from); arrow.addLine(to: to)
                let dir: CGFloat = speed > 0 ? -1 : 1
                arrow.move(to: to); arrow.addLine(to: CGPoint(x: to.x + 6 * dir, y: to.y - 3))
                arrow.move(to: to); arrow.addLine(to: CGPoint(x: to.x + 6 * dir, y: to.y + 3))
                context.stroke(arrow, with: .color(.orange), lineWidth: 1.5)
                context.draw(Text(label).font(.caption2).foregroundStyle(.orange),
                             at: CGPoint(x: rect.midX + 50, y: labelY), anchor: .leading)
            } else {
                context.draw(Text(label).font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: rect.midX, y: labelY), anchor: .center)
            }
        }

        // Analytic u(y) profile near the outlet.
        let samples = (0...24).map { Double($0) / 24 }
        let speeds = samples.map { settings.velocity(yFraction: $0) }
        let maxSpeed = max(speeds.map(abs).max() ?? 0, 1e-12)
        let baseX = rect.minX + rect.width * 0.72
        let span = min(rect.width * 0.22, 90)
        var profile = Path()
        for (index, yFraction) in samples.enumerated() {
            let point = CGPoint(x: baseX + span * CGFloat(speeds[index] / maxSpeed),
                                y: rect.maxY - rect.height * CGFloat(yFraction))
            if index == 0 { profile.move(to: point) } else { profile.addLine(to: point) }
        }
        var axis = Path(); axis.move(to: CGPoint(x: baseX, y: rect.minY)); axis.addLine(to: CGPoint(x: baseX, y: rect.maxY))
        context.stroke(axis, with: secondary, style: StrokeStyle(lineWidth: 0.7, dash: [3, 2]))
        context.stroke(profile, with: .color(.purple), lineWidth: 1.8)
        context.draw(Text(verbatim: "u(y)").font(.caption2.italic()).foregroundStyle(.purple),
                     at: CGPoint(x: baseX + 4, y: rect.minY + 10), anchor: .leading)

        // Dimensions.
        context.draw(Text(verbatim: "L = \(format(settings.lengthMillimetres)) mm" + (abs(Double(width / height) - aspect) > 0.05 * aspect ? " " + L("(shortened)") : ""))
                        .font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: rect.minX + 4, y: rect.minY + 10), anchor: .leading)
        context.draw(Text(verbatim: "h = \(format(settings.heightMillimetres)) mm").font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: rect.maxX + 6, y: rect.maxY - 8), anchor: .leading)
    }
}
