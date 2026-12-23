//
//  ValidationSettingsSection.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Settings → Validation: short state of the reference cases and the way to their window.
struct ValidationSettingsSection: View {
    let model: WorkbenchModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("Validation") {
            Text("Each case is a problem whose answer is known from a formula or from measurements. Kernfield computes it with the real solvers, and you see how close it gets. Your project is not touched.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Last results", value: summary)
            if let run = model.validationRun {
                LabeledContent("Running now", value: [ValidationCatalog.all.first { $0.id == run.caseID }?.title, run.headline]
                    .compactMap { $0 }.joined(separator: " · "))
                ProgressView(value: run.fraction).accessibilityLabel(L("Progress of the reference case"))
            }
            Button("Open reference cases…", systemImage: "checkmark.seal") { openWindow(id: ValidationWindow.windowID) }
        }
        .onAppear { model.loadValidationOutcomes() }
    }

    private var summary: String {
        let total = ValidationCatalog.all.count
        let states = ValidationCatalog.all.compactMap { model.validationOutcomes[$0.id]?.state }
        let passed = states.filter { $0 == .passed }.count
        let failed = states.filter { ![.passed, .notRun, .running].contains($0) }.count
        return L("\(passed) of \(total) passed, \(failed) failed, \(total - passed - failed) not computed")
    }
}
