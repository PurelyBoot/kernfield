//
//  TopologyVariantViews.swift
//  Kernfield - Open Engineering Workbench
//
//  The parts of one search side by side, and the limits of the shown part.
//

import Charts
import SwiftUI

/// Mass against stiffness for all parts of one run. A click shows that part.
struct TopologyVariantChart: View {
    var runs: [TopologyRunRecord]
    var selected: UUID?
    var select: (UUID) -> Void

    private struct Point: Identifiable {
        var id: UUID
        var grams: Double
        var stiffness: Double
        var holds: Bool
    }

    private var points: [Point] {
        runs.compactMap { run in
            guard let bionic = run.result.bionic, let mass = run.keptMassKilograms else { return nil }
            return Point(id: run.id, grams: mass * 1000, stiffness: bionic.relativeStiffness * 100, holds: bionic.keepsLimits)
        }
        .sorted { $0.grams < $1.grams }
    }

    var body: some View {
        let points = points
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(points) { point in
                    LineMark(x: .value("Mass", point.grams), y: .value("Stiffness", point.stiffness))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                ForEach(points) { point in
                    PointMark(x: .value("Mass", point.grams), y: .value("Stiffness", point.stiffness))
                        .symbol(point.holds ? BasicChartSymbolShape.circle : .cross)
                        .symbolSize(point.id == selected ? 190 : 90)
                        .foregroundStyle(point.holds ? Color.green : Color.orange)
                        .annotation(position: .top) {
                            if point.id == selected {
                                Text(verbatim: "\(Self.mass(point.grams)) · \(String(format: "%.0f %%", point.stiffness))").font(.caption.weight(.semibold)).monospacedDigit()
                            }
                        }
                }
            }
            .chartXScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel(L("Mass [g]"))
            .chartYAxisLabel(L("Stiffness vs. full block [%]"))
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let frame = proxy.plotFrame else { return }
                            let origin = geometry[frame].origin
                            let tap = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
                            func distance(_ point: Point) -> CGFloat {
                                let at = proxy.position(for: (point.grams, point.stiffness)) ?? CGPoint(x: -1000, y: -1000)
                                return hypot(at.x - tap.x, at.y - tap.y)
                            }
                            if let nearest = points.min(by: { distance($0) < distance($1) }), distance(nearest) < 40 { select(nearest.id) }
                        }
                }
            }
            .frame(height: 210)
            HStack(spacing: 18) {
                Label(L("Keeps every limit"), systemImage: "circle.fill").foregroundStyle(.green)
                Label(L("Breaks a limit"), systemImage: "xmark").foregroundStyle(.orange)
                Text("Click a point to show that part.").foregroundStyle(.secondary)
            }
            .font(.caption)
        }
    }

    static func mass(_ grams: Double) -> String { grams >= 1000 ? String(format: "%.2f kg", grams / 1000) : String(format: "%.3g g", grams) }
}

struct TopologyLimitTable: View {
    var limits: [TopologyLimitCheck]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            GridRow { Text("Limit"); Text("Reached"); Text("Allowed"); Text("Used") }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(limits, id: \.limit) { item in
                GridRow {
                    Label(item.limit.title, systemImage: item.isKept ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(item.isKept ? Color.green : Color.red)
                    Text(item.formatted(item.value))
                    Text(verbatim: "\(item.limit == .stress || item.limit == .displacement ? "≤" : "≥") \(item.formatted(item.allowed))")
                    Text(String(format: "%.0f %%", min(9.99, item.utilisation) * 100))
                }
                .monospacedDigit()
            }
        }
    }
}
