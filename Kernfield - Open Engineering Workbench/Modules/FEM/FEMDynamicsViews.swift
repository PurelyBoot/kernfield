//
//  FEMDynamicsViews.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Eigenfrequency table, mode selection and mode-shape animation.
struct FEMModalPanel: View {
    @Environment(WorkbenchModel.self) private var model
    let modal: FEMModalResults
    @State private var isAnimating = false
    @State private var amplitude = 0.6

    var body: some View {
        GroupBox(modal.isBuckling ? L("Buckling") : L("Eigenmodes")) {
            VStack(alignment: .leading, spacing: 10) {
                if modal.isBuckling, let factor = modal.modes.map(\.frequencyHz).filter({ $0 > 0 }).min() {
                    Label(factor < 1 ? String(format: L("The part buckles below the applied load (factor %.2f)."), factor)
                          : String(format: L("The loads may grow by a factor of %.2f until the part buckles."), factor),
                          systemImage: factor < 1 ? "xmark.octagon" : factor < 3 ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(factor < 1 ? .red : factor < 3 ? .orange : .green)
                }
                if modal.excludedRigidBodyModes > 0 {
                    Text("\(modal.excludedRigidBodyModes) rigid-body modes below \(CalculiXInpWriter.rigidBodyCutoffHz.formatted()) Hz left out.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    GridRow {
                        Text("Mode").font(.caption.weight(.semibold))
                        Text(modal.isBuckling ? L("Load factor") : L("Frequency")).font(.caption.weight(.semibold))
                        Text("")
                    }
                    ForEach(Array(modal.modes.enumerated()), id: \.offset) { index, mode in
                        GridRow {
                            Text("\(mode.number)").monospacedDigit()
                            Text(String(format: modal.isBuckling ? "%.4g ×" : "%.4g Hz", mode.frequencyHz)).monospacedDigit()
                            Button("Show", systemImage: model.femSelectedMode == index ? "eye.fill" : "eye") {
                                model.selectFEMMode(index)
                            }
                            .buttonStyle(.borderless)
                            .help(L("Show mode \(mode.number)"))
                        }
                    }
                }
                HStack {
                    Toggle("Animate mode shape", isOn: $isAnimating)
                    Slider(value: $amplitude, in: 0.1...1)
                        .frame(maxWidth: 160)
                        .accessibilityLabel(L("Animation amplitude"))
                }
                Text("Mode shapes are normalised by CalculiX; the amplitude has no physical size.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isAnimating {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        Color.clear
                            .frame(height: 0)
                            .onChange(of: context.date) { _, date in
                                model.femDeformationExaggeration = amplitude * sin(date.timeIntervalSinceReferenceDate * 2 * .pi / 1.5)
                            }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: isAnimating) { _, running in
            if !running { model.femDeformationExaggeration = amplitude }
        }
    }
}

/// Stress-life fatigue assessment of the static result.
struct FEMFatiguePanel: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GroupBox("Fatigue (stress-life)") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $model.femSettings.fatigue.isEnabled) {
                    FieldInfoLabel(title: L("Assess fatigue"), info: L("Scales the static von Mises field to amplitude and mean per block, corrects the mean stress and sums the damage over the blocks (Palmgren–Miner) on the material's S-N curve."))
                }
                if model.femSettings.fatigue.isEnabled {
                    settings(model: model)
                    if let error = model.femFatigueError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let result = model.femFatigueResult {
                        results(result)
                    } else {
                        Text("Run a static solve with stress output to assess fatigue.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: model.femSettings.fatigue) { _, _ in model.refreshFEMFatigue() }
        .onChange(of: model.femSettings.materialID) { _, _ in model.refreshFEMFatigue() }
    }

    private func settings(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Mean stress", selection: $model.femSettings.fatigue.correction) {
                    ForEach(FEMMeanStressCorrection.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 260)
                LabeledContent {
                    TextField("f", value: $model.femSettings.fatigue.lowCycleFraction, format: .number).frame(width: 60)
                } label: {
                    FieldInfoLabel(title: "f", info: L("Fraction of Rm reached at 10³ cycles (Shigley Fig. 6-18): 0.9 for Rm ≤ 490 MPa, down to about 0.77 for high-strength steel."))
                }
                LabeledContent {
                    TextField("k", value: $model.femSettings.fatigue.marinFactor, format: .number).frame(width: 60)
                } label: {
                    FieldInfoLabel(title: L("Marin factor"), info: L("Product of the surface, size, load, temperature and reliability factors that reduce the polished-specimen fatigue strength (1 = polished specimen)."))
                }
            }
            HStack {
                Picker("Below the endurance limit", selection: Binding(
                    get: { model.femSettings.fatigue.minerRule ?? .original },
                    set: { model.femSettings.fatigue.minerRule = $0 == .original ? nil : $0 }
                )) {
                    ForEach(FEMMinerRule.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 460)
                Toggle(isOn: Binding(get: { model.femSettings.fatigue.usesSignedStress ?? false },
                                     set: { model.femSettings.fatigue.usesSignedStress = $0 ? true : nil })) {
                    FieldInfoLabel(title: L("Signed stress"), info: L("Counts areas under compression as compression, so a mean value there is not treated as harmful tension."))
                }
            }
            FEMSpectrumEditor()
            if model.femSettings.fatigue.spectrum == nil { blocks(model: model) }
        }
    }

    private func blocks(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Block").font(.caption.weight(.semibold))
                    Text("Amplitude ×").font(.caption.weight(.semibold))
                    Text("Mean ×").font(.caption.weight(.semibold))
                    Text("Cycles").font(.caption.weight(.semibold))
                    Text("")
                }
                ForEach($model.femSettings.fatigue.blocks) { $block in
                    GridRow {
                        TextField("Name", text: $block.name).frame(width: 110)
                        TextField("a", value: $block.amplitudeFactor, format: .number).frame(width: 70)
                        TextField("m", value: $block.meanFactor, format: .number).frame(width: 70)
                        TextField("n", value: $block.cycles, format: .number).frame(width: 100)
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            let id = block.id
                            model.femSettings.fatigue.blocks.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Remove block \(block.name)"))
                        .disabled(model.femSettings.fatigue.blocks.count <= 1)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            Button("Add block", systemImage: "plus") {
                let count = model.femSettings.fatigue.blocks.count + 1
                model.femSettings.fatigue.blocks.append(FEMFatigueBlock(name: L("Block \(count)"), amplitudeFactor: 1, meanFactor: 0, cycles: 1e5))
            }
            .buttonStyle(.bordered)
            Text("σ_a = amplitude × σ(load case), σ_m = mean × σ(load case). A fully reversed load is amplitude 1, mean 0; a pulsating load 0 → F is amplitude 0.5, mean 0.5.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func results(_ result: FEMFatigue.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(L("Damage per sequence (Miner)"), value: String(format: "%.3g", result.worstDamage))
            LabeledContent(L("Sequences to failure"), value: result.sequenceRepetitions.isInfinite ? L("infinite (below the endurance limit)") : String(format: "%.3g", result.sequenceRepetitions))
            LabeledContent(model.femSettings.fatigue.spectrum == nil ? L("Goodman safety factor (block 1, peak)") : L("Goodman safety factor (largest cycle)"), value: result.minimumSafetyFactor.isInfinite ? "∞" : String(format: "%.2f", result.minimumSafetyFactor))
            if let worst = result.worstNodeIndex, let node = model.femNodalResults?.nodes[safe: worst] {
                LabeledContent(L("Critical point (X, Y, Z)"), value: String(format: "(%.1f, %.1f, %.1f) mm", node.position.x * 1e3, node.position.y * 1e3, node.position.z * 1e3))
            }
            Chart {
                ForEach(Array(stride(from: 3.0, through: 8.0, by: 0.1)), id: \.self) { exponent in
                    LineMark(x: .value(L("Cycles (log₁₀ N)"), exponent),
                             y: .value(L("Fatigue strength [MPa]"), result.curve.strength(atCycles: pow(10, exponent)) / 1e6))
                }
            }
            .chartXAxisLabel(L("log₁₀ N"))
            .chartYAxisLabel("S [MPa]")
            .frame(height: 160)
            .accessibilityLabel(L("S-N curve of the material"))
            Text(String(format: L("S-N curve: S = %.0f MPa · N^%.4f, fatigue strength %.0f MPa at %.0e cycles."),
                        result.curve.a / 1e6, result.curve.b, result.curve.fatigueStrengthPa / 1e6, result.curve.fatigueCycles))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            ForEach(result.notes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
