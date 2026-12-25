//
//  MaterialCharts.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Stress–strain curve with the single specimens, S–N curve and values over temperature.
struct MaterialCurvesView: View {
    let material: EngineeringMaterial

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let curve = material.stressStrainReference, curve.isUsable(kind: .stressStrain) {
                section(L("Stress–strain curve"), curve) {
                    Chart {
                        ForEach(material.tensileTests ?? []) { test in
                            ForEach(test.curve.indices, id: \.self) { i in
                                LineMark(x: .value("Strain", test.curve[i].x * 100), y: .value("Stress", test.curve[i].stressPa / 1e6), series: .value("Specimen", test.id.uuidString))
                            }
                            .foregroundStyle(.secondary.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        }
                        ForEach(curve.points.indices, id: \.self) { i in
                            LineMark(x: .value("Strain", curve.points[i].x * 100), y: .value("Stress", curve.points[i].stressPa / 1e6), series: .value("Specimen", "reference"))
                        }
                        .foregroundStyle(.blue)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    .chartXAxisLabel(L("Engineering strain [%]"))
                    .chartYAxisLabel(L("Engineering stress [MPa]"))
                }
                if material.tensileTests?.isEmpty == false {
                    Text("Blue: curve used by the FEM. Grey: single specimens.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let curve = material.stressLifeReference, curve.isUsable(kind: .stressLife) {
                section(L("S–N curve (R = −1)"), curve) {
                    Chart(curve.points.indices, id: \.self) { i in
                        LineMark(x: .value("Cycles", curve.points[i].x), y: .value("Amplitude", curve.points[i].stressPa / 1e6)).foregroundStyle(.blue)
                        PointMark(x: .value("Cycles", curve.points[i].x), y: .value("Amplitude", curve.points[i].stressPa / 1e6)).foregroundStyle(.blue)
                    }
                    .chartXScale(type: .log)
                    .chartYScale(domain: AshbyChart.range(curve.points.map { $0.stressPa / 1e6 }), type: .log)
                    .chartYAxis { AshbyChart.logMarks(AshbyChart.range(curve.points.map { $0.stressPa / 1e6 })) }
                    .chartXAxisLabel(L("Cycles to failure"))
                    .chartYAxisLabel(L("Stress amplitude [MPa]"))
                }
            }
            temperature
        }
    }

    private func section(_ title: String, _ curve: MaterialReferenceCurve, @ViewBuilder chart: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            chart().frame(height: 210)
            Text([curve.state, curve.source, curve.basis?.title].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    @ViewBuilder private var temperature: some View {
        let columns = MaterialTemperaturePoint.columns.map { column in
            (property: column.property, points: (material.temperatureTable ?? []).compactMap { p in p[keyPath: column.path].map { (t: p.celsius, v: $0 / column.property.scale) } }.sorted { $0.t < $1.t })
        }.filter { !$0.points.isEmpty }
        if !columns.isEmpty {
            Text("Values over temperature").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14)], spacing: 14) {
                ForEach(columns, id: \.property) { column in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(column.property.title) [\(column.property.unit)]").font(.caption).foregroundStyle(.secondary)
                        Chart(column.points, id: \.t) { point in
                            LineMark(x: .value("T", point.t), y: .value("Value", point.v)).foregroundStyle(.blue)
                            PointMark(x: .value("T", point.t), y: .value("Value", point.v)).foregroundStyle(.blue).symbolSize(20)
                        }
                        .chartXAxisLabel("°C")
                        .frame(height: 120)
                    }
                }
            }
        }
    }
}

/// Property map after Ashby on logarithmic axes.
struct AshbyChart: View {
    let materials: [EngineeringMaterial]
    let x: MaterialProperty
    let y: MaterialProperty
    /// Lines of equal performance pass through the selected material.
    let selection: MaterialSelection
    @Binding var selected: UUID?
    @State private var hovered: UUID?

    struct Point: Identifiable, Equatable {
        var id: UUID
        var name: String
        var category: MaterialCategory
        var x, y: Double
    }

    static func points(_ materials: [EngineeringMaterial], x: MaterialProperty, y: MaterialProperty) -> [Point] {
        materials.compactMap { m in
            guard let a = m[x], let b = m[y], a > 0, b > 0 else { return nil }
            return Point(id: m.id, name: m.name, category: m.category, x: a / x.scale, y: b / y.scale)
        }
    }

    /// Outline of one class in log scale.
    static func hull(_ points: [Point]) -> [SIMD2<Double>] {
        let logs: [SIMD2<Double>] = points.map { p in SIMD2<Double>(log10(p.x), log10(p.y)) }
        let sorted = logs.sorted { (a: SIMD2<Double>, b: SIMD2<Double>) -> Bool in a.x == b.x ? a.y < b.y : a.x < b.x }
        guard sorted.count >= 3 else { return [] }
        func half(_ list: [SIMD2<Double>]) -> [SIMD2<Double>] {
            var out: [SIMD2<Double>] = []
            for p in list {
                while out.count >= 2 {
                    let origin: SIMD2<Double> = out[out.count - 2]
                    let a: SIMD2<Double> = out[out.count - 1] - origin
                    let b: SIMD2<Double> = p - origin
                    if a.x * b.y - a.y * b.x > 1e-12 { break }
                    out.removeLast()
                }
                out.append(p)
            }
            return Array(out.dropLast())
        }
        let ring = half(sorted) + half(sorted.reversed())
        guard ring.count >= 3 else { return [] }
        return (ring + [ring[0]]).map { p in SIMD2<Double>(pow(10, p.x), pow(10, p.y)) }
    }

