import SwiftUI

/// Compact plan view of the simulated route with optional S/F, straights and cones.
struct FormulaStudentTrackMapView: View {
    enum Metric: String, CaseIterable, Identifiable {
        case speed = "Speed"
        case acceleration = "Acceleration"
        case power = "Battery power"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .speed: return L("Speed")
            case .acceleration: return L("Acceleration")
            case .power: return L("Battery power")
            }
        }
    }

    let result: FormulaStudentSimulationResult
    let settings: FormulaStudentSettings
    var layout: FormulaStudentTrackLayout? = nil
    @State private var metric: Metric = .speed

    var body: some View {
        GroupBox("Track response") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Track colour", selection: $metric) {
                    ForEach(Metric.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Canvas { context, size in
                    let path = mapPoints()
                    guard path.count > 1 else { return }
                    let xs = path.map(\.x), ys = path.map(\.y)
                    let minX = xs.min() ?? 0, minY = ys.min() ?? 0
                    let dx = max((xs.max() ?? 1) - minX, 1), dy = max((ys.max() ?? 1) - minY, 1)
                    let scale = min((size.width - 36) / dx, (size.height - 36) / dy)
                    let offsetX = (size.width - dx * scale) / 2 - minX * scale
                    let offsetY = (size.height - dy * scale) / 2 - minY * scale
                    func screen(_ x: Double, _ y: Double) -> CGPoint {
                        CGPoint(x: offsetX + x * scale, y: size.height - (offsetY + y * scale))
                    }

                    if result.event == .skidpad {
                        drawSkidpadAnnotations(context: context, screen: screen)
                    }

                    // Blue straight overlays (hand-drawn layout).
                    if let layout, settings.showTrackAnnotations, !settings.useCustomTrack,
                       result.event == .autocross || result.event == .endurance {
                        for range in layout.straightRanges {
                            let pts = path.filter { $0.distance >= range.startMetres && $0.distance <= range.endMetres }
                            guard pts.count > 1 else { continue }
                            var line = Path()
                            line.move(to: screen(pts[0].x, pts[0].y))
                            for p in pts.dropFirst() { line.addLine(to: screen(p.x, p.y)) }
                            context.stroke(line, with: .color(.blue.opacity(0.55)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        }
                    }

                    let values = path.map { value(atDistance: $0.distance) }
                    let low = values.min() ?? 0
                    let high = values.max() ?? 1
                    for i in 1..<path.count {
                        var line = Path()
                        line.move(to: screen(path[i - 1].x, path[i - 1].y))
                        line.addLine(to: screen(path[i].x, path[i].y))
                        context.stroke(
                            line,
                            with: .color(colour((values[i] - low) / max(high - low, 1e-9))),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                        )
                    }

                    if let layout, settings.showTrackAnnotations, !settings.useCustomTrack,
                       result.event == .autocross || result.event == .endurance {
                        let sf = screen(layout.startFinishXMetres, layout.startFinishYMetres)
                        var cord = Path()
                        cord.move(to: CGPoint(x: sf.x, y: sf.y - 10))
                        cord.addLine(to: CGPoint(x: sf.x, y: sf.y + 10))
                        context.stroke(cord, with: .color(.orange), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        for cone in layout.cones {
                            let p = screen(cone.xMetres, cone.yMetres)
                            var cross = Path()
                            cross.move(to: CGPoint(x: p.x - 4, y: p.y - 4))
                            cross.addLine(to: CGPoint(x: p.x + 4, y: p.y + 4))
                            cross.move(to: CGPoint(x: p.x - 4, y: p.y + 4))
                            cross.addLine(to: CGPoint(x: p.x + 4, y: p.y - 4))
                            context.stroke(cross, with: .color(.red), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        }
                    }

                    let start = screen(path[0].x, path[0].y)
                    context.fill(Path(ellipseIn: CGRect(x: start.x - 5, y: start.y - 5, width: 10, height: 10)), with: .color(.white))
                    context.draw(
                        Text(String(format: "%.1f–%.1f %@", low, high, unit)).font(.caption2).foregroundStyle(.secondary),
                        at: CGPoint(x: size.width - 8, y: 10),
                        anchor: .topTrailing
                    )
                }
                .accessibilityElement()
                .accessibilityLabel(L("Track map"))
                .accessibilityAddTraits(.isImage)
                .frame(height: 260)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var unit: String { metric == .speed ? "m/s" : (metric == .acceleration ? "m/s²" : "kW") }

    private var caption: String {
        switch result.event {
        case .skidpad:
            return L("White = start · colour = \(metric.title) · orange boxes = Start/Stop · orange line = timekeeping · 2 right CW then 2 left CCW.")
        case .autocross, .endurance:
            if settings.builtInTrack == .fsgDriveMap && !settings.useCustomTrack {
                return L("White = start · colour = \(metric.title) · FSG Drive map (Optimum Lap).")
            }
            return L("White = start · colour = \(metric.title) · orange = S/F · blue = straights · red × = slalom cones (≤5, ≥10 m apart).")
        case .acceleration:
            return L("White = start · colour = \(metric.title).")
        }
    }

    private func drawSkidpadAnnotations(context: GraphicsContext, screen: (Double, Double) -> CGPoint) {
        let boxes = FormulaStudentPointMassModel.skidpadBoxRectangles()
        for box in [boxes.start, boxes.end] {
            let a = screen(box.minX, box.minY)
            let b = screen(box.maxX, box.minY)
            let c = screen(box.maxX, box.maxY)
            let d = screen(box.minX, box.maxY)
            var rect = Path()
            rect.move(to: a); rect.addLine(to: b); rect.addLine(to: c); rect.addLine(to: d); rect.closeSubpath()
            context.stroke(rect, with: .color(.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 2))
        }
        // Timekeeping chord through the waist.
        let tk = FormulaStudentPointMassModel.skidpadTimekeepingSegment()
        var timing = Path()
        timing.move(to: screen(tk.x1, tk.y1))
        timing.addLine(to: screen(tk.x2, tk.y2))
        context.stroke(timing, with: .color(.orange), style: StrokeStyle(lineWidth: 3))

        // Faint circle guides.
        let r = FormulaStudentPointMassModel.skidpadCenterlineRadiusMetres()
        let sep = FormulaStudentPointMassModel.skidpadCenterSeparationMetres
        for cx in [sep / 2, -sep / 2] {
            var circle = Path()
            let steps = 64
            for i in 0...steps {
                let ang = 2 * .pi * Double(i) / Double(steps)
                let p = screen(cx + r * cos(ang), r * sin(ang))
                if i == 0 { circle.move(to: p) } else { circle.addLine(to: p) }
            }
            context.stroke(circle, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    private func value(atDistance d: Double) -> Double {
        guard let sample = result.trace.min(by: { abs($0.distanceMetres - d) < abs($1.distanceMetres - d) }) else { return 0 }
        switch metric {
        case .speed: return sample.speedMetresPerSecond
        case .acceleration: return abs(sample.accelerationMetresPerSecondSquared)
        case .power: return sample.batteryPowerKW
        }
    }

    private func colour(_ f: Double) -> Color {
        Color(hue: 0.60 - 0.58 * min(1, max(0, f)), saturation: 0.86, brightness: 0.92)
    }

    private func mapPoints() -> [(x: Double, y: Double, distance: Double)] {
        switch result.event {
        case .acceleration:
            return result.trace.map { ($0.distanceMetres, 0, $0.distanceMetres) }
        case .skidpad:
            return FormulaStudentPointMassModel.skidpadPlanPath()
        case .autocross, .endurance:
            if settings.useCustomTrack {
                let route = settings.customTrack
                if route.allSatisfy({ $0.xMetres != nil && $0.yMetres != nil }) {
                    return route.compactMap { s in s.xMetres.flatMap { x in s.yMetres.map { (x, $0, s.distanceMetres) } } }
                }
                return integrate(route)
            }
            let layout = self.layout ?? FormulaStudentPointMassModel.builtInLayout(for: settings)
            return layout.samples.compactMap { s in
                guard let x = s.xMetres, let y = s.yMetres else { return nil }
                return (x, y, s.distanceMetres)
            }
        }
    }

    private func integrate(_ route: [FormulaStudentTrackSample]) -> [(Double, Double, Double)] {
        var x = 0.0, y = 0.0, heading = 0.0
        var output: [(Double, Double, Double)] = []
        for (i, sample) in route.enumerated() {
            if i > 0 {
                let ds = max(0, sample.distanceMetres - route[i - 1].distanceMetres)
                heading += sample.curvaturePerMetre * ds
                x += cos(heading) * ds
                y += sin(heading) * ds
            }
            output.append((x, y, sample.distanceMetres))
        }
        return output
    }
}
