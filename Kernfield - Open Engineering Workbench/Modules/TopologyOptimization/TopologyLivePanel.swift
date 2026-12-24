//
//  TopologyLivePanel.swift
//  Kernfield - Open Engineering Workbench
//
//  The running optimisation on the Run page: shape, figures and stiffness course.
//

import Charts
import SwiftUI

/// One iteration as the live view shows it.
struct TopologyLivePoint: Sendable, Equatable {
    var attempt: Int
    var iteration: Int
    var volumeFraction: Double
    /// Stiffness compared with the full design space, 0…1.
    var relativeStiffness: Double
}

struct TopologyLivePanel<Start: View>: View {
    var shape: TopologyLiveShape?
    var points: [TopologyLivePoint]
    var isRunning: Bool
    var maximumIterations: Int
    var height: CGFloat
    /// Shown until the first iteration is finished.
    @ViewBuilder var start: () -> Start

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let shape {
                    TopologyLivePreview(shape: shape).frame(height: height)
                } else {
                    start().overlay(alignment: .topLeading) {
                        CaseWorkflowPreviewBadge(
                            text: isRunning ? L("Start: full design space. The first shape appears after the first iteration.")
                                            : L("Design space. The part takes shape here during the run."),
                            systemImage: isRunning ? "hourglass" : "cube.transparent"
                        )
                        .padding(8)
                    }
                }
                if let last = points.last {
                    HStack(spacing: 24) {
                        figure(L("Iteration"), "\(last.iteration) / \(maximumIterations)")
                        if last.attempt > 1 { figure(L("Attempt"), "\(last.attempt)") }
                        figure(L("Volume"), last.volumeFraction.formatted(.percent.precision(.fractionLength(0))))
                        figure(L("Stiffness vs. full block"), last.relativeStiffness.formatted(.percent.precision(.fractionLength(0))))
                    }
                    course(points.filter { $0.attempt == last.attempt })
                }
            }
            .padding(.vertical, 4)
        } label: {
            Label(isRunning ? L("Live view of the current iteration") : L("Live view"), systemImage: "dot.radiowaves.left.and.right")
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }

    @ViewBuilder
    private func course(_ points: [TopologyLivePoint]) -> some View {
        if points.count >= 2 {
            VStack(alignment: .leading, spacing: 4) {
                Text("Stiffness vs. full block over the iterations").font(.caption).foregroundStyle(.secondary)
                Chart(points, id: \.iteration) { point in
                    LineMark(x: .value("Iteration", point.iteration), y: .value("Stiffness", point.relativeStiffness * 100))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                .chartXScale(domain: 1...max(2, points.last?.iteration ?? 2))
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel { if let number = value.as(Double.self) { Text(verbatim: "\(Int(number.rounded())) %") } }
                    }
                }
                .frame(height: 110)
            }
        }
    }
}
