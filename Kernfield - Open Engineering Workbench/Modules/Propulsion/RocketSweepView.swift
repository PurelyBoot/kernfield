import SwiftUI

struct RocketSweepView: View {
    let settings: RocketEngineSettings
    let onExport: ([RocketSweepPoint], RocketSweepParameter) -> Void
    @State private var parameter: RocketSweepParameter = .expansionRatio
    @State private var metric: RocketSweepMetric = .ispAmbient
    @State private var start = 5.0
    @State private var end = 40.0
    @State private var sampleCount = 25
    @State private var points: [RocketSweepPoint] = []

    var body: some View {
        GroupBox("Parameter study · compare designs") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Vary", selection: $parameter) {
                        ForEach(RocketSweepParameter.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Plot", selection: $metric) {
                        ForEach(RocketSweepMetric.allCases) { Text($0.title).tag($0) }
                    }
                }
                HStack {
                    TextField("From", value: $start, format: .number).frame(width: 95)
                    Text("to")
                    TextField("To", value: $end, format: .number).frame(width: 95)
                    Text(parameter.unit)
                    Stepper("\(sampleCount) samples", value: $sampleCount, in: 3...101)
                        .frame(maxWidth: 190)
                }
                if !parameter.isActive(settings) {
                    Text("This input is solved by the selected sizing mode. Change ‘Solve for’ to sweep it.")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Run study", systemImage: "play.fill") {
                        points = RocketParameterSweep.evaluate(settings: settings, parameter: parameter,
                                                               start: start, end: end, samples: sampleCount)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!parameter.isActive(settings) || !start.isFinite || !end.isFinite || end <= start)
                    Button("Export study CSV…", systemImage: "square.and.arrow.up") { onExport(points, parameter) }
                        .disabled(points.isEmpty)
                }
                if !points.isEmpty {
                    let vals = points.map { $0.value(metric) }
                    Text(String(format: L("%@: %.3f–%.3f · %d designs · frozen γ/c* ideal model"), metric.title,
                                vals.min() ?? 0, vals.max() ?? 0, points.count))
                        .font(.caption.monospacedDigit())
                    RocketSweepPlot(points: points, metric: metric)
                        .frame(height: 210)
                    HStack {
                        Text(String(format: "%.3f %@", points.first?.parameterValue ?? 0, parameter.unit))
                        Spacer()
                        Text(String(format: "%.3f %@", points.last?.parameterValue ?? 0, parameter.unit))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text("Each point is a separate sizing calculation; the CSV includes every input and output. Geometry-only changes can leave ideal thrust unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: parameter) { _, newValue in
            let center = newValue.value(settings)
            start = max(0.01, center * 0.5)
            end = max(start + 0.01, center * 1.5)
            points = []
        }
        .onChange(of: settings) { _, _ in points = [] }
    }
}

private struct RocketSweepPlot: View {
    let points: [RocketSweepPoint]
    let metric: RocketSweepMetric

    var body: some View {
        Canvas { context, size in
            guard points.count > 1 else { return }
            let values = points.map { $0.value(metric) }
            let rawMin = values.min() ?? 0, rawMax = values.max() ?? 1
            let padding = max(1e-6, (rawMax - rawMin) * 0.08)
            let lower = rawMin - padding, upper = rawMax + padding
            let left: CGFloat = 54, right: CGFloat = 12, top: CGFloat = 12, bottom: CGFloat = 22
            let width = max(1, size.width - left - right), height = max(1, size.height - top - bottom)
            for tick in 0...4 {
                let y = top + height * CGFloat(tick) / 4
                var grid = Path()
                grid.move(to: CGPoint(x: left, y: y)); grid.addLine(to: CGPoint(x: left + width, y: y))
                context.stroke(grid, with: .color(.secondary.opacity(0.2)))
                context.draw(Text(String(format: "%.2f", upper - (upper - lower) * Double(tick) / 4)).font(.caption2),
                             at: CGPoint(x: 27, y: y))
            }
            var line = Path()
            for (index, value) in values.enumerated() {
                let x = left + width * CGFloat(index) / CGFloat(values.count - 1)
                let y = top + height * CGFloat((upper - value) / (upper - lower))
                if index == 0 { line.move(to: CGPoint(x: x, y: y)) }
                else { line.addLine(to: CGPoint(x: x, y: y)) }
                context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(.green))
            }
            context.stroke(line, with: .color(.green), lineWidth: 2)
        }
        .accessibilityElement()
        .accessibilityLabel(L("Parameter sweep: \(metric.title) for \(points.count) designs"))
        .accessibilityAddTraits(.isImage)
        .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}