    static func range(_ values: [Double]) -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max() else { return 0.1...10 }
        return low / 1.4...high * 1.4
    }

    /// 1, 2 and 5 of each decade, thinned out over many decades.
    static func ticks(_ range: ClosedRange<Double>) -> [Double] {
        let low = Int(log10(range.lowerBound).rounded(.down)), high = Int(log10(range.upperBound).rounded(.up))
        let steps: [Double] = log10(range.upperBound / range.lowerBound) > 3 ? [1] : [1, 2, 5]
        return (low...high).flatMap { decade in steps.map { $0 * pow(10, Double(decade)) } }.filter { range.contains($0) }
    }

    static func logMarks(_ range: ClosedRange<Double>) -> some AxisContent {
        AxisMarks(values: ticks(range)) { value in
            AxisGridLine()
            AxisValueLabel {
                if let v = value.as(Double.self) { Text(verbatim: v.formatted(.number.precision(.significantDigits(1...2)).grouping(.never))) }
            }
        }
    }

    private static func color(_ category: MaterialCategory) -> Color {
        switch category {
        case .metals: return .blue
        case .plasticsConventional: return .orange
        case .plasticsFFF: return .green
        case .composites: return .purple
        }
    }

    var body: some View {
        let points = Self.points(materials, x: x, y: y)
        let used = MaterialCategory.allCases.filter { c in points.contains { $0.category == c } }
        let xRange = Self.range(points.map(\.x)), yRange = Self.range(points.map(\.y))
        let marked = points.filter { $0.id == selected || $0.id == hovered }
        let guide = selected.flatMap { id in materials.first { $0.id == id } }.flatMap {
            selection.guide(through: $0, x: x, y: y, xRange: xRange.lowerBound * x.scale...xRange.upperBound * x.scale)
        }?.map { SIMD2($0.x / x.scale, $0.y / y.scale) }
        VStack(alignment: .leading, spacing: 8) {
            if points.isEmpty {
                ContentUnavailableView("No values", systemImage: "chart.dots.scatter", description: Text("No material has both properties."))
            } else {
                Text(verbatim: "↑ \(y.title) [\(y.unit)]   → \(x.title) [\(x.unit)]").font(.caption).foregroundStyle(.secondary)
                Chart {
                    ForEach(used) { category in
                        let ring = Self.hull(points.filter { $0.category == category })
                        ForEach(ring.indices, id: \.self) { i in
                            LineMark(x: .value("x", ring[i].x), y: .value("y", ring[i].y), series: .value("Class", category.rawValue))
                        }
                        .foregroundStyle(Self.color(category).opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                    if let guide {
                        ForEach(guide.indices, id: \.self) { i in
                            LineMark(x: .value("x", guide[i].x), y: .value("y", guide[i].y), series: .value("Class", "guide"))
                        }
                        .foregroundStyle(Color.gray)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    }
                    ForEach(points) { point in
                        PointMark(x: .value("x", point.x), y: .value("y", point.y))
                            .foregroundStyle(by: .value("Class", point.category.title))
                            .symbol(by: .value("Class", point.category.title))
                            .symbolSize(point.id == selected ? 170 : 70)
                    }
                    ForEach(marked) { point in
                        PointMark(x: .value("x", point.x), y: .value("y", point.y))
                            .opacity(0)
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                Text(point.name).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.background.opacity(0.9), in: Capsule())
                            }
                    }
                }
                .chartForegroundStyleScale(domain: used.map(\.title), range: used.map(Self.color))
                .chartXScale(domain: xRange, type: .log)
                .chartYScale(domain: yRange, type: .log)
                .chartXAxis { Self.logMarks(xRange) }
                .chartYAxis { Self.logMarks(yRange) }
                .chartPlotStyle { $0.clipped() }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                if case .active(let location) = phase { hovered = nearest(location, points, proxy, geometry) } else { hovered = nil }
                            }
                            .onTapGesture { location in if let id = nearest(location, points, proxy, geometry) { selected = id } }
                    }
                }
                .frame(minHeight: 340)
                .accessibilityLabel(Text("\(y.title) over \(x.title), \(points.count) materials"))
                let missing = materials.count - points.count
                HStack {
                    if guide != nil { Text("Dashed: equally good for “\(selection.objective.title)”. Better materials lie on the upper side.") }
                    if missing > 0 { Text("\(missing) materials have no value for one of the axes.") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func nearest(_ location: CGPoint, _ points: [Point], _ proxy: ChartProxy, _ geometry: GeometryProxy) -> UUID? {
        guard let frame = proxy.plotFrame else { return nil }
        let origin = geometry[frame].origin
        let distances = points.compactMap { p -> (id: UUID, d: CGFloat)? in
            guard let px = proxy.position(forX: p.x), let py = proxy.position(forY: p.y) else { return nil }
            return (p.id, hypot(px + origin.x - location.x, py + origin.y - location.y))
        }
        guard let best = distances.min(by: { $0.d < $1.d }), best.d < 24 else { return nil }
        return best.id
    }
}
