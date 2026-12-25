//
//  CFDFanCurve.swift
//  Kernfield - Open Engineering Workbench
//
//  Operating point of a duct with its pump or fan: where the curve of the
//  machine meets the resistance of the duct.
//

import SwiftUI

struct CFDFanCurve: Equatable, Codable, Sendable {
    enum FlowUnit: String, CaseIterable, Identifiable, Codable, Sendable {
        case cubicMetresPerSecond = "m³/s", cubicMetresPerHour = "m³/h", litresPerMinute = "l/min"
        var id: String { rawValue }
        /// Units per m³/s.
        var factor: Double {
            switch self {
            case .cubicMetresPerSecond: return 1
            case .cubicMetresPerHour: return 3600
            case .litresPerMinute: return 60_000
            }
        }
    }

    /// One "flow pressure" pair per line, from the data sheet.
    var text = ""
    var unit = FlowUnit.cubicMetresPerHour

    /// (volume flow [m³/s], pressure rise [Pa]) by rising flow.
    var points: [SIMD2<Double>] {
        var seen: Set<Double> = []
        return text.split(whereSeparator: \.isNewline).compactMap { line -> SIMD2<Double>? in
            // "120; 85,5", "120 85.5" and "120<tab>85.5"; a comma is a decimal comma.
            let numbers = line.replacingOccurrences(of: ",", with: ".").split { !($0.isNumber || $0 == "." || $0 == "-" || $0 == "e" || $0 == "E") }.compactMap { Double($0) }
            guard numbers.count == 2, numbers[0] >= 0, numbers.allSatisfy(\.isFinite), seen.insert(numbers[0]).inserted else { return nil }
            return SIMD2(numbers[0] / unit.factor, numbers[1])
        }
        .sorted { $0.x < $1.x }
    }

    /// Meets the duct resistance Δp = Δp₀·(Q/Q₀)ⁿ; nil where the curves do not cross within the data.
    static func operatingPoint(_ curve: [SIMD2<Double>], flow: Double, loss: Double, exponent: Double) -> SIMD2<Double>? {
        guard curve.count >= 2, flow > 0, loss > 0 else { return nil }
        func surplus(_ q: Double, _ rise: Double) -> Double { rise - loss * pow(q / flow, exponent) }
        // The last crossing from surplus to deficit is the stable one.
        for i in curve.indices.dropFirst().reversed() {
            let a = curve[i - 1], b = curve[i]
            guard surplus(a.x, a.y) >= 0, surplus(b.x, b.y) < 0 else { continue }
            var low = 0.0, high = 1.0
            for _ in 0..<60 {
                let t = (low + high) / 2, p = a + t * (b - a)
                if surplus(p.x, p.y) >= 0 { low = t } else { high = t }
            }
            return a + low * (b - a)
        }
        return nil
    }
}

struct CFDFanCurveView: View {
    @Environment(WorkbenchModel.self) private var model
    let result: CFDInternalFlowResult

    /// Laminar pipe losses grow with the flow, turbulent ones with its square.
    private var exponent: Double { model.cfdSettings.turbulenceModel == CFDTurbulenceModel.laminar.rawValue ? 1 : 2 }

    var body: some View {
        @Bindable var model = model
        let curve = model.cfdSettings.fanCurve, points = curve.points
        DisclosureGroup(L("Pump or fan")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading) {
                        Text("Curve from the data sheet: one line per point, flow and pressure rise in Pa").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $model.cfdSettings.fanCurve.text).font(.body.monospaced()).frame(width: 260, height: 96)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
                            .accessibilityLabel(L("Points of the pump or fan curve"))
                    }
                    Picker("Flow in", selection: $model.cfdSettings.fanCurve.unit) { ForEach(CFDFanCurve.FlowUnit.allCases) { Text(verbatim: $0.rawValue).tag($0) } }.fixedSize()
                }
                if points.count >= 2 {
                    let point = CFDFanCurve.operatingPoint(points, flow: result.volumeFlow, loss: result.totalPressureLoss, exponent: exponent)
                    let figure = figure(points, unit: curve.unit)
                    PlotFigureChart(figure: figure).frame(height: 200)
                    PlotExportMenu(figure: figure, name: "operating-point", directory: model.cfdExportsDirectoryURL)
                    if let point {
                        Text(String(format: L("Operating point: %.4g %@ at %.4g Pa · %.3g W of flow power"), point.x * curve.unit.factor, curve.unit.rawValue, point.y, point.x * point.y))
                            .font(.headline).monospacedDigit()
                        let ratio = point.x / result.volumeFlow
                        if abs(ratio - 1) > 0.05 {
                            HStack {
                                Text(String(format: L("The run had %.0f %% of this flow; the loss is scaled from it."), 100 / ratio)).font(.caption).foregroundStyle(.secondary)
                                Button("Use this flow for the next case") {
                                    model.cfdSettings.inletVelocity *= ratio
                                    for i in model.cfdSettings.openings.indices where model.cfdSettings.openings[i].role == .inlet { model.cfdSettings.openings[i].value *= ratio }
                                }
                                .controlSize(.small)
                            }
                        }
                    } else {
                        Label("The curves do not cross within the given points. Add points or choose another machine.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private func figure(_ points: [SIMD2<Double>], unit: CFDFanCurve.FlowUnit) -> PlotFigure {
        let end = points.last?.x ?? 1
        let top = (points.map(\.y).max() ?? 1) * 1.3
        let duct = (0...60).map { i -> SIMD2<Double> in
            let q = end * Double(i) / 60, loss = result.totalPressureLoss * pow(q / result.volumeFlow, exponent)
            return SIMD2(q * unit.factor, loss <= top ? loss : .nan)
        }
        return PlotFigure(title: L("Operating point"), xLabel: L("Volume flow [\(unit.rawValue)]"), yLabel: L("Total pressure [Pa]"), series: [
            .init(name: L("Pump or fan"), points: points.map { SIMD2($0.x * unit.factor, $0.y) }),
            .init(name: L("Duct"), points: duct, isDashed: true),
        ])
    }
}
