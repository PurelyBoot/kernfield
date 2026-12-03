//
//  SolverRunMonitorView.swift
//  Kernfield - Open Engineering Workbench
//
//  Live diagram in the Run step: force coefficients (top) and compute time
//  per step (bottom) on one shared time axis, plus a cautious trend verdict.
//  Two stacked panels instead of a second y-axis, so neither scale can be
//  misread against the other.
//

import Charts
import SwiftUI

struct SolverRunMonitorView: View {
    let casePath: String
    /// Log names to look for, e.g. `["simpleFoam"]` or `["pimpleFoam", "foamRun"]`.
    let solvers: [String]
    let isTransient: Bool
    let isRunning: Bool
    /// Fluid density for converting coefficients back to forces (N); nil hides forces.
    var fluidDensity: Double?
    /// Courant number above which the log is flagged (nil: not checked).
    var courantLimit: Double?
    /// False for cases without a forceCoeffs function object (e.g. the channel).
    var expectsForces = true

    @State private var snapshot: SolverRunSnapshot
    @State private var window: HistoryWindow = .lastHalf
    @State private var showsMoment = false
    @State private var selectedTime: Double?

    init(
        casePath: String,
        solvers: [String],
        isTransient: Bool,
        isRunning: Bool,
        fluidDensity: Double? = nil,
        courantLimit: Double? = nil,
        expectsForces: Bool = true,
        preloaded: SolverRunSnapshot = SolverRunSnapshot()
    ) {
        self.casePath = casePath
        self.solvers = solvers
        self.isTransient = isTransient
        self.isRunning = isRunning
        self.fluidDensity = fluidDensity
        self.courantLimit = courantLimit
        self.expectsForces = expectsForces
        _snapshot = State(initialValue: preloaded)
    }

