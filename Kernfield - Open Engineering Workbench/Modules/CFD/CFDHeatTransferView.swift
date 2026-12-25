//
//  CFDHeatTransferView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import UniformTypeIdentifiers
import simd

/// Heat between the flow and the body: inputs, run and result.
struct CFDHeatTransferView: View {
    @Environment(WorkbenchModel.self) private var model
    let casePath: String

    @State private var result: CFDHeatResult?
    @State private var latestTime: String?
    @State private var message: String?
    @State private var isExpanded = false
    @State private var selected: UUID?

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                if let result { CFDHeatResultView(casePath: casePath, result: result, isOutdated: isOutdated(result)) }
                inputs
                actions
            }
            .padding(.top, 6)
        } label: {
            Text("Heat transfer").font(.headline)
                .fieldInfo(L("How hot the body gets in this flow. The temperature is calculated in the fluid and in the material at once, on top of the finished flow."))
        }
        .accessibilityIdentifier("cfd.heat")
        .task(id: casePath) { reload() }
        .onChange(of: model.isSimulationRunning) { _, _ in reload() }
    }

    private func reload() {
        result = CFDHeatResult.load(casePath: casePath)
        latestTime = OpenFOAMMeshAdaptation.latestTimeDirectory(casePath: casePath)
        message = nil
        if result != nil { isExpanded = true }
    }

    private func isOutdated(_ result: CFDHeatResult) -> Bool {
        guard result.settings == model.cfdSettings.heat, result.flowTime == latestTime else { return true }
        let flux = URL(fileURLWithPath: casePath).appendingPathComponent("\(result.flowTime)/phi")
        let solved = (try? flux.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return solved.map { $0 > result.date } ?? false
    }

    // MARK: Inputs

    private func number(_ title: LocalizedStringKey, _ value: Binding<Double>, width: CGFloat = 90) -> some View {
        LabeledContent(title) { TextField(title, value: value, format: .number).labelsHidden().textFieldStyle(.roundedBorder).frame(width: width) }
    }

    private var boxes: [PreviewBox] {
        let heat = model.cfdSettings.heat
        return heat.sources.filter { !$0.isWholeBody }.map { PreviewBox(id: $0.id, name: $0.name, minimum: $0.minimum, maximum: $0.maximum, isSelected: $0.id == selected) }
            + heat.materialBoxes.map { PreviewBox(id: $0.id, name: $0.name, minimum: $0.minimum, maximum: $0.maximum, isSelected: $0.id == selected) }
    }

    @ViewBuilder
    private var inputs: some View {
        @Bindable var model = model
        let materials = model.availableMaterials.filter { $0.thermalConductivityWPerMK != nil }
        HStack(spacing: 16) {
            Picker("Material of the body", selection: Binding(
                get: { materials.first { $0.name == model.cfdSettings.heat.materialName && $0.thermalConductivityWPerMK == model.cfdSettings.heat.conductivity }?.id },
                set: { id in
                    guard let material = materials.first(where: { $0.id == id }), let k = material.thermalConductivityWPerMK else { return }
                    model.cfdSettings.heat.materialName = material.name
                    model.cfdSettings.heat.conductivity = k
                }
            )) {
                Text("Own value").tag(Optional<UUID>.none)
                ForEach(materials) { Text($0.name).tag(Optional($0.id)) }
            }
            .frame(maxWidth: 320)
            number("Conductivity [W/(m·K)]", $model.cfdSettings.heat.conductivity)
        }
        if !boxes.isEmpty {
            GeometryPreviewView(stlPath: model.importedGeometryPath, boxes: boxes, onBoxChange: { change in
                if let i = model.cfdSettings.heat.sources.firstIndex(where: { $0.id == change.id }) {
                    model.cfdSettings.heat.sources[i].minimum = change.minimum
                    model.cfdSettings.heat.sources[i].maximum = change.maximum
                } else if let i = model.cfdSettings.heat.materialBoxes.firstIndex(where: { $0.id == change.id }) {
                    model.cfdSettings.heat.materialBoxes[i].minimum = change.minimum
                    model.cfdSettings.heat.materialBoxes[i].maximum = change.maximum
                }
            }, minimumViewportSize: CGSize(width: 240, height: 200))
            .frame(height: 280)
        }
        Text("Heat sources").font(.subheadline.weight(.semibold))
        ForEach($model.cfdSettings.heat.sources) { $source in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    if !source.isWholeBody { selection(source.id, source.name) }
                    TextField("Name", text: $source.name).textFieldStyle(.roundedBorder).frame(width: 130)
                    Picker("Where", selection: $source.isWholeBody) {
                        Text("Whole body").tag(true)
                        Text("Box").tag(false)
                    }
                    .labelsHidden().fixedSize()
                    .onChange(of: source.isWholeBody) { _, isWhole in
                        if !isWhole, let box = centreBox { (source.minimum, source.maximum) = box; selected = source.id }
                    }
                    Picker("Kind", selection: $source.kind) { ForEach(CFDHeatSource.Kind.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                    TextField("Value", value: $source.value, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                    remove(source.name) { model.cfdSettings.heat.sources.removeAll { $0.id == source.id } }
                }
                if !source.isWholeBody { CFDBoxFields(minimum: $source.minimum, maximum: $source.maximum) }
            }
        }
        ForEach($model.cfdSettings.heat.materialBoxes) { $box in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    selection(box.id, box.name)
                    TextField("Name", text: $box.name).textFieldStyle(.roundedBorder).frame(width: 130)
                    Menu("Material") { ForEach(materials) { m in Button(m.name) { box.name = m.name; box.conductivity = m.thermalConductivityWPerMK ?? box.conductivity } } }
                        .fixedSize()
                    number("Conductivity [W/(m·K)]", $box.conductivity)
                    remove(box.name) { model.cfdSettings.heat.materialBoxes.removeAll { $0.id == box.id } }
                }
                CFDBoxFields(minimum: $box.minimum, maximum: $box.maximum)
            }
        }
        HStack {
            Button("Add heat source", systemImage: "plus") {
                var source = CFDHeatSource(name: L("Heat source \(model.cfdSettings.heat.sources.count + 1)"), isWholeBody: false)
                if let box = centreBox { (source.minimum, source.maximum) = box }
                model.cfdSettings.heat.sources.append(source)
                selected = source.id
            }
            Button("Add other material", systemImage: "plus") {
                var box = CFDHeatMaterialBox()
                if let centre = centreBox { (box.minimum, box.maximum) = centre }
                model.cfdSettings.heat.materialBoxes.append(box)
                selected = box.id
            }
            .help(L("Material inside this box conducts differently from the rest of the body, for example a plastic holder."))
        }
        .controlSize(.small)
        if model.cfdSettings.caseKind == .internalFlow {
            HStack(spacing: 16) {
                number("Outside heat transfer [W/(m²·K)]", $model.cfdSettings.heat.outsideCoefficient)
                number("Outside temperature [°C]", $model.cfdSettings.heat.outsideTemperature)
            }
            .help(L("Heat that leaves through the dry outer faces. Still air takes about 5 to 10 W/(m²·K); 0 means insulated."))
        }
        if model.cfdSettings.fluid == .custom {
            HStack(spacing: 16) {
                number("Heat capacity of the fluid [J/(kg·K)]", $model.cfdSettings.heat.customHeatCapacity)
                number("Conductivity of the fluid [W/(m·K)]", $model.cfdSettings.heat.customConductivity)
            }
        }
        HStack {
            Toggle("Own cell size in the body [mm]", isOn: Binding(
                get: { model.cfdSettings.heat.cellSizeMillimetres != nil }, set: { model.cfdSettings.heat.cellSizeMillimetres = $0 ? 2 : nil }))
            if model.cfdSettings.heat.cellSizeMillimetres != nil {
                TextField("Cell size", value: Binding(get: { model.cfdSettings.heat.cellSizeMillimetres ?? 2 }, set: { model.cfdSettings.heat.cellSizeMillimetres = $0 }), format: .number)
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 70)
            }
        }
        .help(L("Without a value, about four cells fit across the mean wall thickness."))
    }

    /// Middle third of the body.
    private var centreBox: (SIMD3<Double>, SIMD3<Double>)? {
        model.geometryBoundingBox.map { b in
            let low = SIMD3(b.minX, b.minY, b.minZ), size = SIMD3(b.maxX, b.maxY, b.maxZ) - low
            return (low + size / 3, low + size * 2 / 3)
        }
    }

    private func selection(_ id: UUID, _ name: String) -> some View {
        Button { selected = selected == id ? nil : id } label: {
            Image(systemName: selected == id ? "largecircle.fill.circle" : "circle").foregroundStyle(selected == id ? Color.orange : Color.secondary)
        }
        .buttonStyle(.borderless).accessibilityLabel(L("Select \(name)"))
    }

    private func remove(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) { Image(systemName: "minus.circle").accessibilityLabel(L("Remove \(name)")) }.buttonStyle(.borderless)
    }

    // MARK: Run

    @ViewBuilder
    private var actions: some View {
        let problem = model.cfdSettings.heat.validationMessage
        HStack {
            Button("Calculate temperatures", systemImage: "thermometer.medium") {
                message = nil
                let path = casePath
                model.startCFDHeat(casePath: path) { outcome in
                    guard path == casePath else { return }
                    switch outcome {
                    case .success(let new): result = new; latestTime = new.flowTime
                    case .failure(is CancellationError): message = L("Heat calculation cancelled.")
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(problem != nil || latestTime == nil || model.isComputeBusy || model.isSimulationRunning)
            .accessibilityIdentifier("cfd.heat.run")
            if model.isCFDHeatRunning {
                Button("Cancel") { Task { await model.cancelCFDHeat(casePath: casePath) } }
                ProgressView(value: model.computeProgress).frame(width: 140)
                Text(model.computeDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
        if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
        if let message { Text(message).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        if model.cfdSettings.solver.isTransient { Text("The last written moment of the flow is used.").font(.caption).foregroundStyle(.secondary) }
        Text("The flow stays as calculated: buoyancy and radiation are not included, and the fluid keeps its properties at inflow temperature.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Figures of a finished heat calculation.
struct CFDHeatResultView: View {
    @Environment(WorkbenchModel.self) private var model
    let casePath: String
    let result: CFDHeatResult
    let isOutdated: Bool
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isOutdated {
                Label("The flow or the inputs changed after this calculation.", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.orange)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                row(L("Hottest place in the body"), "%.1f °C", result.bodyMaximum, isStrong: true)
                row(L("Mean body temperature"), "%.1f °C", result.bodyMean)
                row(L("Mean wall temperature"), "%.1f °C", result.wallMean)
                ForEach(result.sources) { source in
                    GridRow {
                        Text(source.name).foregroundStyle(.secondary)
                        Text(String(format: L("%.1f °C on average, %.1f °C at most"), source.mean, source.maximum)).monospacedDigit()
                    }
                }
                row(L("Heat to the fluid"), "%.4g W", result.heatToFluid)
                if result.heatToSurroundings != 0 { row(L("Heat to the surroundings"), "%.4g W", result.heatToSurroundings) }
                if let h = result.coefficient { row(L("Heat transfer coefficient"), "%.3g W/(m²·K)", h) }
                if let r = result.resistance { row(L("Thermal resistance"), "%.3g K/W", r) }
            }
            Label(result.isReliable
                  ? String(format: L("Settled after %d iterations; the heat balance closes within %.1f %%."), result.iterations, result.imbalance * 100)
                  : result.isConverged ? String(format: L("The heat balance is off by %.1f %%. A finer mesh at the wall and in the body helps."), result.imbalance * 100)
                  : L("The temperatures are still changing. Treat them as a first estimate."),
                  systemImage: result.isReliable ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.caption).foregroundStyle(result.isReliable ? Color.green : Color.orange)
            if result.isHalfModel { hint(L("Half model: heat flows are doubled to the whole body.")) }
            if result.buoyancy > 0.1 {
                hint(L("The flow is so slow that warm fluid would rise noticeably. The real temperatures may be lower or higher."))
            }
            if result.possibleRadiation > 0.05 * abs(result.totalHeat) {
                hint(String(format: L("Radiation is left out. A dark surface at this temperature could give off up to %.3g W more."), result.possibleRadiation))
            }
            HStack {
                Button("Show temperatures", systemImage: "square.split.2x1") {
                    model.showInResults(casePath: URL(fileURLWithPath: casePath).appendingPathComponent(CFDHeatCaseWriter.folderName).path)
                }
                Button("Export CSV…", systemImage: "square.and.arrow.up", action: export)
            }
            .controlSize(.small)
            if let message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
    }

    private func row(_ title: String, _ format: String, _ value: Double, isStrong: Bool = false) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(String(format: format, value)).monospacedDigit().fontWeight(isStrong ? .semibold : .regular)
        }
    }

    private func hint(_ text: String) -> some View { Label(text, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }

    private func export() {
        do {
            let url = try PreviewCapture.resolveOutputURL(suggestedName: "heat-transfer", ext: "csv", exportDirectory: model.cfdExportsDirectoryURL,
                                                          panelTitle: L("Export CSV…"), contentTypes: [.commaSeparatedText])
            try result.csv.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { message = error.localizedDescription }
    }
}
