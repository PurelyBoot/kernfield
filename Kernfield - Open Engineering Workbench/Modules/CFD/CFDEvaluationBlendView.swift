//
//  CFDEvaluationBlendView.swift
//  Kernfield - Open Engineering Workbench
//
//  Weighted blend of the Cd/Cl evaluation methods. Shows every raw estimate,
//  its normalised weight and contribution; the blended value is an extra row
//  and never replaces the representative result above it.
//

import SwiftUI

struct CFDEvaluationBlendView: View {
    let result: ForceCoefficientsResult
    @Binding var settings: CFDEvaluationBlendSettings

    var body: some View {
        DisclosureGroup(L("Blend evaluation methods")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Combines estimates of the same coefficient from the same force file (same reference area and directions). Raw values stay unchanged; the blend is shown in addition."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(L("Show blended value"), isOn: $settings.isEnabled)
                    .accessibilityIdentifier("cfd.evaluation.blend.enabled")

                if settings.isEnabled {
                    HStack(spacing: 8) {
                        Button(L("Equal weights")) {
                            settings.weights = [.latest: 1, .windowMean: 1, .trailingMean: 1]
                        }
                        .accessibilityIdentifier("cfd.evaluation.blend.preset.equal")
                        Button(L("Means only")) {
                            settings.weights = [.latest: 0, .windowMean: 1, .trailingMean: 1]
                        }
                        .accessibilityIdentifier("cfd.evaluation.blend.preset.means")
                        Button(L("Last value only")) {
                            settings.weights = [.latest: 1, .windowMean: 0, .trailingMean: 0]
                        }
                        .accessibilityIdentifier("cfd.evaluation.blend.preset.latest")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(CFDEvaluationMethod.allCases) { method in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(method.title).foregroundStyle(.secondary)
                                    Text(method.shortHint)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Slider(value: weightBinding(method), in: 0...1, step: 0.05)
                                    .frame(width: 140)
                                    .accessibilityIdentifier("cfd.evaluation.blend.weight.\(method.rawValue)")
                                Text(String(format: "%.2f", settings.weight(method)))
                                    .font(.caption.monospaced())
                            }
                        }
                    }

                    ForEach(CFDEvaluationQuantity.allCases) { quantity in
                        quantityTable(quantity)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("cfd.evaluation.blend")
    }

    private func weightBinding(_ method: CFDEvaluationMethod) -> Binding<Double> {
        Binding(
            get: { settings.weight(method) },
            set: { settings.weights[method] = max(0, $0) }
        )
    }

    @ViewBuilder
    private func quantityTable(_ quantity: CFDEvaluationQuantity) -> some View {
        let estimates = result.evaluationEstimates(for: quantity)
        switch CFDEvaluationBlender.blend(estimates, weights: settings.weights) {
        case .success(let blend):
            VStack(alignment: .leading, spacing: 4) {
                Text(quantity.rawValue).font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                    GridRow {
                        Text(L("Method")).font(.caption.bold())
                        Text(L("Raw value")).font(.caption.bold())
                        Text(L("Samples")).font(.caption.bold())
                        Text(L("Weight")).font(.caption.bold())
                        Text(L("Contribution")).font(.caption.bold())
                    }
                    ForEach(blend.contributions) { item in
                        GridRow {
                            Text(item.estimate.method.title).foregroundStyle(.secondary)
                            Text(String(format: "%.5f", item.estimate.value)).font(.caption.monospaced())
                            Text("\(item.estimate.sampleCount)").font(.caption.monospaced())
                            Text(String(format: "%.0f %%", item.weight * 100)).font(.caption.monospaced())
                            Text(String(format: "%.5f", item.contribution)).font(.caption.monospaced())
                        }
                    }
                    GridRow {
                        Text(L("Blended")).bold()
                        Text(String(format: "%.5f", blend.value)).font(.body.monospaced().bold())
                        Text("")
                        Text("100 %").font(.caption.monospaced())
                        Text(String(format: L("spread %.5f"), blend.spread)).font(.caption.monospaced())
                    }
                }
                Text(L("Reference: \(blend.reference)"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .accessibilityIdentifier("cfd.evaluation.blend.table.\(quantity.rawValue)")
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

/// One Cd/Cl blend row for the main force summary `Grid` (must stay a `GridRow`).
struct CFDEvaluationBlendSummaryRow: View {
    let quantity: CFDEvaluationQuantity
    let result: ForceCoefficientsResult
    let settings: CFDEvaluationBlendSettings

    var body: some View {
        switch CFDEvaluationBlender.blend(result.evaluationEstimates(for: quantity), weights: settings.weights) {
        case .success(let blend):
            GridRow {
                Text(String(format: L("%@ blended"), quantity.rawValue))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(String(format: "%.5f", blend.value))
                        .font(.body.monospaced())
                    Text(String(format: L("spread %.5f"), blend.spread))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("cfd.evaluation.blend.summary.\(quantity.rawValue)")
        case .failure(let error):
            GridRow {
                Text(String(format: L("%@ blend"), quantity.rawValue))
                    .foregroundStyle(.secondary)
                Text(error.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

extension CFDEvaluationMethod {
    var shortHint: String {
        switch self {
        case .latest:
            return L("Final written sample")
        case .windowMean:
            return L("Δt-weighted over the averaging window")
        case .trailingMean:
            return L("Arithmetic mean of the last tenth")
        }
    }
}
