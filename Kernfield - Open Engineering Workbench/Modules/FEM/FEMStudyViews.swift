//
//  FEMStudyViews.swift
//  Kernfield - Open Engineering Workbench
//
//  Mesh type and local refinement, adaptive meshing, mesh convergence study
//  and the stress path.
//

import Charts
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Averaged cells or one element per print line, for parts read from a print file.
struct FEMPrintDetailEditor: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if model.activePrintPathSource != nil, !model.femSettings.usesConformingMesh {
            VStack(alignment: .leading, spacing: 6) {
                Picker(selection: $model.femSettings.printDetail) {
                    ForEach(FEMPrintDetail.allCases) { Text($0.title).tag($0) }
                } label: {
                    FieldInfoLabel(title: L("Detail of the print"), info: L("Averaged cells are quick and good for the stiffness of the whole part. Print lines give every line of the walls and the infill its own elements, so the gaps between them stay open. Create the case again after a change."))
                }
                .frame(maxWidth: 460)
                if model.femSettings.resolvesPrintLines {
                    Label("Each line is one element thick, so thin walls and infill bend slightly too stiffly. Lines and layers count as fully welded. The calculation can take much longer.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(model.isComputeBusy || model.isFEMSimulationRunning || model.isFEMStudyRunning)
        }
    }
}

struct FEMMeshMethodEditor: View {
    @Environment(WorkbenchModel.self) private var model
    let isPicking: Bool
    let onPickRefinement: () -> Void
    let onShow: ([Int]) -> Void

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Picker(selection: Binding(get: { model.femSettings.meshMethod }, set: { method in
                if method == .tetrahedral { model.selectConformingFEMMesh() } else { model.femSettings.meshMethod = method }
            })) {
                ForEach(FEMMeshMethod.allCases) { Text($0.title).tag($0) }
            } label: {
                FieldInfoLabel(title: L("Mesh type"), info: L("Voxels are robust for any STL but leave steps on curved faces. Tetrahedra follow the exact surface and are needed for contact, bolts, bearings and trustworthy peak stresses."))
            }
            .frame(maxWidth: 420)
            if !model.femSettings.usesConformingMesh {
                if model.femSTEPMaster != nil {
                    Label("This part has an exact STEP surface. Tetrahedra give better stresses here.", systemImage: "lightbulb")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(model.femSTEPMaster != nil ? L("Gmsh meshes the exact STEP surface.") : L("Gmsh meshes the STL surface. Its facets stay in the mesh; import a STEP for true roundings."))
                    .font(.caption).foregroundStyle(.secondary)
                if model.femSettings.elementOrder == .first {
                    Label("First-order tetrahedra are far too stiff in bending. Use 2nd order for results.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if model.femMeshUsesStraightEdges {
                    Label(GmshTetMesh.straightEdgesNote, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    LabeledContent {
                        TextField("n", value: $model.femSettings.tetMesh.elementsPerTurn, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                    } label: {
                        FieldInfoLabel(title: L("Elements per full circle"), info: L("Finer elements on small radii and bores. 0 switches this off."))
                    }
                    FEMNumberField(title: L("Smallest element [mm]"), info: L("0 = automatic."), value: $model.femSettings.tetMesh.minimumSizeMillimetres, width: 60)
                }
                refinements
            }
        }
        .disabled(model.isComputeBusy || model.isFEMSimulationRunning || model.isFEMStudyRunning)
    }

    private var refinements: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            Button("Refine at faces or edges…", systemImage: "plus.magnifyingglass") { onPickRefinement() }
                .fieldInfo(L("Click the faces in the preview, then confirm with ✓. For an edge, pick the face or both faces next to it and choose the outline or the shared edges."))
                .disabled(isPicking || model.importedGeometryPath.isEmpty)
            ForEach($model.femSettings.tetMesh.refinements) { $item in
                HStack(spacing: 12) {
                    TextField("Name", text: $item.name).textFieldStyle(.roundedBorder).frame(width: 130)
                    Picker("Where", selection: $item.target) { ForEach(FEMMeshRefinement.Target.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                    FEMNumberField(title: L("Size [mm]"), value: $item.sizeMillimetres, width: 60)
                    FEMNumberField(title: L("Transition [mm]"), info: L("Distance over which the elements grow back to the general size."), value: $item.transitionMillimetres, width: 60)
                    Button("Show", systemImage: "eye") { onShow(item.region.triangleIndices) }.labelStyle(.iconOnly)
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        let id = item.id
                        model.femSettings.tetMesh.refinements.removeAll { $0.id == id }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }
    }
}

struct FEMStudyControls: View {
    @Environment(WorkbenchModel.self) private var model
    let title: String
    let isEnabled: Bool
    let start: () -> Void

    var body: some View {
        HStack {
            Button(title, systemImage: "play.fill", action: start)
                .disabled(!isEnabled || model.isFEMStudyRunning || model.isComputeBusy || model.isFEMSimulationRunning || model.isSimulationRunning
                          || model.isOptimizationRunning || model.selectedFEMMaterial == nil || model.importedGeometryPath.isEmpty)
            if model.isFEMStudyRunning {
                Button("Cancel") { Task { await model.cancelFEMStudy() } }
                ProgressView().controlSize(.small)
            }
        }
    }
}

struct FEMAdaptiveMeshBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if model.femSettings.usesConformingMesh, model.femSettings.analysisKind == .staticLinear {
            GroupBox("Adaptive mesh") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Solves, estimates the error from the stress jumps between elements, makes the mesh finer where the stress changes quickly, and repeats.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        FEMNumberField(title: L("Target error [%]"), info: L("Estimated error of the whole stress field (energy norm). 5 % is a good start. Single peak stresses can be further off."), value: $model.femSettings.tetMesh.adaptive.targetErrorPercent, width: 60)
                        LabeledContent("Solve passes") {
                            TextField("n", value: $model.femSettings.tetMesh.adaptive.maximumPasses, format: .number).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 50)
                        }
                        LabeledContent("Node limit") {
                            TextField("n", value: $model.femSettings.tetMesh.adaptive.maximumNodes, format: .number).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 90)
                        }
                    }
                    FEMStudyControls(title: L("Start adaptive solve"), isEnabled: true) { model.startFEMAdaptiveMesh() }
                    if !model.femStudyMessage.isEmpty { Text(model.femStudyMessage).font(.caption).foregroundStyle(.secondary) }
                    if !model.femAdaptivePasses.isEmpty {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                            GridRow { Text("Pass"); Text("Nodes"); Text("Estimated error"); Text("Largest von Mises stress"); Text("Largest displacement") }
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(model.femAdaptivePasses) { pass in
                                GridRow {
                                    Text(verbatim: "\(pass.id)")
                                    Text(pass.nodes, format: .number)
                                    Text(String(format: "%.1f %%", pass.errorPercent))
                                    Text(String(format: "%.1f MPa", pass.maxVonMisesMPa))
                                    Text(String(format: "%.4g mm", pass.maxDisplacementMillimetres))
                                }
                                .monospacedDigit()
                            }
                        }
                        Text("A peak that keeps growing from pass to pass sits at a sharp inner corner and has no finite value. Add the real rounding there.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }
}

struct FEMConvergenceBox: View {
    @Environment(WorkbenchModel.self) private var model
    let isPicking: Bool
    let onPickProbe: () -> Void
    @State private var quantity = FEMConvergenceStudy.Quantity.displacement

    var body: some View {
        if model.femSettings.analysisKind == .staticLinear {
            GroupBox("Mesh convergence study") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Solves the same case on several meshes, each in its own case folder, and shows whether the result still depends on the mesh.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let study = model.femConvergenceStudy {
                        editor(study)
                        FEMStudyControls(title: L("Start study"), isEnabled: study.levels.count >= 3) { model.startFEMConvergenceStudy() }
                        if study.finished.count >= 2 { results(study) }
                    } else {
                        Button("Suggest three meshes", systemImage: "square.stack.3d.down.right") {
                            model.femConvergenceStudy = .suggested(elementSize: model.femSettings.elementSizeMillimetres)
                        }
                        .disabled(!(model.femSettings.elementSizeMillimetres > 0))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func editor(_ study: FEMConvergenceStudy) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow { Text("Element size [mm]"); Text("Status"); Text("Nodes"); Text("Displacement"); Text("Peak stress"); Text("Probe"); Text(verbatim: "") }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(study.levels) { level in
                GridRow {
                    TextField("mm", value: size(level.id), format: .number.precision(.significantDigits(1...4)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text(title(level.status)).foregroundStyle(level.status == .failed ? .red : .primary).help(level.message ?? "")
                    Text(level.nodeCount.map { $0.formatted() } ?? "—")
                    Text(level.maxDisplacementMillimetres.map { String(format: "%.4g mm", $0) } ?? "—")
                    Text(level.maxVonMisesMPa.map { String(format: "%.1f MPa", $0) } ?? "—")
                    Text(level.probeVonMisesMPa.map { String(format: "%.1f MPa", $0) } ?? "—")
                    Button("Remove", systemImage: "minus.circle") { model.femConvergenceStudy?.levels.removeAll { $0.id == level.id } }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(study.levels.count <= 3)
                }
                .monospacedDigit()
            }
        }
        .disabled(model.isFEMStudyRunning)
        ForEach(study.levels.filter { $0.status == .failed }) { Text($0.message ?? "").font(.caption).foregroundStyle(.red).lineLimit(3) }
        HStack {
            Button("Add finer mesh", systemImage: "plus") {
                let finest = study.levels.map(\.elementSizeMillimetres).min() ?? 1
                model.femConvergenceStudy?.levels.append(.init(elementSizeMillimetres: finest / 1.5))
            }
            .disabled(study.levels.count >= 6)
            Button("Pick probe point…", systemImage: "scope") { onPickProbe() }
                .disabled(isPicking)
                .fieldInfo(L("The stress at one fixed point converges. The largest stress of the part does not if it sits at a sharp corner."))
            if let p = study.probe, p.count == 3 {
                Text(verbatim: String(format: "(%.1f, %.1f, %.1f) mm", p[0], p[1], p[2])).font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .disabled(model.isFEMStudyRunning)
    }

    @ViewBuilder
    private func results(_ study: FEMConvergenceStudy) -> some View {
        Picker("Quantity", selection: $quantity) {
            ForEach(FEMConvergenceStudy.Quantity.allCases) { Text($0.title).tag($0) }
        }
        .frame(maxWidth: 380)
        let points = study.finished.compactMap { level in quantity.value(level).map { (nodes: level.nodeCount ?? 0, value: $0) } }
        if points.count >= 2 {
            let limit = study.richardson(quantity)?.extrapolated
            Chart {
                ForEach(points, id: \.nodes) { point in
                    LineMark(x: .value(L("Nodes"), point.nodes), y: .value(quantity.title, point.value))
                    PointMark(x: .value(L("Nodes"), point.nodes), y: .value(quantity.title, point.value))
                }
                if let limit {
                    RuleMark(y: .value(L("Extrapolated"), limit)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel(L("Nodes"))
            .chartYAxisLabel("\(quantity.title) [\(quantity.unit)]")
            .frame(height: 190)
            verdict(study)
            Button("Export CSV…", systemImage: "square.and.arrow.up") { model.exportFEMText(study.csv, suggestedName: "mesh-study.csv") }
                .controlSize(.small)
        } else {
            Text("Pick a probe point and run the study again to see this value.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func verdict(_ study: FEMConvergenceStudy) -> some View {
        let change = study.lastChangePercent(quantity)
        if let change {
            let limit = quantity == .displacement ? 2.0 : 5.0
            Label(String(format: change <= limit ? L("The last refinement changes the value by only %.1f %%.") : L("The last refinement still changes the value by %.1f %%. Refine further."), change),
                  systemImage: change <= limit ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.caption).foregroundStyle(change <= limit ? .green : .orange)
        }
        if let richardson = study.richardson(quantity) {
            if let value = richardson.extrapolated, let order = richardson.order {
                Text(String(format: L("Extrapolated to an infinitely fine mesh: %.4g %@ (order %.1f)."), value, quantity.unit, order)).font(.caption)
            } else if richardson.convergence == .divergent {
                Text("The changes grow with refinement. The value probably sits at a sharp corner or point load and has no limit.")
                    .font(.caption).foregroundStyle(.orange)
            } else if richardson.convergence == .oscillatory {
                Text("The value oscillates between the meshes, so it cannot be extrapolated.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func size(_ id: UUID) -> Binding<Double> {
        Binding(get: { model.femConvergenceStudy?.levels.first { $0.id == id }?.elementSizeMillimetres ?? 0 }, set: { value in
            guard let index = model.femConvergenceStudy?.levels.firstIndex(where: { $0.id == id }) else { return }
            model.femConvergenceStudy?.levels[index] = .init(id: id, elementSizeMillimetres: value)
        })
    }

    private func title(_ status: FEMConvergenceStudy.Level.Status) -> String {
        switch status {
        case .queued: return L("Waiting")
        case .running: return L("Running…")
        case .done: return L("Done")
        case .failed: return L("Failed")
        case .cancelled: return L("Cancelled")
        }
    }
}

/// Stress along a line through the part.
struct FEMStressPathBox: View {
    @Environment(WorkbenchModel.self) private var model
    let isPicking: Bool
    let onPickPoints: () -> Void
    @State private var quantity = FEMPathQuantity.vonMises
    @State private var samples: [FEMPathSample] = []

    private struct Request: Equatable { var points: [SIMD3<Double>]; var nodes: Int; var peak: Double; var casePath: String }

    var body: some View {
        if let nodal = model.femNodalResults, model.femModalResults == nil, !nodal.elements.isEmpty {
            GroupBox("Stress along a path") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button("Pick points on the part…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { onPickPoints() }
                            .disabled(isPicking)
                            .fieldInfo(L("Click two or more points on the surface. The path runs straight between them, also through the material."))
                        Button("Add point", systemImage: "plus") { model.femPathPoints.append(model.femPathPoints.last ?? .zero) }
                        if !model.femPathPoints.isEmpty { Button("Clear") { model.femPathPoints = [] } }
                    }
                    points
                    if !samples.isEmpty { chart }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            .task(id: Request(points: model.femPathPoints, nodes: nodal.nodes.count, peak: nodal.maxVonMises ?? 0, casePath: model.calculiXCasePath)) {
                let path = model.femPathPoints
                guard path.count >= 2 else { samples = []; return }
                let result = await Task.detached(priority: .userInitiated) { FEMStressPath.samples(nodal, points: path) }.value
                if !Task.isCancelled { samples = result }
            }
        }
    }

    private var points: some View {
        ForEach(model.femPathPoints.indices, id: \.self) { index in
            HStack(spacing: 6) {
                Text("Point \(index + 1) [mm]").frame(width: 100, alignment: .leading)
                ForEach(0..<3, id: \.self) { axis in
                    TextField("", value: Binding(
                        get: { model.femPathPoints.indices.contains(index) ? model.femPathPoints[index][axis] : 0 },
                        set: { if model.femPathPoints.indices.contains(index) { model.femPathPoints[index][axis] = $0 } }
                    ), format: .number.precision(.fractionLength(0...3)))
                    .textFieldStyle(.roundedBorder).frame(width: 80)
                    .accessibilityLabel(Text(verbatim: ["X", "Y", "Z"][axis]))
                }
                Button("Remove", systemImage: "minus.circle") {
                    if model.femPathPoints.indices.contains(index) { model.femPathPoints.remove(at: index) }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
    }

    /// Consecutive samples inside the material; gaps are not bridged.
    private var pieces: [(id: Int, sample: FEMPathSample, value: Double)] {
        var piece = 0, out: [(id: Int, sample: FEMPathSample, value: Double)] = []
        for sample in samples {
            if let value = sample.value(quantity) { out.append((piece, sample, value)) } else { piece += 1 }
        }
        return out
    }

    private var figure: PlotFigure {
        PlotFigure(title: L("Stress along a path"), xLabel: L("Distance from the first point [mm]"), yLabel: "\(quantity.title) [\(quantity.unit)]",
                   series: [.init(name: quantity.title, points: samples.map { SIMD2($0.distance, $0.value(quantity) ?? .nan) })])
    }

    @ViewBuilder
    private var chart: some View {
        let values = pieces
        Picker("Quantity", selection: $quantity) { ForEach(FEMPathQuantity.allCases) { Text($0.title).tag($0) } }
            .frame(maxWidth: 380)
        if values.isEmpty {
            Text("The path lies outside the material.").foregroundStyle(.orange)
        } else {
            Chart(values, id: \.sample.id) { item in
                LineMark(x: .value(L("Distance"), item.sample.distance), y: .value(quantity.title, item.value), series: .value("", item.id))
            }
            .chartXAxisLabel(L("Distance from the first point [mm]"))
            .chartYAxisLabel("\(quantity.title) [\(quantity.unit)]")
            .frame(height: 200)
            HStack {
                Text(String(format: L("Smallest %.4g · largest %.4g %@"), values.map(\.value).min() ?? 0, values.map(\.value).max() ?? 0, quantity.unit))
                    .font(.caption.monospacedDigit())
                Spacer()
                Button("Export CSV…", systemImage: "square.and.arrow.up") {
                    model.exportFEMText(FEMStressPath.csv(samples), suggestedName: "stress-path.csv")
                }
                .controlSize(.small)
                PlotExportMenu(figure: figure, name: "stress-path")
                    .controlSize(.small)
            }
            if let line = FEMStressPath.linearised(samples) {
                Text(String(format: L("Linearised section stress (von Mises): membrane %.1f MPa, membrane + bending %.1f / %.1f MPa, peak %.1f MPa."),
                            line.membrane / 1e6, line.membranePlusBendingStart / 1e6, line.membranePlusBendingEnd / 1e6, line.peak / 1e6))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// CSV load history or counted spectrum for the fatigue panel.
struct FEMSpectrumEditor: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var table: FEMLoadTable?
    @State private var fileName = ""
    @State private var isHistory = true
    @State private var column = 0
    @State private var meanColumn: Int?
    @State private var cycleColumn = 0
    @State private var reference = 1.0
    @State private var error: String?
    @State private var isImporting = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Import load history (CSV)…", systemImage: "tablecells") { isImporting = true }
                    .fieldInfo(L("One row per sample with a header line; comma or semicolon separated. Kernfield counts the cycles with the rainflow method (ASTM E1049). Already counted spectra with amplitude and cycles work too."))
                if model.femSettings.fatigue.spectrum != nil {
                    Button("Back to blocks") { model.femSettings.fatigue.spectrum = nil; table = nil }
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if let table { importer(table) }
            if let spectrum = model.femSettings.fatigue.spectrum { summary(spectrum) }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.commaSeparatedText, .plainText, .tabSeparatedText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let text = try String(contentsOf: url, encoding: .utf8)
                let parsed = try FEMLoadTable(csv: text)
                table = parsed
                fileName = url.deletingPathExtension().lastPathComponent
                column = parsed.timeColumn == 0 ? 1 : 0
                cycleColumn = parsed.columns.count - 1
                meanColumn = nil
                reference = parsed.columns[column].map(abs).max() ?? 1
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func importer(_ table: FEMLoadTable) -> some View {
        let names = Array(table.headers.enumerated())
        Picker("Content", selection: $isHistory) {
            Text("Load over time").tag(true)
            Text("Counted cycles").tag(false)
        }
        .pickerStyle(.segmented).frame(maxWidth: 320)
        HStack(spacing: 14) {
            Picker(isHistory ? L("Signal") : L("Amplitude"), selection: $column) { ForEach(names, id: \.offset) { Text($0.element).tag($0.offset) } }.fixedSize()
            if !isHistory {
                Picker("Mean value", selection: $meanColumn) {
                    Text("None (0)").tag(Optional<Int>.none)
                    ForEach(names, id: \.offset) { Text($0.element).tag(Optional($0.offset)) }
                }
                .fixedSize()
                Picker("Cycles", selection: $cycleColumn) { ForEach(names, id: \.offset) { Text($0.element).tag($0.offset) } }.fixedSize()
            }
        }
        FEMNumberField(title: L("Signal value of the solved load case"), info: L("Example: the case was solved with 500 N and the signal is a force in N, so enter 500. All stresses scale with the signal."), value: $reference)
        if table.skippedRows > 0 { Text("\(table.skippedRows) rows without numbers were skipped.").font(.caption).foregroundStyle(.orange) }
        Button("Use this spectrum") {
            do {
                model.femSettings.fatigue.spectrum = try isHistory
                    ? table.rainflowSpectrum(name: fileName, column: column, reference: reference)
                    : table.blockSpectrum(name: fileName, amplitude: column, mean: meanColumn, cycles: cycleColumn, reference: reference)
                self.table = nil
                error = nil
            } catch { self.error = error.localizedDescription }
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private func summary(_ spectrum: FEMLoadSpectrum) -> some View {
        Text(String(format: L("%@: %.0f cycles from %d values, signal %.4g to %.4g, solved at %.4g"), spectrum.name, spectrum.totalCycles, spectrum.sampleCount,
                    spectrum.minimum, spectrum.maximum, spectrum.referenceValue))
            .font(.caption.monospacedDigit())
        Chart(Array(spectrum.cumulative.enumerated()), id: \.offset) { item in
            LineMark(x: .value(L("Cumulative cycles"), max(item.element.cycles, 0.5)), y: .value(L("Amplitude"), item.element.amplitude))
                .interpolationMethod(.stepStart)
        }
        .chartXScale(type: .log)
        .chartXAxisLabel(L("Cumulative cycles"))
        .chartYAxisLabel(L("Signal amplitude"))
        .frame(height: 140)
        if let seconds = spectrum.durationSeconds, seconds > 0, let life = model.femFatigueResult?.sequenceRepetitions, life.isFinite {
            Text(String(format: L("Service life about %.3g h if the time column is in seconds."), life * seconds / 3600)).font(.callout.weight(.medium))
        }
    }
}
