//
//  ValidationWindow.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Window with every reference case: what it checks, how it runs and how close
/// Kernfield came to the known answer.
struct ValidationWindow: View {
    static let windowID = "reference-cases"

    @Bindable var model: WorkbenchModel
    @AppStorage("Kernfield.validation.keepsCaseFolders") private var keepsCaseFolders = false

    private var groups: [(module: String, cases: [ValidationCase])] {
        var order: [String] = []
        let all = ValidationCatalog.all
        for item in all where !order.contains(item.moduleID) { order.append(item.moduleID) }
        return order.map { module in (module, all.filter { $0.moduleID == module }) }
    }

    var body: some View {
        let groups = groups
        NavigationSplitView {
            List(selection: $model.selectedValidationCaseID) {
                ForEach(groups, id: \.module) { group in
                    Section(ValidationGuide.moduleTitle(group.module)) {
                        ForEach(group.cases) { item in
                            ValidationListRow(item: item, outcome: model.validationOutcomes[item.id],
                                              isWaiting: model.validationQueue.contains(item.id))
                                .tag(item.id)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .safeAreaInset(edge: .bottom, spacing: 0) { ValidationSummaryBar(cases: groups.flatMap(\.cases), outcomes: model.validationOutcomes) }
        } detail: {
            if let item = groups.flatMap(\.cases).first(where: { $0.id == model.selectedValidationCaseID }) {
                ValidationCaseDetail(model: model, item: item)
                    .id(item.id)
            } else {
                ContentUnavailableView {
                    Label("Reference cases", systemImage: "checkmark.seal")
                } description: {
                    Text("Each case is a problem whose answer is known from a formula or from measurements. Kernfield computes it with the real solvers, and you see how close it gets. Your project is not touched.")
                }
            }
        }
        .navigationTitle(Text("Reference cases"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle("Keep case folders", systemImage: "folder.badge.plus", isOn: $keepsCaseFolders)
                    .help("Keep the solver files of the next runs for inspection")
                if model.isValidationRunning {
                    Button("Stop", systemImage: "stop.fill") { Task { await model.cancelValidation() } }
                        .disabled(model.validationRun?.stopRequested == true)
                } else {
                    Menu {
                        ForEach(groups, id: \.module) { group in
                            Button(ValidationGuide.moduleTitle(group.module)) { model.runValidation(group.cases.map(\.id)) }
                        }
                        Divider()
                        Button("All reference cases") { model.runValidation(groups.flatMap(\.cases).map(\.id)) }
                    } label: {
                        Label("Compute several", systemImage: "play.fill")
                    }
                    .disabled(model.isComputeBusy)
                    .help("Computes several cases one after another. Strength and heat take a few minutes, all flow cases about one and a half hours.")
                }
            }
        }
        .onAppear {
            ValidationCatalog.keepsCaseFolders = keepsCaseFolders
            model.loadValidationOutcomes()
        }
        .onChange(of: keepsCaseFolders) { _, keeps in ValidationCatalog.keepsCaseFolders = keeps }
        .frame(minWidth: 820, minHeight: 520)
    }
}

/// Passed / failed / open counts below the list.
private struct ValidationSummaryBar: View {
    let cases: [ValidationCase]
    let outcomes: [String: ValidationOutcome]

    var body: some View {
        let states = cases.map { outcomes[$0.id]?.state ?? .notRun }
        let passed = states.filter { $0 == .passed }.count
        let open = states.filter { $0 == .notRun || $0 == .running }.count
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                Label(L("\(passed) passed"), systemImage: "checkmark.seal.fill").foregroundStyle(passed > 0 ? .green : .secondary)
                let failed = states.count - passed - open
                Label(L("\(failed) failed"), systemImage: "xmark.seal.fill").foregroundStyle(failed > 0 ? .red : .secondary)
                Label(L("\(open) open"), systemImage: "circle.dashed").foregroundStyle(.secondary)
            }
            .font(.caption)
            .lineLimit(1)
            .padding(10)
        }
        .background(.bar)
    }
}

private struct ValidationListRow: View {
    let item: ValidationCase
    let outcome: ValidationOutcome?
    let isWaiting: Bool

    var body: some View {
        let style = ValidationStateStyle(outcome?.state ?? .notRun)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if outcome?.state == .running {
                ProgressView().controlSize(.mini).frame(width: 16)
            } else {
                Image(systemName: isWaiting ? "clock" : style.symbol).foregroundStyle(isWaiting ? .secondary : style.tint).frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(2)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        if isWaiting, outcome?.state != .running { return L("waiting") }
        switch outcome?.state ?? .notRun {
        case .notRun:
            return [L("not computed yet"), ValidationGuide.durationText(for: item.id)].compactMap { $0 }.joined(separator: " · ")
        case .running: return L("running…")
        case .passed, .failed: return L("deviation \(outcome?.deviation.map(ValidationText.percent) ?? "—")")
        case .error: return L("ended with an error")
        }
    }
}

/// One wording, symbol and colour per state.
struct ValidationStateStyle {
    let symbol: String
    let tint: Color

    init(_ state: ValidationOutcome.State) {
        switch state {
        case .notRun: (symbol, tint) = ("circle.dashed", .secondary)
        case .running: (symbol, tint) = ("hourglass", .accentColor)
        case .passed: (symbol, tint) = ("checkmark.seal.fill", .green)
        case .failed: (symbol, tint) = ("xmark.seal.fill", .red)
        case .error: (symbol, tint) = ("exclamationmark.triangle.fill", .red)
        }
    }
}

enum ValidationText {
    static func percent(_ fraction: Double) -> String { String(format: fraction < 0.1 ? "%.1f %%" : "%.0f %%", fraction * 100) }

    static func value(_ value: Double, unit: String) -> String {
        let number = String(format: "%.4g", value)
        return unit == "—" ? number : number + " " + unit
    }

    /// "1.112 Cd is 5.9 % above the expected 1.05 Cd. Up to 15 % is allowed."
    static func verdict(item: ValidationCase, value: Double) -> String {
        let deviation = percent(item.deviation(of: value))
        let own = self.value(value, unit: item.unit), expected = self.value(item.expected, unit: item.unit)
        let allowed = percent(item.tolerance)
        if item.deviation(of: value) < 0.0005 { return L("Kernfield computes \(own). That matches the known answer.") }
        return value >= item.expected
            ? L("Kernfield computes \(own). That is \(deviation) above the known answer \(expected). Up to \(allowed) is allowed.")
            : L("Kernfield computes \(own). That is \(deviation) below the known answer \(expected). Up to \(allowed) is allowed.")
    }
}

private struct ValidationCaseDetail: View {
    let model: WorkbenchModel
    let item: ValidationCase

    private var outcome: ValidationOutcome? { model.validationOutcomes[item.id] }
    private var run: ValidationRun? { model.validationRuns[item.id] }
    private var guide: ValidationGuide? { ValidationGuide.entry(for: item.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                result
                if let run { ValidationStepList(run: run) }
                if let run, !run.residuals.isEmpty { ResidualChartView(residuals: run.residuals) }
                figures
                source
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let guide {
                    Text(guide.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if outcome?.state != .running {
                Button(outcome == nil ? L("Compute") : L("Compute again"), systemImage: "play.fill") { model.runValidation([item.id]) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isComputeBusy)
                    .help(model.isComputeBusy ? L("Another calculation is running.") : L("Computes this case with the real solver"))
            }
        }
    }

    // MARK: Result

    private var result: some View {
        let state = outcome?.state ?? .notRun
        let style = ValidationStateStyle(state)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: style.symbol).font(.title2).foregroundStyle(style.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(state)).font(.headline)
                    Text(detail(state)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if state == .running, let run {
                ProgressView(value: run.fraction).accessibilityLabel(L("Progress of the reference case"))
            } else {
                ToleranceScale(expected: item.expected, tolerance: item.tolerance, unit: item.unit,
                               quantity: guide?.quantity ?? "", value: outcome?.value)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    private func title(_ state: ValidationOutcome.State) -> String {
        switch state {
        case .notRun: return run?.wasStopped == true ? L("Stopped by you") : L("Not computed yet")
        case .running: return run?.stopRequested == true ? L("Stopping after the current step…") : (run?.headline ?? L("running…"))
        case .passed: return L("Passed: within the tolerance")
        case .failed: return L("Failed: outside the tolerance")
        case .error: return L("Ended with an error, no result")
        }
    }

    private func detail(_ state: ValidationOutcome.State) -> String {
        switch state {
        case .notRun:
            return L("The known answer is \(ValidationText.value(item.expected, unit: item.unit)). Up to \(ValidationText.percent(item.tolerance)) deviation counts as passed.")
                + (ValidationGuide.durationText(for: item.id).map { " " + L("Computing time: \($0).") } ?? "")
        case .running:
            return run?.explanation ?? ""
        case .passed, .failed:
            return outcome?.value.map { ValidationText.verdict(item: item, value: $0) } ?? "—"
        case .error(let message):
            return message
        }
    }

    // MARK: Figures and source

    @ViewBuilder
    private var figures: some View {
        let list = outcome?.state == .running ? (run?.figures ?? []) : (outcome?.figures ?? [])
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Values on the way").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
                    ForEach(list) { figure in
                        GridRow {
                            Text(figure.label).foregroundStyle(.secondary)
                            Text(figure.value).monospacedDigit().textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
            }
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Where the known answer comes from").font(.headline)
            Text(item.reference).font(.callout).textSelection(.enabled)
            if let outcome, let date = outcome.finishedAt {
                Text(([L("Last computed \(date.formatted(date: .abbreviated, time: .shortened))")]
                      + [outcome.seconds.map { L("computing time \(ComputeProgressETA.formatDuration($0))") },
                         outcome.appVersion.map { L("Kernfield \($0)") }].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            let kept = (outcome?.casePaths ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            if !kept.isEmpty {
                Button("Show case folder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(kept.map { URL(fileURLWithPath: $0) })
                }
                .padding(.top, 4)
            }
        }
    }
}

/// The stages of a case with their computing time.
private struct ValidationStepList: View {
    let run: ValidationRun

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Steps").font(.headline)
            ForEach(run.runLabels.indices, id: \.self) { calculation in
                if !run.runLabels[calculation].isEmpty {
                    Text(L("Calculation \(calculation + 1): \(run.runLabels[calculation])")).font(.callout.weight(.medium)).padding(.top, 2)
                }
                ForEach(run.steps.filter { $0.calculation == calculation }) { step in
                    row(step)
                }
            }
        }
    }

    private func row(_ step: ValidationRun.Step) -> some View {
        HStack(spacing: 8) {
            Group {
                switch step.state {
                case .running: ProgressView().controlSize(.mini)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: run.wasStopped ? "pause.circle.fill" : "xmark.circle.fill").foregroundStyle(run.wasStopped ? .orange : .red)
                case .pending: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16)
            Text(step.stage.title).font(.callout)
            Spacer(minLength: 8)
            if let start = step.startedAt {
                if let end = step.endedAt {
                    duration(end.timeIntervalSince(start))
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { context in duration(context.date.timeIntervalSince(start)) }
                }
            }
        }
        .opacity(step.state == .pending ? 0.6 : 1)
        .accessibilityElement(children: .combine)
    }

    private func duration(_ seconds: Double) -> some View {
        Text(seconds < 1 ? "< 1 s" : ComputeProgressETA.formatDuration(seconds))
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

/// Number line with the allowed band, the known answer and Kernfield's value.
struct ToleranceScale: View {
    let expected: Double
    let tolerance: Double
    let unit: String
    let quantity: String
    let value: Double?

    /// Band fills the middle third unless the value lies further out.
    static func domain(expected: Double, tolerance: Double, value: Double?) -> ClosedRange<Double> {
        let band = max(abs(expected) * tolerance, 1e-12)
        let reach = max(band * 2, (value.map { $0.isFinite ? abs($0 - expected) : 0 } ?? 0) * 1.15)
        return (expected - reach)...(expected + reach)
    }

    var body: some View {
        let domain = Self.domain(expected: expected, tolerance: tolerance, value: value)
        let band = abs(expected) * tolerance
        VStack(alignment: .leading, spacing: 4) {
            if !quantity.isEmpty { Text(quantity).font(.caption.bold()) }
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = { (v: Double) in width * (v - domain.lowerBound) / (domain.upperBound - domain.lowerBound) }
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Color.primary.opacity(0.10)).frame(height: 8).offset(y: 10)
                    Capsule().fill(Color.green.opacity(0.45)).frame(width: x(expected + band) - x(expected - band), height: 8)
                        .offset(x: x(expected - band), y: 10)
                    Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 2, height: 20).offset(x: x(expected) - 1, y: 4)
                    if let value, value.isFinite {
                        Circle().fill(abs(value - expected) <= band ? Color.green : .red)
                            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                            .frame(width: 16, height: 16)
                            .offset(x: x(value) - 8, y: 6)
                    }
                }
            }
            .frame(height: 28)
            HStack {
                Text(ValidationText.value(expected - band, unit: unit))
                Spacer()
                Text(L("known answer \(ValidationText.value(expected, unit: unit))"))
                Spacer()
                Text(ValidationText.value(expected + band, unit: unit))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quantity)
        .accessibilityValue(value.map { ValidationText.value($0, unit: unit) } ?? L("Not computed yet"))
    }
}
