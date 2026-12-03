//
//  ForceHistoryChartView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Cd and Cl over solver time. For steady solves it shows whether the
/// coefficients have settled; for transient (PIMPLE/PISO) solves it also marks
/// the averaging window and the mean that the result table reports.
struct ForceHistoryChartView: View {
    let result: ForceCoefficientsResult
    /// When embedded under a shared “Result charts” heading, hide the local title.
    var showsHeading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeading {
                Text(result.isTimeAveraged ? L("Force history (transient)") : L("Force history (convergence)"))
                    .font(.headline)
            }

            sourceCaption

            if result.history.count < 2 {
                Text(L("Not enough samples for a history yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                coefficientChart(title: "Cd", value: \.cd, color: .blue)
                coefficientChart(title: "Cl", value: \.cl, color: .orange)
                if result.isTimeAveraged {
                    statisticsGrid
                }
                explanation
            }
        }
    }

    private var sourceCaption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: L("Source · %@ / %@"), result.timeDirectory, result.sourceFile))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Text(result.isTimeAveraged ? L("Axes · time [s] · Cd, Cl [–]") : L("Axes · iteration · Cd, Cl [–]"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func coefficientChart(
        title: String,
        value: KeyPath<ForceCoefficientSample, Double>,
        color: Color
    ) -> some View {
        let samples = Self.thinned(result.history)
        let mean = result.isTimeAveraged ? Self.mean(result.averagingWindow.map { $0[keyPath: value] }) : nil

        return VStack(alignment: .leading, spacing: 2) {
            Text("\(title) [–]").font(.caption.bold())
            Chart {
                if let start = result.averagingStartTime, let end = result.history.last?.time {
                    RectangleMark(xStart: .value("Start", start), xEnd: .value("End", end))
                        .foregroundStyle(Color.secondary.opacity(0.12))
                }
                ForEach(samples, id: \.time) { sample in
                    LineMark(x: .value("Time", sample.time), y: .value(title, sample[keyPath: value]))
                        .foregroundStyle(color)
                        .interpolationMethod(.linear)
                }
                if let mean {
                    RuleMark(y: .value("Mean", mean))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .annotation(position: .top, alignment: .trailing) {
                            Text(String(format: L("mean %.4f"), mean))
                                .font(.caption2.monospaced())
                                .foregroundStyle(color)
                        }
                }
            }
            .chartXAxisLabel(result.isTimeAveraged ? L("Time [s]") : L("Iteration"))
            .chartYAxisLabel("\(title) [–]")
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 140)
        }
    }

    private var statisticsGrid: some View {
        let window = result.averagingWindow
        let cd = window.map(\.cd)
        let cl = window.map(\.cl)
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            GridRow {
                Text("")
                Text(L("Mean")).foregroundStyle(.secondary)
                Text(L("Min … Max")).foregroundStyle(.secondary)
                Text(L("Fluctuation ±")).foregroundStyle(.secondary)
            }
            statisticsRow("Cd", cd)
            statisticsRow("Cl", cl)
        }
        .font(.caption)
    }

    private func statisticsRow(_ title: String, _ values: [Double]) -> some View {
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        return GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(String(format: "%.4f", Self.mean(values))).monospaced()
            Text(String(format: "%.4f … %.4f", low, high)).monospaced()
            Text(String(format: "%.4f", (high - low) / 2)).monospaced()
        }
    }

    @ViewBuilder
    private var explanation: some View {
        if result.isTimeAveraged {
            Text(L("A transient solve follows the flow through time, so lift and drag naturally swing back and forth (for example from vortices shedding off the trailing edge). The last value alone means little. The shaded area is the second half of the run, after the start-up phase; the dashed line is its average, and that average is the Cd/Cl reported above. If the curve swings evenly around the dashed line, the result is usable; if it still trends up or down, run longer."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(L("A steady solve iterates towards one final state. The curves should flatten into a horizontal line; only then are the reported Cd/Cl meaningful."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    /// Keeps charts responsive for long runs (thousands of time steps).
    private static func thinned(_ samples: [ForceCoefficientSample], limit: Int = 1500) -> [ForceCoefficientSample] {
        guard samples.count > limit else { return samples }
        let stride = Int((Double(samples.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: samples.count, by: stride).map { samples[$0] }
        if let last = samples.last, result.last != last { result.append(last) }
        return result
    }
}
