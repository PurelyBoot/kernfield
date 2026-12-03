//
//  ValidationSettingsSection.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Settings → Validation: runs the reference cases with the real solvers.
struct ValidationSettingsSection: View {
    let model: WorkbenchModel

    var body: some View {
        Section("Validation") {
            Text("Reference cases with known answers. They run the real solvers in separate case folders and leave your project untouched. Compute cases start the compute environment and take a few minutes each.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(ValidationCatalog.all) { item in
                ValidationCaseRow(item: item, outcome: model.validationOutcomes[item.id], isBusy: model.isValidationRunning) {
                    model.runValidation([item.id])
                }
            }
            HStack {
                Button {
                    model.runValidation(ValidationCatalog.all.map(\.id))
                } label: {
                    Label("Run all reference cases", systemImage: "checkmark.seal")
                }
                .disabled(model.isValidationRunning || model.isComputeBusy || ValidationCatalog.all.isEmpty)
                if model.isValidationRunning {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }
}

private struct ValidationCaseRow: View {
    let item: ValidationCase
    let outcome: ValidationOutcome?
    let isBusy: Bool
    let run: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(item.reference).font(.caption).foregroundStyle(.secondary)
                Text(detail).font(.caption.monospaced()).foregroundStyle(tint)
            }
            Spacer()
            Button(action: run) {
                Label("Run", systemImage: "play.fill")
            }
            .labelStyle(.iconOnly)
            .help(L("Run this reference case"))
            .accessibilityLabel(L("Run \(item.title)"))
            .disabled(isBusy)
        }
        .accessibilityElement(children: .combine)
    }

    private var expected: String {
        L("expected \(String(format: "%.3g", item.expected)) \(item.unit) ± \(String(format: "%.0f", item.tolerance * 100)) %")
    }

    private var detail: String {
        switch outcome?.state ?? .notRun {
        case .notRun: return expected
        case .running: return L("running…") + " · " + expected
        case .passed, .failed:
            let value = outcome?.value.map { String(format: "%.4g", $0) } ?? "—"
            let deviation = outcome?.deviation.map { String(format: "%.1f %%", $0 * 100) } ?? "—"
            return L("\(value) \(item.unit) · deviation \(deviation)") + " · " + expected
        case .error(let message): return message
        }
    }

    private var symbol: String {
        switch outcome?.state ?? .notRun {
        case .notRun: return "circle.dashed"
        case .running: return "hourglass"
        case .passed: return "checkmark.seal.fill"
        case .failed: return "xmark.seal.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch outcome?.state ?? .notRun {
        case .passed: return .green
        case .failed, .error: return .red
        default: return .secondary
        }
    }
}