    enum HistoryWindow: String, CaseIterable, Identifiable {
        case all, lastHalf, lastFifth
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L("Whole run")
            case .lastHalf: L("Last 50 %")
            case .lastFifth: L("Last 20 %")
            }
        }
        var fraction: Double {
            switch self {
            case .all: 1
            case .lastHalf: 0.5
            case .lastFifth: 0.2
            }
        }
    }

    private struct Point: Identifiable {
        let series: String
        let time: Double
        let value: Double
        var id: String { "\(series)|\(time)" }
    }

    var body: some View {
        let assessment = SolverRunAnalysis.evaluate(
            forces: snapshot.forces, log: snapshot.log,
            isTransient: isTransient, courantLimit: courantLimit,
            expectsForces: expectsForces
        )
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isRunning ? "Live run monitor" : "Run monitor")
                    .font(.headline)
                if isRunning {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Picker("Range", selection: $window) {
                    ForEach(HistoryWindow.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await reload() }
                }
                .labelStyle(.iconOnly)
                .help("Read force file and solver log again")
            }

            assessmentLabel(assessment)

            let xDomain = domain()
            if expectsForces {
                forcePanel(xDomain: xDomain)
            }
            timingPanel(xDomain: xDomain)
            latestValues
            Text(isTransient
                 ? L("Top: dimensionless force coefficients over simulation time. Bottom: wall-clock seconds the solver needed per time step. The verdict is a heuristic from the history so far, not a proof of convergence.")
                 : L("Top: dimensionless force coefficients per iteration. Bottom: wall-clock seconds the solver needed per iteration. The verdict is a heuristic from the history so far, not a proof of convergence."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: "\(casePath)|\(isRunning)") {
            await reload()
            while isRunning, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await reload()
            }
        }
    }

    // MARK: Panels

    @ViewBuilder
    private func forcePanel(xDomain: ClosedRange<Double>?) -> some View {
        let components = snapshot.forces.plottedComponents.filter { $0 != "Cm" || showsMoment }
        let points = components.flatMap { name in
            Self.thinned(snapshot.forces.values(of: name)).filter { inDomain($0.time, xDomain) }
                .map { Point(series: name, time: $0.time, value: $0.value) }
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Force coefficients [–]").font(.caption.bold())
                Spacer()
                if snapshot.forces.components.contains("Cm") {
                    Toggle("Show Cm", isOn: $showsMoment)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            if points.isEmpty {
                placeholder(snapshot.forceFileFound
                            ? L("The force file contains no readable samples yet.")
                            : L("No force data for this case (yet). The diagram fills in once postProcessing/forceCoeffs is written."))
            } else {
                Chart {
                    ForEach(points) { point in
                        LineMark(x: .value("Time", point.time), y: .value("Coefficient", point.value))
                            .foregroundStyle(by: .value("Component", point.series))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    selectionRule
                }
                .chartForegroundStyleScale(domain: components, range: components.map(Self.color))
                .chartXScale(domain: xDomain ?? 0...1)
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis { Self.alignedYAxis }
                .chartXSelection(value: $selectedTime)
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 170)
                .accessibilityLabel(Text("Force coefficients over time"))
            }
        }
    }

    @ViewBuilder
    private func timingPanel(xDomain: ClosedRange<Double>?) -> some View {
        let steps = snapshot.log.steps.count > 2 ? Array(snapshot.log.steps.dropFirst()) : snapshot.log.steps
        let points = Self.thinnedSteps(steps).filter { inDomain($0.time, xDomain) }
        VStack(alignment: .leading, spacing: 4) {
            Text(isTransient ? "Compute time per time step [s]" : "Compute time per iteration [s]")
                .font(.caption.bold())
            if points.isEmpty {
                placeholder(snapshot.logFound
                            ? L("The solver log has no ExecutionTime entries yet.")
                            : L("No solver log found yet."))
            } else {
                Chart {
                    ForEach(points, id: \.time) { step in
                        LineMark(x: .value("Time", step.time), y: .value("Seconds", step.seconds))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    selectionRule
                }
                .chartXScale(domain: xDomain ?? 0...1)
                .chartYAxis { Self.alignedYAxis }
                .chartXAxisLabel(isTransient ? L("Simulation time [s]") : L("Iteration"))
                .chartXSelection(value: $selectedTime)
                .frame(height: 90)
                .accessibilityLabel(Text("Compute time per step"))
                Text("Regular spikes at the write interval come from writing fields to disk and are normal.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Fixed-width tick labels so both panels share the exact same plot width
    /// and their time axes line up.
    private static var alignedYAxis: some AxisContent {
        AxisMarks(position: .trailing) { value in
            AxisGridLine()
            AxisValueLabel {
                if let number = value.as(Double.self) {
                    Text(String(format: "%.3g", number))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .leading)
                }
            }
        }
    }

    @ChartContentBuilder
    private var selectionRule: some ChartContent {
        if let selectedTime {
            RuleMark(x: .value("Selected", selectedTime))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    /// Values at the hovered time (or the latest sample) as text — never colour alone.
    @ViewBuilder
    private var latestValues: some View {
        let forces = snapshot.forces
        let row = selectedTime.flatMap { time in forces.rows.min { abs($0.time - time) < abs($1.time - time) } } ?? forces.rows.last
        let step = selectedTime.flatMap { time in snapshot.log.steps.min { abs($0.time - time) < abs($1.time - time) } } ?? snapshot.log.steps.last
        if row != nil || step != nil {
            HStack(spacing: 14) {
                if let time = row?.time ?? step?.time {
                    Text(String(format: L("t = %.4g"), time))
                }
                if let row {
                    ForEach(forces.plottedComponents, id: \.self) { name in
                        if let index = forces.components.firstIndex(of: name), index < row.values.count {
                            Text(verbatim: "\(name) \(String(format: "%.4f", row.values[index]))")
                        }
                    }
                    if let density = fluidDensity, let u = forces.magUInf, let area = forces.referenceArea,
                       let cdIndex = forces.components.firstIndex(of: "Cd"), cdIndex < row.values.count {
                        Text(String(format: L("Drag %.3g N"), row.values[cdIndex] * 0.5 * density * u * u * area))
                    }
                }
                if let step {
                    Text(String(format: L("%.3g s/step"), step.seconds))
                }
                if let courant = snapshot.log.maxCourant, isTransient {
                    Text(String(format: L("Co max %.3g"), courant))
                }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
    }

    private func assessmentLabel(_ assessment: SolverRunAssessment) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(assessment.headline, systemImage: assessment.systemImage)
                .font(.callout)
                .foregroundStyle(assessment.isCritical ? Color.red : assessment.isWarning ? Color.orange : assessment.trend == .settled || assessment.trend == .stableOscillation ? Color.green : Color.secondary)
            ForEach(assessment.notes, id: \.self) { note in
                Text("• " + note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 8)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Data

    private func reload() async {
        let path = casePath
        let names = solvers
        let loaded = await Task.detached(priority: .utility) {
            SolverRunSnapshot.load(casePath: path, solvers: names)
        }.value
        if loaded != snapshot { snapshot = loaded }
    }

    /// Shared x-range of both panels, cut to the chosen tail of the run.
    private func domain() -> ClosedRange<Double>? {
        let times = snapshot.forces.rows.map(\.time) + snapshot.log.steps.map(\.time)
        guard let low = times.min(), let high = times.max(), high > low else { return nil }
        let start = high - (high - low) * window.fraction
        return start...high
    }

    private func inDomain(_ time: Double, _ domain: ClosedRange<Double>?) -> Bool {
        domain.map { $0.contains(time) } ?? true
    }

    private static func color(_ component: String) -> Color {
        switch component {
        case "Cd": .blue
        case "Cl": .orange
        case "Cs": .teal
        default: .purple
        }
    }

    private static func thinned(_ values: [(time: Double, value: Double)], limit: Int = 1200) -> [(time: Double, value: Double)] {
        guard values.count > limit else { return values.filter { $0.value.isFinite } }
        let stride = Int((Double(values.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: values.count, by: stride).map { values[$0] }
        if let last = values.last, result.last?.time != last.time { result.append(last) }
        return result.filter { $0.value.isFinite }
    }

    private static func thinnedSteps(_ steps: [SolverStepTiming], limit: Int = 1200) -> [SolverStepTiming] {
        guard steps.count > limit else { return steps }
        let stride = Int((Double(steps.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: steps.count, by: stride).map { steps[$0] }
        if let last = steps.last, result.last != last { result.append(last) }
        return result
    }
}
