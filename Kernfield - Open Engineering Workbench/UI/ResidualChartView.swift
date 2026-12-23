//
//  ResidualChartView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Compact convergence curve: the remaining error of every equation over the run.
struct ResidualChartView: View {
    let residuals: SolverResidualSeries
    var countsIterations = true
    var height: CGFloat = 150

    private struct Point: Identifiable {
        let field: String
        let time: Double
        let value: Double
        var id: String { "\(field)|\(time)" }
    }

    /// At most `limit` samples of a field: the first of each step, evenly thinned.
    static func thinned(_ samples: [SolverResidualSample], limit: Int = 300) -> [SolverResidualSample] {
        var first: [SolverResidualSample] = []
        for sample in samples where first.last?.time != sample.time { first.append(sample) }
        guard first.count > limit else { return first }
        let stride = Int((Double(first.count) / Double(limit)).rounded(.up))
        var result = Swift.stride(from: 0, to: first.count, by: stride).map { first[$0] }
        if let last = first.last, result.last != last { result.append(last) }
        return result
    }

    var body: some View {
        let points = residuals.plottedFields.flatMap { field in
            Self.thinned(residuals.samples(of: field)).map { Point(field: field, time: $0.time, value: $0.initialResidual) }
        }
        if points.count >= 4 {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Remaining error of each equation (residual)")).font(.caption.bold())
                Chart(points) { point in
                    LineMark(x: .value("Time", point.time), y: .value("Residual", point.value))
                        .foregroundStyle(by: .value("Field", point.field))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                .chartYScale(type: .log)
                .chartXAxisLabel(countsIterations ? L("Iteration") : L("Simulation time [s]"))
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: height)
                .accessibilityLabel(Text(L("Remaining error of each equation (residual)")))
                Text(countsIterations
                     ? L("Falling curves mean the solution settles. When they stay level, further iterations change little.")
                     : L("In a run over time the curves stay at one level: every time step starts with a new small error and removes it."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
