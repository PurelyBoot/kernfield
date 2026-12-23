//
//  CCXConvergenceView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Live error of the iterative equation solver with its target, trend, and remaining time.
struct CCXConvergenceView: View {
    let convergence: CCXConvergence
    @State private var hovered: Int?

    private static func scientific(_ value: Double) -> String { String(format: "%.1e", value) }

    /// Keeps the best and worst value of every slice, so the jumps stay visible.
    static func thinned(_ samples: [CCXConvergence.Sample], slices: Int = 200) -> [CCXConvergence.Sample] {
        guard samples.count > slices * 2 else { return samples }
        let size = Int((Double(samples.count) / Double(slices)).rounded(.up))
        var result: [CCXConvergence.Sample] = []
        for start in stride(from: 0, to: samples.count, by: size) {
            let slice = samples[start..<min(samples.count, start + size)]
            guard let low = slice.min(by: { $0.error < $1.error }),
                  let high = slice.max(by: { $0.error < $1.error }) else { continue }
            result += low.iteration < high.iteration ? [low, high] : (low == high ? [low] : [high, low])
        }
        if let last = samples.last, result.last != last { result.append(last) }
        return result
    }

    var body: some View {
        if convergence.samples.count >= 3, convergence.target > 0 {
            let forecast = convergence.forecast
            VStack(alignment: .leading, spacing: 6) {
                Text(convergence.system > 1
                     ? L("Error of the equation solver · system \(convergence.system)")
                     : L("Error of the equation solver")).font(.caption.bold())
                chart(forecast)
                facts(forecast)
                if let stalled = convergence.stalledIterations {
                    Label(L("No better value for \(stalled) iterations. That is unusually long; a coarser mesh or more supports may be needed."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func chart(_ forecast: CCXConvergence.Forecast?) -> some View {
        let samples = Self.thinned(convergence.samples)
        let current = convergence.samples.last?.iteration ?? 1
        let end = max(current, forecast?.total ?? current)
        let highest = convergence.samples.map(\.error).max() ?? 1
        let error = L("Error"), trend = L("Trend"), target = L("Target")
        return Chart {
            ForEach(samples, id: \.iteration) { sample in
                LineMark(x: .value("Iteration", sample.iteration), y: .value("Error", sample.error),
                         series: .value("Series", error))
                    .foregroundStyle(by: .value("Series", error))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if let forecast {
                LineMark(x: .value("Iteration", forecast.startIteration), y: .value("Error", forecast.startError),
                         series: .value("Series", trend))
                    .foregroundStyle(by: .value("Series", trend))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
                LineMark(x: .value("Iteration", forecast.total), y: .value("Error", convergence.target),
                         series: .value("Series", trend))
                    .foregroundStyle(by: .value("Series", trend))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
            RuleMark(y: .value("Error", convergence.target))
                .foregroundStyle(by: .value("Series", target))
                .lineStyle(StrokeStyle(lineWidth: 2))
                .annotation(position: .top, alignment: .leading) {
                    Text(L("Target \(Self.scientific(convergence.target))")).font(.caption2).foregroundStyle(.secondary)
                }
            if let hovered, let sample = nearest(hovered) {
                RuleMark(x: .value("Iteration", sample.iteration))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text(L("Iteration \(sample.iteration) · error \(Self.scientific(sample.error))"))
                            .font(.caption2.monospacedDigit())
                            .padding(4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    }
            }
        }
        .chartForegroundStyleScale(domain: [error, trend, target], range: [Color.blue, Color.orange, Color.green])
        .chartYScale(domain: (convergence.target / 3)...(highest * 2), type: .log)
        .chartXScale(domain: 0...Int(Double(end) * 1.04 + 1))
        .chartXSelection(value: $hovered)
        .chartXAxisLabel(L("Iteration"))
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(String(format: "%.0e", number)) }
                }
            }
        }
        .chartLegend(position: .top, alignment: .leading)
        .frame(height: 200)
        .accessibilityLabel(Text(L("Error of the equation solver")))
        .accessibilityValue(Text(convergence.remainingText))
    }

    private func nearest(_ iteration: Int) -> CCXConvergence.Sample? {
        convergence.samples.min { abs($0.iteration - iteration) < abs($1.iteration - iteration) }
    }

    @ViewBuilder private func facts(_ forecast: CCXConvergence.Forecast?) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
            if !convergence.isFinished {
                row(L("Remaining"), convergence.remainingText)
                if let forecast {
                    row(L("Expected end"), L("iteration \(forecast.total) (\(forecast.earliest) to \(forecast.latest))"))
                }
            }
            if let best = convergence.best {
                row(L("Best error"), L("\(Self.scientific(best.error)) at iteration \(best.iteration)"))
            }
            if let recent = convergence.recentSecondsPerIteration, let average = convergence.averageSecondsPerIteration {
                row(L("Time per iteration"), L("\(recent.formatted(.number.precision(.fractionLength(2)))) s now · \(average.formatted(.number.precision(.fractionLength(2)))) s on average"))
            }
        }
        .font(.caption.monospacedDigit())
        if !convergence.isFinished {
            Text("The error jumps and often stays level for a while before it falls. The trend follows the best values so far and gets more reliable towards the end.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value)
        }
    }
}
