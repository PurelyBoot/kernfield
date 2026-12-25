//
//  CFDResultChartsView.swift
//  Kernfield - Open Engineering Workbench
//
//  Result-step diagrams from data the case already wrote: residual
//  convergence from the solver log, force coefficients from
//  postProcessing/forceCoeffs, and max Courant when present. Missing or
//  incomplete series show an explicit placeholder instead of an empty plot.
//

import Charts
import SwiftUI

struct CFDResultChartsView: View {
    let casePath: String
    let solvers: [String]
    let isTransient: Bool
    var expectsForces = true
    /// Already-loaded forceCoeffs summary from the workbench (optional overlay).
    var forceResult: ForceCoefficientsResult? = nil
    var exportDirectory: URL? = nil

    @State private var snapshot = SolverRunSnapshot()
    @State private var loadedAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                metadataCaption
                Spacer(minLength: 8)
                Button(L("Refresh"), systemImage: "arrow.clockwise") {
                    reload()
                }
                .labelStyle(.iconOnly)
                .help(L("Re-read the solver log and forceCoeffs files"))
            }

            residualChart
            if expectsForces {
                forceChart
            }
            courantChart

            Text(L("Charts use the case files on disk. Residuals are initial residuals of the linear solvers; they are not a validation of the physical result."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { reload() }
        .onChange(of: casePath) { _, _ in reload() }
    }

    // MARK: - Captions

    private var metadataCaption: some View {
        VStack(alignment: .leading, spacing: 2) {
            if casePath.isEmpty {
                Text(L("No case selected."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(String(format: L("Case · %@"), URL(fileURLWithPath: casePath).lastPathComponent))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let log = snapshot.logSourceName {
                    Text(String(format: L("Residuals · %@"), log))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let forcePath = snapshot.forceSourcePath ?? forceResult.map({ "\($0.timeDirectory)/\($0.sourceFile)" }) {
                    Text(String(format: L("Forces · %@"), forcePath))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let loadedAt {
                    Text(String(format: L("Read at %@"), loadedAt.formatted(date: .omitted, time: .standard)))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let last = snapshot.log.lastTime {
                    Text(isTransient
                          ? String(format: L("Latest simulation time t = %.4g s"), last)
                          : String(format: L("Latest iteration = %.0f"), last))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var timeLabel: String { isTransient ? L("Simulation time [s]") : L("Iteration") }

    /// The first iterations overshoot by orders of magnitude and would flatten the curve.
    private static func exported(_ history: [ForceCoefficientSample]) -> [ForceCoefficientSample] {
        history.count > 100 ? Array(history.dropFirst(history.count / 10)) : history
    }

    // MARK: - Residual convergence

    @ViewBuilder
    private var residualChart: some View {
        let fields = snapshot.log.residuals.plottedFields
        let points = fields.flatMap { field in
            Self.thinnedResiduals(snapshot.log.residuals.samples(of: field)).map {
                ResidualPoint(field: field, time: $0.time, value: $0.initialResidual)
            }
        }
        chartPanel(
            title: L("Residual convergence"),
            yLabel: L("Initial residual [–]"),
            xLabel: isTransient ? L("Simulation time [s]") : L("Iteration")
        ) {
            if !snapshot.logFound {
                placeholder(L("No solver log found yet. Residuals appear after the first iterations are written to log.<solver>."))
            } else if points.count < 2 {
                placeholder(L("Residual history incomplete — need at least two samples per field."))
            } else {
                Chart {
                    ForEach(points) { point in
                        LineMark(
                            x: .value("Time", point.time),
                            y: .value("Residual", point.value)
                        )
                        .foregroundStyle(by: .value("Field", point.field))
                        .lineStyle(StrokeStyle(lineWidth: 1.8))
                        .interpolationMethod(.linear)
                    }
                }
                .chartForegroundStyleScale(domain: fields, range: fields.map(Self.residualColor))
                .chartYScale(type: .log)
                .chartYAxisLabel(L("Initial residual [–]"))
                .chartXAxisLabel(isTransient ? L("Simulation time [s]") : L("Iteration"))
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 180)
                .accessibilityLabel(Text(L("Residual convergence")))
                PlotExportMenu(figure: PlotFigure(title: L("Residual convergence"), xLabel: timeLabel, yLabel: L("Initial residual [–]"),
                                                  series: fields.map { field in .init(name: field, points: points.filter { $0.field == field }.map { SIMD2($0.time, $0.value) }) },
                                                  isLogarithmic: true), name: "residuals", directory: exportDirectory)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Forces

    @ViewBuilder
    private var forceChart: some View {
        chartPanel(
            title: L("Force coefficients"),
            yLabel: L("Coefficient [–]"),
            xLabel: isTransient ? L("Simulation time [s]") : L("Iteration")
        ) {
            if let forceResult, forceResult.history.count >= 2 {
                ForceHistoryChartView(result: forceResult, showsHeading: false)
                PlotExportMenu(figure: PlotFigure(title: L("Force coefficients"), xLabel: timeLabel, yLabel: L("Coefficient [–]"), series: [
                    .init(name: "Cd", points: Self.exported(forceResult.history).map { SIMD2($0.time, $0.cd) }),
                    .init(name: "Cl", points: Self.exported(forceResult.history).map { SIMD2($0.time, $0.cl) }),
                ]), name: "force-coefficients", directory: exportDirectory)
                    .controlSize(.small)
            } else if snapshot.forces.rows.count >= 2 {
                let components = snapshot.forces.plottedComponents.filter { $0 != "Cm" }
                let points = components.flatMap { name in
                    Self.thinnedForces(snapshot.forces.values(of: name)).map {
                        ForcePoint(series: name, time: $0.time, value: $0.value)
                    }
                }
                Chart {
                    ForEach(points) { point in
                        LineMark(
                            x: .value("Time", point.time),
                            y: .value("Coefficient", point.value)
                        )
                        .foregroundStyle(by: .value("Component", point.series))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                .chartForegroundStyleScale(domain: components, range: components.map(Self.forceColor))
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxisLabel(L("Coefficient [–]"))
                .chartXAxisLabel(isTransient ? L("Simulation time [s]") : L("Iteration"))
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 160)
                .accessibilityLabel(Text(L("Force coefficients")))
            } else if snapshot.forceFileFound || forceResult != nil {
                placeholder(L("Force history incomplete — need at least two coefficient samples."))
            } else {
                placeholder(L("No forceCoeffs output for this case yet."))
            }
        }
    }

    // MARK: - Courant

    @ViewBuilder
    private var courantChart: some View {
        let samples = Self.thinnedCourant(snapshot.log.courantHistory)
        chartPanel(
            title: L("Max Courant number"),
            yLabel: L("Co_max [–]"),
            xLabel: isTransient ? L("Simulation time [s]") : L("Iteration")
        ) {
            if samples.count < 2 {
                if snapshot.logFound {
                    placeholder(L("No Courant history in the log (typical for steady simpleFoam)."))
                } else {
                    EmptyView()
                }
            } else {
                Chart {
                    ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                        LineMark(
                            x: .value("Time", sample.time),
                            y: .value("Courant", sample.maxCourant)
                        )
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                .chartYAxisLabel(L("Co_max [–]"))
                .chartXAxisLabel(isTransient ? L("Simulation time [s]") : L("Iteration"))
                .frame(height: 110)
                .accessibilityLabel(Text(L("Max Courant number")))
            }
        }
    }

    // MARK: - Layout helpers

    private func chartPanel<Content: View>(
        title: String,
        yLabel: String,
        xLabel: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold())
            Text("\(yLabel) · \(xLabel)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func placeholder(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func reload() {
        snapshot = SolverRunSnapshot.load(casePath: casePath, solvers: solvers)
        loadedAt = Date()
    }

    // MARK: - Thinning / colours

    private struct ResidualPoint: Identifiable {
        let field: String
        let time: Double
        let value: Double
        var id: String { "\(field)|\(time)" }
    }

    private struct ForcePoint: Identifiable {
        let series: String
        let time: Double
        let value: Double
        var id: String { "\(series)|\(time)" }
    }

    private static func thinnedResiduals(_ samples: [SolverResidualSample], limit: Int = 1200) -> [SolverResidualSample] {
        guard samples.count > limit else { return samples }
        let stride = Int((Double(samples.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: samples.count, by: stride).map { samples[$0] }
        if let last = samples.last, result.last != last { result.append(last) }
        return result
    }

    private static func thinnedForces(_ samples: [(time: Double, value: Double)], limit: Int = 1500) -> [(time: Double, value: Double)] {
        guard samples.count > limit else { return samples }
        let stride = Int((Double(samples.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: samples.count, by: stride).map { samples[$0] }
        if let last = samples.last, result.last?.time != last.time { result.append(last) }
        return result
    }

    private static func thinnedCourant(_ samples: [SolverCourantSample], limit: Int = 1200) -> [SolverCourantSample] {
        guard samples.count > limit else { return samples }
        let stride = Int((Double(samples.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: samples.count, by: stride).map { samples[$0] }
        if let last = samples.last, result.last != last { result.append(last) }
        return result
    }

    private static func residualColor(_ field: String) -> Color {
        switch field {
        case "Ux", "U": .blue
        case "Uy": .cyan
        case "Uz": .teal
        case "p", "p_rgh": .orange
        case "k": .purple
        case "omega", "epsilon": .pink
        case "nuTilda": .mint
        case "T": .red
        default: .secondary
        }
    }

    private static func forceColor(_ name: String) -> Color {
        switch name {
        case "Cd": .blue
        case "Cl": .orange
        case "Cs": .green
        case "Cm": .purple
        default: .secondary
        }
    }
}
